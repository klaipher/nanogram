"""A fixed capture ceiling must not require a synchronous source-track lookup."""
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[3] / "submodules"


class RecordingFrameRateTests(unittest.TestCase):
    def test_video_sticker_start_does_not_read_source_frame_rate(self):
        recorder = (ROOT / "DrawingUI/Sources/DrawingVideoRecorder.swift").read_text()
        constructor = recorder.split("public init(mediaEditor:", 1)[1].split("self.camera =", 1)[0]
        self.assertNotRegex(constructor, r"mainFramerate|nominalFrameRate|minFrameDuration|tracks\(withMediaType:")

    def test_camera_keeps_the_same_rate_ceiling_and_device_negotiation(self):
        source = (ROOT / "Camera/CameraLegacy/Sources/LegacyCamera.swift").read_text()
        limits = re.findall(r"configureDeviceFormat\(.*?maxFramerate:\s*([^,]+),", source)
        self.assertEqual(limits, ["30.0"])
        device = (ROOT / "Camera/CameraLegacy/Sources/CameraDevice.swift").read_text()
        self.assertIn("device.actualFPS(maxFramerate)", device)
