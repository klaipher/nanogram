import Foundation
import SwiftSignalKit
import UIKit

public enum ScreenCaptureEvent {
    case still
    case video
}

struct RecordingState {
    private var active: Bool?

    mutating func update(_ state: UISceneCaptureState) -> Bool? {
        let value: Bool
        switch state {
        case .active:
            value = true
        case .inactive:
            value = false
        case .unspecified:
            return nil
        @unknown default:
            return nil
        }
        guard value != self.active else { return nil }
        self.active = value
        return value
    }
}

@MainActor
final class RecordingObservation {
    private weak var controller: UIViewController?
    private var registration: (any UITraitChangeRegistration)?
    private var state = RecordingState()

    init(controller: UIViewController, changed: @escaping (Bool) -> Void) {
        self.controller = controller
        self.registration = controller.registerForTraitChanges([UITraitSceneCaptureState.self]) { [weak self] (controller: UIViewController, _: UITraitCollection) in
            guard let self, self.registration != nil else { return }
            if let active = self.state.update(controller.traitCollection.sceneCaptureState) {
                changed(active)
            }
        }
        if let active = self.state.update(controller.traitCollection.sceneCaptureState) {
            changed(active)
        }
    }

    func invalidate() {
        if let registration = self.registration {
            self.registration = nil
            self.controller?.unregisterForTraitChanges(registration)
        }
    }

    isolated deinit {
        self.invalidate()
    }
}

// Deduplicate notifications per observer so a gallery and its chat do not suppress each other.
@MainActor
private final class ScreenshotNotificationObserver {
    private var observer: NotificationCenter.ObservationToken?
    private var lastTimestamp: CFAbsoluteTime?

    init(_ f: @escaping () -> Void) {
        self.observer = NotificationCenter.default.addObserver(for: UIApplication.UserDidTakeScreenshotMessage.self) { [weak self] _ in
            guard let self, self.observer != nil else { return }
            let timestamp = CFAbsoluteTimeGetCurrent()
            if let lastTimestamp = self.lastTimestamp, timestamp - lastTimestamp < 0.5 {
                return
            }
            self.lastTimestamp = timestamp
            f()
        }
    }

    func clear() {
        self.observer = nil
    }
}

@MainActor
public func screenCaptureEvents(in controller: UIViewController) -> Signal<ScreenCaptureEvent, NoError> {
    return Signal { [weak controller] subscriber in
        guard let controller else {
            subscriber.putCompletion()
            return EmptyDisposable
        }
        let observer = ScreenshotNotificationObserver {
            subscriber.putNext(.still)
        }
        let recording = RecordingObservation(controller: controller) { active in
            if active {
                subscriber.putNext(.video)
            }
        }
        return ActionDisposable {
            DispatchQueue.main.async {
                observer.clear()
                recording.invalidate()
            }
        }
    }
    |> runOn(Queue.mainQueue())
}

@MainActor
public final class ScreenCaptureDetectionManager {
    private var observer: ScreenshotNotificationObserver?
    private var recording: RecordingObservation?
    private var screenRecordingCheckTimer: SwiftSignalKit.Timer?

    public private(set) var isRecordingActive = false

    public init(controller: UIViewController, check: @escaping () -> Bool) {
        self.observer = ScreenshotNotificationObserver {
            let _ = check()
        }
        self.recording = RecordingObservation(controller: controller) { [weak self] active in
            guard let self else { return }
            self.isRecordingActive = active
            self.screenRecordingCheckTimer?.invalidate()
            self.screenRecordingCheckTimer = nil
            if active {
                let timer = SwiftSignalKit.Timer(timeout: 0.5, repeat: true, completion: { [weak self] in
                    guard let self, self.isRecordingActive else { return }
                    if check() {
                        self.screenRecordingCheckTimer?.invalidate()
                        self.screenRecordingCheckTimer = nil
                    }
                }, queue: Queue.mainQueue())
                self.screenRecordingCheckTimer = timer
                timer.start()
            }
        }
    }

    isolated deinit {
        self.screenRecordingCheckTimer?.invalidate()
    }
}
