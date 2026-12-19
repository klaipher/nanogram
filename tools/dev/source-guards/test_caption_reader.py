"""Signal disposal must never interrupt a synchronous AVAssetReaderOutput pull."""
import unittest
from pathlib import Path

READER = Path(__file__).resolve().parents[3] / (
    "submodules/TelegramUI/Components/MediaEditorScreen/Sources/StoryCaptionsAudioReader.swift"
)


class CaptionReaderTests(unittest.TestCase):
    def test_only_reader_task_stops_avfoundation(self):
        source = READER.read_text()
        self.assertNotIn("copyNextSampleBuffer(", source)
        self.assertIn("try await provider.next()", source)
        self.assertIn("ActionDisposable { task.cancel() }", source)
        self.assertEqual(source.count(".cancelReading()"), 1)
        self.assertRegex(source, r"defer\s*\{\s*if reader\.status == \.reading \{ reader\.cancelReading\(\)")
