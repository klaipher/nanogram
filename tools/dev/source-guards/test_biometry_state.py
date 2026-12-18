"""Exercise the biometric-state accessor with synthetic values, without LocalAuthentication."""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
AUTH = ROOT / "submodules/LocalAuth/Sources/LocalAuth.swift"
ENTRY = ROOT / "submodules/PasscodeUI/Sources/PasscodeEntryController.swift"


class BiometryStateTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swift"), "Swift interpreter required")
    def test_snapshot_tracks_reenrollment_and_unavailability(self):
        source = AUTH.read_text()
        accessor = re.search(r"    public static (?:let|var) evaluatedPolicyDomainState: Data\?.*?\n    \}(?:\(\))?", source, re.S)
        self.assertIsNotNone(accessor)
        body = accessor.group().replace("LAContext()", "SyntheticContext()")
        self.assertNotIn("import ", body)
        self.assertNotIn("LAContext", body)
        self.assertNotIn("SecItem", body)
        script = """
import Foundation
private struct SyntheticDomain {
    struct Biometry { let stateHash: Data? }
    let biometry: Biometry
}
private enum LAPolicy: Int { case deviceOwnerAuthenticationWithBiometrics = 1 }
private struct SyntheticContext {
    static var current: Data?
    let domainState = SyntheticDomain(biometry: .init(stateHash: SyntheticContext.current))
    func canEvaluatePolicy(_ policy: LAPolicy, error: NSError?) -> Bool {
        return domainState.biometry.stateHash != nil
    }
}
private enum Probe {
""" + body + """
}
for value in [1, 2, nil, 3] as [UInt8?] {
    SyntheticContext.current = value.map { Data([$0]) }
    print(Probe.evaluatedPolicyDomainState?.first.map { String($0) } ?? "nil")
}
"""
        with tempfile.TemporaryDirectory() as temp:
            result = subprocess.run(["/usr/bin/swift", "-module-cache-path", temp, "-"], input=script, text=True,
                                    capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["1", "2", "nil", "3"])

    def test_code_refresh_reads_once_before_the_async_save(self):
        success = ENTRY.read_text().split("private func verifyCode(", 1)[1].split("case let .success(session):", 1)[1]
        before, save = success.split("updatePresentationPasscodeSettingsInteractively", 1)
        self.assertEqual(before.count("LocalAuth.evaluatedPolicyDomainState"), 1)
        self.assertNotIn("LocalAuth.evaluatedPolicyDomainState", save.split("}).start()", 1)[0])

    def test_missing_state_never_unlocks_or_seeds_the_extension(self):
        source = ENTRY.read_text().split("if result, case let .enabled(storedDomainState)", 1)[1]
        missing = source.split("guard let evaluatedPolicyDomainState else {", 1)[1].split("}", 1)[0]
        self.assertIn("hasOngoingBiometricsRequest = false", missing)
        self.assertIn("return", missing)
        self.assertNotIn(".unlock()", missing)
        self.assertNotIn("withUpdatedShareBiometricsDomainState", missing)

    def test_mismatch_clears_pending_request_without_unlocking(self):
        source = ENTRY.read_text()
        mismatch = source.split("else if storedDomainState != evaluatedPolicyDomainState {", 1)[1].split("}", 1)[0]
        self.assertIn("hideBiometrics()", mismatch)
        self.assertIn("hasOngoingBiometricsRequest = false", mismatch)
        self.assertIn("return", mismatch)
        self.assertNotIn(".unlock()", mismatch)

    def test_extension_persists_result_from_the_authenticated_context(self):
        source = ENTRY.read_text()
        first = source.split("if !strongSelf.applicationBindings.isMainApp && storedDomainState == nil {", 1)[1]
        first = first.split("else if storedDomainState", 1)[0]
        self.assertIn("withUpdatedShareBiometricsDomainState(evaluatedPolicyDomainState)", first)


if __name__ == "__main__":
    unittest.main()
