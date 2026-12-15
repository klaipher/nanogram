import Foundation
import UIKit
import MessageUI
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import PresentationDataUtils
import AccountContext
import UndoUI

// "Send Report" is the one way logs, reports and diagnostics leave the device from Debug Settings, Settings and the chat
// message menu. It goes through `presentDebugLogExport`: the user picks where the report goes (a chat of their choice,
// an email, or another app), and nothing is sent to a fixed chat or bot. `DebugReportSources.swift` collects the files;
// only the destination step is shared.

/// Where an export can go. There is deliberately no case that carries a fixed peer or username.
enum DebugLogExportDestination: CaseIterable, Equatable {
    /// A chat the user picks in the peer selection controller.
    case nanogram
    /// Mail with the files attached; the share sheet when no Mail account is set up or the report is too big for Mail.
    case email
    /// The share sheet: Files, AirDrop, other apps.
    case otherApps

    var title: String {
        switch self {
        case .nanogram: return "Via Nanogram…"
        case .email: return "Via Email…"
        case .otherApps: return "Other Apps…"
        }
    }
}

/// The user-visible texts and file names of the export.
struct DebugLogExportSpec: Equatable {
    /// What is sent, title case.
    var what: String
    /// The action sheet title.
    var sheetTitle: String
    /// A line under the title describing what the files contain.
    var note: String?
    /// The email subject: "Nanogram iOS report (13.1.2 (202611031553))".
    var subject: String
    /// The archive's name and its root folder: "nanogram-report-ios-202611031553-20261203-1042-iPhone15-2".
    var fileBaseName: String
    /// The chat message under the archive: app version, OS and device, so reports from several devices tell apart.
    var caption: String
    /// Sending to a chat asks first, naming the chat and the account it is sent from.
    var confirmsChatSend: Bool
}

/// `nanogram-report-ios-<build>-<yyyyMMdd-HHmm>-<model>`: reports from several devices and builds never collide.
func debugReportArchiveBaseName(buildNumber: String, model: String, date: Date, timeZone: TimeZone = TimeZone.current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyyMMdd-HHmm"
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    func safe(_ text: String, fallback: String) -> String {
        let result = text.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        return result.isEmpty ? fallback : result
    }
    return "nanogram-report-ios-\(safe(buildNumber, fallback: "unknown"))-\(formatter.string(from: date))-\(safe(model, fallback: "unknown"))"
}

func debugLogExportSpec(appVersion: String, buildNumber: String, model: String, osVersion: String, date: Date = Date(), timeZone: TimeZone = TimeZone.current) -> DebugLogExportSpec {
    return DebugLogExportSpec(
        what: "Report",
        sheetTitle: "Send Report",
        note: debugReportPrivacyNote,
        subject: "Nanogram iOS report (\(appVersion) (\(buildNumber)))",
        fileBaseName: debugReportArchiveBaseName(buildNumber: buildNumber, model: model, date: date, timeZone: timeZone),
        caption: "Nanogram iOS \(appVersion) (\(buildNumber)), \(osVersion), \(model.isEmpty ? "unknown device" : model)",
        confirmsChatSend: true
    )
}

/// The current app's spec for a report started now.
func debugLogExportSpecForNow() -> DebugLogExportSpec {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "?"
    let build = info?[kCFBundleVersionKey as String] as? String ?? "?"
    return debugLogExportSpec(appVersion: version, buildNumber: build, model: debugDeviceModelIdentifier(), osVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
}

/// The destinations offered for an export. A chat can only be picked in the main app with an account.
func debugLogExportDestinations(canSendInApp: Bool) -> [DebugLogExportDestination] {
    return canSendInApp ? [.nanogram, .email, .otherApps] : [.email, .otherApps]
}

/// One prepared file of an export.
struct DebugLogExportFile: Equatable {
    var name: String
    var path: String
    var mimeType: String
}

/// What the export flow needs from the screen it starts on.
struct DebugLogExportHost {
    var sharedContext: SharedAccountContext
    var context: AccountContext?
    /// Presents a Display controller (the action sheet, alerts) over the screen.
    var present: (ViewController) -> Void
    /// Pushes the chat picker.
    var push: (ViewController) -> Void
    /// The UIKit root the Mail composer, the progress alert and the share sheet are presented from.
    var rootViewController: () -> UIViewController?

    var canSendInApp: Bool {
        return self.context != nil && self.sharedContext.applicationBindings.isMainApp
    }
}

/// How far preparing the report is, written from the preparation queue and shown on the main queue; the user can
/// cancel while it runs.
final class DebugLogExportProgress {
    struct State: Equatable {
        var fraction: Double = 0.0
        var filesDone: Int = 0
        var filesTotal: Int = 0
    }

    private let lock = NSLock()
    private var cancelledValue = false
    private var state = State()
    private var isDeliveryScheduled = false

    /// Called on the main queue with the latest state; updates arriving faster are merged. Set on the main queue.
    var onChange: ((State) -> Void)?

    var isCancelled: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.cancelledValue
    }

    var currentState: State {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.state
    }

    func cancel() {
        self.lock.lock()
        self.cancelledValue = true
        self.lock.unlock()
    }

    func update(_ state: State) {
        self.lock.lock()
        self.state = state
        let schedule = !self.isDeliveryScheduled
        self.isDeliveryScheduled = true
        self.lock.unlock()
        if schedule {
            Queue.mainQueue().async { [weak self] in
                self?.deliver()
            }
        }
    }

    private func deliver() {
        self.lock.lock()
        let state = self.state
        self.isDeliveryScheduled = false
        self.lock.unlock()
        self.onChange?(state)
    }
}

/// "Preparing report", a text bar and the percentage: "██████░░░░ 60%  (25 of 41 files)".
func debugLogExportProgressText(_ state: DebugLogExportProgress.State) -> String {
    let fraction = min(1.0, max(0.0, state.fraction))
    let filled = Int((fraction * 10.0).rounded(.down))
    let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: 10 - filled)
    var text = "\(bar) \(Int((fraction * 100.0).rounded(.down)))%"
    if state.filesTotal > 0 {
        text += "  (\(min(state.filesDone, state.filesTotal)) of \(state.filesTotal) files)"
    }
    return text
}

/// A fresh directory for one export's files; removed when the export is delivered.
private func makeDebugLogExportDirectory() -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("nanogram-log-export", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let _ = try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

/// Lets one export run at a time, from the moment its files start being prepared until they are handed to their
/// destination (Mail or the share sheet presented, the chat messages queued). Main queue only.
final class DebugLogExportGate {
    static let shared = DebugLogExportGate()

    private var current: Int?
    private var nextToken = 0

    var isRunning: Bool {
        return self.current != nil
    }

    /// A token for `end`, or nil while another export runs.
    func begin() -> Int? {
        if self.current != nil {
            return nil
        }
        self.nextToken += 1
        self.current = self.nextToken
        return self.nextToken
    }

    /// Ends the run `token` began; a stale token does nothing.
    func end(_ token: Int) {
        if self.current == token {
            self.current = nil
        }
    }
}

/// Prepares an export's files under `gate` and returns false, doing nothing, while another export runs.
/// `showProgress` is called when preparation starts and returns what hides it again. On the main queue, `deliver`
/// gets the files, their directory and `finish`, which it calls once the files are handed over (it ends the run).
/// Without files the directory is removed, the run ends and `nothingToSend` is called; when the user cancelled the
/// progress the run ends silently.
@discardableResult
func runDebugLogExport(gate: DebugLogExportGate, spec: DebugLogExportSpec, prepare: @escaping (URL, DebugLogExportSpec, DebugLogExportProgress) -> Signal<[DebugLogExportFile], NoError>, showProgress: (DebugLogExportProgress) -> (() -> Void), nothingToSend: @escaping () -> Void, deliver: @escaping ([DebugLogExportFile], URL, @escaping () -> Void) -> Void) -> Bool {
    guard let token = gate.begin() else {
        return false
    }
    let directory = makeDebugLogExportDirectory()
    let progress = DebugLogExportProgress()
    let hideProgress = showProgress(progress)
    var handled = false
    let handle: ([DebugLogExportFile]) -> Void = { files in
        if handled {
            return
        }
        handled = true
        hideProgress()
        if progress.isCancelled {
            removeDebugLogExportDirectory(directory)
            gate.end(token)
        } else if files.isEmpty {
            removeDebugLogExportDirectory(directory)
            gate.end(token)
            nothingToSend()
        } else {
            deliver(files, directory, {
                gate.end(token)
            })
        }
    }
    let _ = (prepare(directory, spec, progress)
    |> take(1)
    |> deliverOnMainQueue).start(next: { files in
        handle(files)
    }, completed: {
        handle([])
    })
    return true
}

private func removeDebugLogExportDirectory(_ directory: URL) {
    let _ = try? FileManager.default.removeItem(at: directory)
}


private final class DebugLogMailComposeDelegate: NSObject, MFMailComposeViewControllerDelegate {
    static let shared = DebugLogMailComposeDelegate()

    var directories: [ObjectIdentifier: URL] = [:]

    func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        if let directory = self.directories.removeValue(forKey: ObjectIdentifier(controller)) {
            removeDebugLogExportDirectory(directory)
        }
        controller.dismiss(animated: true, completion: nil)
    }
}

private func topmostPresenter(_ host: DebugLogExportHost) -> UIViewController? {
    guard var presenter = host.rootViewController() else {
        return nil
    }
    while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
        presenter = presented
    }
    return presenter
}

/// The share sheet reports a share extension cancelled inside it (`completed == false` with its activity type) while it
/// stays open, and the files are still offered; they go once an activity completes or the sheet is dismissed
/// (`activityType == nil`).
func debugLogShareSheetRemovesExport(completed: Bool, activityType: UIActivity.ActivityType?) -> Bool {
    return completed || activityType == nil
}

private func presentShareSheet(host: DebugLogExportHost, files: [DebugLogExportFile], directory: URL) {
    guard let presenter = topmostPresenter(host) else {
        removeDebugLogExportDirectory(directory)
        return
    }
    let activityController = UIActivityViewController(activityItems: files.map { URL(fileURLWithPath: $0.path) }, applicationActivities: nil)
    activityController.completionWithItemsHandler = { activityType, completed, _, _ in
        if debugLogShareSheetRemovesExport(completed: completed, activityType: activityType) {
            removeDebugLogExportDirectory(directory)
        }
    }
    if let popover = activityController.popoverPresentationController {
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0.0, height: 0.0)
        popover.permittedArrowDirections = []
    }
    presenter.present(activityController, animated: true, completion: nil)
}

struct DebugLogMailAttachment {
    let data: Data
    let mimeType: String
    let fileName: String
}

/// Reads the files for a Mail composer off the main queue (a full export can be tens of MB) and hands them back on the
/// main queue, in order; a file that cannot be read is left out.
func loadDebugLogMailAttachments(files: [DebugLogExportFile], read: @escaping (String) -> Data? = { path in
    return try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
}, completion: @escaping ([DebugLogMailAttachment]) -> Void) {
    Queue.concurrentDefaultQueue().async {
        let attachments = files.compactMap { file -> DebugLogMailAttachment? in
            guard let data = read(file.path) else {
                return nil
            }
            return DebugLogMailAttachment(data: data, mimeType: file.mimeType, fileName: file.name)
        }
        Queue.mainQueue().async {
            completion(attachments)
        }
    }
}

/// The most a Mail attachment is offered with: above it the share sheet is used.
let debugLogMailAttachmentLimit: Int64 = 20 * 1024 * 1024

func debugLogMailCanCarry(_ files: [DebugLogExportFile], size: (String) -> Int64? = { path in
    return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
}) -> Bool {
    let total = files.reduce(Int64(0)) { $0 + (size($1.path) ?? 0) }
    return total <= debugLogMailAttachmentLimit
}

/// Opens Mail with the files attached when a Mail account is set up (and they are small enough), and the share sheet otherwise.
/// Presenting MFMailComposeViewController without a Mail account raises an exception (TestFlight crash
/// report: SIGABRT in -[UIViewController presentViewController:] from the old Send Logs menu). It is
/// presented from the topmost controller, so a sheet still on screen cannot reject the presentation.
private func presentMailOrShareSheet(host: DebugLogExportHost, subject: String, files: [DebugLogExportFile], directory: URL, finish: @escaping () -> Void) {
    // Mail providers refuse attachments over about 20 MB, and the composer would hold them all in memory.
    guard MFMailComposeViewController.canSendMail(), debugLogMailCanCarry(files) else {
        presentShareSheet(host: host, files: files, directory: directory)
        finish()
        return
    }
    loadDebugLogMailAttachments(files: files, completion: { attachments in
        defer {
            finish()
        }
        guard let presenter = topmostPresenter(host) else {
            removeDebugLogExportDirectory(directory)
            return
        }
        let composeController = MFMailComposeViewController()
        composeController.mailComposeDelegate = DebugLogMailComposeDelegate.shared
        DebugLogMailComposeDelegate.shared.directories[ObjectIdentifier(composeController)] = directory
        composeController.setSubject(subject)
        for attachment in attachments {
            composeController.addAttachmentData(attachment.data, mimeType: attachment.mimeType, fileName: attachment.fileName)
        }
        presenter.present(composeController, animated: true, completion: nil)
    })
}

enum DebugLogChatUploadState: Equatable {
    /// Sent (stored again under its server id, so the local id reads nil) or deleted.
    case gone
    case sent
    case sending
    /// Failed; the chat's Retry reads the file again while it is still there.
    case failed(fileExists: Bool)
}

/// Whether a chat export's directory can go: every message has left, or failed after its upload took the file.
func debugLogChatUploadsSettled(_ states: [DebugLogChatUploadState]) -> Bool {
    return states.allSatisfy { state in
        switch state {
        case .gone, .sent:
            return true
        case .sending:
            return false
        case let .failed(fileExists):
            return !fileExists
        }
    }
}

/// Keeps a chat export's directory until its messages have left: they reference the files by path until the media box
/// takes them over when the upload starts, and a failed message keeps its file for Retry until it is sent or deleted.
/// Main queue only.
private final class DebugLogChatUploads {
    static let shared = DebugLogChatUploads()

    private var disposables: [URL: MetaDisposable] = [:]

    func keep(_ directory: URL, until messages: [(id: EngineMessage.Id, path: String)], context: AccountContext) {
        let disposable = MetaDisposable()
        self.disposables[directory] = disposable
        let paths = messages.map(\.path)
        disposable.set((context.engine.data.subscribe(EngineDataList(messages.map { TelegramEngine.EngineData.Item.Messages.Message(id: $0.id) }))
        |> filter { messages -> Bool in
            let states = zip(messages, paths).map { message, path -> DebugLogChatUploadState in
                guard let message else {
                    return .gone
                }
                if message.flags.contains(.Failed) {
                    return .failed(fileExists: FileManager.default.fileExists(atPath: path))
                }
                return message.flags.contains(.Unsent) ? .sending : .sent
            }
            return debugLogChatUploadsSettled(states)
        }
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] _ in
            removeDebugLogExportDirectory(directory)
            self?.disposables.removeValue(forKey: directory)?.dispose()
        }))
    }
}

private func debugLogFileSize(_ path: String) -> Int64? {
    return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
}

/// Sends the files as documents. They are read from disk by the upload (as Critical Logs always did), never on the
/// main queue, and the directory stays until the messages have left.
private func sendToChat(host: DebugLogExportHost, context: AccountContext, peer: EnginePeer, spec: DebugLogExportSpec, files: [DebugLogExportFile], directory: URL, finish: @escaping () -> Void) {
    let messages: [EnqueueMessage] = files.enumerated().map { index, file in
        let id = Int64.random(in: Int64.min ... Int64.max)
        let size = debugLogFileSize(file.path)
        let resource = LocalFileReferenceMediaResource(localFilePath: file.path, randomId: id, isUniquelyReferencedTemporaryFile: true, size: size)
        let media = TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: file.mimeType, size: size, attributes: [.FileName(fileName: file.name)], alternativeRepresentations: [])
        return .message(text: index == 0 ? spec.caption : "", attributes: [], inlineStickers: [:], mediaReference: .standalone(media: media), threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
    }
    let _ = (enqueueMessages(account: context.account, peerId: peer.id, messages: messages)
    |> deliverOnMainQueue).start(next: { ids in
        finish()
        let presentationData = host.sharedContext.currentPresentationData.with { $0 }
        let queued = zip(ids, files).compactMap { id, file -> (id: EngineMessage.Id, path: String)? in
            return id.flatMap { (id: $0, path: file.path) }
        }
        if queued.isEmpty {
            removeDebugLogExportDirectory(directory)
            presentDebugLogExportFailure(host: host, title: "Could Not Send \(spec.what)", text: "Please try again.")
            return
        }
        DebugLogChatUploads.shared.keep(directory, until: queued, context: context)
        let savedMessages = peer.id == context.account.peerId
        let text = savedMessages ? "Sent to **Saved Messages**." : "Sent to **\(peer.debugDisplayTitle.replacingOccurrences(of: "*", with: ""))**."
        host.present(UndoOverlayController(presentationData: presentationData, content: .forward(savedMessages: savedMessages, text: text), elevatedLayout: false, animateInAsReplacement: false, action: { _ in
            return false
        }))
    })
}

private func presentDebugLogExportFailure(host: DebugLogExportHost, title: String, text: String) {
    let presentationData = host.sharedContext.currentPresentationData.with { $0 }
    host.present(textAlertController(sharedContext: host.sharedContext, title: title, text: text, actions: [
        TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})
    ]))
}

private func presentNothingToSend(host: DebugLogExportHost, spec: DebugLogExportSpec) {
    presentDebugLogExportFailure(host: host, title: "Could Not Prepare \(spec.what)", text: "There was nothing to send, or the files could not be written. Please try again.")
}

/// A native alert with the report's progress (a text bar, the percentage and the file count) and Cancel, shown at
/// once: the user is waiting for it. Returns what hides it again.
private func showDebugLogExportProgress(host: DebugLogExportHost, progress: DebugLogExportProgress, state: DebugLogExportAlertState) -> () -> Void {
    guard let presenter = topmostPresenter(host) else {
        return {
        }
    }
    let presentationData = host.sharedContext.currentPresentationData.with { $0 }
    let alert = UIAlertController(title: "Preparing Report", message: debugLogExportProgressText(progress.currentState), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel, handler: { _ in
        progress.cancel()
    }))
    progress.onChange = { [weak alert] state in
        alert?.message = debugLogExportProgressText(state)
    }
    presenter.present(alert, animated: false, completion: nil)
    return { [weak alert] in
        progress.onChange = nil
        guard let alert, alert.presentingViewController != nil else {
            // Never shown, or already gone because the user tapped Cancel.
            return
        }
        state.isDismissing = true
        alert.dismiss(animated: false, completion: {
            state.finishDismissal()
        })
    }
}

/// Whether the progress alert is still leaving the screen. What presents something next (the share sheet, the Mail
/// composer, the failure alert) waits for it: UIKit refuses a presentation while another one is being dismissed.
private final class DebugLogExportAlertState {
    var isDismissing = false
    private var waiting: [() -> Void] = []

    func whenDismissed(_ action: @escaping () -> Void) {
        if self.isDismissing {
            self.waiting.append(action)
        } else {
            action()
        }
    }

    func finishDismissal() {
        self.isDismissing = false
        let actions = self.waiting
        self.waiting = []
        for action in actions {
            action()
        }
    }
}

/// Prepares the files off the main queue under the progress alert, then hands them to `deliver` on the main queue.
/// Does nothing while another export is being prepared or delivered.
private func prepareDebugLogExport(host: DebugLogExportHost, spec: DebugLogExportSpec, prepare: @escaping (URL, DebugLogExportSpec, DebugLogExportProgress) -> Signal<[DebugLogExportFile], NoError>, deliver: @escaping ([DebugLogExportFile], URL, @escaping () -> Void) -> Void) {
    let state = DebugLogExportAlertState()
    runDebugLogExport(gate: DebugLogExportGate.shared, spec: spec, prepare: prepare, showProgress: { progress in
        return showDebugLogExportProgress(host: host, progress: progress, state: state)
    }, nothingToSend: {
        state.whenDismissed {
            presentNothingToSend(host: host, spec: spec)
        }
    }, deliver: { files, directory, finish in
        state.whenDismissed {
            deliver(files, directory, finish)
        }
    })
}

/// Names the chat and the account the report is sent from, and asks first.
private func confirmChatSend(host: DebugLogExportHost, context: AccountContext, peer: EnginePeer, spec: DebugLogExportSpec, send: @escaping () -> Void) {
    let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId))
    |> deliverOnMainQueue).start(next: { account in
        let presentationData = host.sharedContext.currentPresentationData.with { $0 }
        var lines: [String] = []
        if peer.id == context.account.peerId {
            lines.append("To: Saved Messages")
        } else {
            lines.append("To: \(peer.debugDisplayTitle)")
        }
        if let account {
            var sender = account.debugDisplayTitle
            if let username = account.addressName, !username.isEmpty {
                sender += " (@\(username))"
            }
            lines.append("From: \(sender)")
        }
        var text = lines.joined(separator: "\n")
        if let note = spec.note {
            text += "\n\n" + note
        }
        host.present(textAlertController(sharedContext: host.sharedContext, title: "\(spec.sheetTitle)?", text: text, actions: [
            TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
            TextAlertAction(type: .defaultAction, title: "Send", action: send)
        ]))
    })
}

/// Runs the export to the destination the user picked. The file name carries the time the preparation starts.
func performDebugLogExport(host: DebugLogExportHost, destination: DebugLogExportDestination, prepare: @escaping (URL, DebugLogExportSpec, DebugLogExportProgress) -> Signal<[DebugLogExportFile], NoError>) {
    switch destination {
    case .nanogram:
        guard let context = host.context, host.canSendInApp else {
            return
        }
        let controller = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(context: context, filter: [.onlyWriteable, .excludeDisabled]))
        controller.peerSelected = { [weak controller] peer, _ in
            controller?.dismiss()
            let spec = debugLogExportSpecForNow()
            confirmChatSend(host: host, context: context, peer: peer, spec: spec, send: {
                let spec = debugLogExportSpecForNow()
                prepareDebugLogExport(host: host, spec: spec, prepare: prepare, deliver: { files, directory, finish in
                    sendToChat(host: host, context: context, peer: peer, spec: spec, files: files, directory: directory, finish: finish)
                })
            })
        }
        host.push(controller)
    case .email:
        let spec = debugLogExportSpecForNow()
        prepareDebugLogExport(host: host, spec: spec, prepare: prepare, deliver: { files, directory, finish in
            presentMailOrShareSheet(host: host, subject: spec.subject, files: files, directory: directory, finish: finish)
        })
    case .otherApps:
        let spec = debugLogExportSpecForNow()
        prepareDebugLogExport(host: host, spec: spec, prepare: prepare, deliver: { files, directory, finish in
            presentShareSheet(host: host, files: files, directory: directory)
            finish()
        })
    }
}

/// Asks where to send the report ("Via Nanogram…", "Via Email…", "Other Apps…") and sends it there.
/// `prepare` writes the report into the directory it is given; it runs only after a destination (and, for a chat, the
/// chat) has been picked. Ignored while another export is being prepared or delivered.
func presentDebugLogExport(host: DebugLogExportHost, prepare: @escaping (URL, DebugLogExportSpec, DebugLogExportProgress) -> Signal<[DebugLogExportFile], NoError>) {
    if DebugLogExportGate.shared.isRunning {
        return
    }
    let spec = debugLogExportSpecForNow()
    let presentationData = host.sharedContext.currentPresentationData.with { $0 }
    let actionSheet = ActionSheetController(presentationData: presentationData)

    var items: [ActionSheetItem] = []
    var title = spec.sheetTitle
    if let note = spec.note {
        title += "\n\n" + note
    }
    items.append(ActionSheetTextItem(title: title, parseMarkdown: false))
    for destination in debugLogExportDestinations(canSendInApp: host.canSendInApp) {
        items.append(ActionSheetButtonItem(title: destination.title, color: .accent, action: { [weak actionSheet] in
            actionSheet?.dismissAnimated()
            performDebugLogExport(host: host, destination: destination, prepare: prepare)
        }))
    }
    actionSheet.setItemGroups([
        ActionSheetItemGroup(items: items),
        ActionSheetItemGroup(items: [
            ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, color: .accent, font: .bold, action: { [weak actionSheet] in
                actionSheet?.dismissAnimated()
            })
        ])
    ])
    host.present(actionSheet)
}

/// The queue the report is prepared on. It is serial: on a concurrent queue the completion that follows the prepared
/// files could overtake them, and the export reported "nothing to send" while the files were still being zipped
/// (MetricKit reports, 2026-11-03..06). `.userInitiated`: the user waits on the progress alert.
func debugLogExportPreparationQueue() -> Queue {
    return Queue(name: "org.telegram.debug-log-export", qos: .userInitiated)
}
