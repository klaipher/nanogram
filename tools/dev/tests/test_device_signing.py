import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))

import device_signing  # noqa: E402


class TestflightWorkFilesTests(unittest.TestCase):
    # Each upload staged a ~1.9 GB archive and .ipa in TMPDIR and never removed it: 13 uploads filled 24 GB.
    def make_work(self):
        work = tempfile.mkdtemp(prefix='testflight-test-')
        self.addCleanup(shutil.rmtree, work, True)
        os.makedirs(os.path.join(work, 'Nanogram.xcarchive'))
        return work

    def test_an_uploaded_build_leaves_no_work_files(self):
        work = self.make_work()
        device_signing.finish_testflight_work(work, uploaded=True)
        self.assertFalse(os.path.exists(work))

    def test_an_export_only_build_keeps_the_signed_package(self):
        work = self.make_work()
        message = device_signing.finish_testflight_work(work, uploaded=False)
        self.assertTrue(os.path.isdir(work))
        self.assertIn(work, message)


class ExportedIpaTests(unittest.TestCase):
    def setUp(self):
        self.out = tempfile.mkdtemp(prefix='device-signing-test-')
        self.addCleanup(shutil.rmtree, self.out, True)

    def touch(self, name):
        open(os.path.join(self.out, name), 'w').close()

    def test_the_exported_ipa_is_found_under_the_app_name(self):
        self.touch('Nanogram.ipa')
        self.touch('DistributionSummary.plist')
        self.assertEqual(device_signing.exported_ipa(self.out), os.path.join(self.out, 'Nanogram.ipa'))

    def test_no_exported_ipa_stops_the_upload(self):
        with self.assertRaises(SystemExit):
            device_signing.exported_ipa(self.out)

    def test_two_exported_ipas_stop_the_upload(self):
        self.touch('Nanogram.ipa')
        self.touch('Telegram.ipa')
        with self.assertRaises(SystemExit):
            device_signing.exported_ipa(self.out)


class PayloadAppNameTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        os.makedirs(os.path.join(self.root, 'Payload'))

    def test_the_renamed_bundle_is_found(self):
        os.makedirs(os.path.join(self.root, 'Payload', 'Nanogram.app'))
        self.assertEqual(device_signing.payload_app_name(self.root), 'Nanogram.app')

    def test_an_ipa_from_before_the_rename_still_works(self):
        os.makedirs(os.path.join(self.root, 'Payload', 'Telegram.app'))
        self.assertEqual(device_signing.payload_app_name(self.root), 'Telegram.app')

    def test_no_app_or_two_apps_stop(self):
        with self.assertRaises(SystemExit):
            device_signing.payload_app_name(self.root)
        os.makedirs(os.path.join(self.root, 'Payload', 'Nanogram.app'))
        os.makedirs(os.path.join(self.root, 'Payload', 'Telegram.app'))
        with self.assertRaises(SystemExit):
            device_signing.payload_app_name(self.root)


if __name__ == '__main__':
    unittest.main()


class GeneratedEntitlementsTests(unittest.TestCase):
    # The main app is signed with com.apple.developer.usernotifications.communication (Telegram/BUILD), so its
    # development profile must grant it or the phone refuses the install (0xe8008015). Xcode only adds a
    # capability to the team profile when the generated project asks for it.
    def test_the_main_app_asks_for_communication_notifications(self):
        plist = device_signing.entitlements_plist(['group.org.klaipher.Nanogram'], push=True, communication=True)
        self.assertIn('com.apple.developer.usernotifications.communication', plist)

    def test_extensions_do_not_ask_for_communication_notifications(self):
        plist = device_signing.entitlements_plist(['group.org.klaipher.Nanogram'], push=False)
        self.assertNotIn('com.apple.developer.usernotifications.communication', plist)


class WatchProfilesTests(unittest.TestCase):
    # IOS-WATCH-WIDGET-1: `profiles` must register the watch app, its widget extension and the watch App Group, which
    # Xcode only does for a bundle that asks for the group in its entitlements.
    APP = 'org.klaipher.Nanogram'

    def test_the_watch_app_and_the_widget_get_profiles(self):
        found = {name: bundle for name, bundle, _ in device_signing.profile_targets(self.APP)}
        self.assertEqual(found['WatchApp'], self.APP + '.watchkitapp')
        self.assertEqual(found['WatchWidget'], self.APP + '.watchkitapp.widget')
        self.assertEqual(found['Telegram'], self.APP)
        self.assertEqual(len(found), len(set(found.values())))

    def test_the_main_app_comes_first_because_its_id_names_the_groups(self):
        self.assertEqual(device_signing.profile_targets(self.APP)[0], ('Telegram', self.APP, True))

    def test_the_watch_pair_asks_for_the_watch_group_only(self):
        for suffix in ['.watchkitapp', '.watchkitapp.widget']:
            self.assertEqual(device_signing.target_groups(self.APP + suffix, self.APP), ['group.org.klaipher.Nanogram.watch'])

    def test_everything_else_keeps_the_phone_group(self):
        for suffix in ['', '.Share', '.Widget', '.NotificationService']:
            self.assertEqual(device_signing.target_groups(self.APP + suffix, self.APP), ['group.org.klaipher.Nanogram'])

    def test_the_watch_pair_asks_for_no_push_or_phone_capabilities(self):
        for name, bundle, push in device_signing.profile_targets(self.APP):
            if name.startswith('Watch'):
                self.assertFalse(push)
                self.assertFalse(device_signing.wants_enhanced_security(bundle, self.APP))
                self.assertFalse(device_signing.wants_time_sensitive(bundle, self.APP))

    def test_the_generated_project_writes_the_group_into_the_watch_entitlements(self):
        directory = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, directory, True)
        device_signing.write_project(directory, 'TEAM', device_signing.profile_targets(self.APP))
        for name in ['WatchApp', 'WatchWidget']:
            with open(os.path.join(directory, name + '.entitlements')) as f:
                text = f.read()
            self.assertIn('<string>group.org.klaipher.Nanogram.watch</string>', text)
            self.assertNotIn('<string>group.org.klaipher.Nanogram</string>', text)
            self.assertNotIn('aps-environment', text)
        with open(os.path.join(directory, 'App.xcodeproj', 'project.pbxproj')) as f:
            project = f.read()
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER = "org.klaipher.Nanogram.watchkitapp.widget"', project)

    def test_the_source_entitlements_use_the_same_group(self):
        root = os.path.join(os.path.dirname(__file__), '..', '..', '..', 'Telegram', 'WatchApp', 'WatchWidget')
        for name in ['WatchApp.entitlements', 'WatchWidget.entitlements']:
            with open(os.path.join(root, name)) as f:
                self.assertIn(device_signing.watch_app_group(self.APP), f.read())


class TimeSensitiveEntitlementsTests(unittest.TestCase):
    KEY = 'com.apple.developer.usernotifications.time-sensitive'

    def test_the_app_and_the_notification_service_ask_for_time_sensitive(self):
        for suffix in ['', '.NotificationService']:
            self.assertTrue(device_signing.wants_time_sensitive('org.klaipher.Nanogram' + suffix, 'org.klaipher.Nanogram'))
        plist = device_signing.entitlements_plist(['group.org.klaipher.Nanogram'], push=False, time_sensitive=True)
        self.assertIn(self.KEY, plist)

    def test_other_extensions_do_not(self):
        for suffix in ['.Share', '.Widget', '.SiriIntents', '.BroadcastUpload', '.NotificationContent']:
            self.assertFalse(device_signing.wants_time_sensitive('org.klaipher.Nanogram' + suffix, 'org.klaipher.Nanogram'))
        self.assertNotIn(self.KEY, device_signing.entitlements_plist(['group.org.klaipher.Nanogram'], push=False))


class NotificationFilteringEntitlementsTests(unittest.TestCase):
    # Apple granted notification filtering to the .NotificationService App ID only (2026-11-30); Telegram/BUILD signs
    # only the extension with it, so only the extension's development profile must grant it.
    KEY = 'com.apple.developer.usernotifications.filtering'

    def test_only_the_notification_service_asks_for_filtering(self):
        self.assertTrue(device_signing.wants_notification_filtering('org.klaipher.Nanogram.NotificationService', 'org.klaipher.Nanogram'))
        for suffix in ['', '.Share', '.Widget', '.SiriIntents', '.BroadcastUpload', '.NotificationContent', '.watchkitapp']:
            self.assertFalse(device_signing.wants_notification_filtering('org.klaipher.Nanogram' + suffix, 'org.klaipher.Nanogram'))

    def test_the_plist_carries_the_key_only_when_asked(self):
        self.assertIn(self.KEY, device_signing.entitlements_plist(['group.org.klaipher.Nanogram'], push=True, notification_filtering=True))
        self.assertNotIn(self.KEY, device_signing.entitlements_plist(['group.org.klaipher.Nanogram'], push=True))

    def test_the_generated_project_asks_for_it_on_the_notification_service(self):
        directory = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, directory, True)
        targets = device_signing.profile_targets('org.klaipher.Nanogram')
        device_signing.write_project(directory, 'TEAM', targets)
        for name, bundle_id, _ in targets:
            with open(os.path.join(directory, name + '.entitlements')) as f:
                self.assertEqual(self.KEY in f.read(), bundle_id.endswith('.NotificationService'), bundle_id)


class NotificationFilteringAppStoreProfileTests(unittest.TestCase):
    # tg testflight exports with the App Store profiles `appstore-signing` made. Profiles made before the capability
    # was enabled lack the key, and the export of the extension (signed with it) fails after a full build; so tg
    # testflight asks first (`notification_filtering_problems`).
    KEY = 'com.apple.developer.usernotifications.filtering'
    NSE = 'org.klaipher.Nanogram.NotificationService'

    def problems(self, manual, profiles):
        return device_signing.notification_filtering_problems(
            'org.klaipher.Nanogram', manual_profiles=manual, profile_entitlements=lambda name: profiles.get(name))

    def test_a_profile_with_the_key_passes(self):
        name = device_signing.appstore_profile_name(self.NSE)
        self.assertEqual(self.problems({self.NSE: name}, {name: {self.KEY: True}}), [])

    def test_a_profile_without_the_key_is_named(self):
        name = device_signing.appstore_profile_name(self.NSE)
        problems = self.problems({self.NSE: name}, {name: {'aps-environment': 'production'}})
        self.assertEqual(len(problems), 1)
        self.assertIn(name, problems[0])
        self.assertIn('appstore-signing', problems[0])

    def test_a_missing_profile_file_is_a_problem(self):
        name = device_signing.appstore_profile_name(self.NSE)
        self.assertEqual(len(self.problems({self.NSE: name}, {})), 1)

    def test_xcode_managed_export_is_not_checked(self):
        # Without `appstore-signing` the export lets Xcode make the profiles, which follow the App ID.
        self.assertEqual(self.problems(None, {}), [])

    def test_bundles_build_does_not_sign_with_filtering_are_not_checked(self):
        self.assertEqual(device_signing.notification_filtering_problems(
            'org.example.Other', manual_profiles={'org.example.Other.NotificationService': 'x'},
            profile_entitlements=lambda name: {}), [])

    def test_the_bundle_list_comes_from_the_build_file(self):
        self.assertEqual(device_signing.notification_service_filtering_bundle_ids(),
                         ['ph.telegra.Telegraph', 'org.klaipher.Nanogram'])


class EnhancedSecurityEntitlementsTests(unittest.TestCase):
    # Enhanced Security (soft mode) is on the App IDs of the app, NotificationService and Share since 2026-11-05;
    # Telegram/entitlements.bzl signs those three with it, so their development profiles must grant it.
    KEYS = ['com.apple.security.hardened-process', 'com.apple.security.hardened-process.checked-allocations']

    def test_hardened_targets_ask_for_enhanced_security(self):
        for suffix in ['', '.NotificationService', '.Share']:
            self.assertTrue(device_signing.wants_enhanced_security('org.klaipher.Nanogram' + suffix, 'org.klaipher.Nanogram'))
        plist = device_signing.entitlements_plist(['group.org.klaipher.Nanogram'], push=False, enhanced_security=True)
        for key in self.KEYS:
            self.assertIn(key, plist)

    def test_other_extensions_do_not(self):
        for suffix in ['.Widget', '.SiriIntents', '.BroadcastUpload', '.NotificationContent']:
            self.assertFalse(device_signing.wants_enhanced_security('org.klaipher.Nanogram' + suffix, 'org.klaipher.Nanogram'))
        self.assertNotIn(self.KEYS[0], device_signing.entitlements_plist(['g'], push=False))


class EnhancedSecurityVerificationTests(unittest.TestCase):
    # tg testflight re-signs for distribution; the three hardened bundles must keep the entitlements, and
    # their distribution profiles must grant them, or the upload is stopped.
    APP = 'org.klaipher.Nanogram'
    FULL = dict(device_signing.ENHANCED_SECURITY_REQUIRED)

    def make_app(self, suffixes=('.NotificationService', '.Share', '.Widget')):
        import plistlib
        root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, root)
        app = os.path.join(root, 'Nanogram.app')
        bundles = {self.APP: app}
        os.makedirs(app)
        for suffix in suffixes:
            appex = os.path.join(app, 'PlugIns', suffix[1:] + '.appex')
            os.makedirs(appex)
            bundles[self.APP + suffix] = appex
        for bundle_id, path in bundles.items():
            with open(os.path.join(path, 'Info.plist'), 'wb') as f:
                plistlib.dump({'CFBundleIdentifier': bundle_id}, f)
        return app, {path: bundle_id for bundle_id, path in bundles.items()}

    def problems(self, app, names, signed, profile, check_profiles=True):
        return device_signing.app_enhanced_security_problems(
            app, check_profiles,
            entitlements_of=lambda path: signed(names[path]),
            profile_of=lambda path: profile(names[path]))

    def test_everything_present_has_no_problems(self):
        app, names = self.make_app()
        full_profile = {device_signing.HARDENED_PROCESS_KEY: True}
        self.assertEqual([], self.problems(app, names, lambda b: self.FULL, lambda b: full_profile))

    def test_a_resign_that_drops_the_entitlements_is_reported_per_bundle(self):
        app, names = self.make_app()
        signed = lambda b: {} if b.endswith('.Share') else self.FULL
        problems = self.problems(app, names, signed, lambda b: {device_signing.HARDENED_PROCESS_KEY: True})
        self.assertEqual(4, len(problems))
        self.assertTrue(all(p.startswith(self.APP + '.Share:') and 'signed without' in p for p in problems))

    def test_a_distribution_profile_without_the_capability_is_reported(self):
        app, names = self.make_app()
        profile = lambda b: {} if b == self.APP else {device_signing.HARDENED_PROCESS_KEY: True}
        problems = self.problems(app, names, lambda b: self.FULL, profile)
        self.assertEqual([self.APP + ': its provisioning profile does not grant com.apple.security.hardened-process'], problems)

    def test_a_missing_profile_is_reported_when_profiles_are_checked(self):
        app, names = self.make_app()
        problems = self.problems(app, names, lambda b: self.FULL, lambda b: None)
        self.assertEqual(3, len(problems))
        self.assertTrue(all('no embedded provisioning profile' in p for p in problems))

    def test_profiles_are_not_read_before_export(self):
        app, names = self.make_app()
        self.assertEqual([], self.problems(app, names, lambda b: self.FULL, lambda b: self.fail('read'), check_profiles=False))

    def test_a_missing_extension_is_reported(self):
        app, names = self.make_app(suffixes=('.NotificationService', '.Widget'))
        problems = self.problems(app, names, lambda b: self.FULL, lambda b: {device_signing.HARDENED_PROCESS_KEY: True})
        self.assertEqual([self.APP + '.Share: the bundle is not in the app'], problems)

    def test_the_wrong_version_string_is_reported(self):
        app, names = self.make_app()
        signed = lambda b: dict(self.FULL, **{'com.apple.security.hardened-process.enhanced-security-version-string': '2'})
        problems = self.problems(app, names, signed, lambda b: {device_signing.HARDENED_PROCESS_KEY: True})
        self.assertEqual(3, len(problems))

    def test_require_stops_the_upload_loudly(self):
        app, names = self.make_app()
        with self.assertRaises(SystemExit) as raised:
            device_signing.require_enhanced_security(app, True, 'in the exported App Store build',
                                                     entitlements_of=lambda p: {}, profile_of=lambda p: {})
        self.assertIn('Nothing was uploaded', str(raised.exception))
        self.assertIn('TG_TF_ENHANCED_SECURITY=0', str(raised.exception))


class WidgetRuntimeEmbeddedTests(unittest.TestCase):
    APP = 'org.example.app'

    def make_app(self, extensions, folder='Extensions'):
        import plistlib
        app = os.path.join(tempfile.mkdtemp(), 'Nanogram.app')
        self.addCleanup(shutil.rmtree, os.path.dirname(app), True)
        os.makedirs(app)
        with open(os.path.join(app, 'Info.plist'), 'wb') as f:
            plistlib.dump({'CFBundleIdentifier': self.APP}, f)
        for suffix in extensions:
            appex = os.path.join(app, folder, suffix[1:] + '.appex')
            os.makedirs(appex)
            with open(os.path.join(appex, 'Info.plist'), 'wb') as f:
                plistlib.dump({'CFBundleIdentifier': self.APP + suffix}, f)
        return app

    def test_the_embedded_extension_has_no_problems(self):
        app = self.make_app(['.Share', '.WidgetRuntime'])
        self.assertEqual([], device_signing.widget_runtime_problems(app))

    def test_an_extension_only_under_plugins_does_not_count(self):
        app = self.make_app(['.WidgetRuntime'], folder='PlugIns')
        self.assertEqual(1, len(device_signing.widget_runtime_problems(app)))

    def test_a_build_without_the_extension_is_reported(self):
        app = self.make_app(['.Share', '.Widget'])
        problems = device_signing.widget_runtime_problems(app)
        self.assertEqual(1, len(problems))
        self.assertIn(self.APP + '.WidgetRuntime', problems[0])

    def test_require_stops_the_upload_loudly(self):
        app = self.make_app([])
        with self.assertRaises(SystemExit) as raised:
            device_signing.require_widget_runtime(app, 'in the built app')
        self.assertIn('Nothing was uploaded', str(raised.exception))
        self.assertIn('TG_TF_WIDGET_RUNTIME=0', str(raised.exception))


class FirstPhysicalDeviceTests(unittest.TestCase):
    LISTING = """Name                           Hostname   Identifier                                    State         Model                                     Reality
----------------------------   --------   -------------------------------------------   -----------   ---------------------------------------   ---------
iPad Pro 13                               00008132-000E21622E39001C (UDID)              unavailable   iPad Pro 13-inch (M4) (iPad16,5)          physical
iPhone 17 Pro Max                         00008150-001A2D1C34C1401C (UDID)              connected     iPhone 17 Pro Max (iPhone18,2)            physical
iPhone 17                                 2803824B-7F63-4010-97A0-CA0241828E1A (UDID)   connected     iPhone 17 (iPhone18,3)                    simulated
"""

    def test_a_connected_iphone_wins_over_an_unavailable_ipad_listed_first(self):
        self.assertEqual(device_signing.first_physical_device(self.LISTING), '00008150-001A2D1C34C1401C')

    def test_simulators_are_never_picked(self):
        only_sim = "\n".join(l for l in self.LISTING.splitlines() if 'simulated' in l or 'Name' in l)
        self.assertIsNone(device_signing.first_physical_device(only_sim))

    def test_an_iphone_available_over_wifi_wins_over_an_unavailable_ipad(self):
        listing = self.LISTING.replace('connected     iPhone 17 Pro Max', 'available (paired)     iPhone 17 Pro Max')
        self.assertEqual(device_signing.first_physical_device(listing), '00008150-001A2D1C34C1401C')

    def test_an_unavailable_device_is_the_last_resort(self):
        ipad_only = "\n".join(l for l in self.LISTING.splitlines() if 'iPad' in l)
        self.assertEqual(device_signing.first_physical_device(ipad_only), '00008132-000E21622E39001C')


class ExportOptionsTests(unittest.TestCase):
    def test_automatic_without_appstore_profiles(self):
        options = device_signing.export_options('TEAM', 'export')
        self.assertEqual(options['signingStyle'], 'automatic')
        self.assertNotIn('provisioningProfiles', options)

    def test_manual_with_appstore_profiles_covers_the_watch_bundles(self):
        names = {b: device_signing.appstore_profile_name(b) for _, b, _ in device_signing.profile_targets('org.example.App')}
        options = device_signing.export_options('TEAM', 'export', names)
        self.assertEqual(options['signingStyle'], 'manual')
        self.assertEqual(options['signingCertificate'], 'Apple Distribution')
        self.assertEqual(options['provisioningProfiles']['org.example.App.watchkitapp'], 'Nanogram App Store org.example.App.watchkitapp')
        self.assertEqual(len(options['provisioningProfiles']), 9)  # app, 5 extensions, WidgetRuntime, watch app and widget


class WidgetRuntimeProfileTests(unittest.TestCase):
    # Bot widgets run only in the WidgetRuntime extension (owner, 2026-12-02); Make.py embeds it when
    # WidgetRuntime.mobileprovision is in the profiles folder, so `profiles` makes it once the App ID exists.
    APP = 'org.klaipher.Nanogram'

    def test_it_gets_a_profile_named_for_make_py(self):
        found = {name: bundle for name, bundle, _ in device_signing.profile_targets(self.APP)}
        self.assertEqual(found['WidgetRuntime'], self.APP + '.WidgetRuntime')

    def test_it_is_optional_and_nothing_else_is(self):
        for name, bundle, _ in device_signing.profile_targets(self.APP):
            self.assertEqual(device_signing.is_optional_bundle(bundle, self.APP), name == 'WidgetRuntime')

    def test_it_asks_for_its_own_hardened_entitlements_and_nothing_shared(self):
        bundle = self.APP + '.WidgetRuntime'
        self.assertEqual(device_signing.target_groups(bundle, self.APP), [])
        self.assertFalse(device_signing.wants_enhanced_security(bundle, self.APP))
        self.assertFalse(device_signing.wants_time_sensitive(bundle, self.APP))
        plist = device_signing.entitlements_plist([], push=False, widget_runtime=True)
        for key in ['hardened-process.dyld-ro', 'hardened-process.hardened-heap', 'hardened-process.platform-restrictions-string']:
            self.assertIn('com.apple.security.' + key, plist)
        self.assertNotIn('soft-mode', plist)
        self.assertNotIn('application-groups', plist)
        self.assertNotIn('aps-environment', plist)

    def test_the_entitlements_match_what_the_extension_is_signed_with(self):
        import re
        bzl = os.path.join(device_signing.REPO_ROOT, 'submodules', 'TelegramUI', 'Components', 'MessageWidget',
                           'WidgetRuntimeExtension', 'extension.bzl')
        with open(bzl) as f:
            signed = set(re.findall(r'<key>(com\.apple\.security\.hardened-process[^<]*)</key>', f.read()))
        asked = set(re.findall(r'<key>([^<]+)</key>', ''.join(device_signing.WIDGET_RUNTIME_ENTRIES)))
        self.assertEqual(asked, signed)


class DevelopmentProfileSelectionTests(unittest.TestCase):
    TEAM = 'YGTMYL879P'

    def profile(self, get_task_allow=True, devices=('00008150-001A2D1C34C1401C',), beta=False, team=TEAM,
                app_id='YGTMYL879P.org.klaipher.Nanogram'):
        entitlements = {'application-identifier': app_id, 'get-task-allow': get_task_allow}
        if beta:
            entitlements['beta-reports-active'] = True
        profile = {'TeamIdentifier': [team], 'Entitlements': entitlements}
        if devices:
            profile['ProvisionedDevices'] = list(devices)
        return profile

    def test_a_development_profile_is_taken(self):
        self.assertEqual(device_signing.development_profile_bundle_id(self.profile(), self.TEAM), 'org.klaipher.Nanogram')

    def test_app_store_profiles_are_skipped(self):
        app_store = self.profile(get_task_allow=False, devices=(), beta=True)
        self.assertIsNone(device_signing.development_profile_bundle_id(app_store, self.TEAM))
        self.assertIsNone(device_signing.development_profile_bundle_id(self.profile(devices=()), self.TEAM))
        self.assertIsNone(device_signing.development_profile_bundle_id(self.profile(get_task_allow=False), self.TEAM))
        self.assertIsNone(device_signing.development_profile_bundle_id(self.profile(beta=True), self.TEAM))

    def test_other_teams_are_skipped(self):
        self.assertIsNone(device_signing.development_profile_bundle_id(self.profile(team='OTHER'), self.TEAM))
        self.assertIsNone(device_signing.development_profile_bundle_id(self.profile(app_id='OTHER.x'), self.TEAM))
