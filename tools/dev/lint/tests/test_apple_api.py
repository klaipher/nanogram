import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import apple_api


class AppleAPITests(unittest.TestCase):
    def test_multi_platform_and_duplicate_diagnostics(self):
        lines = [
            "/old/my mac/packages/Calls/A.swift:1:9: warning: 'play()' was deprecated in macOS 27.0: replace\n",
            "/old/my mac/packages/Calls/A.swift:1:9: warning: 'play()' was deprecated in macOS 27.0: replace\n",
            "submodules/Media/M.mm:18:2: warning: 'foo:' is deprecated [-Wdeprecated-declarations]\n",
            "submodules/Media/M.mm:19:2: error: 'foo:' is deprecated [-Werror,-Wdeprecated-declarations]\n",
            "  |   warning: 'foo' was deprecated\n",
            "a.swift:9:8: warning: unused result\n",
            "third-party/Foo.h:6:5: warning: 'bar' is deprecated [-Wdeprecated-declarations]\n",
            "src/Proof.lean:1:2: warning: 'old' has been deprecated\n",
        ]
        rows = apple_api.collect(lines)
        self.assertEqual(sum(len(coords) for v in rows.values() for coords in v.values()), 4)
        self.assertEqual(len(rows['submodules/Media/M.mm']['foo:']), 2)
        self.assertEqual(rows['packages/Calls/A.swift']['play()'], {(1, 9)})

    def test_source_moves_do_not_hide_new_symbols(self):
        before = apple_api.collect(["Telegram/A.swift:1:1: warning: 'one' is deprecated"])
        after = apple_api.collect(["Telegram/A.swift:7:2: warning: 'one' is deprecated",
                                   "Telegram/A.swift:8:2: warning: 'two' is deprecated"])
        self.assertEqual(apple_api.additions(before, after), [('Telegram/A.swift', 'two', 1)])

    def test_ansi_and_paths_from_nested_checkout(self):
        rows = apple_api.collect(["/tmp/w/submodules/telegram-ios/submodules/Core/A.swift:2:1: warning: 'x' was obsoleted in iOS 27.0",
                                  "\x1b[31mTelegram/A.swift:5:2: warning: 'old' is deprecated\x1b[0m"])
        self.assertIn('submodules/telegram-ios/submodules/Core/A.swift', rows)
        self.assertIn('Telegram/A.swift', rows)

    def test_repeated_calls_are_counted_but_generated_files_are_excluded(self):
        rows = apple_api.collect(["/tmp/x/bazel-out/d/bin/submodules/C/A.swift:2:3: warning: 'a' is deprecated",
                                  "Telegram/A.swift:5:3: warning: 'old' is deprecated",
                                  "Telegram/A.swift:5:8: warning: 'old' is deprecated"])
        self.assertEqual(apple_api.additions({}, rows), [('Telegram/A.swift', 'old', 2)])
