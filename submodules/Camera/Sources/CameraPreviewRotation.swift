import AVFoundation
import QuartzCore

/// One request per preview connection. The preview owns the request, so replacing
/// it or detaching the preview also retires its iOS 26 observation.
public final class CameraPreviewRotation {
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?

    public init() {}

    /// Called on the session queue. Keep all connection access there, including
    /// the updates delivered by the layer-aware coordinator on the main queue.
    public func apply(
        to layer: AVCaptureVideoPreviewLayer,
        orientation: AVCaptureVideoOrientation,
        queue: DispatchQueue?,
        isStopped: @escaping () -> Bool,
        didApply: @escaping () -> Void
    ) {
        guard !isStopped(), let connection = layer.connection,
              let input = connection.inputPorts.first(where: { $0.mediaType == .video })?.input as? AVCaptureDeviceInput else { return }
        let device = input.device
        if #available(iOS 27.0, *) {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
            let angle = coordinator.videoRotationAngleRelative(toDeviceOrientation: orientation)
            if Self.set(angle, on: connection) { didApply() }
        } else {
            // No static body-orientation conversion on iOS 26. Let AVFoundation
            // account for the actual sensor mount and the preview's window.
            DispatchQueue.main.async { [weak self, weak layer, weak connection] in
                guard let self, let layer, let connection, !isStopped() else { return }
                let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
                self.coordinator = coordinator
                self.observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self, weak layer, weak connection] coordinator, _ in
                    guard let layer, layer.superlayer != nil, !isStopped() else { return }
                    let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                    let change = { [weak self, weak layer, weak connection] in
                        guard self != nil, !isStopped(), let connection, layer?.connection === connection else { return }
                        if Self.set(angle, on: connection) { didApply() }
                    }
                    if let queue {
                        queue.async(execute: change)
                    } else {
                        change()
                    }
                }
            }
        }
    }

    private static func set(_ angle: CGFloat, on connection: AVCaptureConnection) -> Bool {
        guard connection.isVideoRotationAngleSupported(angle) else { return false }
        if connection.videoRotationAngle != angle {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            connection.videoRotationAngle = angle
            CATransaction.commit()
        }
        return true
    }
}
