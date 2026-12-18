"""The legacy media editor should render and display windows through their actual host."""
from pathlib import Path
import unittest

SOURCES = Path(__file__).resolve().parents[3] / "submodules/LegacyComponents/Sources"


class LegacyCameraSurfaceTests(unittest.TestCase):
    def test_preview_submits_and_flushes_the_same_renderer(self):
        source = (SOURCES / "TGCameraPreviewView.m").read_text()
        self.assertEqual(source.count("self.displayLayer.sampleBufferRenderer flushWithRemovalOfDisplayedImage:YES"), 2)
        self.assertIn("self.displayLayer.sampleBufferRenderer enqueueSampleBuffer:buffer", source)

    def test_editor_and_overlays_prefer_the_attached_scene(self):
        for name in ("TGPhotoEditorController", "TGOverlayControllerWindow", "TGOverlayFormsheetWindow"):
            with self.subTest(name=name):
                source = (SOURCES / f"{name}.m").read_text()
                self.assertNotIn("[[TGProgressWindow alloc] init]", source)
                self.assertNotRegex(source, r"\[super initWithFrame:")
                self.assertIn("viewIfLoaded.window.windowScene", source)
                self.assertIn("initWithWindowScene:", source)
