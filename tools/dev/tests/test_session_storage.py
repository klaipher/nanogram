"""Guard the production entry points. Cryptographic behavior lives in SessionStorageTests."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3]


class SessionStorageTests(unittest.TestCase):
    def test_every_process_uses_vault(self):
        for path in (
            "submodules/TelegramUI/Sources/AppDelegate.swift",
            "Telegram/NotificationService/Sources/NotificationService.swift",
            "Telegram/SiriIntents/IntentHandler.swift",
            "Telegram/WidgetKitWidget/TodayViewController.swift",
            "Telegram/Share/ShareRootController.swift",
        ):
            with self.subTest(path=path):
                source = (ROOT / path).read_text()
                self.assertTrue("SessionStorage.open(" in source, path)
                self.assertFalse("BuildConfig.deviceSpecificEncryptionParameters(" in source, path)

    def test_no_direct_metadata_file_access(self):
        source = (ROOT / "submodules/TelegramCore/Sources/AccountManager/AccountManagerImpl.swift").read_text()
        for line in source.splitlines():
            if "atomicStatePath" in line or "loginTokensPath" in line:
                self.assertNotIn("Data(contentsOf:", line)
                self.assertNotIn(".write(to:", line)
                self.assertNotIn(".removeItem(atPath:", line)

    def test_postbox_secrets_are_protected_before_network_start(self):
        source = (ROOT / "submodules/Postbox/Sources/Postbox.swift").read_text()
        self.assertLess(source.index("KeychainTable.prepareProtection"), source.index("subscriber.putNext(.postbox(Postbox("))

    def test_keychain_and_launch_policy(self):
        vault = (ROOT / "submodules/TelegramCore/Sources/AccountManager/SessionStorage.swift").read_text()
        self.assertIn("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly", vault)
        self.assertIn("kSecAttrSynchronizable as String: false", vault)
        self.assertNotIn("SecItemDelete", vault)
        app = (ROOT / "submodules/TelegramUI/Sources/AppDelegate.swift").read_text()
        self.assertLess(app.index("self.registerDatabaseCleanup("), app.index("self.openSessionStorage("))
        self.assertLess(app.index("self.accountManagerState = extractAccountManagerState"), app.index("desiredPushTypes ="))
        self.assertIn("applicationProtectedDataDidBecomeAvailable", app)
        self.assertIn("setupProtectedAccountManager(", app)


if __name__ == "__main__":
    unittest.main()
