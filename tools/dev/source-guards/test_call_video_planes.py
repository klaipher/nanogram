"""Check the shared YUV plane order of the call layer and its Metal kernels."""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


SCREEN = Path(__file__).resolve().parents[3] / "submodules/TelegramUI/Components/Calls/CallScreen"
SHADER = SCREEN / "Metal/CallScreenShaders.metal"


class CallVideoPlanesTests(unittest.TestCase):
    def test_all_three_input_planes_are_distinct(self):
        source = (SCREEN / "Sources/Components/PrivateCallVideoLayer.swift").read_text()
        inputs = re.findall(r"setTexture\(triPlanar\.([yuv]), index: (\d+)\)", source)
        self.assertTrue(inputs)
        self.assertEqual(len(inputs) % 3, 0)
        for i in range(0, len(inputs), 3):
            self.assertEqual(inputs[i:i+3], [("y", "0"), ("u", "1"), ("v", "2")])

    @unittest.skipUnless(shutil.which("xcrun"), "Apple Metal toolchain required")
    def test_shader_does_not_discard_a_chroma_component(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run(
                ["/usr/bin/xcrun", "-sdk", "iphonesimulator", "metal", "-Werror=unused-value",
                 "-c", str(SHADER), "-o", str(Path(tmp) / "planes.air")],
                capture_output=True, text=True, timeout=90,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
