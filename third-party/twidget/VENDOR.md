# twidget (a submodule: klaipher/twidget `nanogram`)

The renderer is no longer a vendored copy. `twidget/` is the submodule https://github.com/klaipher/twidget.git, branch
`nanogram`: Telegram's twidget on the Android line (4769d72, the reorganised layout) plus the macOS branch's commits
plus this app's litehtml and Apple-layer edits (the 91 numbered edits of the old VENDOR.md, as carried, adapted or
dropped in the fork's `NANOGRAM-CHANGES.md`), plus the gumbo limits. Since `a23d978` it also carries Telegram-iOS 13.5's
litehtml and Apple-layer edits (VENDOR edits 92-129 and 200-208 of 13.5's copy, merged three-way on 13.2's), so
`LHHostSupport.h` equals 13.5's and `litehtml::document` has 13.5's layout budget (`set_layout_budget`,
`layouts_fresh()`, `layout_over_budget()`, which WidgetRuntime's `RenderTree::layOut` reads) on the same counter as the
fork's core-renderer stop (`layout_exhausted()`). Since `8a76284` (2026-12-04) it is also merged with Telegram's twidget
`4e91abb`, the pin of telegram-macos 13.3.0 (merge `f24c32f`; below, "Telegram's 4e91abb"). One renderer for Nanogram on
iOS, macOS and Android (the shared codebase plan, W3.3 and W3.4). The old text, with the full record of the 91 edits, is
`docs/shared/twidget-ios-vendor-history.md`.

What stays here is ours:

| path | what |
|---|---|
| `BUILD` | the targets below, reading the fork's layout (`TW`, `LHP`, `APPLE`, `ASSETS` at its top) |
| `tests/*.cpp`, `tests/test_container.h` | the host tests of the litehtml fork and the deterministic test container: Telegram-iOS 13.5's eight, unedited but for two cases of `external_test.cpp`'s `testACountedPrintWaitsForTheRun` (below); they pass against the fork at `8a76284` |
| `tests/LiteHTMLTests/` | 21 iOS-simulator tests of the Apple layer that differ from the fork's, with `LHTestShim.h` (AppKit spellings and the corpus path). The other 9 (BackgroundImageExclusion, SVGLayerExport, PixelSnap, ColorMatch, FormRendering, SourceFilterCache, PointerEventsHit, FontCache, CSSMath) are byte-identical to `twidget/apple/Tests/LiteHTMLTests` and compiled from the submodule by `FORK_LITEHTML_TESTS` in the BUILD |
| `tests/DocumentTests/` | two Swift renderer tests (DashboardLayout, CompositorClip) that differ from the fork's; DamageBand and CachePurge are byte-identical to `twidget/apple/Tests/TwidgetRendererTests` and compiled from the submodule (`FORK_RENDERER_TESTS`). The 19 that differ stay here until their iOS changes are upstreamed into the fork |

## Where each former path now comes from

| was | now (the submodule) |
|---|---|
| `LiteHTML/litehtml/{src,include}` | `litehtml/{src,include}` |
| `LiteHTML/*.mm`, `*.h`, `core/`, `include/` | `apple/Sources/LiteHTML/` |
| `TwidgetAssets/` | `apple/Sources/TwidgetAssets/` (the icon sources `icons/*`, `icons.json` are there now, unused) |
| `Examples/chats/` | `apple/Examples/chats/` (13 files, five of them newer) |
| `../gumbo/{src,include}` | `litehtml/src/gumbo`, `litehtml/gumbo-include` (`//third-party/twidget:gumbo`; `//third-party/gumbo` is an alias that keeps the html5lib tests) |
| `LICENSE`, `THIRD_PARTY_NOTICES.md` | the fork's |

Consumers include the host-support header as `third-party/twidget/twidget/apple/Sources/LiteHTML/LHHostSupport.h`.

## Fork follow-up

- Carried by the fork since 456583c: edit 47 (UAX #9 levels through the host, `bidi_levels`). The calc trees of edits 48,
  49 and 56 (`calc_node`, counted references) are in the fork too, so `tests/fork_test.cpp` is upstream's whole file again,
  its first edit 48 block included.
- Where the fork and 13.5 differ (the fork's `NANOGRAM-CHANGES.md` has the list): the fork's repeating-gradient guard,
  `var()` token budget (16,384) and its rule not to cache viewport-unit declarations stay; an exhausted layout budget stays
  exhausted, so a later `render()` of that document lays out nothing and reports `layout_over_budget()` again (13.5
  forgets it at the next `render()`; WidgetRuntime stops the widget at the first, so both behave the same here).
- C++ standard: the fork's CMake builds the portable half as C++20; this BUILD keeps `-std=gnu++17` for litehtml and the Apple
  layer, as the fork's SwiftPM package does.

## Telegram's 4e91abb (telegram-macos 13.3.0), merged at `8a76284`

The fork's `NANOGRAM-CHANGES.md` ("Merged with Telegram's 4e91abb") has every decision. For this app:

- Nothing this BUILD compiles was added, removed or renamed. The one new file under its globs is the header
  `litehtml/include/litehtml/c_locale.h` (CSS numbers read and printed in the C locale through a `newlocale` locale and
  `strtod_l`, whatever `LC_NUMERIC` the process has; Telegram 80b75c5): header-only, no I/O
  (`WidgetRuntimeNoIOScanTests` scans it with the rest of `:ScanSources`). No Rust, no new submodule, no new flag.
- Not used here: the html5ever parser (`litehtml/html5`, Rust, the Mac's default parser), the Rust port (`rust/`) and
  `core/`. They are outside every glob and must stay so. gumbo stays this app's parser (`:gumbo`,
  `//third-party/gumbo`).
- gumbo: Telegram's two parser stops (6f41081) are options, `max_open_elements` and `max_cloned_bytes_over_input`, -1
  (off) in `kGumboDefaultOptions`, so WidgetRuntime's parser (`optionsFor` copies the defaults) and the gumbo tests are
  unchanged. litehtml's own documents (`createFromString`: `LHDocument`, the host tests, the WidgetRuntime tests that
  compare with a parse) turn them on: 400 open elements, and clones up to the input's length plus 1 MiB; past either
  the parse stops and the document reports `sanitizer_limit("elements")` (`GumboOutput::truncated`).
- New `document_container` hooks with defaults that keep this app's behaviour: `build_depth_limit()` 256 (Telegram's
  hosts on the Mac answer 128; `document::max_build_depth` is now public and 128, WidgetRuntime builds to
  `max_external_depth`, 256), `matching_selectors_limit()` 0 (none; the Mac answers 256), `measures_text_later()` false.
  `LHContainer` answers Telegram's values only under `TARGET_OS_OSX`.
- What changes on iOS (Telegram's hardening, taken as Telegram has it): lengths clamp at 2^25 px (a transform or shadow
  length that reaches the clamp is unset, as a non-finite one was); generated content is no sibling for `:first-child`,
  `:nth-*` and the `+`/`~` combinators (7661f1b, in place of edit 120's rule); an element's counters are counted once
  (4383064); `:nth-*` arithmetic in 64 bits; a selector budget for matching outside a pass (a no-op while an edit-18
  step session is open); the 1,000-track grid lists; the table's padded-cell budget; SVG arcs with non-finite angles;
  per-element `var()` budget and the generated-content byte budget beside the fork's caps.
- `tests/external_test.cpp`: with 4383064 a story hovered or classed in the middle no longer counts again, so the
  stories after it keep their numbers and their `::before`. The two middle-story cases of
  `testACountedPrintWaitsForTheRun` now expect every story kept (13.5's copy expected s4-s6 made again);
  `structureMatchesFresh` (equal to a fresh build) holds either way.
- The Apple layer: `LHContainer.mm` encodes icon PNGs with ImageIO's `CGImageDestination` (`ImageIO` is in
  `sdk_frameworks`) and reads `twa::parseIconURL` (`:TwidgetAssets`); `LHImages` gains `iconPNGDataURL`. The macOS-only
  raster decode policy (1024 px a side) is guarded out on iOS, which keeps its image policy (4096 px, 16 Mpx).

## Telegram-Android 13.4.4's core renderer fixes, at `724c7f4` (2026-12-06)

The pin moved from `8a76284` to `724c7f4` with the fork's port of Telegram-Android 13.4.4's twidget fixes (its pin is
Telegram's `21f54c1` on `bot-profile`): the bot profile page surface, device safe area and viewport (`d6eabf2`), a
scripted layer that keeps the overflow clip it moves under (`3b6c9b1`), and `21f54c1`'s tighter image limits (1,024
URLs and 4 MiB of URL bytes over a widget's life, were 4,096 and 32 MiB). All of it is in the fork's top-level
`core/` (TwidgetCore, the renderer behind the fork's `platforms/` backends: `core/src/{css,renderer}.{cpp,h}`,
`tests/core_tests.cpp`), which no glob of this BUILD reaches (above: `core/` must stay outside; the Apple layer's own
`apple/Sources/LiteHTML/core/` is unchanged). Nothing this app compiles changed; the pin moves so that the three apps
keep one twidget commit.

## Bazel targets (`BUILD`)

`:litehtml_fork` (the litehtml sources, `-O2`), `:gumbo`, `:TwidgetAssets`, `:LiteHTML` (the Objective-C++ layer; links
`z`, which `LHContainer.mm` needs), the host tests `:TwidgetLitehtmlSmokeTests`, `:TwidgetForkTests`, `:TwidgetExternalTests`,
`:TwidgetSchemeTests`, `:TwidgetProfileHooksTests`, `:TwidgetCssNestingTests`, `:TwidgetCssListsTests`,
`:TwidgetPseudoNestingTests`, the simulator test `:TwidgetRenderingTests`, and `:litehtml_test_container`, `:ScanSources`,
`:GumboScanSources`. The litehtml sources are compiled by this package only: the fork's own `CMakeLists.txt` and
`Package.swift` are not used.
