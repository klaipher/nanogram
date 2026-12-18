"""Summarize UIClock and UIHitch for one device and run. Read exported text on stdin."""
import json
import re
import sys

NUMBER = r"(\d{1,12}(?:\.\d{1,9})?)"
CLOCK = re.compile(r"UIClock shared intervals=(\d+) activeS=" + NUMBER +
                   r" late=(\d+) gapMsPerS=" + NUMBER + " maxGapMs=" + NUMBER +
                   r" batches5ms=(\d+) maxBatchMs=" + NUMBER + r" peakClients=(\d+)\b")
DAY = re.compile("UIHitch MetricKit trackedS=" + NUMBER + " hitchMs=" + NUMBER +
                 " msPerS=" + NUMBER + r"(?:\s|$)")
MX = re.compile("UIHitch MetricKit MX ratio=" + NUMBER + r"(?:\s|$)")


def summarize(stream):
    active = lost = longest = work = tracked = hitches = ratios = 0.0
    clients = batches = windows = mx = days = 0
    while chunk := stream.readline(4097):
        if len(chunk) > 4096:
            while chunk and not chunk.endswith(b"\n"):
                chunk = stream.readline(4097)
            continue
        line = chunk.decode("utf-8", errors="replace")
        if match := CLOCK.search(line):
            _, seconds, _, rate, gap, slow, batch, count = map(float, match.groups())
            if not (seconds > 0 and rate <= 1000 and gap < 1000 and max(count, slow) < 1e12):
                continue
            active += seconds
            lost += rate * seconds
            longest = max(longest, gap)
            work = max(work, batch)
            batches += int(slow)
            clients = max(clients, int(count))
            windows += 1
        elif match := DAY.search(line):
            seconds, hitch, rate = map(float, match.groups())
            if seconds > 0 and rate <= 1000 and hitch <= seconds * 1000:
                tracked += seconds
                hitches += hitch
                days += 1
        elif match := MX.search(line):
            ratios += float(match[1])
            mx += 1
    result = {}
    if active:
        result["clock"] = dict(windows=windows, activeS=round(active, 2),
                               gapMsPerS=round(lost / active, 3), maxGapMs=longest,
                               batches5ms=batches, maxBatchMs=work, peakClients=clients)
    if tracked:
        result["system"] = dict(reports=days, trackedS=round(tracked, 2),
                                msPerS=round(hitches / tracked, 3))
    if mx:
        result["mx"] = dict(reports=mx, meanRawRatio=round(ratios / mx, 8))
    return result


if __name__ == "__main__":
    print(json.dumps(summarize(sys.stdin.buffer), sort_keys=True, indent=2, allow_nan=False))
