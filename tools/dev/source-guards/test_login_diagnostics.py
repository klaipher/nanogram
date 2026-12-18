"""The two login paths must agree when no mobile network code is available."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3] / "submodules"


class LoginDiagnosticsTests(unittest.TestCase):
    def test_login_and_phone_changes_do_not_send_placeholder_carrier_values(self):
        for file in ["AuthorizationUI/Sources/AuthorizationSequenceController.swift",
                     "SettingsUI/Sources/ChangePhoneNumberController.swift"]:
            with self.subTest(file=file):
                text = (ROOT / file).read_text()
                self.assertNotIn("CTCarrier(", text)
                self.assertNotIn(".mobileNetworkCode", text)
                self.assertNotIn('"65535"', text)
                self.assertIn("AuthorizationSequenceController.unavailableMobileNetworkCode", text)
                self.assertIn("auth.reportMissingCode(", text)
                self.assertIn("mnc: mnc", text)
