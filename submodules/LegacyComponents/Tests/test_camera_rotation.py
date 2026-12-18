from pathlib import Path
import re
import unittest


SOURCES = Path(__file__).resolve().parents[1] / "Sources"


class CameraRotationContracts(unittest.TestCase):
    def test_explicit_angles_when_sample_differs(self):
        source = (SOURCES / "PGCameraRotation.h").read_text()
        self.assertIn("videoRotationAngleRelativeToDeviceOrientation:orientation", source)
        self.assertIn("videoRotationAngleForHorizonLevelCapture", source)
        self.assertIn("[connection isVideoRotationAngleSupported:angle]", source)
        cases = re.findall(
            r"case AVCaptureVideoOrientation(\w+):\s*"
            r"if \(sampledOrientation != UIDeviceOrientation(\w+)\) "
            r"return (?:front \? (\d+) : )?(\d+);", source
        )
        self.assertEqual(len(cases), 4)
        self.assertEqual(
            {name: (device, int(front or rear), int(rear)) for name, device, front, rear in cases},
            {
                "Portrait": ("Portrait", 90, 90),
                "PortraitUpsideDown": ("PortraitUpsideDown", 270, 270),
                "LandscapeLeft": ("LandscapeRight", 0, 180),
                "LandscapeRight": ("LandscapeLeft", 180, 0),
            },
        )

    def test_duo_box_and_camera_mirror_once(self):
        controller = (SOURCES / "TGCameraController.m").read_text()
        pairs = dict(re.findall(r"case UIInterfaceOrientation(\w+):\s*return UIInterfaceOrientation(\w+);", controller))
        self.assertEqual(pairs["Portrait"], "PortraitUpsideDown")
        self.assertEqual(pairs["LandscapeLeft"], "LandscapeRight")
        for name in ("Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight"):
            self.assertEqual(pairs[pairs[name]], name)
        self.assertIn("bodyOrientationForBoxOrientation:[strongSelf->_interfaceView interfaceOrientation]", controller)
        camera = (SOURCES / "PGCamera.m").read_text()
        self.assertIn("[imageConnection isVideoMirroringSupported]", camera)
        self.assertIn("_videoOrientationForInterfaceOrientation:orientation mirrored:false", camera)
        self.assertIn("_videoOrientationForInterfaceOrientation:orientation mirrored:mirrored", camera)

    def test_rotation_refresh_targets_active_controllers(self):
        source = (SOURCES / "TGViewController.mm").read_text()
        self.assertNotIn("attemptRotationToDeviceOrientation", source)
        self.assertIn("window.isKeyWindow", source)
        self.assertIn("UISceneActivationStateForegroundActive", source)
        self.assertIn("setNeedsUpdateOfSupportedInterfaceOrientations", source)
        self.assertIn("setNeedsUpdateOfPrefersInterfaceOrientationLocked", source)

    def test_camera_preview_requests_are_cancellable(self):
        controller = (SOURCES / "TGCameraController.m").read_text()
        self.assertNotIn("copyCGImageAtTime:", controller)
        self.assertIn("generateCGImageAsynchronouslyForTime:kCMTimeZero", controller)
        self.assertIn("generator.appliesPreferredTrackTransform = YES", controller)
        self.assertIn("owner->_resultThumbnailGenerator != activeGenerator", controller)
        self.assertIn("cancelAllCGImageGeneration", controller)
        self.assertIn("if (image == nil && [input isKindOfClass:TGCameraCapturedVideo.class])", controller)


if __name__ == "__main__":
    unittest.main()
