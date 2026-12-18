import Foundation
import UIKit
import SwiftSignalKit
import ChatPresentationInterfaceState

/// A label is constant while waiting for a message. For timed restrictions the boost button
/// truncates the time left, while the placeholder subtracts the current whole second.
public struct SlowmodeCountdownStep {
    public enum Style {
        case boost
        case placeholder
    }

    public let seconds: Int32
    public let rotates: Bool
    public let nextDelay: Double?

    public init(state: ChatSlowmodeState, now: Double, style: Style) {
        switch state.variant {
        case .pendingMessages:
            self.seconds = max(0, state.timeout)
            self.rotates = false
            self.nextDelay = nil
        case let .timestamp(deadline):
            let remaining = now.isFinite ? max(0.0, Double(deadline) - now) : 0.0
            let whole = min(Double(Int32.max), remaining.rounded(style == .boost ? .down : .up))
            self.seconds = Int32(exactly: whole) ?? 0
            self.rotates = style == .placeholder && whole > 0 && whole <= 30
            if whole == 0 {
                self.nextDelay = nil
            } else {
                let boundary = style == .boost ? whole : whole - 1
                self.nextDelay = min(1.001, remaining - boundary + 0.001)
            }
        }
    }
}

/// A single precise wake at the next digit change. The owner refreshes its label and
/// supplies the current state again on each wake or when wall-clock time changes.
public final class SlowmodeCountdown {
    private let style: SlowmodeCountdownStep.Style
    private var timer: SwiftSignalKit.Timer?
    private var nextBoundary: Double?
    private var observers: [NSObjectProtocol] = []
    public var onRefresh: (() -> Void)?

    public init(style: SlowmodeCountdownStep.Style) {
        self.style = style
    }

    deinit {
        self.cancel()
    }

    public var isScheduled: Bool {
        return self.timer != nil
    }

    public func cancel() {
        self.timer?.invalidate()
        self.timer = nil
        self.nextBoundary = nil
        for observer in self.observers {
            NotificationCenter.default.removeObserver(observer)
        }
        self.observers.removeAll()
    }

    public func update(state: ChatSlowmodeState, isVisible: Bool, now: Double = Date().timeIntervalSince1970) -> SlowmodeCountdownStep {
        let step = SlowmodeCountdownStep(state: state, now: now, style: self.style)
        guard isVisible, let delay = step.nextDelay else {
            self.cancel()
            return step
        }
        let boundary = now + delay
        if let nextBoundary = self.nextBoundary, abs(boundary - nextBoundary) < 0.0001 {
            return step
        }
        if self.observers.isEmpty {
            for name in [UIApplication.willEnterForegroundNotification, UIApplication.significantTimeChangeNotification] {
                self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: { [weak self] _ in
                    self?.nextBoundary = nil
                    self?.onRefresh?()
                }))
            }
        }
        self.timer?.invalidate()
        self.nextBoundary = boundary
        let timer = SwiftSignalKit.Timer(timeout: delay, repeat: false, completion: { [weak self] fired in
            guard let self, self.timer === fired else {
                return
            }
            self.nextBoundary = nil
            self.timer = nil
            self.onRefresh?()
        }, queue: .mainQueue(), leeway: .precise)
        self.timer = timer
        timer.start()
        return step
    }
}
