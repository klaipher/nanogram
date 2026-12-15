# Launch order files

One file per framework, passed to the linker with `-order_file` in release builds only
(`Telegram/BUILD`). They list, in order, the functions that run while the app launches, so the
linker places them next to each other: a cold launch then touches fewer pages of the binary.

The lists come from sampling real launches with Instruments ("App Launch", 1 ms samples), so
they cover the hot path of launch rather than every function. Names the linker cannot find
are ignored, so a stale list never breaks the build; it only lays out less of the launch.

Regenerate after large changes to the launch path. Preferred: the iPhone, because the release binary decides
which functions survive inlining. Install with `tg device`, log in, keep the phone unlocked, then:

```sh
python3 tools/dev/orderfile.py --device <DEVICE_UDID> --bundle-id org.klaipher.Nanogram \
    --dsyms ~/Library/Application\ Support/Nanogram/dsyms/<build> --runs 4 --keep-traces ~/traces/<name>
# rebuild the lists from kept traces without new launches:
python3 tools/dev/orderfile.py --device <DEVICE_UDID> --dsyms <dsyms> --from-traces ~/traces/<name>
```

On a device every sample address is mapped to the linker symbol that contains it (nm on the dSYM), so no
profiled name is lost to specializations or closures the profiler prints differently. Over Wi-Fi each launch
trace takes about 4 minutes to copy off the phone; over USB much less. The simulator mode
(`--udid <SIMULATOR_UDID>`) maps by name and stays for machines without a phone.

Generated 2026-12-15 from 5 launches of the r1215 release build on an iPhone 17 Pro Max (iOS 27.3), mapped by
address: TelegramUI 1,876 measured symbols, TelegramCore 841, Postbox 588, SwiftSignalKit 164, MtProtoKit 30 (the
Rust engine now carries most networking), each followed by the symbols of the 2026-11-08 simulator list that were
not measured (a symbol the binary lacks is ignored by the linker). Launch on that build, process start to first
frame: about 185 ms (system frameworks 63 ms, static initializers 29 ms, didFinishLaunching 58 ms).
