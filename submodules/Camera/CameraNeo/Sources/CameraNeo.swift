import Foundation
import UIKit
import AVFoundation
import CoreMedia
import CoreVideo
import SwiftSignalKit
import DeviceModel
import Camera
import CameraMultitaskingPolicy
import os.log

private let cameraCaptureLog = OSLog(subsystem: "org.telegram.CameraNeo", category: "Capture")

private enum CaptureInitializationStatus {
    case pending
    case ready
    case failed(CameraRecordingError)
}

final class CameraNeo: NSObject, CameraProtocol {
    private let configuration: Camera.Configuration
    private let useMultiCam: Bool
    private let roundVideoMode: NeoCameraImpl.RoundVideoMode
    /// Debug Settings ▸ "Circle Close Focus (Macro)": the back camera is a virtual device with the ultra-wide
    /// and zoom is mapped relative to its neutral (1x) factor (`Camera.RoundVideoCloseFocus`). Every new
    /// device setting is gated on it, so with it off the camera does exactly what it did before.
    private let closeFocus: Bool
    /// Debug Settings ▸ "Circle Colour Decode" (`NeoCameraImpl.RoundVideoCameraMatrix`).
    private let cameraMatrix: NeoCameraImpl.RoundVideoCameraMatrix
    private let log: ((String) -> Void)?
    private let previewView: CameraPreviewView?
    private let secondaryPreviewView: CameraPreviewView?

    private let sessionQueue = DispatchQueue(label: "Camera.Session", qos: .userInitiated)
    private let mediaQueue = DispatchQueue(label: "Camera.Media", qos: .userInitiated)
    private let sessionQueueKey = DispatchSpecificKey<Void>()
    private let mediaQueueKey = DispatchSpecificKey<Void>()

    private let session: AVCaptureSession
    private var wantsRunning = false
    private var isConfigured = false
    private let invalidation = CameraSessionInvalidation()
    private var isInvalidated: Bool {
        return self.invalidation.isInvalidated
    }

    private var backDevice: AVCaptureDevice?
    private var frontDevice: AVCaptureDevice?
    private var singleVideoInput: AVCaptureDeviceInput?
    private var backVideoInput: AVCaptureDeviceInput?
    private var frontVideoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?

    private var primaryVideoOutput: AVCaptureVideoDataOutput?
    private var secondaryVideoOutput: AVCaptureVideoDataOutput?
    private var audioOutput: AVCaptureAudioDataOutput?
    private var stabilizationObservers: [NSKeyValueObservation] = []
    /// iPad (audit A-4): system pressure observers of the capture devices, and the level last logged per device.
    private var systemPressureObservers: [NSKeyValueObservation] = []
    private let systemPressureLevels = Atomic<[ObjectIdentifier: String]>(value: [:])
    private var primaryConstituentObserver: NSKeyValueObservation?
    private let secondaryVideoOutputIdentity = Atomic<ObjectIdentifier?>(value: nil)
    private let audioOutputIdentity = Atomic<ObjectIdentifier?>(value: nil)

    private var singleFramesEnabled = true
    private var singleMediaPosition: Camera.Position
    private var recordingOrientation: AVCaptureVideoOrientation = .portrait

    private var frameProcessor: RoundVideoFrameProcessor?
    private var recorder: VideoRecorder?
    /// Camera positions whose colour diagnostics this recording has logged (media queue only).
    private var colorDiagnosticsLoggedPositions = Set<Camera.Position>()
    private let recordingActive = Atomic<Bool>(value: false)
    private let recordingStopRequested = Atomic<Bool>(value: false)
    private let recordingDuration = Atomic<Double>(value: 0.0)
    private let singleCameraSwitchGeneration = Atomic<Int>(value: 0)
    private let recordingCompletionPipe = ValuePipe<VideoCaptureResult>()
    private let captureInitializationStatus = Atomic<CaptureInitializationStatus>(value: .pending)

    private var mainVideoOutput: CameraVideoOutput?
    private var additionalVideoOutput: CameraVideoOutput?

    private let positionValue: Atomic<Camera.Position>
    private let positionPromise: ValuePromise<Camera.Position>
    private let flashModePromise = ValuePromise<Camera.FlashMode>(.off)
    private let hasTorchPromise = ValuePromise<Bool>(false)
    private let isFlashActivePromise = ValuePromise<Bool>(false)
    private let transitionImagePromise = ValuePromise<UIImage?>(nil)
    private let modeChangePromise = ValuePromise<Camera.ModeChange>(.none)

    let metrics: Camera.Metrics

    init(
        configuration: Camera.Configuration,
        previewView: CameraPreviewView?,
        secondaryPreviewView: CameraPreviewView?,
        useMultiCam: Bool,
        roundVideoMode: NeoCameraImpl.RoundVideoMode,
        closeFocus: Bool,
        cameraMatrix: NeoCameraImpl.RoundVideoCameraMatrix,
        log: ((String) -> Void)?
    ) {
        self.configuration = configuration
        self.previewView = previewView
        self.secondaryPreviewView = secondaryPreviewView
        self.useMultiCam = useMultiCam
        self.roundVideoMode = roundVideoMode
        self.closeFocus = closeFocus
        self.cameraMatrix = cameraMatrix
        self.log = log
        self.singleMediaPosition = configuration.position
        self.positionValue = Atomic<Camera.Position>(value: configuration.position)
        self.positionPromise = ValuePromise<Camera.Position>(configuration.position)
        self.metrics = Camera.Metrics(model: DeviceModel.current)

        if useMultiCam, #available(iOS 13.0, *) {
            self.session = AVCaptureMultiCamSession()
        } else {
            self.session = AVCaptureSession()
        }

        super.init()

        self.session.usesApplicationAudioSession = true
        self.session.automaticallyConfiguresApplicationAudioSession = false
        Camera.applyBluetoothHighQualityRecordingPolicy(to: self.session, configuration: configuration)
        // iPad: the camera keeps running in Split View, Slide Over and Stage Manager.
        CameraMultitaskingAccess.apply(to: self.session)

        self.sessionQueue.setSpecific(key: self.sessionQueueKey, value: ())
        self.mediaQueue.setSpecific(key: self.mediaQueueKey, value: ())
        self.previewView?.connectionQueue = self.sessionQueue
        self.previewView?.setSession(self.session, automaticallyConnect: !useMultiCam)
        if useMultiCam {
            self.secondaryPreviewView?.connectionQueue = self.sessionQueue
            self.secondaryPreviewView?.setSession(self.session, automaticallyConnect: false)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.sessionRuntimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification,
            object: self.session
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.sessionInterruptionEnded(_:)),
            name: AVCaptureSession.interruptionEndedNotification,
            object: self.session
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.sessionDidStartRunning(_:)),
            name: AVCaptureSession.didStartRunningNotification,
            object: self.session
        )

        self.sessionQueue.async { [weak self] in
            self?.configureSession()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        // Never wait for the session queue here: deinit usually runs on main, and `startRunning()`/`stopRunning()`
        // on that queue block for as long as AVFoundation takes (a long time while the app goes to the background:
        // the watchdog killed the app, 0x8BADF00D). The clean-up owns what it touches instead of `self`; the session
        // stops as soon as the queue gets to it. Nothing else touches `self` now: every block that did held it.
        let session = self.session
        let sampleOutputs: [AVCaptureOutput?] = [self.primaryVideoOutput, self.secondaryVideoOutput, self.audioOutput]
        let needsTearDown = self.invalidation.needsTearDownOnDeinit
        let previewView = self.previewView
        let secondaryPreviewView = self.secondaryPreviewView
        if needsTearDown {
            let previews = PreviewHolder(previewView, secondaryPreviewView)
            let log = self.log
            // Same order as an invalidation: the preview layers (held by the closures until then) leave the session on
            // main only after the session queue has stopped it, and the graph is changed only after that.
            CameraSessionInvalidation.tearDownWithoutOwner(
                sessionQueue: self.sessionQueue,
                mainQueue: .main,
                stopConnectionChanges: {
                    previewView?.stopConnectionChanges()
                    secondaryPreviewView?.stopConnectionChanges()
                },
                stopSession: {
                    Self.cleanUpOnDeinit(session: session, sampleOutputs: sampleOutputs, tearDownGraph: false)
                },
                detachPreview: {
                    CameraSessionInvalidation.logged(log) {
                        previews.detachAndRelease()
                    }
                },
                tearDown: {
                    Self.removeGraph(of: session)
                }
            )
        } else {
            self.sessionQueue.async {
                Self.cleanUpOnDeinit(session: session, sampleOutputs: sampleOutputs, tearDownGraph: false)
            }
        }
        let recorder = self.recorder
        self.mediaQueue.async {
            recorder?.cancel()
        }
    }

    /// Runs on the session queue after the camera is gone.
    static func cleanUpOnDeinit(session: AVCaptureSession, sampleOutputs: [AVCaptureOutput?], tearDownGraph: Bool) {
        for output in sampleOutputs {
            (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
            (output as? AVCaptureAudioDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
        }
        if session.isRunning {
            session.stopRunning()
        }
        if tearDownGraph {
            Self.removeGraph(of: session)
        }
    }

    /// Holds the preview views for `deinit`'s teardown and lets go of them on main, after detaching, so the last
    /// reference (and the layer's own detach on dealloc) can neither be dropped on another queue nor come earlier.
    private final class PreviewHolder {
        private var views: [CameraPreviewView]

        init(_ views: CameraPreviewView?...) {
            self.views = views.compactMap { $0 }
        }

        func detachAndRelease() {
            dispatchPrecondition(condition: .onQueue(.main))
            for view in self.views {
                view.invalidate()
            }
            self.views = []
        }
    }

    static func removeGraph(of session: AVCaptureSession) {
        session.beginConfiguration()
        for output in session.outputs {
            session.removeOutput(output)
        }
        for input in session.inputs {
            session.removeInput(input)
        }
        session.commitConfiguration()
    }

    func startCapture() {
        self.sessionQueue.async { [weak self] in
            guard let self, !self.isInvalidated else {
                return
            }
            self.wantsRunning = true
            if !self.isConfigured {
                self.configureSession()
            }
            if self.isConfigured && !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stopCapture(invalidate: Bool) {
        self.sessionQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.wantsRunning = false
            if self.session.isRunning {
                self.session.stopRunning()
            }
            if invalidate {
                // Once: the preview layers leave the session on main before the session's graph is torn down
                // here, never at the same time (see CameraSessionInvalidation for the lock ordering).
                self.previewView?.stopConnectionChanges()
                self.secondaryPreviewView?.stopConnectionChanges()
                let previewView = self.previewView
                let secondaryPreviewView = self.secondaryPreviewView
                let log = self.log
                self.invalidation.invalidate(
                    sessionQueue: self.sessionQueue,
                    mainQueue: .main,
                    detachPreview: {
                        CameraSessionInvalidation.logged(log) {
                            previewView?.invalidate()
                            secondaryPreviewView?.invalidate()
                        }
                    },
                    tearDown: {
                        self.tearDownSession()
                    }
                )
            }
        }

        if invalidate {
            self.mediaQueue.async { [weak self] in
                guard let self else {
                    return
                }
                self.recorder?.cancel()
                self.recorder = nil
                let _ = self.recordingActive.modify { _ in false }
                let _ = self.recordingStopRequested.modify { _ in false }
            }
        }
    }

    var position: Signal<Camera.Position, NoError> {
        return self.positionPromise.get()
    }

    func togglePosition() {
        let currentPosition = self.positionValue.with { $0 }
        self.setPosition(currentPosition == .front ? .back : .front)
    }

    func setPosition(_ position: Camera.Position) {
        let previousPosition = self.positionValue.swap(position)
        guard previousPosition != position else {
            return
        }

        let switchGeneration = self.useMultiCam ? 0 : self.singleCameraSwitchGeneration.modify { $0 + 1 }

        self.modeChangePromise.set(.position)
        self.positionPromise.set(position)
        self.mediaQueue.async { [weak self] in
            guard let self else {
                return
            }
            if !self.useMultiCam {
                self.recorder?.beginSingleCameraSwitch(
                    generation: switchGeneration,
                    from: previousPosition,
                    to: position
                )
            }
            self.recorder?.beginPositionChange(to: position)
            if !self.useMultiCam {
                self.singleFramesEnabled = false
            }
        }

        self.sessionQueue.async { [weak self] in
            guard let self, self.isConfigured, !self.isInvalidated else {
                return
            }
            if previousPosition == .back, position == .front, let backDevice = self.backDevice {
                self.withLockedDevice(backDevice) { device in
                    if device.isTorchModeSupported(.off) {
                        device.torchMode = .off
                    }
                }
            }
            if self.useMultiCam {
                self.updateActiveDeviceState()
            } else {
                self.switchSingleCamera(to: position, generation: switchGeneration)
            }
            self.sessionQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.modeChangePromise.set(.none)
            }
        }
    }

    func setDualCameraEnabled(_ enabled: Bool) {
    }

    func setCaptureMode(_ mode: CameraCaptureMode) -> Signal<Void, NoError> {
        return .single(Void())
    }

    func setZoomScale(_ zoomScale: CGFloat) {
    }

    func startRecording(captureMode: CameraCaptureMode) -> Signal<CameraRecordingData, CameraRecordingError> {
        return self.startRecording()
    }

    func beginExposureTargetBiasChange() {
    }

    func setExposureTargetBias(_ bias: CGFloat) {
    }

    func endExposureTargetBiasChange() {
    }

    func setCaptureOrientation(_ orientation: CameraVideoOrientation?) {
    }

    func takePhoto() -> Signal<PhotoCaptureResult, NoError> {
        return .complete()
    }

    func startRecording() -> Signal<CameraRecordingData, CameraRecordingError> {
        guard self.configuration.isRoundVideo else {
            return .complete()
        }
        if case let .failed(error) = self.captureInitializationStatus.with({ $0 }) {
            return .fail(error)
        }

        var wasActive = false
        let _ = self.recordingActive.modify { current in
            wasActive = current
            return true
        }
        guard !wasActive else {
            return .complete()
        }
        let _ = self.recordingStopRequested.modify { _ in false }

        let outputUrl = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        let orientation: AVCaptureVideoOrientation
        if cameraRecordsRoundVideoInPreviewOrientation {
            orientation = self.previewView?.captureOrientation ?? .portrait
        } else {
            orientation = .portrait
        }
        let _ = self.recordingDuration.modify { _ in 0.0 }
        self.transitionImagePromise.set(nil)

        return Signal { [weak self] subscriber in
            guard let self else {
                subscriber.putCompletion()
                return EmptyDisposable
            }

            let subscriberActive = Atomic<Bool>(value: true)
            let recordingPrepared = Atomic<Bool>(value: false)
            let beginRecording: (RoundVideoDecorationResources?) -> Void = { [weak self] decorationResources in
                guard let self else {
                    return
                }
                self.mediaQueue.async { [weak self] in
                    guard let self else {
                        return
                    }
                    guard subscriberActive.with({ $0 }), self.recordingActive.with({ $0 }) else {
                        let _ = self.recordingActive.modify { _ in false }
                        let _ = self.recordingStopRequested.modify { _ in false }
                        return
                    }
                    if case let .failed(error) = self.captureInitializationStatus.with({ $0 }) {
                        let _ = self.recordingActive.modify { _ in false }
                        let _ = self.recordingStopRequested.modify { _ in false }
                        if subscriberActive.swap(false) {
                            subscriber.putError(error)
                        }
                        return
                    }

                    let processor: RoundVideoFrameProcessor
                    if let current = self.frameProcessor {
                        processor = current
                    } else if let decorationResources, let current = RoundVideoFrameProcessor(mediaQueue: self.mediaQueue, decorationResources: decorationResources, mode: self.roundVideoMode, cameraMatrix: self.cameraMatrix) {
                        self.frameProcessor = current
                        processor = current
                    } else {
                        guard let current = RoundVideoFrameProcessor(mediaQueue: self.mediaQueue, decorationResources: nil, mode: self.roundVideoMode, cameraMatrix: self.cameraMatrix) else {
                            let _ = self.recordingActive.modify { _ in false }
                            let _ = self.recordingStopRequested.modify { _ in false }
                            if subscriberActive.swap(false) {
                                subscriber.putError(.videoRecorderInitializationError)
                            }
                            return
                        }
                        self.frameProcessor = current
                        processor = current
                    }

                    self.recordingOrientation = orientation
                    self.colorDiagnosticsLoggedPositions.removeAll()
                    let recorder = VideoRecorder(
                        mediaQueue: self.mediaQueue,
                        processor: processor,
                        url: outputUrl,
                        hasAudio: self.configuration.audio,
                        initialPosition: self.positionValue.with { $0 },
                        mode: self.roundVideoMode,
                        usesMultiCam: self.useMultiCam,
                        log: self.log,
                        durationUpdated: { [weak self] duration in
                            guard let self else {
                                return
                            }
                            let _ = self.recordingDuration.modify { _ in duration }
                        },
                        transitionImageUpdated: { [weak self] image in
                            self?.transitionImagePromise.set(image)
                        },
                        runtimeFailure: { error in
                            let wasActive = subscriberActive.swap(false)
                            if wasActive {
                                subscriber.putError(error)
                            }
                        },
                        completion: { [weak self] result in
                            guard let self else {
                                return
                            }
                            self.recorder = nil
                            let _ = self.recordingActive.modify { _ in false }
                            let _ = self.recordingStopRequested.modify { _ in false }
                            switch result {
                            case let .success(url, thumbnail, duration, positionChangeTimestamps):
                                self.recordingCompletionPipe.putNext(.finished(
                                    main: VideoCaptureResult.Result(
                                        path: url.path,
                                        thumbnail: thumbnail ?? UIImage(),
                                        isMirrored: false,
                                        dimensions: CGSize(width: RoundVideoFrameProcessor.outputWidth, height: RoundVideoFrameProcessor.outputHeight)
                                    ),
                                    additional: nil,
                                    duration: duration,
                                    positionChangeTimestamps: positionChangeTimestamps.map { ($0.0 == .front, $0.1) },
                                    captureTimestamp: CACurrentMediaTime()
                                ))
                            case .failed:
                                self.recordingCompletionPipe.putNext(.failed)
                            }
                        }
                    )
                    self.recorder = recorder
                    let _ = recordingPrepared.modify { _ in true }
                    if self.recordingStopRequested.with({ $0 }) {
                        recorder.stop()
                    }
                }
            }

            RoundVideoDecorationProvider.shared.prepare(completion: beginRecording)

            let timer = SwiftSignalKit.Timer(timeout: 0.09, repeat: true, completion: { [weak self] in
                guard let self, subscriberActive.with({ $0 }), recordingPrepared.with({ $0 }) else {
                    return
                }
                subscriber.putNext(CameraRecordingData(
                    duration: self.recordingDuration.with { $0 },
                    filePath: outputUrl.path
                ))
            }, queue: Queue.mainQueue())
            timer.start()

            return ActionDisposable {
                let _ = subscriberActive.modify { _ in false }
                timer.invalidate()
            }
        }
    }

    func stopRecording() -> Signal<VideoCaptureResult, NoError> {
        guard self.recordingActive.with({ $0 }) else {
            return .complete()
        }
        let _ = self.recordingStopRequested.modify { _ in true }
        self.mediaQueue.async { [weak self] in
            self?.recorder?.stop()
        }
        return self.recordingCompletionPipe.signal()
        |> take(1)
    }

    func focus(at point: CGPoint, autoFocus: Bool) {
        self.sessionQueue.async { [weak self] in
            guard let device = self?.activeDevice else {
                return
            }
            self?.withLockedDevice(device) { device in
                let focusMode: AVCaptureDevice.FocusMode = autoFocus ? .continuousAutoFocus : .autoFocus
                let exposureMode: AVCaptureDevice.ExposureMode = autoFocus ? .continuousAutoExposure : .autoExpose
                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(focusMode) {
                    device.focusPointOfInterest = point
                    device.focusMode = focusMode
                }
                if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(exposureMode) {
                    device.exposurePointOfInterest = point
                    device.exposureMode = exposureMode
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
            }
        }
    }

    func setFps(_ fps: Double) {
        self.sessionQueue.async { [weak self] in
            guard let self, !self.isInvalidated else {
                return
            }
            self.session.beginConfiguration()
            if self.useMultiCam {
                if let backDevice = self.backDevice, let backVideoInput = self.backVideoInput {
                    self.configureFrameRate(fps, device: backDevice, input: backVideoInput)
                }
                if let frontDevice = self.frontDevice, let frontVideoInput = self.frontVideoInput {
                    self.configureFrameRate(fps, device: frontDevice, input: frontVideoInput)
                }
            } else if let activeDevice = self.activeDevice, let singleVideoInput = self.singleVideoInput {
                self.configureFrameRate(fps, device: activeDevice, input: singleVideoInput)
            }
            self.session.commitConfiguration()
            self.configureVideoStabilization()
        }
    }

    func setFlashMode(_ flashMode: Camera.FlashMode) {
        self.flashModePromise.set(flashMode)
    }

    func setZoomLevel(_ zoomLevel: CGFloat) {
        self.updateZoom { [weak self] device in
            return Camera.RoundVideoCloseFocus.zoomFactor(forLevelOffset: zoomLevel, neutral: self?.neutralZoomFactor(device: device) ?? 1.0)
        }
    }

    func setZoomDelta(_ zoomDelta: CGFloat) {
        self.updateZoom { device in
            return device.videoZoomFactor * zoomDelta
        }
    }

    func rampZoom(_ zoomLevel: CGFloat, rate: CGFloat) {
        self.sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else {
                return
            }
            self.withLockedDevice(device) { device in
                let zoomFactor = Camera.RoundVideoCloseFocus.zoomFactor(forRampLevel: zoomLevel, neutral: self.neutralZoomFactor(device: device))
                device.ramp(toVideoZoomFactor: self.clampedZoom(zoomFactor, device: device), withRate: Float(rate))
            }
        }
    }

    func setTorchActive(_ active: Bool) {
        self.sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else {
                return
            }
            var effectiveActive = false
            self.withLockedDevice(device) { device in
                let mode: AVCaptureDevice.TorchMode = active ? .on : .off
                if device.isTorchModeSupported(mode) {
                    device.torchMode = mode
                    effectiveActive = active
                }
            }
            self.isFlashActivePromise.set(effectiveActive)
        }
    }

    var hasTorch: Signal<Bool, NoError> {
        return self.hasTorchPromise.get()
    }

    var isFlashActive: Signal<Bool, NoError> {
        return self.isFlashActivePromise.get()
    }

    var flashMode: Signal<Camera.FlashMode, NoError> {
        return self.flashModePromise.get()
    }

    func setMainVideoOutput(_ output: CameraVideoOutput?) {
        self.mediaQueue.async { [weak self] in
            self?.mainVideoOutput = output
        }
    }

    func setAdditionalVideoOutput(_ output: CameraVideoOutput?) {
        self.mediaQueue.async { [weak self] in
            self?.additionalVideoOutput = output
        }
    }

    func attachSimplePreviewView(_ view: CameraSimplePreviewView) {
    }

    var detectedCodes: Signal<[CameraCode], NoError> {
        return .never()
    }

    var audioLevel: Signal<Float, NoError> {
        return .never()
    }

    var transitionImage: Signal<UIImage?, NoError> {
        return self.transitionImagePromise.get()
    }

    var modeChange: Signal<Camera.ModeChange, NoError> {
        return self.modeChangePromise.get()
    }

    private var activeDevice: AVCaptureDevice? {
        if self.positionValue.with({ $0 }) == .front {
            return self.frontDevice
        } else {
            return self.backDevice
        }
    }

    private func configureSession() {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        guard !self.isConfigured, !self.isInvalidated else {
            return
        }

        self.session.beginConfiguration()
        self.session.sessionPreset = .inputPriority
        var videoConfigured: Bool
        if self.useMultiCam {
            videoConfigured = self.configureMultiCamVideo()
        } else {
            videoConfigured = self.configureSingleCameraVideo(position: self.positionValue.with { $0 }, addOutput: true)
        }
        let audioConfigured = !self.configuration.audio || self.configureAudio()
        if !audioConfigured {
            // The camera fails as before; the route says which audio device was in it (#288).
            self.log?("audio input not configured: \(CameraAudioRoute.current.description)")
        }
        self.session.commitConfiguration()
        self.configureVideoStabilization()
        if videoConfigured && self.useMultiCam {
            videoConfigured = self.configureSupportedMultiCamCosts()
        }
        self.logCaptureState(reason: "configured")

        self.isConfigured = videoConfigured && audioConfigured
        let initializationStatus: CaptureInitializationStatus
        if !videoConfigured {
            initializationStatus = .failed(.videoRecorderInitializationError)
        } else if !audioConfigured {
            initializationStatus = .failed(.audioInitializationError)
        } else {
            initializationStatus = .ready
        }
        let _ = self.captureInitializationStatus.modify { _ in initializationStatus }
        if !self.isConfigured {
            self.tearDownSession()
            if case let .failed(error) = initializationStatus {
                self.mediaQueue.async { [weak self] in
                    self?.recorder?.failInitialization(error)
                }
            }
        }
        self.updateActiveDeviceState()
        DispatchQueue.main.async { [weak self] in
            self?.previewView?.updateOrientation(force: true)
            self?.secondaryPreviewView?.updateOrientation(force: true)
        }
    }

    private func configureSingleCameraVideo(position: Camera.Position, addOutput: Bool) -> Bool {
        guard let device = self.makeVideoDevice(position: position) else {
            return false
        }
        guard self.configureCaptureFormat(device: device) else {
            return false
        }

        let videoInput: AVCaptureDeviceInput
        do {
            videoInput = try AVCaptureDeviceInput(device: device)
        } catch {
            return false
        }
        guard self.session.canAddInput(videoInput) else {
            return false
        }
        self.session.addInput(videoInput)
        self.configureFrameRate(roundVideoCaptureFrameRate, device: device, input: videoInput)
        if self.closeFocus && position == .back {
            self.withLockedDevice(device) { device in
                self.applyCloseFocusSettings(device: device)
            }
        }

        if addOutput {
            guard let output = self.makeVideoOutput(), self.session.canAddOutput(output) else {
                self.session.removeInput(videoInput)
                return false
            }
            self.session.addOutput(output)
            self.primaryVideoOutput = output
        }

        self.singleVideoInput = videoInput
        if position == .front {
            self.frontDevice = device
        } else {
            self.backDevice = device
            if self.closeFocus {
                self.observePrimaryConstituent(device: device)
            }
        }
        return true
    }

    private func configureMultiCamVideo() -> Bool {
        guard #available(iOS 13.0, *),
              let multiCamSession = self.session as? AVCaptureMultiCamSession,
              let backDevice = self.makeVideoDevice(position: .back),
              let frontDevice = self.makeVideoDevice(position: .front) else {
            return false
        }
        guard self.configureCaptureFormat(device: backDevice), self.configureCaptureFormat(device: frontDevice) else {
            return false
        }

        guard let backInput = try? AVCaptureDeviceInput(device: backDevice),
              let frontInput = try? AVCaptureDeviceInput(device: frontDevice),
              multiCamSession.canAddInput(backInput),
              multiCamSession.canAddInput(frontInput),
              let backOutput = self.makeVideoOutput(),
              let frontOutput = self.makeVideoOutput(),
              multiCamSession.canAddOutput(backOutput),
              multiCamSession.canAddOutput(frontOutput) else {
            return false
        }

        multiCamSession.addInputWithNoConnections(backInput)
        multiCamSession.addInputWithNoConnections(frontInput)
        self.configureFrameRate(roundVideoCaptureFrameRate, device: backDevice, input: backInput)
        self.configureFrameRate(roundVideoCaptureFrameRate, device: frontDevice, input: frontInput)
        if self.closeFocus {
            self.withLockedDevice(backDevice) { device in
                self.applyCloseFocusSettings(device: device)
            }
        }
        multiCamSession.addOutputWithNoConnections(backOutput)
        multiCamSession.addOutputWithNoConnections(frontOutput)

        guard self.connectVideo(
            input: backInput,
            output: backOutput,
            previewView: self.previewView,
            mirrored: false
        ), self.connectVideo(
            input: frontInput,
            output: frontOutput,
            previewView: self.secondaryPreviewView,
            mirrored: true
        ) else {
            return false
        }

        self.backDevice = backDevice
        self.frontDevice = frontDevice
        self.backVideoInput = backInput
        self.frontVideoInput = frontInput
        if self.closeFocus {
            self.observePrimaryConstituent(device: backDevice)
        }
        self.primaryVideoOutput = backOutput
        self.secondaryVideoOutput = frontOutput
        let _ = self.secondaryVideoOutputIdentity.modify { _ in ObjectIdentifier(frontOutput) }
        return true
    }

    @available(iOS 13.0, *)
    private func connectVideo(
        input: AVCaptureDeviceInput,
        output: AVCaptureVideoDataOutput,
        previewView: CameraPreviewView?,
        mirrored: Bool
    ) -> Bool {
        let videoPorts = input.ports.filter { $0.mediaType == .video }
        guard !videoPorts.isEmpty else {
            return false
        }

        let outputConnection = AVCaptureConnection(inputPorts: videoPorts, output: output)
        outputConnection.automaticallyAdjustsVideoMirroring = false
        if outputConnection.isVideoMirroringSupported {
            outputConnection.isVideoMirrored = false
        }
        guard self.session.canAddConnection(outputConnection) else {
            return false
        }
        self.session.addConnection(outputConnection)

        if let previewView, let port = videoPorts.first {
            let previewConnection = AVCaptureConnection(inputPort: port, videoPreviewLayer: previewView.videoPreviewLayer)
            previewConnection.automaticallyAdjustsVideoMirroring = false
            if previewConnection.isVideoMirroringSupported {
                previewConnection.isVideoMirrored = mirrored
            }
            guard self.session.canAddConnection(previewConnection) else {
                return false
            }
            self.session.addConnection(previewConnection)
        }
        return true
    }

    // The log lines name no device: its name can carry the owner's (the route's port types are logged instead, #288).
    private func configureAudio() -> Bool {
        guard let audioDevice = AVCaptureDevice.default(for: .audio) else {
            self.log?("audio input: no audio capture device")
            return false
        }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: audioDevice)
        } catch {
            // The domain and code only: an AVFoundation error's user info can describe the device.
            let nsError = error as NSError
            self.log?("audio input: not opened (\(nsError.domain) \(nsError.code))")
            return false
        }
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: self.mediaQueue)

        if self.useMultiCam, #available(iOS 13.0, *), let multiCamSession = self.session as? AVCaptureMultiCamSession {
            guard multiCamSession.canAddInput(input), multiCamSession.canAddOutput(output) else {
                self.log?("audio input: not added (canAddInput \(multiCamSession.canAddInput(input)), canAddOutput \(multiCamSession.canAddOutput(output)))")
                return false
            }
            multiCamSession.addInputWithNoConnections(input)
            multiCamSession.addOutputWithNoConnections(output)
            let audioPorts = input.ports.filter { $0.mediaType == .audio }
            guard !audioPorts.isEmpty else {
                self.log?("audio input: no audio ports")
                return false
            }
            let connection = AVCaptureConnection(inputPorts: audioPorts, output: output)
            guard multiCamSession.canAddConnection(connection) else {
                self.log?("audio input: not connected (\(audioPorts.count) audio ports)")
                return false
            }
            multiCamSession.addConnection(connection)
        } else {
            guard self.session.canAddInput(input), self.session.canAddOutput(output) else {
                self.log?("audio input: not added (canAddInput \(self.session.canAddInput(input)), canAddOutput \(self.session.canAddOutput(output)))")
                return false
            }
            self.session.addInput(input)
            self.session.addOutput(output)
        }

        self.audioInput = input
        self.audioOutput = output
        let _ = self.audioOutputIdentity.modify { _ in ObjectIdentifier(output) }
        return true
    }

    private func makeVideoOutput() -> AVCaptureVideoDataOutput? {
        let output = AVCaptureVideoDataOutput()
        let formats = output.availableVideoPixelFormatTypes
        let pixelFormat: OSType
        if formats.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
            pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        } else if formats.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
            pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        } else {
            return nil
        }
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: self.mediaQueue)
        return output
    }

    private func makeVideoDevice(position: Camera.Position) -> AVCaptureDevice? {
        if let device = closeFocusRoundVideoCaptureDevice(position: position, closeFocus: self.closeFocus, multiCam: self.useMultiCam, mode: self.roundVideoMode) {
            return device
        }
        return defaultRoundVideoCaptureDevice(position: position)
    }

    private func configureCaptureFormat(device: AVCaptureDevice) -> Bool {
        guard let selectedFormat = roundVideoCaptureFormat(for: device, requiresMultiCam: self.useMultiCam, mode: self.roundVideoMode) else {
            return false
        }
        return self.applyCaptureFormat(selectedFormat, device: device)
    }

    private func applyCaptureFormat(_ format: AVCaptureDevice.Format, device: AVCaptureDevice) -> Bool {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.activeFormat = format
            if device.isLowLightBoostSupported {
                device.automaticallyEnablesLowLightBoostWhenAvailable = true
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            self.applyCloseFocusSettings(device: device)
            return true
        } catch {
            return false
        }
    }

    private func configureSupportedMultiCamCosts() -> Bool {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        guard #available(iOS 13.0, *), let session = self.session as? AVCaptureMultiCamSession,
              var backDevice = self.backDevice, let frontDevice = self.frontDevice,
              var backInput = self.backVideoInput, let frontInput = self.frontVideoInput else {
            return false
        }

        let initialProfile: RoundVideoCaptureProfile = self.roundVideoMode == .vga ? .vga : .high
        for maximumProfile in RoundVideoCaptureProfile.allCases where maximumProfile.rawValue >= initialProfile.rawValue {
            if maximumProfile != initialProfile {
                guard let backFormat = roundVideoCaptureFormat(for: backDevice, requiresMultiCam: true, mode: self.roundVideoMode, maximumProfile: maximumProfile),
                      let frontFormat = roundVideoCaptureFormat(for: frontDevice, requiresMultiCam: true, mode: self.roundVideoMode, maximumProfile: maximumProfile) else {
                    continue
                }
                session.beginConfiguration()
                let backConfigured = self.applyCaptureFormat(backFormat, device: backDevice)
                let frontConfigured = self.applyCaptureFormat(frontFormat, device: frontDevice)
                self.configureFrameRate(roundVideoCaptureFrameRate, device: backDevice, input: backInput)
                self.configureFrameRate(roundVideoCaptureFrameRate, device: frontDevice, input: frontInput)
                session.commitConfiguration()
                guard backConfigured && frontConfigured else {
                    return false
                }
                self.configureVideoStabilization()
            }
            self.logCaptureState(reason: "MultiCam budget")
            if roundVideoCaptureCostsAreSupported(hardwareCost: session.hardwareCost, systemPressureCost: session.systemPressureCost) {
                return true
            }
            if self.closeFocus && maximumProfile == initialProfile && backDevice.isVirtualDevice {
                // The virtual back device streams two sensors. Losing macro is better than losing resolution:
                // try the plain wide at the same profile before stepping down.
                guard self.replaceMultiCamBackDeviceWithDefault(),
                      let replacedDevice = self.backDevice, let replacedInput = self.backVideoInput else {
                    return false
                }
                backDevice = replacedDevice
                backInput = replacedInput
                self.logCaptureState(reason: "MultiCam budget without close focus")
                if roundVideoCaptureCostsAreSupported(hardwareCost: session.hardwareCost, systemPressureCost: session.systemPressureCost) {
                    return true
                }
            }
        }
        return false
    }

    /// Close focus only: swaps the multi-cam session's virtual back device for the camera it opens without the
    /// switch, rebuilding the back input's manual connections to the same output and preview layer.
    @available(iOS 13.0, *)
    private func replaceMultiCamBackDeviceWithDefault() -> Bool {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        guard let session = self.session as? AVCaptureMultiCamSession,
              let oldInput = self.backVideoInput, let backOutput = self.primaryVideoOutput,
              let device = defaultRoundVideoCaptureDevice(position: .back) else {
            return false
        }
        self.observePrimaryConstituent(device: nil)
        session.beginConfiguration()
        // Removing the input also removes its output and preview connections.
        session.removeInput(oldInput)
        self.backVideoInput = nil
        self.backDevice = nil
        guard self.configureCaptureFormat(device: device),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return false
        }
        session.addInputWithNoConnections(input)
        self.configureFrameRate(roundVideoCaptureFrameRate, device: device, input: input)
        let connected = self.connectVideo(input: input, output: backOutput, previewView: self.previewView, mirrored: false)
        session.commitConfiguration()
        guard connected else {
            return false
        }
        self.backDevice = device
        self.backVideoInput = input
        self.configureVideoStabilization()
        return true
    }

    private func configureFrameRate(_ fps: Double, device: AVCaptureDevice, input: AVCaptureDeviceInput) {
        guard fps.isFinite, fps > 0.0 else {
            return
        }
        guard let range = device.activeFormat.videoSupportedFrameRateRanges.first(where: { $0.minFrameRate <= fps && $0.maxFrameRate >= fps }) else {
            return
        }
        let effectiveFps = min(range.maxFrameRate, max(range.minFrameRate, fps))
        let duration = CMTime(seconds: 1.0 / effectiveFps, preferredTimescale: 60_000)
        self.withLockedDevice(device) { device in
            if #available(iOS 18.0, *), device.activeFormat.isAutoVideoFrameRateSupported, device.isAutoVideoFrameRateEnabled {
                device.isAutoVideoFrameRateEnabled = false
            }
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
        }
        input.videoMinFrameDurationOverride = duration
    }

    private func configureVideoStabilization() {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        self.stabilizationObservers.removeAll()
        for (output, device) in [
            (self.primaryVideoOutput, self.useMultiCam ? self.backDevice : self.activeDevice),
            (self.secondaryVideoOutput, self.frontDevice)
        ] {
            guard let connection = output?.connection(with: .video), let device else {
                continue
            }
            let supportsStandard = connection.isVideoStabilizationSupported && device.activeFormat.isVideoStabilizationModeSupported(.standard)
            connection.preferredVideoStabilizationMode = supportsStandard ? .standard : .off
            self.stabilizationObservers.append(connection.observe(\.activeVideoStabilizationMode, options: [.new]) { [weak self, weak connection] _, _ in
                self?.sessionQueue.async { [weak self, weak connection] in
                    guard let self, let connection,
                          connection === self.primaryVideoOutput?.connection(with: .video) || connection === self.secondaryVideoOutput?.connection(with: .video) else {
                        return
                    }
                    self.logCaptureState(reason: "stabilization changed")
                }
            })
        }
        self.configureTabletCaptureDiagnostics()
    }

    /// iPad only (audit A-4, A-1): watches each capture device's system pressure, which is what stops a camera that
    /// shares the screen in Stage Manager, and logs once how the front camera's video-data connection rotates its
    /// buffers (Spring 2024+ iPads default to 180°). Both only log (`CameraTabletPolicy`); nothing about the capture
    /// changes.
    private func configureTabletCaptureDiagnostics() {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        self.systemPressureObservers.removeAll()
        guard UIDevice.current.userInterfaceIdiom == .pad, let log = self.log else {
            return
        }
        let levels = self.systemPressureLevels
        for (output, device) in [
            (self.primaryVideoOutput, self.useMultiCam ? self.backDevice : self.activeDevice),
            (self.secondaryVideoOutput, self.frontDevice)
        ] {
            guard let device else {
                continue
            }
            let position = device.position == .front ? "front" : "back"
            let deviceId = ObjectIdentifier(device)
            self.systemPressureObservers.append(device.observe(\.systemPressureState, options: [.initial, .new]) { device, _ in
                let state = device.systemPressureState
                let level = CameraTabletPolicy.systemPressureLevelName(state.level)
                let previous = levels.with { $0[deviceId] }
                if let message = CameraTabletPolicy.systemPressureMessage(isTablet: true, position: position, level: level, previousLevel: previous, factors: CameraTabletPolicy.systemPressureFactorNames(state.factors)) {
                    let _ = levels.modify { current in
                        var current = current
                        current[deviceId] = level
                        return current
                    }
                    log(message)
                }
            })
            if device.position == .front, let connection = output?.connection(with: .video) {
                var connectionAngle = 0.0
                var captureAngle: Double?
                if #available(iOS 17.0, *) {
                    connectionAngle = Double(connection.videoRotationAngle)
                    let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
                    captureAngle = Double(coordinator.videoRotationAngleForHorizonLevelCapture)
                }
                if let message = CameraTabletPolicy.rotationDiagnosticsMessage(isTablet: true, position: position, connectionAngle: connectionAngle, coordinatorCaptureAngle: captureAngle, coordinatorPreviewAngle: nil) {
                    log(message)
                }
            }
        }
    }

    private func logCaptureState(reason: String) {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        for (output, device, preview) in [
            (self.primaryVideoOutput, self.useMultiCam ? self.backDevice : self.activeDevice, self.previewView),
            (self.secondaryVideoOutput, self.frontDevice, self.secondaryPreviewView)
        ] {
            guard let connection = output?.connection(with: .video), let device else {
                continue
            }
            let format = device.activeFormat
            let previewMode = preview?.videoPreviewLayer.connection?.activeVideoStabilizationMode.rawValue ?? -1
            let message = "\(reason): mode=\(self.roundVideoMode.rawValue), position=\(device.position.rawValue), format=\(format), frameDuration=\(device.activeVideoMinFrameDuration.seconds), standardSupported=\(format.isVideoStabilizationModeSupported(.standard)), requested=\(connection.preferredVideoStabilizationMode.rawValue), active=\(connection.activeVideoStabilizationMode.rawValue), previewActive=\(previewMode), zoom=\(device.videoZoomFactor), upscaleThreshold=\(format.videoZoomFactorUpscaleThreshold), \(self.closeFocusDiagnostics(device: device))"
            os_log("%{public}@", log: cameraCaptureLog, type: .info, message)
            self.log?(message)
        }
        if #available(iOS 13.0, *), let session = self.session as? AVCaptureMultiCamSession {
            let message = "\(reason): hardwareCost=\(session.hardwareCost), systemPressureCost=\(session.systemPressureCost)"
            os_log("%{public}@", log: cameraCaptureLog, type: .info, message)
            self.log?(message)
        }
    }

    /// What the camera really delivers and how the processor decodes it, once per camera position per recording,
    /// for Debug Settings ▸ "Circle Colour Decode" A/B checks (the buffers' matrix tag cannot be seen otherwise).
    private func logColorDiagnosticsIfNeeded(_ sampleBuffer: CMSampleBuffer, position: Camera.Position) {
        dispatchPrecondition(condition: .onQueue(self.mediaQueue))
        guard self.log != nil, !self.colorDiagnosticsLoggedPositions.contains(position),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        self.colorDiagnosticsLoggedPositions.insert(position)
        let bufferDescription = roundVideoCameraBufferColorDescription(
            pixelBuffer: pixelBuffer,
            formatDescription: CMSampleBufferGetFormatDescription(sampleBuffer),
            setting: self.cameraMatrix
        )
        self.sessionQueue.async { [weak self] in
            guard let self else {
                return
            }
            let device = position == .front ? self.frontDevice : self.backDevice
            let activeFormat = device.flatMap { device -> String in
                let subtype = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
                let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
                return "\(roundVideoFourCharCode(subtype)) \(dimensions.width)x\(dimensions.height)"
            } ?? "unknown"
            let message = "colour: mode=\(self.roundVideoMode.rawValue), position=\(position.rawValue), activeFormat=\(activeFormat), \(bufferDescription)"
            os_log("%{public}@", log: cameraCaptureLog, type: .info, message)
            self.log?(message)
        }
    }

    private func switchSingleCamera(to position: Camera.Position, generation: Int) {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        self.session.beginConfiguration()
        if let singleVideoInput = self.singleVideoInput {
            self.session.removeInput(singleVideoInput)
        }
        self.singleVideoInput = nil
        let configured = self.configureSingleCameraVideo(position: position, addOutput: false)
        self.session.commitConfiguration()
        self.configureVideoStabilization()
        self.logCaptureState(reason: "camera switched")

        if !configured {
            let error = CameraRecordingError.videoRecorderInitializationError
            let _ = self.captureInitializationStatus.modify { _ in .failed(error) }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.tearDownSession()
            self.mediaQueue.async { [weak self] in
                self?.recorder?.noteSingleCameraSwitchCommitted(generation: generation)
                self?.singleFramesEnabled = false
                self?.recorder?.failInitialization(error)
            }
            self.updateActiveDeviceState()
            return
        }

        self.mediaQueue.async { [weak self] in
            self?.recorder?.noteSingleCameraSwitchCommitted(generation: generation)
            self?.singleMediaPosition = position
            self?.singleFramesEnabled = true
        }
        self.updateActiveDeviceState()
        // The new input gives the preview a new connection, which starts in portrait (not the body's orientation on
        // iPhone Duo's inner screen).
        DispatchQueue.main.async { [weak self] in
            self?.previewView?.updateOrientation(force: true)
        }
    }

    private func updateActiveDeviceState() {
        guard let device = self.activeDevice else {
            self.hasTorchPromise.set(false)
            self.isFlashActivePromise.set(false)
            return
        }
        self.hasTorchPromise.set(device.hasTorch && device.isTorchAvailable)
        self.isFlashActivePromise.set(device.torchMode == .on)
    }

    private func updateZoom(_ value: @escaping (AVCaptureDevice) -> CGFloat) {
        self.sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else {
                return
            }
            self.withLockedDevice(device) { device in
                device.videoZoomFactor = self.clampedZoom(value(device), device: device)
            }
        }
    }

    private func clampedZoom(_ value: CGFloat, device: AVCaptureDevice) -> CGFloat {
        return Camera.RoundVideoCloseFocus.clampedZoomFactor(
            value,
            neutral: self.neutralZoomFactor(device: device),
            minAvailable: device.minAvailableVideoZoomFactor,
            maxAvailable: device.maxAvailableVideoZoomFactor
        )
    }

    /// The zoom factor that frames like the plain wide-angle camera at 1x: the wide's switch-over factor on the
    /// close-focus virtual back device, 1.0 everywhere else (and always with the switch off).
    private func neutralZoomFactor(device: AVCaptureDevice) -> CGFloat {
        guard self.closeFocus, device.position == .back else {
            return 1.0
        }
        return Camera.RoundVideoCloseFocus.neutralZoomFactor(for: device)
    }

    /// Close focus only: framing and focus for the back camera. Changing `activeFormat` resets the focus point
    /// of interest (and may reset zoom), so this runs after every format change and after the input is added.
    /// The caller holds the device's configuration lock.
    private func applyCloseFocusSettings(device: AVCaptureDevice) {
        guard self.closeFocus, device.position == .back else {
            return
        }
        // primaryConstituentDeviceSwitchingBehavior stays at its default (.auto): that is what lets the device
        // fall back to the ultra-wide for close subjects.
        device.videoZoomFactor = self.clampedZoom(self.neutralZoomFactor(device: device), device: device)
        // Quality tweaks, not the macro fix: smooth continuous focus on the centre. The range restriction stays
        // .none (.near only narrows the scan; it cannot focus closer than the lens can).
        if device.isFocusModeSupported(.continuousAutoFocus) {
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
            }
            if device.isSmoothAutoFocusSupported {
                device.isSmoothAutoFocusEnabled = true
            }
            // Last: setting the mode applies the point of interest.
            device.focusMode = .continuousAutoFocus
        }
    }

    /// Close focus only: logs each switch between the virtual device's constituent cameras (wide to ultra-wide
    /// for a close subject and back), so a macro switch shows up in the device log. (`activePrimaryConstituent`
    /// is the Swift name of the Objective-C `activePrimaryConstituentDevice`, which is the KVO key.)
    private func observePrimaryConstituent(device: AVCaptureDevice?) {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        self.primaryConstituentObserver = nil
        guard self.closeFocus, let device, device.isVirtualDevice else {
            return
        }
        if #available(iOS 15.0, *) {
            self.primaryConstituentObserver = device.observe(\.activePrimaryConstituent, options: [.new]) { [weak self] device, _ in
                self?.sessionQueue.async { [weak self, weak device] in
                    guard let self, let device, device === self.backDevice else {
                        return
                    }
                    self.logCaptureState(reason: "primary constituent changed")
                }
            }
        }
    }

    private func closeFocusDiagnostics(device: AVCaptureDevice) -> String {
        var result = "deviceType=\(device.deviceType.rawValue)"
        if #available(iOS 15.0, *) {
            result += ", minimumFocusDistance=\(device.minimumFocusDistance)"
        }
        guard self.closeFocus, device.position == .back else {
            return result
        }
        result += ", closeFocus=1, neutralZoom=\(self.neutralZoomFactor(device: device)), focusMode=\(device.focusMode.rawValue), smoothAutoFocus=\(device.isSmoothAutoFocusEnabled)"
        if #available(iOS 15.0, *), device.isVirtualDevice {
            result += ", switching=\(device.activePrimaryConstituentDeviceSwitchingBehavior.rawValue), activePrimaryConstituent=\(device.activePrimaryConstituent?.deviceType.rawValue ?? "none")"
        }
        return result
    }

    private func withLockedDevice(_ device: AVCaptureDevice, _ update: (AVCaptureDevice) -> Void) {
        do {
            try device.lockForConfiguration()
            update(device)
            device.unlockForConfiguration()
        } catch {
        }
    }

    private func tearDownSession() {
        dispatchPrecondition(condition: .onQueue(self.sessionQueue))
        self.stabilizationObservers.removeAll()
        self.systemPressureObservers.removeAll()
        self.primaryConstituentObserver = nil
        self.primaryVideoOutput?.setSampleBufferDelegate(nil, queue: nil)
        self.secondaryVideoOutput?.setSampleBufferDelegate(nil, queue: nil)
        self.audioOutput?.setSampleBufferDelegate(nil, queue: nil)

        self.session.beginConfiguration()
        for output in self.session.outputs {
            self.session.removeOutput(output)
        }
        for input in self.session.inputs {
            self.session.removeInput(input)
        }
        self.session.commitConfiguration()

        self.primaryVideoOutput = nil
        self.secondaryVideoOutput = nil
        self.audioOutput = nil
        let _ = self.secondaryVideoOutputIdentity.modify { _ in nil }
        let _ = self.audioOutputIdentity.modify { _ in nil }
        self.singleVideoInput = nil
        self.backVideoInput = nil
        self.frontVideoInput = nil
        self.audioInput = nil
        self.backDevice = nil
        self.frontDevice = nil
        self.isConfigured = false
    }

    @objc private func sessionDidStartRunning(_ notification: Notification) {
        self.sessionQueue.async { [weak self] in
            self?.logCaptureState(reason: "started")
        }
    }

    @objc private func sessionRuntimeError(_ notification: Notification) {
        guard let errorValue = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError,
              AVError(_nsError: errorValue).code == .mediaServicesWereReset else {
            return
        }
        self.sessionQueue.async { [weak self] in
            guard let self, !self.isInvalidated else {
                return
            }
            let shouldRestart = self.wantsRunning
            let _ = self.captureInitializationStatus.modify { _ in .pending }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.tearDownSession()
            if shouldRestart {
                self.configureSession()
                if self.isConfigured {
                    self.session.startRunning()
                }
            }
        }
    }

    @objc private func sessionInterruptionEnded(_ notification: Notification) {
        self.sessionQueue.async { [weak self] in
            guard let self, self.wantsRunning, self.isConfigured, !self.isInvalidated, !self.session.isRunning else {
                return
            }
            self.session.startRunning()
        }
    }
}

extension CameraNeo: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        dispatchPrecondition(condition: .onQueue(self.mediaQueue))
        let position: Camera.Position
        if self.useMultiCam {
            position = self.secondaryVideoOutputIdentity.with({ $0 }) == ObjectIdentifier(output) ? .front : .back
        } else {
            position = self.singleMediaPosition
        }
        self.recorder?.noteDroppedVideoSampleBuffer(sampleBuffer, position: position)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        dispatchPrecondition(condition: .onQueue(self.mediaQueue))

        let outputIdentity = ObjectIdentifier(output)
        if self.audioOutputIdentity.with({ $0 }) == outputIdentity {
            self.recorder?.appendAudioSampleBuffer(sampleBuffer)
            return
        }

        let position: Camera.Position
        if self.useMultiCam {
            if self.secondaryVideoOutputIdentity.with({ $0 }) == outputIdentity {
                position = .front
            } else {
                position = .back
            }
        } else {
            position = self.singleMediaPosition
        }

        if !self.useMultiCam, !self.singleFramesEnabled {
            return
        }

        if let recorder = self.recorder {
            self.logColorDiagnosticsIfNeeded(sampleBuffer, position: position)
            recorder.appendVideoSampleBuffer(
                sampleBuffer,
                position: position,
                orientation: self.recordingOrientation
            )
        }

        if self.useMultiCam {
            if position == .front {
                self.additionalVideoOutput?.push(sampleBuffer, mirror: true)
            } else {
                self.mainVideoOutput?.push(sampleBuffer, mirror: false)
            }
        } else {
            self.mainVideoOutput?.push(sampleBuffer, mirror: position == .front)
        }
    }

}
