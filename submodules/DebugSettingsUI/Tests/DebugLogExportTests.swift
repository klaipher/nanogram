import XCTest
import SwiftSignalKit
@testable import DebugSettingsUI

/// "Send Report" is the one export from Debug Settings, Settings and the chat message menu, and it lets the user pick the
/// destination. These pin the names it shows and writes, the progress it reports, and that no export is tied to a fixed
/// chat or bot.
final class DebugLogExportTests: XCTestCase {
    private let version = "13.1.2"
    private let build = "202611031553"

    private func spec(date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> DebugLogExportSpec {
        return debugLogExportSpec(appVersion: self.version, buildNumber: self.build, model: "iPhone15,2", osVersion: "iOS 26.1", date: date, timeZone: TimeZone(identifier: "UTC") ?? TimeZone.current)
    }

    func testReportSpec() {
        let spec = self.spec()
        XCTAssertEqual(spec.what, "Report")
        XCTAssertEqual(spec.sheetTitle, "Send Report")
        XCTAssertEqual(spec.subject, "Nanogram iOS report (13.1.2 (202611031553))")
        XCTAssertEqual(spec.note, debugReportPrivacyNote)
        XCTAssertTrue(spec.confirmsChatSend)
        XCTAssertEqual(spec.caption, "Nanogram iOS 13.1.2 (202611031553), iOS 26.1, iPhone15,2")
        for text in [spec.what, spec.sheetTitle, spec.subject, spec.fileBaseName, spec.caption] {
            XCTAssertFalse(text.lowercased().contains("telegram"), text)
        }
    }

    /// Reports from several devices and builds must not collide: build, time and model are in the name.
    func testArchiveNameHasBuildTimeAndModel() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let utc = TimeZone(identifier: "UTC") ?? TimeZone.current
        let name = debugReportArchiveBaseName(buildNumber: "202612080040", model: "iPhone15,2", date: date, timeZone: utc)
        XCTAssertEqual(name, "nanogram-report-ios-202612080040-20270115-0800-iPhone15-2")
        XCTAssertEqual(debugReportArchiveBaseName(buildNumber: "", model: "", date: date, timeZone: utc), "nanogram-report-ios-unknown-20270115-0800-unknown")
        XCTAssertEqual(debugReportArchiveBaseName(buildNumber: "1/2", model: "a b", date: date, timeZone: utc), "nanogram-report-ios-1-2-20270115-0800-a-b")
        let later = debugReportArchiveBaseName(buildNumber: "202612080040", model: "iPhone15,2", date: date.addingTimeInterval(120), timeZone: utc)
        XCTAssertNotEqual(name, later)
    }

    func testEveryDestinationIsOffered() {
        XCTAssertEqual(debugLogExportDestinations(canSendInApp: true), [.nanogram, .email, .otherApps])
        // Without an account (or outside the main app) there is no chat to pick, but the files still leave.
        XCTAssertEqual(debugLogExportDestinations(canSendInApp: false), [.email, .otherApps])
        XCTAssertEqual(DebugLogExportDestination.allCases.map(\.title), ["Via Nanogram…", "Via Email…", "Other Apps…"])
    }

    func testProgressTextShowsABarThePercentageAndTheFiles() {
        XCTAssertEqual(debugLogExportProgressText(DebugLogExportProgress.State(fraction: 0.0, filesDone: 0, filesTotal: 0)), "░░░░░░░░░░ 0%")
        XCTAssertEqual(debugLogExportProgressText(DebugLogExportProgress.State(fraction: 0.4, filesDone: 12, filesTotal: 41)), "████░░░░░░ 40%  (12 of 41 files)")
        XCTAssertEqual(debugLogExportProgressText(DebugLogExportProgress.State(fraction: 1.5, filesDone: 50, filesTotal: 41)), "██████████ 100%  (41 of 41 files)")
    }

    func testProgressIsCoalescedOnTheMainQueueAndCancels() {
        let progress = DebugLogExportProgress()
        XCTAssertFalse(progress.isCancelled)
        let delivered = self.expectation(description: "delivered")
        delivered.assertForOverFulfill = false
        var states: [DebugLogExportProgress.State] = []
        progress.onChange = { state in
            XCTAssertTrue(Thread.isMainThread)
            states.append(state)
            delivered.fulfill()
        }
        // Written from another queue, as the preparation does; the updates in one go reach the screen as one.
        DispatchQueue.global().async {
            for index in 0 ... 50 {
                progress.update(DebugLogExportProgress.State(fraction: Double(index) / 50.0, filesDone: index, filesTotal: 50))
            }
        }
        self.wait(for: [delivered], timeout: 5.0)
        XCTAssertFalse(states.isEmpty)
        XCTAssertLessThanOrEqual(states.count, 51)
        progress.cancel()
        XCTAssertTrue(progress.isCancelled)
    }

    func testMailTakesOnlyAReportItCanCarry() {
        let small = DebugLogExportFile(name: "a.zip", path: "/small", mimeType: "application/zip")
        let big = DebugLogExportFile(name: "b.zip", path: "/big", mimeType: "application/zip")
        let size: (String) -> Int64? = { path in
            return path == "/big" ? debugLogMailAttachmentLimit + 1 : 5 * 1024 * 1024
        }
        XCTAssertTrue(debugLogMailCanCarry([small], size: size))
        XCTAssertFalse(debugLogMailCanCarry([big], size: size))
        XCTAssertTrue(debugLogMailCanCarry([], size: size))
    }

    func testGateLetsOneExportRunAtATime() {
        let gate = DebugLogExportGate()
        XCTAssertFalse(gate.isRunning)
        let first = gate.begin()
        XCTAssertNotNil(first)
        XCTAssertNil(gate.begin())
        XCTAssertTrue(gate.isRunning)
        gate.end(first!)
        XCTAssertFalse(gate.isRunning)
        let second = gate.begin()
        XCTAssertNotNil(second)
        // A finished run's token cannot end a later one.
        gate.end(first!)
        XCTAssertTrue(gate.isRunning)
        gate.end(second!)
        XCTAssertFalse(gate.isRunning)
    }

    /// A repeat tap while the files are being prepared (or handed over) starts nothing: no second overlay, no
    /// second preparation.
    func testRepeatExportIsIgnoredUntilTheFirstIsDelivered() throws {
        let gate = DebugLogExportGate()
        let spec = self.spec()
        var preparations = 0
        var progressShown = 0
        var progressHidden = 0
        var subscribers: [Subscriber<[DebugLogExportFile], NoError>] = []
        let prepare: (URL, DebugLogExportSpec, DebugLogExportProgress) -> Signal<[DebugLogExportFile], NoError> = { _, _, _ in
            preparations += 1
            return Signal { subscriber in
                subscribers.append(subscriber)
                return EmptyDisposable
            }
        }
        var delivered: [(files: [DebugLogExportFile], directory: URL, finish: () -> Void)] = []
        let run: () -> Bool = {
            return runDebugLogExport(gate: gate, spec: spec, prepare: prepare, showProgress: { _ in
                progressShown += 1
                return { progressHidden += 1 }
            }, nothingToSend: {
                XCTFail("nothing to send")
            }, deliver: { files, directory, finish in
                delivered.append((files, directory, finish))
            })
        }

        XCTAssertTrue(run())
        XCTAssertFalse(run())
        XCTAssertEqual(preparations, 1)
        XCTAssertEqual(progressShown, 1)
        XCTAssertEqual(progressHidden, 0)

        let file = DebugLogExportFile(name: "nanogram-report.zip", path: "/nonexistent/nanogram-report.zip", mimeType: "application/zip")
        subscribers[0].putNext([file])
        subscribers[0].putCompletion()
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered[0].files, [file])
        XCTAssertEqual(progressHidden, 1)
        // Still being handed over.
        XCTAssertFalse(run())

        delivered[0].finish()
        try? FileManager.default.removeItem(at: delivered[0].directory)
        XCTAssertFalse(gate.isRunning)
        XCTAssertTrue(run())
        XCTAssertEqual(preparations, 2)
        XCTAssertEqual(progressShown, 2)
    }

    func testExportWithNoFilesEndsTheRunAndRemovesItsDirectory() {
        let gate = DebugLogExportGate()
        let spec = self.spec()
        var directory: URL?
        var nothingToSend = 0
        var progressHidden = 0
        XCTAssertTrue(runDebugLogExport(gate: gate, spec: spec, prepare: { url, _, _ in
            directory = url
            return .single([])
        }, showProgress: { _ in
            return { progressHidden += 1 }
        }, nothingToSend: {
            nothingToSend += 1
        }, deliver: { _, _, _ in
            XCTFail("delivered nothing")
        }))
        XCTAssertEqual(nothingToSend, 1)
        XCTAssertEqual(progressHidden, 1)
        XCTAssertFalse(gate.isRunning)
        XCTAssertNotNil(directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory?.path ?? "/"))

        // A preparation that completes without files counts as nothing to send too.
        XCTAssertTrue(runDebugLogExport(gate: gate, spec: spec, prepare: { _, _, _ in .complete() }, showProgress: { _ in {} }, nothingToSend: {
            nothingToSend += 1
        }, deliver: { _, _, _ in
            XCTFail("delivered nothing")
        }))
        XCTAssertEqual(nothingToSend, 2)
        XCTAssertFalse(gate.isRunning)
    }

    /// Cancel on the progress alert: the run ends without a "nothing to send" alert and without delivering, and its
    /// directory (with a partial archive) is removed.
    func testCancelledExportEndsSilently() {
        let gate = DebugLogExportGate()
        let spec = self.spec()
        var directory: URL?
        XCTAssertTrue(runDebugLogExport(gate: gate, spec: spec, prepare: { url, _, progress in
            directory = url
            progress.cancel()
            return .single([DebugLogExportFile(name: "x.zip", path: url.appendingPathComponent("x.zip").path, mimeType: "application/zip")])
        }, showProgress: { _ in {} }, nothingToSend: {
            XCTFail("a cancelled export is not an empty one")
        }, deliver: { _, _, _ in
            XCTFail("delivered a cancelled export")
        }))
        XCTAssertFalse(gate.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory?.path ?? "/"))
    }

    /// A share extension cancelled inside the sheet (Mail, Notes…) reports `completed == false` with its activity
    /// type while the sheet stays open; the files are still offered, so only completion or dismissal removes them.
    func testShareSheetKeepsTheExportWhileAnActivityIsCancelled() {
        XCTAssertFalse(debugLogShareSheetRemovesExport(completed: false, activityType: .mail))
        XCTAssertTrue(debugLogShareSheetRemovesExport(completed: true, activityType: .mail))
        XCTAssertTrue(debugLogShareSheetRemovesExport(completed: false, activityType: nil))
    }

    /// A failed message can be retried from the chat, and the retry reads the file again; the directory goes once
    /// every message is sent or deleted, or the upload has already taken a failed message's file.
    func testChatUploadKeepsTheFilesOfAFailedMessageThatCanBeRetried() {
        XCTAssertFalse(debugLogChatUploadsSettled([.failed(fileExists: true)]))
        XCTAssertFalse(debugLogChatUploadsSettled([.sent, .failed(fileExists: true)]))
        XCTAssertFalse(debugLogChatUploadsSettled([.sent, .sending]))
        XCTAssertTrue(debugLogChatUploadsSettled([.failed(fileExists: false)]))
        XCTAssertTrue(debugLogChatUploadsSettled([.sent, .gone]))
    }

    /// Mail attachments are read off the main queue; the composer is built with them on the main queue.
    func testMailAttachmentsAreReadOffTheMainQueue() throws {
        let files = [
            DebugLogExportFile(name: "a.txt", path: "/a", mimeType: "text/plain"),
            DebugLogExportFile(name: "b.zip", path: "/b", mimeType: "application/zip"),
            DebugLogExportFile(name: "c.zip", path: "/missing", mimeType: "application/zip")
        ]
        var readOnMain: [Bool] = []
        let lock = NSLock()
        let done = self.expectation(description: "loaded")
        loadDebugLogMailAttachments(files: files, read: { path in
            lock.lock()
            readOnMain.append(Thread.isMainThread)
            lock.unlock()
            return path == "/missing" ? nil : Data(path.utf8)
        }, completion: { attachments in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(attachments.map(\.fileName), ["a.txt", "b.zip"])
            XCTAssertEqual(attachments.map(\.mimeType), ["text/plain", "application/zip"])
            XCTAssertEqual(attachments.map(\.data), [Data("/a".utf8), Data("/b".utf8)])
            done.fulfill()
        })
        self.wait(for: [done], timeout: 5.0)
        XCTAssertEqual(readOnMain, [false, false, false])
    }

    /// The module's sources are bundled with the tests (`data` in BUILD). Only the shared export flow may pick a
    /// chat or send a message, and nothing may resolve a fixed username.
    func testNoExportUsesAFixedPeer() throws {
        let sources = try self.moduleSources()
        XCTAssertTrue(sources.keys.contains("DebugController.swift"))
        XCTAssertTrue(sources.keys.contains("CrashReportsController.swift"))
        XCTAssertTrue(sources.keys.contains("DebugLogExport.swift"))
        for (name, text) in sources {
            for forbidden in ["resolvePeerByName", "iOSCrashReportsBot", "PeerId(", "EnginePeer.Id(", "Via Telegram", "Telegram Logs", "Telegram Team", "help us", "helping make"] {
                XCTAssertFalse(text.contains(forbidden), "\(name) contains \(forbidden)")
            }
            if name != "DebugLogExport.swift" {
                for sending in ["enqueueMessages(", "makePeerSelectionController(", "MFMailComposeViewController(", "UIActivityViewController("] {
                    XCTAssertFalse(text.contains(sending), "\(name) sends on its own (\(sending)); use presentDebugLogExport")
                }
            }
        }
    }

    /// TestFlight 13.1.1 (202611012239) crashed with SIGABRT in -[UIViewController _presentViewController:...] from
    /// DebugLogAction.perform: it presented an MFMailComposeViewController without a Mail account, straight from the
    /// window's root controller. The composer is only made after `canSendMail()` said yes, and UIKit controllers are
    /// only presented from the topmost controller that is not being dismissed.
    func testMailComposerNeedsAMailAccountAndTheTopmostPresenter() throws {
        let sources = try self.moduleSources()
        let export = try XCTUnwrap(sources["DebugLogExport.swift"])
        let guardRange = try XCTUnwrap(export.range(of: "guard MFMailComposeViewController.canSendMail(), debugLogMailCanCarry(files) else {"))
        let composerRange = try XCTUnwrap(export.range(of: "MFMailComposeViewController()"))
        XCTAssertLessThan(guardRange.lowerBound, composerRange.lowerBound, "the composer is made before canSendMail() is checked")
        XCTAssertNil(export.range(of: "MFMailComposeViewController()", range: composerRange.upperBound ..< export.endIndex), "a second composer bypasses the canSendMail() guard")
        XCTAssertTrue(export.contains("while let presented = presenter.presentedViewController, !presented.isBeingDismissed {"))
        for (name, text) in sources {
            for direct in ["rootViewController()?.present(", "getRootController()?.present(", "rootViewController?.present("] {
                XCTAssertFalse(text.contains(direct), "\(name) presents from the root controller (\(direct)); use topmostPresenter")
            }
        }
    }

    private func moduleSources() throws -> [String: String] {
        let bundle = Bundle(for: DebugLogExportTests.self)
        let root = try XCTUnwrap(bundle.resourceURL)
        var result: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift", !url.lastPathComponent.hasSuffix("Tests.swift") {
                result[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        return result
    }
}
