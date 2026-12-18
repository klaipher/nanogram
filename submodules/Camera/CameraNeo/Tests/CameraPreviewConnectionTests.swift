import XCTest
import AVFoundation
import Camera
import SwiftSignalKit
@testable import CameraNeo

/// Pins where the round-video preview connection is switched on and off.
///
/// The circle screen disables the preview on pause and enables it on resume, on the main thread. The change
/// is a capture graph change that AVFoundation serializes with the session's `startRunning()`/`stopRunning()`,
/// which run on CameraNeo's session queue and block for as long as they take. So the preview view hands the
/// change to that queue (in order, ahead of the start or stop the screen queues right after it) instead of
/// making it on the calling thread.
final class CameraPreviewConnectionTests: XCTestCase {
    func testWithAQueueTheChangeRunsLaterOnThatQueueInOrder() {
        let queue = DispatchQueue(label: "CameraPreviewConnectionTests.session")
        queue.suspend()

        var applied: [Bool] = []
        for value in [false, true, false] {
            CameraPreviewView.perform(on: queue) {
                dispatchPrecondition(condition: .onQueue(queue))
                applied.append(value)
            }
        }
        // A synchronous hop onto the (stuck) queue would never have returned; nothing ran on this thread either.
        XCTAssertEqual(applied, [])

        let drained = self.expectation(description: "queue drained")
        queue.async {
            drained.fulfill()
        }
        queue.resume()
        self.wait(for: [drained], timeout: 2.0)
        queue.sync {
            XCTAssertEqual(applied, [false, true, false])
        }
    }

    func testWithoutAQueueTheChangeIsImmediate() {
        var applied: [Bool] = []
        CameraPreviewView.perform(on: nil) {
            applied.append(true)
        }
        XCTAssertEqual(applied, [true])
    }

    func testSettingIsEnabledDoesNotWaitForABusySessionQueue() {
        let view = CameraPreviewView(frame: CGRect(x: 0.0, y: 0.0, width: 100.0, height: 100.0), main: true, roundVideo: true)
        let session = AVCaptureSession()
        let queue = DispatchQueue(label: "CameraPreviewConnectionTests.busySession")
        view.connectionQueue = queue
        view.setSession(session, automaticallyConnect: true)

        // The session queue is stuck (as in a long startRunning()/stopRunning()).
        queue.suspend()
        let start = CACurrentMediaTime()
        view.isEnabled = false
        view.isEnabled = true
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.5)
        XCTAssertTrue(view.isEnabled)

        let drained = self.expectation(description: "queue drained")
        queue.async {
            drained.fulfill()
        }
        queue.resume()
        self.wait(for: [drained], timeout: 2.0)
    }

    func testOrientationChangesNeverRunOnTheCallingThreadAndKeepTheirOrder() {
        let queue = DispatchQueue(label: "CameraPreviewConnectionTests.orientation")
        queue.suspend()
        var applied: [AVCaptureVideoOrientation] = []
        let callerIsMain = Thread.isMainThread
        for orientation in [AVCaptureVideoOrientation.portrait, .landscapeLeft, .portrait] {
            CameraPreviewView.applyOrientation(orientation, queue: queue, isStopped: { false }) { value in
                dispatchPrecondition(condition: .onQueue(queue))
                XCTAssertEqual(Thread.isMainThread, false, "ran on main (caller main: \(callerIsMain))")
                applied.append(value)
            }
        }
        XCTAssertEqual(applied, [])
        queue.resume()
        queue.sync {
            XCTAssertEqual(applied, [.portrait, .landscapeLeft, .portrait])
        }
    }

    func testOrientationChangesAreSkippedOnceConnectionChangesStopped() {
        let queue = DispatchQueue(label: "CameraPreviewConnectionTests.orientationStopped")
        let stopped = Atomic<Bool>(value: false)
        var applied = 0
        queue.suspend()
        CameraPreviewView.applyOrientation(.portrait, queue: queue, isStopped: { stopped.with { $0 } }) { _ in
            applied += 1
        }
        let _ = stopped.swap(true)
        queue.resume()
        queue.sync {
            XCTAssertEqual(applied, 0)
        }
    }

    /// A session with a real input, so the preview layer has a connection and the old main-thread setter would have
    /// had something to block on while the session queue is busy. Skipped where there is no capture device.
    func testUpdatingTheOrientationDoesNotWaitForABusySessionQueue() throws {
        let session = AVCaptureSession()
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            throw XCTSkip("No camera device: the preview layer has no connection")
        }
        session.addInput(input)
        let view = CameraPreviewView(frame: CGRect(x: 0.0, y: 0.0, width: 100.0, height: 100.0), main: true, roundVideo: false)
        let queue = DispatchQueue(label: "CameraPreviewConnectionTests.busyOrientation")
        view.connectionQueue = queue
        view.setSession(session, automaticallyConnect: true)

        let release = DispatchSemaphore(value: 0)
        queue.async {
            release.wait()
        }
        let start = CACurrentMediaTime()
        view.updateOrientation()
        view.layoutIfNeeded()
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.5)
        release.signal()
        queue.sync {}
        let connection = try XCTUnwrap(view.videoPreviewLayer.connection)
        XCTAssertEqual(view.captureOrientation, .portrait)
        if #available(iOS 27.0, *) {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
            let angle = coordinator.videoRotationAngleRelative(toDeviceOrientation: view.captureOrientation)
            XCTAssertEqual(connection.videoRotationAngle, angle)
        }
    }

    func testOnlyTheLatestOrientationIsAppliedWhenTheQueueWasBusy() {
        let queue = DispatchQueue(label: "CameraPreviewConnectionTests.latestOrientation")
        let tracker = PreviewOrientationTracker()
        var applied: [AVCaptureVideoOrientation] = []
        queue.suspend()
        for orientation in [AVCaptureVideoOrientation.landscapeLeft, .portrait, .landscapeRight] {
            if tracker.request(orientation) {
                CameraPreviewView.applyOrientation(orientation, queue: queue, isStopped: { false }) { queued in
                    let latest = tracker.latest ?? queued
                    applied.append(latest)
                    tracker.markApplied(latest)
                }
            }
        }
        queue.resume()
        queue.sync {
            XCTAssertEqual(applied.last, .landscapeRight)
            XCTAssertEqual(Set(applied), [.landscapeRight])
        }
    }
}


extension CameraPreviewConnectionTests {
    func testDeviceRelativePreviewAngles() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Device-relative rotation requires iOS 27") }
        let session = AVCaptureSession()
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            throw XCTSkip("No camera device")
        }
        session.addInput(input)
        let layer = AVCaptureVideoPreviewLayer(session: session)
        let connection = try XCTUnwrap(layer.connection)
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        for orientation in [AVCaptureVideoOrientation.portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight] {
            let request = CameraPreviewRotation()
            let angle = coordinator.videoRotationAngleRelative(toDeviceOrientation: orientation)
            var applied = false
            request.apply(to: layer, orientation: orientation, queue: nil, isStopped: { false }, didApply: { applied = true })
            XCTAssertEqual(applied, connection.isVideoRotationAngleSupported(angle))
            if applied { XCTAssertEqual(connection.videoRotationAngle, angle) }
        }
    }
}
