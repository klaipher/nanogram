"""Nullable AVFoundation frames must not reach UIKit unconditionally."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[3] / "submodules/LegacyComponents/Sources"


class VideoFrameFailureTests(unittest.TestCase):
    def test_unavailable_frames_are_handled_before_ui_image_creation(self):
        files = ["TGCameraController.m", "TGPhotoEditorController.m", "TGMediaPickerGalleryVideoItemView.m"]
        for name in files:
            lines = (ROOT / name).read_text().splitlines()
            for index, line in enumerate(lines):
                if "CGImageRef imageRef = [generator copyCGImageAtTime:" not in line:
                    continue
                following = "\n".join(lines[index + 1:index + 16])
                if "WithCGImage:imageRef" in following:
                    with self.subTest(source=name, line=index + 1):
                        self.assertRegex(following.split("WithCGImage:imageRef", 1)[0],
                                         r"imageRef\s*(?:==|!=)\s*NULL")

    def test_screen_image_balances_its_drawing_context(self):
        source = (ROOT / "TGMediaPickerGalleryVideoItemView.m").read_text()
        body = source.split("- (UIImage *)screenImage", 1)[1].split("- (UIImage *)transitionImage", 1)[0]
        self.assertEqual(len(re.findall("UIGraphicsBeginImageContext", body)),
                         len(re.findall("UIGraphicsEndImageContext", body)))
