#!/usr/bin/env python3
"""Regenerate Telegram/OrderFiles/*.order from real app launches.

Usage:
    # Simulator (app installed and logged in):
    python3 tools/dev/orderfile.py --udid <SIMULATOR_UDID> [--runs 3]
    # iPhone over USB (preferred: the release binary decides what survives inlining). Install with
    # `tg device`, log in, unlock the phone, then pass the dSYMs of that build:
    python3 tools/dev/orderfile.py --device <DEVICE_UDID> --bundle-id <id> --dsyms bazel-bin/Telegram [--runs 5]

What it does:
1. Records --runs cold launches with the Instruments "App Launch" template (xctrace).
2. Collects every function seen in the samples of each framework, in order of first
   appearance (outermost frame first, so callers come before callees).
3. Maps the profiler's simplified names back to linker symbols with nm + swift-demangle,
   using the installed simulator binaries, or on a device the dSYMs of the installed build (Swift
   symbol names do not depend on the build configuration). Overloads that share a simplified name are all listed; that is harmless.
4. Writes one order file per framework. The release link passes them with -order_file.

The lists are an approximation from 1 ms sampling: they cover the launch's hot path, not every
function. A symbol the linker cannot find is ignored, so stale entries never break the build.
"""
import argparse
import bisect
import collections
import json
import os
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

FRAMEWORKS = {
    'TelegramUIFramework': 'TelegramUI',
    'TelegramCoreFramework': 'TelegramCore',
    'PostboxFramework': 'Postbox',
    'SwiftSignalKitFramework': 'SwiftSignalKit',
    'MtProtoKitFramework': 'MtProtoKit',
}
BUNDLE_ID = 'ph.telegra.Telegraph'
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def run(args, **kwargs):
    return subprocess.run(args, check=False, capture_output=True, text=True, **kwargs)


def samples_from_trace(trace_path, xml_path):
    with open(xml_path, 'w') as out:
        subprocess.run(['xcrun', 'xctrace', 'export', '--input', trace_path, '--xpath',
                        '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'],
                       stdout=out, stderr=subprocess.DEVNULL, check=False)
    if os.path.getsize(xml_path) == 0:
        return []
    root = ET.parse(xml_path).getroot()
    ids = {el.get('id'): el for el in root.iter() if el.get('id') is not None}
    resolve = lambda el: ids[el.get('ref')] if el.get('ref') is not None else el
    samples = []
    for row in root.iter('row'):
        t, frames = None, []
        for c in row:
            c = resolve(c)
            if c.tag == 'sample-time':
                t = int(c.text)
            elif c.tag in ('backtrace', 'tagged-backtrace'):
                for f in c:
                    f = resolve(f)
                    if f.tag != 'frame':
                        continue
                    binary, load = None, None
                    for b in f:
                        b = resolve(b)
                        if b.tag == 'binary':
                            binary = b.get('name')
                            load = b.get('load-addr')
                    addr = None
                    if f.get('addr') and load:
                        try:
                            addr = int(f.get('addr'), 16) - int(load, 16)
                        except ValueError:
                            addr = None
                    frames.append((f.get('name') or '', binary or '', addr))
        if t is not None:
            samples.append((t, frames))
    return samples


def text_vmaddr(binary_path):
    out = run(['otool', '-l', binary_path]).stdout.split('\n')
    for i, line in enumerate(out):
        if line.strip() == 'segname __TEXT':
            for follow in out[i + 1:i + 4]:
                parts = follow.split()
                if len(parts) == 2 and parts[0] == 'vmaddr':
                    return int(parts[1], 16)
    return 0


def address_symbolizer(binary_path):
    """Maps an offset from the binary's load address to the linker symbol that contains it (nm -n on the
    dSYM or unstripped binary). Names alone miss specializations and closures the profiler prints differently."""
    base = text_vmaddr(binary_path)
    starts, names = [], []
    for line in run(['nm', '-n', '--defined-only', binary_path]).stdout.split('\n'):
        parts = line.split(' ', 2)
        if len(parts) != 3 or parts[1] not in ('t', 'T'):
            continue
        starts.append(int(parts[0], 16))
        names.append(parts[2])

    def lookup(offset):
        # Non-leaf frames hold return addresses: look up the byte before.
        target = base + offset - 1
        index = bisect.bisect_right(starts, target) - 1
        return names[index] if index >= 0 else None
    return lookup


def symbol_map(binary_path):
    names = run(['nm', '-j', binary_path]).stdout.split('\n')
    names = sorted(set(n for n in names if n))
    joined = '\n'.join(names) + '\n'
    full = run(['xcrun', 'swift-demangle'], input=joined).stdout.split('\n')
    simplified = run(['xcrun', 'swift-demangle', '--simplified'], input=joined).stdout.split('\n')
    mapping = collections.defaultdict(list)
    for name, a, b in zip(names, full, simplified):
        for key in (name, a, b, name[1:] if name.startswith('_') else None):
            if key:
                mapping[key].append(name)
    return mapping


def find_dsym_binary(dsyms, framework):
    suffix = os.path.join(f'{framework}.framework.dSYM', 'Contents', 'Resources', 'DWARF')
    for dirpath, _, files in os.walk(dsyms):
        if dirpath.endswith(suffix) and framework in files:
            return os.path.join(dirpath, framework)
    return None


def terminate_on_device(device, executable):
    # devicectl lists processes by executable URL; terminate every instance of the app's executable.
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, 'processes.json')
        run(['xcrun', 'devicectl', 'device', 'info', 'processes', '--device', device, '--json-output', out])
        try:
            with open(out) as f:
                procs = json.load(f).get('result', {}).get('runningProcesses', [])
        except (ValueError, OSError):
            procs = []
    for p in procs:
        url = (p.get('executable') or '').rstrip('/')
        if url.endswith(f'/{executable}.app/{executable}') and p.get('processIdentifier'):
            run(['xcrun', 'devicectl', 'device', 'process', 'terminate', '--device', device,
                 '--pid', str(p['processIdentifier'])])


def main():
    parser = argparse.ArgumentParser()
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument('--udid', help='simulator UDID')
    target.add_argument('--device', help='iPhone UDID (USB); needs --dsyms')
    parser.add_argument('--bundle-id', default=BUNDLE_ID)
    parser.add_argument('--executable', default='Nanogram')
    parser.add_argument('--dsyms', help='directory with the dSYMs of the build installed on the device')
    parser.add_argument('--runs', type=int, default=3)
    parser.add_argument('--keep-traces', help='copy the launch traces to this directory')
    parser.add_argument('--from-traces', help='device mode: build the lists from these symbolicated .trace files '
                        '(a directory) instead of recording new launches')
    args = parser.parse_args()

    app = None
    if args.device:
        if not args.dsyms or not os.path.isdir(args.dsyms):
            sys.exit("--device needs --dsyms <directory with the installed build's dSYMs>")
    else:
        app = run(['xcrun', 'simctl', 'get_app_container', args.udid, args.bundle_id, 'app']).stdout.strip()
        if not app:
            sys.exit('Telegram is not installed on the simulator')

    first_seen = collections.OrderedDict()
    recorded = sorted(os.path.join(args.from_traces, n) for n in os.listdir(args.from_traces)
                      if n.endswith('.trace')) if args.from_traces else None
    with tempfile.TemporaryDirectory() as tmp:
        for i in range(len(recorded) if recorded is not None else args.runs):
            if recorded is not None:
                samples = samples_from_trace(recorded[i], os.path.join(tmp, f'launch{i}.xml'))
                print(f'{os.path.basename(recorded[i])}: {len(samples)} samples')
                for _, frames in sorted(samples, key=lambda s: s[0]):
                    for name, binary, addr in reversed(frames):
                        if binary in FRAMEWORKS:
                            first_seen.setdefault((binary, name, addr), None)
                continue
            trace = os.path.join(tmp, f'launch{i}.trace')
            if args.device:
                terminate_on_device(args.device, args.executable)
                run(['xcrun', 'xctrace', 'record', '--template', 'App Launch', '--device', args.device,
                     '--time-limit', '8s', '--output', trace, '--launch', '--', args.bundle_id])
                run(['xcrun', 'xctrace', 'symbolicate', '--input', trace, '--dsym', args.dsyms])
            else:
                run(['xcrun', 'simctl', 'terminate', args.udid, args.bundle_id])
                run(['xcrun', 'xctrace', 'record', '--template', 'App Launch', '--device', args.udid,
                     '--time-limit', '8s', '--output', trace, '--launch', '--', app])
            samples = samples_from_trace(trace, os.path.join(tmp, f'launch{i}.xml'))
            print(f'launch {i + 1}: {len(samples)} samples')
            if args.keep_traces:
                os.makedirs(args.keep_traces, exist_ok=True)
                subprocess.run(['cp', '-R', trace, args.keep_traces], check=False)
            for _, frames in sorted(samples, key=lambda s: s[0]):
                for name, binary, addr in reversed(frames):
                    if binary in FRAMEWORKS:
                        first_seen.setdefault((binary, name, addr), None)
        if recorded is not None:
            pass
        elif args.device:
            terminate_on_device(args.device, args.executable)
        else:
            run(['xcrun', 'simctl', 'terminate', args.udid, args.bundle_id])

    out_dir = os.path.join(ROOT, 'Telegram', 'OrderFiles')
    for framework, short in FRAMEWORKS.items():
        if args.device:
            binary_path = find_dsym_binary(args.dsyms, framework)
            if not binary_path:
                print(f'{short}.order: no dSYM for {framework}, left unchanged')
                continue
        else:
            binary_path = os.path.join(app, 'Frameworks', f'{framework}.framework', framework)
        mapping = symbol_map(binary_path)
        by_address = address_symbolizer(binary_path) if args.device else None
        symbols, missed = [], 0
        for binary, name, addr in first_seen:
            if binary != framework:
                continue
            if by_address is not None and addr is not None:
                symbol = by_address(addr)
                if symbol:
                    symbols.append(symbol)
                    continue
            candidates = mapping.get(name)
            if candidates:
                symbols.extend(candidates[:4])
            else:
                missed += 1
        symbols = list(dict.fromkeys(symbols))
        with open(os.path.join(out_dir, f'{short}.order'), 'w') as f:
            f.write('\n'.join(symbols) + '\n')
        print(f'{short}.order: {len(symbols)} symbols ({missed} profiled names not found)')


if __name__ == '__main__':
    main()
