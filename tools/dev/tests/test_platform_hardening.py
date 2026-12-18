import ast
import os
import plistlib
import re
import runpy
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..'))
BUILD = os.path.join(ROOT, 'Telegram', 'BUILD')
ENTITLEMENTS_BZL = os.path.join(ROOT, 'Telegram', 'entitlements.bzl')
BAZELRC = os.path.join(ROOT, '.bazelrc')

TEAM = 'ABCDE12345'
BUNDLE = 'org.example.App'
GROUP = 'group.' + BUNDLE
HARDENED = 'com.apple.security.hardened-process'
KEYCHAIN = 'keychain-access-groups'
EXTENSIONS = {
    'NotificationServiceExtension': 'NotificationService',
    'ShareExtension': 'Share',
    'WidgetExtension': 'Widget',
    'IntentsExtension': 'SiriIntents',
    'BroadcastUploadExtension': 'BroadcastUpload',
}


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def entitlements_module():
    return runpy.run_path(ENTITLEMENTS_BZL)


def plist_of(template):
    xml = '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>' + template + '</dict></plist>'
    return plistlib.loads(xml.encode())


def blocks(text, rule):
    result = {}
    for match in re.finditer(r'^' + rule + r'\(\n(.*?)^\)', text, re.S | re.M):
        name = re.search(r'name = "(\w+)"', match.group(1))
        if name:
            result[name.group(1)] = match.group(1)
    return result


class ExtensionEntitlementTests(unittest.TestCase):
    def setUp(self):
        self.bzl = entitlements_module()

    def entitlements(self, suffix, **kwargs):
        return plist_of(self.bzl['extension_entitlements'](TEAM, BUNDLE, suffix, **kwargs))

    def test_only_account_extensions_share_the_session_group(self):
        private_group = TEAM + '.' + BUNDLE
        for suffix in ('NotificationService', 'Share', 'Widget', 'SiriIntents'):
            plist = self.entitlements(suffix)
            identifier = private_group + '.' + suffix
            self.assertEqual(plist['application-identifier'], identifier)
            self.assertEqual(plist['com.apple.security.application-groups'], [GROUP])
            self.assertEqual(plist.get(KEYCHAIN), [identifier, private_group + '.sessions'])
            self.assertNotIn(private_group, plist[KEYCHAIN])

    def test_broadcast_and_unknown_extensions_get_no_session_group(self):
        for suffix in ('BroadcastUpload', 'Unregistered'):
            self.assertNotIn(KEYCHAIN, self.entitlements(suffix))

    def test_extra_fragments_are_added_after_the_base_keys(self):
        extra = '<key>com.apple.developer.usernotifications.communication</key><true/>'
        plist = self.entitlements('NotificationService', extras=[extra])
        self.assertIs(plist['com.apple.developer.usernotifications.communication'], True)
        self.assertEqual(plist['com.apple.security.application-groups'], [GROUP])

    def test_build_file_and_bzl_parse(self):
        ast.parse(read(BUILD))
        ast.parse(read(ENTITLEMENTS_BZL))

    def test_every_extension_in_the_build_file_has_explicit_entitlements(self):
        build = read(BUILD)
        extensions = blocks(build, 'ios_extension')
        self.assertEqual(set(extensions), set(EXTENSIONS))
        for name, body in extensions.items():
            self.assertRegex(body, r'entitlements = [":\w]+\.entitlements', name + ' has no entitlements attribute')
            self.assertNotIn('provisioning_profile = None', body)

    def test_each_extension_fragment_uses_its_own_bundle_suffix(self):
        build = read(BUILD)
        fragments = blocks(build, 'plist_fragment')
        for name, body in blocks(build, 'ios_extension').items():
            target = re.search(r'entitlements = ":(\w+)\.entitlements"', body).group(1)
            self.assertIn(target, fragments, name)
            self.assertIn('extension_entitlements(telegram_team_id, telegram_bundle_id, "%s"' % EXTENSIONS[name],
                          re.sub(r'\s+', ' ', fragments[target]).replace('( ', '('), name)

    def test_only_notification_service_asks_for_more_than_the_group(self):
        build = read(BUILD)
        fragments = blocks(build, 'plist_fragment')
        extensions = blocks(build, 'ios_extension')
        for name, suffix in EXTENSIONS.items():
            target = re.search(r'entitlements = ":(\w+)\.entitlements"', extensions[name]).group(1)
            extras = 'extras' in fragments[target]
            self.assertEqual(extras, suffix == 'NotificationService', name)

    def test_notification_service_asks_only_for_what_its_profile_grants(self):
        # The extension's profile carries notification filtering (granted by Apple for the .NotificationService App ID
        # on 2026-11-30; official Telegram's has it too) and Time Sensitive Notifications (ticked on the
        # .NotificationService App ID) but not communication notifications, which only the main app's App ID has;
        # asking for it would make the signed extension fail to install or upload. The sender avatars come from the
        # main app's entitlement.
        fragment = re.sub(r'\s+', ' ', blocks(read(BUILD), 'plist_fragment')['NotificationServiceEntitlements'])
        extras = re.search(r'extras = \[([^\]]*)\]', fragment).group(1)
        self.assertEqual([item.strip() for item in extras.split(',') if item.strip()], ['notification_service_filtering_fragment', 'time_sensitive_notifications_fragment'])


class NotificationFilteringTests(unittest.TestCase):
    # Apple granted com.apple.developer.usernotifications.filtering to the .NotificationService App ID only. The
    # extension is what filters; the main app keeps upstream's rule (official Telegram only), so its profile is untouched.
    def assignment(self, name):
        match = re.search(r'^' + name + r' = (.+)$', read(BUILD), re.MULTILINE)
        self.assertIsNotNone(match, name)
        return match.group(1).strip()

    def test_the_notification_service_is_signed_with_filtering_for_nanogram(self):
        bundle_ids = ast.literal_eval(self.assignment('notification_service_filtering_bundle_ids'))
        self.assertIn('org.klaipher.Nanogram', bundle_ids)
        self.assertIn('ph.telegra.Telegraph', bundle_ids)
        self.assertEqual(self.assignment('notification_service_filtering_fragment'),
                         'official_notification_filtering_fragment if telegram_bundle_id in notification_service_filtering_bundle_ids else ""')

    def test_the_main_app_keeps_upstreams_rule(self):
        self.assertEqual(self.assignment('notification_filtering_fragment'),
                         'official_notification_filtering_fragment if telegram_bundle_id == "ph.telegra.Telegraph" else ""')
        main_app = re.sub(r'\s+', ' ', blocks(read(BUILD), 'plist_fragment')['TelegramEntitlements'])
        self.assertIn('notification_filtering_fragment,', main_app)
        self.assertNotIn('notification_service_filtering_fragment', main_app)

    def test_no_info_plist_switch_is_left(self):
        # The extension used to read NanogramNotificationFiltering to choose between CallKit and a ringing notification.
        # Like upstream it now always hands calls to CallKit (when system integration is on); a refusal still rings.
        self.assertNotIn('NanogramNotificationFiltering', read(BUILD))
        self.assertNotIn('notification_filtering_enabled', read(BUILD))


class CallDonationWiringTests(unittest.TestCase):
    # The Swift units are not built here; this pins that the extension's ringing call reads the Recents switch.
    def test_notification_service_donates_a_ringing_call_only_while_calls_show_in_recents(self):
        source = read(os.path.join(ROOT, 'Telegram', 'NotificationService', 'Sources', 'NotificationService.swift'))
        self.assertEqual(source.count('showCallsInRecents: voiceCallSettings.showCallsInRecents,'), 2)
        self.assertIn('donatesCall: IncomingCallCommunication.donatesCall(showCallsInRecents: showCallsInRecents)', source)
        self.assertRegex(source, r'if call\.donatesCall \{\n\s+let interaction = INInteraction\(intent: donatedIntent')
        self.assertEqual(source.count('interaction.donate(completion: nil)'), 2)


class EnhancedSecurityTests(unittest.TestCase):
    def setUp(self):
        self.bzl = entitlements_module()

    def test_soft_mode_entitlements(self):
        plist = plist_of(self.bzl['enhanced_security_fragment']())
        self.assertIs(plist[HARDENED], True)
        self.assertEqual(plist[HARDENED + '.enhanced-security-version-string'], '1')
        self.assertIs(plist[HARDENED + '.checked-allocations'], True)
        self.assertIs(plist[HARDENED + '.checked-allocations.soft-mode'], True)
        self.assertNotIn(HARDENED + '.dyld-ro', plist)
        self.assertNotIn(HARDENED + '.platform-restrictions-string', plist)

    def test_platform_restrictions_are_a_separate_opt_in(self):
        plist = plist_of(self.bzl['enhanced_security_restrictions_fragment']())
        self.assertEqual(plist[HARDENED + '.platform-restrictions-string'], '2')
        self.assertIs(plist[HARDENED + '.dyld-ro'], True)
        self.assertNotIn(HARDENED, plist)

    def test_off_by_default_and_wired_to_app_notification_service_and_share(self):
        build = read(BUILD)
        for flag in ('enhancedSecurity', 'enhancedSecurityRestrictions'):
            self.assertRegex(build, r'bool_flag\(\n    name = "%s",\n    build_setting_default = False,' % flag)
        self.assertRegex(build, r'enhanced_security_select = select\(\{\n    ":enhancedSecuritySetting": enhanced_security_fragment\(\),\n    "//conditions:default": "",')
        self.assertIn('":enhancedSecurityRestrictionsSetting": enhanced_security_restrictions_fragment()', build)
        fragments = blocks(build, 'plist_fragment')
        for target in ('TelegramEntitlements', 'NotificationServiceEntitlements', 'ShareExtensionEntitlements'):
            self.assertIn('enhanced_security_select', fragments[target], target)
        for target in ('WidgetEntitlements', 'IntentsEntitlements', 'BroadcastUploadEntitlements'):
            self.assertNotIn('enhanced_security', fragments[target], target)


class CompilerHardeningTests(unittest.TestCase):
    def setUp(self):
        self.rc = [line.strip() for line in read(BAZELRC).splitlines() if not line.strip().startswith('#')]

    def test_zero_initialised_automatic_variables(self):
        self.assertIn('build --copt=-ftrivial-auto-var-init=zero', self.rc)

    def test_libcxx_fast_hardening(self):
        self.assertIn('build --copt=-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST', self.rc)

    def test_strong_stack_protector(self):
        self.assertIn('build --copt=-fstack-protector-strong', self.rc)

    def test_ffmpeg_is_built_with_the_strong_stack_protector(self):
        script = read(os.path.join(ROOT, 'submodules', 'ffmpeg', 'Sources', 'FFMpeg', 'build-ffmpeg-bazel.sh'))
        self.assertRegex(script, r'EXTRA_CFLAGS="[^"]*-fstack-protector-strong')

    def test_build_tools_are_not_hardened(self):
        for line in self.rc:
            self.assertFalse(line.startswith('build --host_copt') and 'ftrivial' in line)


if __name__ == '__main__':
    unittest.main()
