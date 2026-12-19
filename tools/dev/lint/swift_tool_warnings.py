"""Exact host tool diagnostics, tied to the selected Bazel Central Registry sources."""
import json
from pathlib import Path


def reviewed(hashes):
    def pinned(module, version, source_hash, module_hash):
        prefix = f"https://bcr.bazel.build/modules/{module}/"
        # Lockfiles can contain several candidate MODULE.bazel entries. A second
        # resolved archive, a new version or a registry edit reopens the review.
        selected = {key: value for key, value in hashes.items()
                    if key.startswith(prefix) and key.endswith("/source.json")}
        base = f"{prefix}{version}/"
        return (selected == {base + "source.json": source_hash}
                and hashes.get(base + "MODULE.bazel") == module_hash)

    accepted = {}
    # The compatibility accessors still support old commands and old help decoders in 1.7.1.
    if pinned("swift_argument_parser", "1.7.0",
              "b9b952cba0c748083b9b891e6ac46d347c92d37e8a92ead96d2a54b966bacd87",
              "40d4e44950e44973dcf8590bcee637591de196b5dbe3696d07eb342b74d53672"):
        prefix = "external/swift_argument_parser+/Sources/ArgumentParser/"
        accepted[prefix + "Parsable Types/ParsableArguments.swift:76:8: warning: "
                 "'_errorLabel' is deprecated: Use _errorPrefix instead. [#DeprecatedDeclaration]"] = "ArgumentParser 1.7.0"
        accepted[prefix + "Usage/DumpHelpGenerator.swift:209:15: warning: "
                 "'customDeprecated' is deprecated: Use custom instead. [#DeprecatedDeclaration]"] = "ArgumentParser 1.7.0"
    # The rules_swift MODULE.bazel digest pins the SymbolKit archive and its format compatibility encoder.
    if pinned("rules_swift", "4.5.0",
              "32d780fdd32c8d006a2f56c640e6f760971d41307e822ad60dd2219b18d64a13",
              "007e733163f5426f17ca3acc6b3c0b0bb9ea9b6e2f4ff7fba605fe634e67992f"):
        accepted["external/rules_swift++http_archive+com_github_apple_swift_docc_symbolkit/Sources/SymbolKit/"
                 "UnifiedSymbolGraph/UnifiedSymbolGraph+Encodable.swift:44:30: warning: 'relationships' is deprecated: "
                 "Use unifiedRelationships and orphanRelationships instead [#DeprecatedDeclaration]"] = "SymbolKit swift-5.10-RELEASE"
    return accepted


def report(diagnostics):
    if not diagnostics:
        return 0
    lock = Path(__file__).resolve().parents[3] / "MODULE.bazel.lock"
    try:
        accepted = reviewed(json.loads(lock.read_text())["registryFileHashes"])
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        accepted = {}
    pending = diagnostics.difference(accepted)
    print(f"Bazel external diagnostics: {len(diagnostics) - len(pending)} reviewed, {len(pending)} unreviewed")
    for line in sorted(diagnostics):
        print(f"[{accepted.get(line, 'unreviewed')}] {line}")
    return len(pending)
