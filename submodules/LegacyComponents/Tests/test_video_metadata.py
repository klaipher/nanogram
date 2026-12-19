from pathlib import Path
import unittest


SOURCES = Path(__file__).resolve().parents[1] / "Sources"


class VideoMetadataContracts(unittest.TestCase):
    def test_no_deprecated_track_queries(self):
        for file in ["AVURLAsset+TGMediaItem", "TGCameraCapturedVideo", "PGCameraMovieWriter", "TGMediaAssetModernImageSignals", "TGPhotoQualityController"]:
            with self.subTest(file=file):
                self.assertNotIn("tracksWithMediaType:", (SOURCES / f"{file}.m").read_text())

    def test_dimensions_keep_the_original_video_transform(self):
        source = (SOURCES / "TGVideoTrackDimensions.h").read_text()
        self.assertIn("loadTracksWithMediaType:AVMediaTypeVideo", source)
        self.assertIn('@"naturalSize"', source)
        self.assertIn('@"preferredTransform"', source)
        self.assertIn("TGTransformDimensionsWithTransform", source)
        self.assertNotIn("dispatch_semaphore_wait", source)

    def test_recording_finishes_before_releasing_the_writer(self):
        source = (SOURCES / "PGCameraMovieWriter.m").read_text()
        start = source.index("- (void)_finishWithCompletion\n")
        end = source.index("- (void)_processSampleBuffer:", start)
        finish = source[start:end]
        self.assertIn("loadTracksWithMediaType:AVMediaTypeVideo", finish)
        report = finish.index("strongSelf.finishedWithMovieAtURL(")
        release = finish.index("strongSelf->_assetWriter = nil;")
        self.assertLess(report, release)
        self.assertLess(release, finish.index("strongSelf->_finishCompletion();"))

    def test_thumbnail_rotation_never_reconfigures_data_output(self):
        source = (SOURCES / "TGVideoCameraPipeline.m").read_text()
        self.assertNotIn("_videoConnection.videoOrientation", source)
        self.assertNotIn("videoRotationAngle =", source)
        self.assertIn("videoRotationAngleRelativeToDeviceOrientation:", source)
        self.assertIn("videoRotationAngle", source)

    def test_wrong_device_is_not_used_after_a_failed_switch(self):
        source = (SOURCES / "TGVideoCameraPipeline.m").read_text()
        switch = source.split("- (void)setCameraPosition:", 1)[1].split("- (void)_enableLowLightBoost", 1)[0]
        self.assertIn("_videoDevice = _videoInput.device;", switch)
        self.assertIn("TGVideoCameraBufferOrientation(_videoConnection, _videoDevice)", switch)
        self.assertNotIn("devicesWithMediaType:", source)
        self.assertIn("_recorder.paused = false;", switch)

    def test_preset_refresh_ignores_progress_and_waits_for_audio_metadata(self):
        source = (SOURCES / "TGPhotoQualityController.m").read_text()
        self.assertIn("isKindOfClass:[AVAsset class]", source)
        self.assertIn("loadTracksWithMediaType:AVMediaTypeAudio", source)
        self.assertIn("[metadata deliverOn:[SQueue mainQueue]]", source)
        self.assertIn("[prepared mapToSignal:", source)
