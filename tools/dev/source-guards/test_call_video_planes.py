"""Check YUV plane order in the call and camera layers and their Metal kernels."""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


COMPONENTS = Path(__file__).resolve().parents[3] / "submodules/TelegramUI/Components"
SCREEN = COMPONENTS / "Calls/CallScreen"
CAMERA = COMPONENTS / "CameraScreen"
LAYERS = (SCREEN / "Sources/Components/PrivateCallVideoLayer.swift", CAMERA / "Sources/CameraVideoLayer.swift")
SHADERS = (SCREEN / "Metal/CallScreenShaders.metal", CAMERA / "MetalResources/cameraScreen.metal")


class CallVideoPlanesTests(unittest.TestCase):
    def test_all_three_input_planes_are_distinct(self):
        for layer in LAYERS:
            with self.subTest(layer=layer.name):
                inputs = re.findall(r"setTexture\(triPlanar\.([yuv]), index: (\d+)\)", layer.read_text())
                self.assertTrue(inputs)
                self.assertEqual(len(inputs) % 3, 0)
                for i in range(0, len(inputs), 3):
                    self.assertEqual(inputs[i:i+3], [("y", "0"), ("u", "1"), ("v", "2")])

    def test_kernel_reads_u_and_v_in_order(self):
        for shader in SHADERS:
            with self.subTest(shader=shader.name):
                kernel = shader.read_text().split("kernel void videoTriPlanarToRGBA(", 1)[1].split("}", 1)[0]
                inputs = re.findall(r"inTexture([YUV])\s*\[\[\s*texture\((\d+)\)", kernel)
                self.assertEqual(inputs, [("Y", "0"), ("U", "1"), ("V", "2")])
                self.assertRegex(kernel, r"half2\(inTextureU\.read\(uvPosition\)\.r,\s*inTextureV\.read\(uvPosition\)\.r\)")

    @unittest.skipUnless(shutil.which("xcrun"), "Apple Metal toolchain required")
    def test_shader_does_not_discard_a_chroma_component(self):
        with tempfile.TemporaryDirectory() as tmp:
            for shader in SHADERS:
                with self.subTest(shader=shader.name):
                    result = subprocess.run(
                        ["/usr/bin/xcrun", "-sdk", "iphonesimulator", "metal", "-Werror=unused-value",
                         f"-fmodules-cache-path={tmp}/modules", "-c", str(shader), "-o", str(Path(tmp) / "planes.air")],
                        capture_output=True, text=True, timeout=90,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
