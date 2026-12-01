# widget-sandbox (a submodule: klaipher/widget-sandbox `nanogram`)

The framework is no longer a vendored subset. `widget-sandbox/` is the submodule
https://github.com/klaipher/widget-sandbox.git, branch `nanogram`: Telegram's v0.6.5 line (v0.6.3 was Android's c498cef)
plus the macOS app's Swift remote engine and bubble safe-area commits, with the nested QuickJS pointing at
klaipher/quickjs. Since `a779a51` (Telegram-iOS 13.5) it also has the files Telegram's untagged `bot-profile` branch
(`733594c`) changed and 13.5 vendors: `packages/core/profile.json` (surfaces, the device's safe-area layer),
`sdk_policy.h` (`WidgetSurface`, `MAX_BRIDGE_CALL_BYTES`, `MAX_HOST_CALL_BYTES`), `json.h` and the conformance set
(`auto/46`-`48`, run on a profile page, never as a message); the rest of that branch is not taken, as in 13.5. Its 885
files equal 13.5's vendored ones; the nested QuickJS is klaipher/quickjs `5c5b5d89`. One framework for Nanogram on iOS,
macOS and Android (the shared codebase plan, W3.2 and W3.4). The fork's record is `widget-sandbox/NANOGRAM-CHANGES.md`.
The text of the old numbered vendoring notes (v0.5.0 subset, the tag-by-tag history, the unedited-copy commands) is in
git history: `git show <the commit that added this version>^:third-party/widget-sandbox/VENDOR.md`.

What stays in this package is ours:

| path | what |
|---|---|
| `BUILD` | the targets below, reading the submodule's layout (`WS`, `CORPUS`, `CONFORMANCE`, `STRESS`, `FIXTURES`, `SANDBOX` at its top) |
| `ios/WidgetSandboxIntl.swift`, `ios/Tests/` | the public entry of the Intl glue and its test, on the Intl fixture |
| `gesture/{GesturePolicy,SdkPolicy,CpuBudget}Tests.cpp` | the hosts for the shared-fixture tests of upstream's C++ policies (Telegram-iOS 13.5's bodies; they pass against the pin) |

## Where each former copy now comes from

| was (v0.5.0, copied) | now (the submodule) |
|---|---|
| `corpus/` | `widget-sandbox/corpus/` |
| `conformance/` | `widget-sandbox/packages/conformance/` (`tools/report.mjs` for `Tests/WidgetHarness/Tools/conformance_report.sh`) |
| `stress/` | `widget-sandbox/packages/stress/` |
| `profile/profile.json` | `widget-sandbox/packages/core/profile.json` (`IDL/generate-profile-tables.py` reads it) |
| `fixtures/{intl-cases,gesture-policy,sdk-policy,cpu-budget,paint-policy}.json` | `widget-sandbox/packages/core/tests/fixtures/` (`:PaintPolicyFixture` for WidgetRuntime's `PaintPolicyTests`) |
| `VERSION.json` | `widget-sandbox/VERSION.json` (`:VersionJSON` for WidgetRuntime's `VersionTests`) |
| `gesture/twidget/*.h` (`version.h` included), `gesture/*.cpp` | `widget-sandbox/packages/desktop/sandbox/{include/twidget,src}/` |
| `ios/PluralRules.swift` | `widget-sandbox/packages/ios/Sources/WidgetSandbox/PluralRules.swift` |
| `ios/IntlBridge.swift` (the "Intl delegation" tail of `SandboxEngine.swift`, after an `import Foundation`) | the genrule `:IntlBridgeSource`, which cuts it out of the submodule's `SandboxEngine.swift` at build time (the bytes equal the old copy's when the source is unchanged) |

Resource bundles: the test groups `:WidgetCorpus` and `:WidgetConformance` now carry the submodule's paths
(`widget-sandbox/corpus/…`, `widget-sandbox/packages/conformance/…`) inside a test bundle; the harness bundles
(`:WidgetCorpusBundle`, `:WidgetConformanceBundle`, `:WidgetStressBundle`) strip them, so the app's layout is unchanged.
`:WidgetConformance` no longer carries the web harness, `results/` or `catalogue.md`.

## The v0.6.x limits: followed since Telegram-iOS 13.5

Telegram-iOS 13.5's WidgetRuntime, merged here, follows the v0.6.0-v0.6.5 limits that the 13.2 runtime did not:

- the nesting-depth cap (decision L3, v0.6.5: 1024 levels, `Limits::nestingDepth`, counted in the node cap's walk,
  `RenderTree::checkDocumentNodes`; the parser's own `maxDepth` stays 256), and the 2,000-node cap
  (`Limits::documentNodes`, `auto/44-stop-nodes`);
- the paint limit (decision L2: at most 16 heavy boxes, 2 with a backdrop filter; `Render/PaintPolicy`, `auto/37`-`43`, the
  `paint-*` attack pages). `LayerTreePainter` keeps our cap of 16 nested filters (`kMaxNestedFilters`, counted through a
  backdrop's replay) on top, since a replay can still double the decoder's heavy boxes;
- the canvas command cap (4,000 per canvas in one task, `auto/19-limits`);
- the layout limit (v0.6.3, `attacks/render-nested-flex`): `RenderTree::layOut` gives a document 100,000 + 50 per element
  boxes per layout through twidget's `set_layout_budget` / `layouts_fresh()` / `layout_over_budget()`, and past it
  `Runtime::stopForLayout` posts the diagnostic `layout-limit` and stops the widget under every policy ("Layout limit
  exceeded: one layout laid out more than N boxes (max 100000 + 50 per element)"; `StopGuardTests`, `RenderCorpusTests`).
  It replaces the 13.2 runtime's `renderWithinBudget`, which had the same budget;
- the layout-query limit (128 queries and 1,000 ms per task, `Runtime::queryLimitHit` over the vendored
  `CpuBudget::queryLimitHit`; `LayoutQueryLimitTests`);
- the CPU quota's debt model (`CpuBudget`: the whole slice for every task, no floor).

`Tests/WidgetHarness/Conformance/baseline.json` is 13.5's and expects these passes; re-record it after the combined build
(`Tools/conformance_report.sh --record`). The profile cases `auto/46`-`48` are in the pinned manifest, which equals
13.5's, so `ConformanceRunnerTests.testTheProfileCasesAreTheirOwnSet` reads them from the submodule.
Corpus goldens (`WidgetRuntime/Tests/CorpusGoldens`) are ours, drawn by the klaipher/twidget pin, not 13.5's; if the
pin at `a23d978` draws a page differently, regenerate them with `WR_GOLDENS_UPDATE=1` (the header of
`CorpusGoldenTests.cpp`) after the combined build.
