"""The simulator uses Accelerate's allocated ARGB image until both YUV planes are written."""
import unittest
from pathlib import Path


class CallImageOwnership(unittest.TestCase):
    def test_release_the_returned_buffer_on_every_exit_after_conversion(self):
        root = Path(__file__).resolve().parents[3]
        code = (root / "submodules/TelegramVoip/Sources/OngoingCallContext.swift").read_text()
        body = code.split("func toBiplanarYUVPixelBuffer()", 1)[1].split("return pixelBuffer", 1)[0]
        before, after = body.split("vImageBuffer_InitWithCGImage(", 1)
        self.assertNotIn("malloc(", before)
        self.assertIn("kvImageNoFlags", after)
        self.assertIn("defer { free(argbBuffer.data) }", after.split("CVPixelBufferCreate(", 1)[0])
