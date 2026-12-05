"""Tests that Make.py embeds the WidgetRuntime extension exactly when this build's profiles include WidgetRuntime.

Run: python3 -m unittest discover -s build-system/Make/tests -v
"""

import os
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))

import Make  # noqa: E402


class FakeBuildConfiguration:
    def __init__(self):
        self.has_widget_runtime_profile = None

    def write_to_variables_file(self, bazel_path, use_xcode_managed_codesigning, aps_environment, path,
                                has_widget_runtime_profile=False):
        self.has_widget_runtime_profile = has_widget_runtime_profile


class WidgetRuntimeProfileTest(unittest.TestCase):
    def setUp(self):
        self.base_path = tempfile.mkdtemp(prefix='make-widget-runtime-')
        self.configuration = FakeBuildConfiguration()
        self.staged_profiles = []

        configuration_patcher = mock.patch.object(Make, 'build_configuration_from_json',
                                                  lambda path: self.configuration)
        configuration_patcher.start()
        self.addCleanup(configuration_patcher.stop)

        def resolve_codesigning(arguments, base_path, build_configuration, provisioning_profiles_path,
                                additional_codesigning_output_path):
            for name in self.staged_profiles:
                with open(os.path.join(provisioning_profiles_path, name), 'w') as file:
                    file.write('profile')
            return types.SimpleNamespace(aps_environment='production', use_xcode_managed_codesigning=False)

        codesigning_patcher = mock.patch.object(Make, 'resolve_codesigning', resolve_codesigning)
        codesigning_patcher.start()
        self.addCleanup(codesigning_patcher.stop)

    def resolve(self):
        Make.resolve_configuration(
            base_path=self.base_path,
            bazel_command_line=types.SimpleNamespace(bazel='/fake/bazel'),
            arguments=types.SimpleNamespace(configurationPath='/fake/configuration.json'),
            additional_codesigning_output_path=None
        )
        return self.configuration.has_widget_runtime_profile

    def provisioning_path(self):
        return os.path.join(self.base_path, 'build-input', 'configuration-repository', 'provisioning')

    def test_a_fresh_checkout_with_the_profile_embeds_the_extension_on_its_first_build(self):
        self.staged_profiles = ['Telegram.mobileprovision', 'WidgetRuntime.mobileprovision']
        self.assertTrue(self.resolve())
        self.assertTrue(os.path.exists(os.path.join(self.provisioning_path(), 'WidgetRuntime.mobileprovision')))

    def test_no_profile_means_no_extension(self):
        self.staged_profiles = ['Telegram.mobileprovision']
        self.assertFalse(self.resolve())

    def test_a_profile_left_from_an_earlier_build_does_not_count(self):
        self.staged_profiles = ['Telegram.mobileprovision', 'WidgetRuntime.mobileprovision']
        self.assertTrue(self.resolve())
        self.staged_profiles = ['Telegram.mobileprovision']
        self.assertFalse(self.resolve())
        self.assertFalse(os.path.exists(os.path.join(self.provisioning_path(), 'WidgetRuntime.mobileprovision')))


if __name__ == '__main__':
    unittest.main()
