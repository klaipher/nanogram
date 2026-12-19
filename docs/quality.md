# Apple diagnostics and pre-push checks

Use the same scripts for iOS and macOS. The Mac finds them at the committed core pin.
Install the repository SwiftLint with `python3 tools/dev/lint/tglint.py install`. For the local
changed-line gate install `brew install ruff shellcheck actionlint zizmor gitleaks`. For deeper
local checks install `brew install llvm cppcheck periphery`. Keep Xcode selected for Apple builds.
Homebrew LLVM provides clang-tidy separately.

## Before a push

- `tools/dev/tg lint --base origin/main` runs the pinned SwiftLint profile on the changes.
- `tools/dev/tg quality --base origin/main --tip HEAD --require-tools` runs the additional
  offline checks on the committed delta. Each pre-push hook supplies its real base and tip.
  A clean metadata-only push still checks tool availability. No implicit installation.
- Gitleaks sees added source and script lines on stdin and reports only a redacted failure.
  No history, app data, provisioning files or signing directories are inputs. No source is sent off-device.
- Ruff checks Python correctness, security and performance. Definite syntax, unknown-name,
  invalid control-flow and selected security failures block. ShellCheck warnings and errors block
  on changed script lines. The diff also compares base and tip diagnostics so deleting an import or
  assignment cannot silently introduce a new error on an untouched line. Workflow changes run actionlint and offline zizmor. High-severity findings
  at high confidence block. Swift style and potential optimization findings remain review items.
- A reviewed exception in `tools/dev/lint/reviewed.json` names one relative path, rule, exact line,
  context hash and reason. Hash input is the normalized line and five lines either side, joined by LF.
  Workflow security reviews hash the complete file. Any mismatch reopens the finding. Never add wildcards
  or blanket exclusions for a useful rule. Read exceptions from the pushed revision. A different local
  SwiftLint configuration stops the check. Do not update hashes automatically.

## Deeper checks

- `tools/dev/tg api-audit --verify-tools` probes Swift and Clang deprecation diagnostics on temporary
  examples. `tools/dev/tg api-audit --format-lint path/to/File.swift` runs Xcode swift-format in read-only
  mode with four-space indentation. These tools complement the SwiftLint checks.
- `tools/dev/tg api-audit --log /absolute/path/to/build.log --json /tmp/apis.json` collects distinct
  compiler-reported sites and symbols. Pass `--compare /tmp/previous.json --strict` to reject increases
  per symbol and file. Use equivalent clean builds with the same SDK, scheme and compiler flags.
  The report also lists Bazel external source diagnostics separately. Strict mode rejects every
  unreviewed external warning or error, independently of the app JSON. Three Swift host tool warnings
  require exact matches for severity, path, line, column, full message and current registry hashes in
  `MODULE.bazel.lock`. Audit logs from the same checkout and dependency resolution that produced them.
  Missing warnings in a cached build do not demonstrate a successful migration.
- `tools/dev/tg quality --apple-analyze` runs Xcode's static analyzer on the media and HTTP Objective-C
  files with the installed simulator SDK. A full native review also needs flags for each translation unit.
- `tools/dev/tg quality --compile-db /path/to/compile_commands.json --native file.cpp` uses clang-tidy
  and Cppcheck. Supply only a trusted local compilation database matching the files and build.
- `tools/dev/tg quality --project-root /path/to/package --index-store /path/to/index/store` runs Periphery
  without building. Index the intended targets, extensions and tests first. Keep reflection, callbacks,
  plugins and dynamically registered entry points under manual review.
- `swift package migrate --target Example --to-feature ExistentialAny` is an example of an editing
  command for an isolated SwiftPM checkout. Inspect diffs and run tests. It migrates language features.
  Review SDK replacements individually and measure CPU, memory, latency, cancellation and output parity.


## Zero compiler warnings

The target is zero across all modules, including generated sources and build dependencies.
The normal build, test, device and TestFlight paths, plus watchOS simulator and renderer builds, stream diagnostics through
`tools/dev/lint/build_warnings.py`. The check preserves compiler output. It fails on a new
diagnostic before installation or upload. Existing compiler failures still fail through
Bash pipefail. An incremental run covers only emitted diagnostics. Confirm totals with a
clean build, using the same toolchain and configuration. Keep raw logs private.

Three exact host-tool messages are tied to registry hashes (see the API audit above).
The two compatibility diagnostics in application code remain visible and are counted
separately. A change to the message, position or surrounding code requires a fresh review.

- Geocoding needs structured street, region and ocean fields. A localized address cannot
  replace these reliably when choosing the precision of shared locations.
  See [MKAddressRepresentations](https://developer.apple.com/documentation/mapkit/mkaddressrepresentations)
  and [Apple DTS](https://developer.apple.com/forums/thread/795687).
- The initial window serves background startup and AppLock before a window scene connects.
  Remove this compatibility entry with a verified [scene lifecycle migration](https://developer.apple.com/documentation/uikit/transitioning-to-the-uikit-scene-based-life-cycle).
  Test cold VoIP startup, AppLock and keyboard reconnection.

When a warning disappears, remove its entry in the same change. Do not disable a whole
warning class, file, package or language. Keep compiler diagnostics enabled in line with
[Apple build settings](https://developer.apple.com/documentation/xcode/build-settings-reference).
