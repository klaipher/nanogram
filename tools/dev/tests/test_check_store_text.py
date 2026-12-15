import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_store_text  # noqa: E402


class CheckStoreTextTests(unittest.TestCase):
    def phrases(self, text):
        return [phrase for _, phrase, _ in check_store_text.check_text(text)]

    def test_each_forbidden_phrase_is_found(self):
        for phrase in check_store_text.FORBIDDEN:
            self.assertEqual([phrase], self.phrases("Widgets are %s." % phrase.upper()), phrase)

    def test_whitespace_and_line_numbers(self):
        hits = check_store_text.check_text("fine\nThe wallet is not  available in this build\n")
        self.assertEqual([(2, "not available in this build", "The wallet is not  available in this build")], hits)

    def test_reachable_wording_passes(self):
        self.assertEqual([], self.phrases("Settings > Nanogram Features > Bot Widgets. Adult media is blurred."))

    def test_a_word_inside_another_word_is_not_a_hit(self):
        self.assertEqual([], self.phrases("A Hiddenite sticker pack."))

    def test_tagged_rule_line_is_skipped(self):
        self.assertEqual([], self.phrases("Never say hidden. 5.6-rule-quote"))

    def test_the_store_texts_in_the_repo_are_clean(self):
        for name in check_store_text.DEFAULT_FILES:
            text = (check_store_text.ROOT / name).read_text(encoding="utf-8")
            self.assertEqual([], check_store_text.check_text(text), name)


if __name__ == "__main__":
    unittest.main()
