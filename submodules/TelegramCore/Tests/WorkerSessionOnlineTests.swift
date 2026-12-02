import Foundation
import XCTest
import SwiftSignalKit
import MtProtoKit
@testable import TelegramCore

/// What each session was told by `setOnline`, in order. Written on the network's queue, read by the test.
private final class OnlineLog {
    private let lock = NSLock()
    private var values: [Bool] = []

    func append(_ value: Bool) {
        self.lock.lock()
        self.values.append(value)
        self.lock.unlock()
    }

    var all: [Bool] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.values
    }
}

private final class OnlineRecordingRequestService: NetworkEngineRequestService {
    func add(_ request: NetworkEngineRequest) -> Disposable {
        return EmptyDisposable
    }
}

private final class OnlineRecordingSession: NetworkEngineSession {
    let datacenterId: Int
    let role: NetworkEngineSessionRole
    let online = OnlineLog()
    let requestService: NetworkEngineRequestService = OnlineRecordingRequestService()

    init(datacenterId: Int, role: NetworkEngineSessionRole) {
        self.datacenterId = datacenterId
        self.role = role
    }

    func setPaused(_ paused: Bool) {
    }

    func setOnline(_ online: Bool) {
        self.online.append(online)
    }

    func awaitLaunchLead() {
    }

    func addUpdateSink(_ sink: NetworkEngineUpdateSink) {
    }

    func stop() {
    }

    func movePendingRequests(to service: NetworkEngineRequestService, deadline: Double, completion: @escaping () -> Void) {
        completion()
    }
}

private final class OnlineRecordingEngine: NetworkEngine {
    let kind: NetworkEngineKind = .rust
    private let lock = NSLock()
    private var made: [OnlineRecordingSession] = []

    func makeSession(datacenterId: Int, role: NetworkEngineSessionRole, usageCalculationInfo: MTNetworkUsageCalculationInfo?, delegate: NetworkEngineSessionDelegate?) -> NetworkEngineSession {
        let session = OnlineRecordingSession(datacenterId: datacenterId, role: role)
        self.lock.lock()
        self.made.append(session)
        self.lock.unlock()
        return session
    }

    var sessions: [OnlineRecordingSession] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.made
    }

    var mainSession: OnlineRecordingSession? {
        return self.sessions.first(where: { $0.role == .main })
    }

    var workerSessions: [OnlineRecordingSession] {
        return self.sessions.filter { $0.role != .main }
    }
}

/// `Network.isUserOnline` (the app in front, primary account) reaches the main session only. The Rust engine turns
/// an online session's keepalive to round-trip pace (a ping about every 2 s while idle, a 7 s read timeout); a
/// download or upload session already gets that pace on its own whenever it has queries or resends outstanding (its
/// `was_busy`, protocol-coverage L02), so being online changed only its idle time: every idle transfer connection
/// pinged every ~2 s until its 60 s idle close, keeping the radio up. tdlib keeps its non-primary sessions offline
/// while they have nothing in flight (`Session::connection_online_update`). MtProtoKit ignores the flag.
final class WorkerSessionOnlineTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // `Network` logs the pauses it makes; `Logger.shared` asserts without a logger.
        Logger.setSharedLogger(StateSyncFixture.logger)
    }

    private func makeNetwork(engine: OnlineRecordingEngine) -> Network {
        return Network.makeForTesting(engine: engine, basePath: NSTemporaryDirectory() + "/worker-online-\(UUID().uuidString)", encryptionProvider: UnusedEncryptionProvider())
    }

    /// Spins the run loop until `condition` holds, for `timeout` seconds at most.
    private func waitUntil(timeout: Double = 5.0, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        return true
    }

    /// Sets the user's presence and waits until the main session has it. Every session subscribes to the same
    /// promise and delivers on the network's serial queue, so once the main session has this value, every worker
    /// delivery queued by an EARLIER `set` has run.
    private func setUserOnline(_ online: Bool, network: Network, main: OnlineRecordingSession, file: StaticString = #filePath, line: UInt = #line) {
        let before = main.online.all.count
        network.isUserOnline.set(.single(online))
        XCTAssertTrue(self.waitUntil {
            let values = main.online.all
            return values.count > before && values.last == online
        }, "the main session never heard online=\(online)", file: file, line: line)
    }

    private func worker(_ signal: Signal<Download, NoError>, file: StaticString = #filePath, line: UInt = #line) -> Download? {
        var result: Download?
        let _ = signal.start(next: { download in
            result = download
        })
        XCTAssertNotNil(result, "the worker signal hands its Download over synchronously", file: file, line: line)
        return result
    }

    func testTheMainSessionFollowsTheUser() {
        let engine = OnlineRecordingEngine()
        let network = self.makeNetwork(engine: engine)
        guard let main = engine.mainSession else {
            return XCTFail("no main session")
        }

        self.setUserOnline(true, network: network, main: main)
        self.setUserOnline(false, network: network, main: main)
        self.setUserOnline(true, network: network, main: main)

        XCTAssertEqual(main.online.all.last, true)
        XCTAssertTrue(main.online.all.contains(false))
        withExtendedLifetime(network) {
        }
    }

    func testTransferSessionsAreNeverToldTheUserIsOnline() {
        let engine = OnlineRecordingEngine()
        let network = self.makeNetwork(engine: engine)
        guard let main = engine.mainSession else {
            return XCTFail("no main session")
        }

        // Made while the user is online: a worker subscribing now gets the current value at once.
        self.setUserOnline(true, network: network, main: main)
        let downloads: [Download] = [
            self.worker(network.download(datacenterId: 2, isMedia: true, tag: nil)),
            self.worker(network.download(datacenterId: 4, isMedia: false, tag: nil)),
            self.worker(network.download(datacenterId: 4, isMedia: true, isCdn: true, tag: nil)),
            self.worker(network.upload(tag: nil)),
            self.worker(network.background())
        ].compactMap { $0 }
        XCTAssertEqual(downloads.count, 5)
        XCTAssertEqual(engine.workerSessions.count, 5)

        // Flushes the workers' first delivery, then two more changes each way.
        self.setUserOnline(false, network: network, main: main)
        self.setUserOnline(true, network: network, main: main)
        self.setUserOnline(false, network: network, main: main)
        self.setUserOnline(true, network: network, main: main)
        // The last `true` reached the workers' queue before this `false` reached the main session.
        self.setUserOnline(false, network: network, main: main)

        for session in engine.workerSessions {
            XCTAssertFalse(session.online.all.contains(true), "\(session.role) was told the user is online: \(session.online.all)")
        }
        XCTAssertEqual(main.online.all.filter { $0 }.count, 3, "the main session still follows every change")

        withExtendedLifetime((network, downloads)) {
        }
    }
}
