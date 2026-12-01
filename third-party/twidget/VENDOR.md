# twidget (a submodule: klaipher/twidget `nanogram`)

The renderer is no longer a vendored copy. `twidget/` is the submodule https://github.com/klaipher/twidget.git, branch
`nanogram`: Telegram's twidget on the Android line (4769d72, the reorganised layout) plus the macOS branch's commits
plus this app's litehtml and Apple-layer edits (the 91 numbered edits of the old VENDOR.md, as carried, adapted or
dropped in the fork's `NANOGRAM-CHANGES.md`), plus the gumbo limits. Since `a23d978` it also carries Telegram-iOS 13.5's
litehtml and Apple-layer edits (VENDOR edits 92-129 and 200-208 of 13.5's copy, merged three-way on 13.2's), so
`LHHostSupport.h` equals 13.5's and `litehtml::document` has 13.5's layout budget (`set_layout_budget`,
`layouts_fresh()`, `layout_over_budget()`, which WidgetRuntime's `RenderTree::layOut` reads) on the same counter as the
fork's core-renderer stop (`layout_exhausted()`). One renderer for Nanogram on iOS, macOS and Android (the shared
codebase plan, W3.3 and W3.4). The old text, with the full record of the 91 edits, is
`docs/shared/twidget-ios-vendor-history.md`.

What stays here is ours:

| path | what |
|---|---|
| `BUILD` | the targets below, reading the fork's layout (`TW`, `LHP`, `APPLE`, `ASSETS` at its top) |
| `tests/*.cpp`, `tests/test_container.h` | the host tests of the litehtml fork and the deterministic test container: Telegram-iOS 13.5's eight, unedited; they pass against the fork at `a23d978` |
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

## Bazel targets (`BUILD`)

`:litehtml_fork` (the litehtml sources, `-O2`), `:gumbo`, `:TwidgetAssets`, `:LiteHTML` (the Objective-C++ layer; links
`z`, which `LHContainer.mm` needs), the host tests `:TwidgetLitehtmlSmokeTests`, `:TwidgetForkTests`, `:TwidgetExternalTests`,
`:TwidgetSchemeTests`, `:TwidgetProfileHooksTests`, `:TwidgetCssNestingTests`, `:TwidgetCssListsTests`,
`:TwidgetPseudoNestingTests`, the simulator test `:TwidgetRenderingTests`, and `:litehtml_test_container`, `:ScanSources`,
`:GumboScanSources`. The litehtml sources are compiled by this package only: the fork's own `CMakeLists.txt` and
`Package.swift` are not used.
