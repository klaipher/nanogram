import Foundation

/// Holds a `UniversalSoftwareVideoSource`'s decoding thread back until the first bytes of its file are on disk.
///
/// Sources that do not fetch the header themselves (chat video first frames, gallery scrub previews) used to start the
/// thread at once, and the thread's first read then waited on a semaphore for bytes that nothing might ever fetch: a
/// video that is not downloaded, a gallery item next to the one playing. Until the owner went, that parked a thread
/// with its run loop and the FFmpeg I/O and format contexts. Frame requests made before the gate opens are kept and
/// run, in order, right after the thread starts. `start` and `perform` run under the gate's lock, so a request made
/// while the gate opens cannot overtake the kept ones; both only hand work to the thread and do not block.
final class UniversalSoftwareVideoSourceStartGate<Request>: @unchecked Sendable {
    /// FFmpeg's first header read: the source's AVIO buffer, or the whole file when it is smaller.
    static func firstRange(size: Int64) -> Range<Int64>? {
        guard size > 0 else {
            return nil
        }
        return 0 ..< min(size, Int64(UniversalSoftwareVideoSourceStartGate.firstReadLength))
    }

    static var firstReadLength: Int {
        return 64 * 1024
    }

    private enum State {
        case waiting([Request])
        case open
        case closed
    }

    private let lock = NSLock()
    private var state: State = .waiting([])

    var hasStarted: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        if case .open = self.state {
            return true
        }
        return false
    }

    /// Runs `perform` at once when the thread runs and returns true; keeps the request until `open` otherwise, or
    /// drops it after `close`, and returns false.
    @discardableResult
    func submit(_ request: Request, perform: (Request) -> Void) -> Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        switch self.state {
        case var .waiting(pending):
            pending.append(request)
            self.state = .waiting(pending)
            return false
        case .open:
            perform(request)
            return true
        case .closed:
            return false
        }
    }

    /// Starts the thread once, then runs the kept requests in order. Does nothing after `close`.
    func open(start: () -> Void, perform: (Request) -> Void) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        guard case let .waiting(pending) = self.state else {
            return
        }
        self.state = .open
        start()
        for request in pending {
            perform(request)
        }
    }

    /// The owner is gone. `wasStarted` says whether the thread runs and has to be stopped; `dropped` are the requests
    /// that never reached it.
    func close() -> (wasStarted: Bool, dropped: [Request]) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        let previous = self.state
        self.state = .closed
        switch previous {
        case let .waiting(pending):
            return (false, pending)
        case .open:
            return (true, [])
        case .closed:
            return (false, [])
        }
    }
}
