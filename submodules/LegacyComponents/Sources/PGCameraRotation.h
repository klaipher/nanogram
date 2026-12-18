#pragma once

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

static inline CGFloat PGCameraRotationAngle(AVCaptureDeviceRotationCoordinator *coordinator, AVCaptureVideoOrientation orientation, UIDeviceOrientation sampledOrientation) {
    if (@available(iOS 27.0, *)) {
        return [coordinator videoRotationAngleRelativeToDeviceOrientation:orientation];
    }
    if (coordinator.device.position == AVCaptureDevicePositionUnspecified) {
        return 0;
    }
    BOOL front = coordinator.device.position == AVCaptureDevicePositionFront;
    switch (orientation) {
        case AVCaptureVideoOrientationPortrait:
            if (sampledOrientation != UIDeviceOrientationPortrait) return 90;
            break;
        case AVCaptureVideoOrientationPortraitUpsideDown:
            if (sampledOrientation != UIDeviceOrientationPortraitUpsideDown) return 270;
            break;
        case AVCaptureVideoOrientationLandscapeRight:
            if (sampledOrientation != UIDeviceOrientationLandscapeLeft) return front ? 180 : 0;
            break;
        case AVCaptureVideoOrientationLandscapeLeft:
            if (sampledOrientation != UIDeviceOrientationLandscapeRight) return front ? 0 : 180;
            break;
    }
    return coordinator.videoRotationAngleForHorizonLevelCapture;
}

static inline void PGCameraApplyRotation(AVCaptureConnection *connection, AVCaptureDeviceRotationCoordinator *coordinator, AVCaptureVideoOrientation orientation, UIDeviceOrientation sampledOrientation) {
    if (!connection || !coordinator.device) return;
    CGFloat angle = PGCameraRotationAngle(coordinator, orientation, sampledOrientation);
    if ([connection isVideoRotationAngleSupported:angle] && connection.videoRotationAngle != angle) {
        connection.videoRotationAngle = angle;
    }
}
