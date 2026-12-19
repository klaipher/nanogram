"""Guard the production entry points. Cryptographic behavior lives in SessionStorageTests."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3]


class SessionStorageTests(unittest.TestCase):
    def test_unlock_retry_does_not_retain_its_owner_through_completion(self):
        app = (ROOT / "submodules/TelegramUI/Sources/AppDelegate.swift").read_text()
        start = app.index("self.openSessionStorage(rootPath: rootPath) {")
        code = app[start:app.index("private func confirmSessionRecovery", start)]
        self.assertIn("rootPath) { [weak self] parameters, manager in", code)
        self.assertIn("self?.finishSessionLaunch(", code)
        self.assertIn("Queue.concurrentDefaultQueue().async { [weak self] in", code)
        self.assertIn("Queue.mainQueue().async { [weak self] in", code)
        self.assertIn("let retry: () -> Void = { [weak self] in", code)
        self.assertIn("self.pendingSessionUnlock = retry", code)
        self.assertIn("completion(parameters, manager)", code)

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

    def test_tokens_are_local_and_legacy_cloud_copy_is_only_removed(self):
        text = (ROOT / "submodules/TelegramCore/Sources/Authorization.swift").read_text()
        self.assertNotIn("NSUbiquitousKeyValueStore", text)
        app = (ROOT / "submodules/TelegramUI/Sources/AppDelegate.swift").read_text()
        self.assertIn('removeObject(forKey: "T_SLTokens")', app)
        self.assertIn("transaction.setStoredLoginTokens(tokens)", text)
        self.assertIn("transaction.getStoredLoginTokens()", text)

    def test_session_decoders_use_secure_coding(self):
        for name in ("Account/Account.swift", "Network/Network.swift"):
            source = (ROOT / "submodules/TelegramCore/Sources" / name).read_text()
            self.assertNotIn("requiringSecureCoding: false", source.split("class Keychain:")[-1])
            self.assertNotIn("MTDeprecated.unarchiveDeprecated", source.split("class Keychain:")[-1])
        for name in ("MTDatacenterAuthInfo", "MTDatacenterSaltInfo", "MTDatacenterAddress", "MTDatacenterAddressSet", "MTTransportScheme", "MTTransportSchemeStats"):
            text = (ROOT / "submodules/MtProtoKit/Sources" / (name + ".m")).read_text()
            self.assertIn("supportsSecureCoding", text, name)
            self.assertNotIn("decodeObjectForKey:", text, name)

    def test_plaintext_database_key_writer_is_retired(self):
        source = (ROOT / "submodules/BuildConfig/Sources/BuildConfig.m").read_text()
        self.assertFalse('stringByAppendingPathComponent:@".tempkey"' in source)

    def test_protected_storage_cannot_open_without_vault(self):
        box = (ROOT / "submodules/Postbox/Sources/Postbox.swift").read_text()
        opening = box[box.index("public func openPostbox("):]
        self.assertTrue("requiresSessionProtection" in opening.split("SqliteValueBox(")[0])
        manager = (ROOT / "submodules/TelegramCore/Sources/AccountManager/AccountManagerImpl.swift").read_text()
        self.assertGreaterEqual(manager.count("requiresSessionProtection"), 2)

    def test_new_ios_media_use_system_protection_without_a_bulk_rewrite(self):
        source = (ROOT / "submodules/TelegramCore/Sources/AccountManager/SessionStorage.swift").read_text()
        self.assertTrue("readExistingOnly: true" in source)
        self.assertFalse("protectWrites: true" in source)
        box = (ROOT / "submodules/Postbox/Sources/MediaBox.swift").read_text()
        self.assertIn("FileProtectionType.completeUntilFirstUserAuthentication", box)
        legacy = box.split("if key.readExistingOnly {")[1].split("let markerPath")[0]
        self.assertIn("self.encryption.isConfigured", legacy)
        self.assertIn("self.encryption.encryptsWrites = false", legacy)
        self.assertNotIn("migrateExistingFiles", legacy)

    def test_media_encryption_bound_to_session(self):
        vault = (ROOT / "submodules/TelegramCore/Sources/AccountManager/SessionStorage.swift").read_text()
        self.assertTrue("HKDF<SHA256>" in vault)
        for name in ("Postbox/Sources/Postbox.swift", "TelegramCore/Sources/AccountManager/AccountManagerImpl.swift"):
            self.assertTrue("sessionMediaKey" in (ROOT / "submodules" / name).read_text(), name)

    def test_owner_validates_database_conversion_before_activation(self):
        vault = (ROOT / "submodules/TelegramCore/Sources/AccountManager/SessionStorage.swift").read_text()
        self.assertTrue("SqliteValueBox.migrateDatabaseEncryption" in vault)
        self.assertLess(vault.index("try migrateSessionDatabases("), vault.index("item[0] = 1"))

    def test_session_group_is_wired_to_every_reader(self):
        for path in ("Telegram/Share/ShareRootController.swift",
                     "Telegram/SiriIntents/IntentHandler.swift",
                     "Telegram/WidgetKitWidget/TodayViewController.swift",
                     "Telegram/NotificationService/Sources/NotificationService.swift",
                     "submodules/TelegramUI/Sources/AppDelegate.swift"):
            source = (ROOT / path).read_text()
            self.assertIn("accessGroup: BuildConfig.sessionAccessGroup", source, path)
        self.assertIn("{telegram_team_id}.{telegram_bundle_id}.sessions", (ROOT / "Telegram/BUILD").read_text())
        self.assertIn("{}.{}.sessions", (ROOT / "submodules/BuildConfig/BUILD").read_text())

    def test_encrypted_video_does_not_export_a_temporary_movie(self):
        base = ROOT / "submodules/TelegramUniversalVideoContent/Sources"
        node = (base / "PlatformVideoContent.swift").read_text()
        loader = (base / "ProtectedVideoLoader.swift").read_text()
        self.assertIn("completedResourceStoragePath(", node)
        self.assertIn("ProtectedVideoLoader(reader: reader)", node)
        self.assertIn("request.isCancelled", loader)
        self.assertIn("self.reader.read(", loader)
        self.assertNotIn("readAll()", loader)
        self.assertNotIn("temporaryCopy", loader)

    def test_recovery_requires_specific_missing_key_and_user_action(self):
        app = (ROOT / "submodules/TelegramUI/Sources/AppDelegate.swift").read_text()
        vault = (ROOT / "submodules/TelegramCore/Sources/AccountManager/SessionStorage.swift").read_text()
        self.assertTrue("SessionStorageError.missingProfileKey" in app)
        self.assertTrue("confirmSessionRecovery" in app)
        self.assertTrue("RENAME_SWAP" in vault)
        self.assertLess(vault.index("try verifyMissingKey()"), vault.index("RENAME_SWAP"))

    def test_media_presence_queries_do_not_materialize_a_file(self):
        import re
        violations = []
        for base in ["Telegram", "submodules"]:
            for path in (ROOT / base).rglob("*.swift"):
                if "Tests" in str(path):
                    continue
                for line in path.read_text(errors="replace").splitlines():
                    if ".completedResourcePath(" in line and re.search(r"\.completedResourcePath\([^\n]*?\)\s*[!=]= nil|let _ = [^\n]*?\.completedResourcePath\(", line):
                        violations.append(path.name)
        self.assertEqual([], sorted(set(violations)))

    def test_image_consumers_do_not_round_trip_through_plaintext(self):
        for name in ["Telegram/SiriIntents/IntentHandler.swift", "Telegram/NotificationService/Sources/NotificationService.swift"]:
            source = (ROOT / name).read_text()
            self.assertFalse("storeTemporaryImage(" in source, name)
            self.assertFalse(".cachedRepresentationPathForId(" in source, name)
            self.assertTrue(".cachedImageData(" in source, name)
        cache = (ROOT / "submodules/DirectMediaImageCache/Sources/DirectMediaImageCache.swift").read_text()
        self.assertFalse(".cachedRepresentationPathForId(" in cache)
        self.assertFalse("fileURLWithPath: self.getCachePath(" in cache)
        for name in ["submodules/PhotoResources/Sources/PhotoResources.swift", "submodules/TelegramUI/Sources/FetchCachedRepresentations.swift"]:
            self.assertFalse("fileURLWithPath: resourceData.path" in (ROOT / name).read_text(), name)

    def test_incomplete_profile_is_checked_before_resetting_credentials(self):
        manager = (ROOT / "submodules/TelegramCore/Sources/AccountManager/AccountManagerImpl.swift").read_text()
        before_prepare = manager.split("try accessChallenge.prepare(isFreshInstallation)")[0]
        self.assertTrue('hasPrefix("account-")' in before_prepare)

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
