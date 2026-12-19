"""Keep every CPU pixel access behind a successful lock with a matching scoped unlock."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
BROADCAST = "Telegram/BroadcastUpload/BroadcastUploadExtension.swift"
STICKERS = "submodules/AnimatedStickerNode/Sources/"
CAMERA = "submodules/Camera/CameraLegacy/Sources/CameraUtils.swift"
DISPLAY = "submodules/Display/Source/GenerateImage.swift"


class PixelBufferLocks(unittest.TestCase):
    def test_lock_failure_stops_before_access_and_unlock(self):
        for file, buffer, flags, failure in (
            (BROADCAST, "sourcePixelBuffer", ".readOnly", "return"),
            (BROADCAST, "outputPixelBuffer", "[]", "return"),
            (CAMERA, "pixelBuffer", ".readOnly", "return nil"),
            (CAMERA, "self", ".readOnly", "return nil"),
            (CAMERA, "unwrappedPixelBuffer", "[]", "return nil"),
            (DISPLAY, "pixelBuffer", "[]", "return nil"),
            ("submodules/TelegramVoip/Sources/OngoingCallContext.swift", "pixelBuffer", "[]", "return nil"),
            (STICKERS + "VideoStickerFrameCache.swift", "imageBuffer", ".readOnly", "return false"),
            (STICKERS + "VideoStickerFrameSource.swift", "imageBuffer", ".readOnly", "return nil"),
        ):
            with self.subTest(file=file, buffer=buffer):
                source = (ROOT / file).read_text()
                args = re.escape(f"({buffer}, {flags})")
                expected = (rf"guard CVPixelBufferLockBaseAddress{args} == kCVReturnSuccess else\s*\{{\s*{failure}\s*\}}"
                            rf"\s*defer\s*\{{\s*CVPixelBufferUnlockBaseAddress{args}\s*\}}")
                self.assertTrue(re.search(expected, source), f"Unpaired or unchecked lock for {buffer}")
                self.assertEqual(source.count(f"CVPixelBufferUnlockBaseAddress({buffer},"), 1)

    def test_failing_row_copy_does_not_publish_a_screen_recording(self):
        source = (ROOT / BROADCAST).read_text().split("guard let outputPixelBuffer = self.makeOutputPixelBuffer", 1)[1]
        copy = source.split("var orientation =", 1)[0]
        self.assertEqual(copy.count("guard copyRows("), 2)
        self.assertIn("guard let source, let output", copy)
        self.assertIn("planeCount == CVPixelBufferGetPlaneCount(outputPixelBuffer)", copy)
        self.assertIn("return false", copy)

    def test_missing_base_does_not_create_an_unrelated_bitmap(self):
        for file in (CAMERA, DISPLAY):
            with self.subTest(file=file):
                self.assertIn("guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer)", (ROOT / file).read_text())
