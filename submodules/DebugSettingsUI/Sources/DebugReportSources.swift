import Foundation
import UIKit
import SwiftSignalKit
import Display
import TelegramCore
import TelegramUIPreferences
import AccountContext
import CrashReporting
import MediaCapabilities
import DiskWriteAccounting
import EnergyNumbers
import WatchReport
import DarwinDirStat
import InAppPurchaseManager

/// What the report's info file says about the device and the app.
struct DebugReportInfo: Equatable {
    var appVersion: String
    var buildNumber: String
    var bundleId: String
    var osVersion: String
    var deviceModelIdentifier: String
    var deviceChip: String
    var isMainApp: Bool
    var hasAccount: Bool
    var logToFile: Bool
    var redactSensitiveData: Bool
    var lowPowerMode: Bool
    var thermalState: String
    var localeIdentifier: String
    /// Hardware decode and encode answers (`MediaCapabilities`).
    var capabilitiesReport: String
    var isStoreBuild: Bool = StorePurchasePolicy.current.isStoreBuild
}

func debugReportInfoLines(_ info: DebugReportInfo) -> [String] {
    return [
        "App: Nanogram iOS \(info.appVersion) (\(info.buildNumber)), \(info.bundleId)",
        "OS: \(info.osVersion)",
        "Device: \(info.deviceChip) (\(info.deviceModelIdentifier))"
    ]
}

func debugReportInfoText(_ info: DebugReportInfo) -> String {
    var lines = debugReportInfoLines(info)
    lines.append("Running as: \(info.isMainApp ? "main app" : "extension"), account signed in: \(info.hasAccount ? "yes" : "no")")
    lines.append("Log to File: \(info.logToFile ? "on" : "off"), Remove Sensitive Data: \(info.redactSensitiveData ? "on" : "off")")
    lines.append("Low Power Mode: \(info.lowPowerMode ? "on" : "off"), thermal state: \(info.thermalState)")
    lines.append("Locale: \(info.localeIdentifier)")
    lines.append("Store build: \(info.isStoreBuild ? "yes (Premium and Stars purchases hidden)" : "no")")
    lines.append("")
    lines.append(info.capabilitiesReport)
    lines.append("")
    return lines.joined(separator: "\n")
}

private func debugReportThermalName(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}

private func debugReportCurrentInfo(sharedContext: SharedAccountContext, context: AccountContext?) -> DebugReportInfo {
    let info = Bundle.main.infoDictionary
    let identifier = debugDeviceModelIdentifier()
    return DebugReportInfo(
        appVersion: info?["CFBundleShortVersionString"] as? String ?? "?",
        buildNumber: info?[kCFBundleVersionKey as String] as? String ?? "?",
        bundleId: Bundle.main.bundleIdentifier ?? "?",
        osVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
        deviceModelIdentifier: identifier,
        deviceChip: debugDeviceChip(identifier: identifier),
        isMainApp: sharedContext.applicationBindings.isMainApp,
        hasAccount: context != nil,
        logToFile: Logger.shared.logToFile,
        redactSensitiveData: Logger.shared.redactSensitiveData,
        lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
        thermalState: debugReportThermalName(ProcessInfo.processInfo.thermalState),
        localeIdentifier: Locale.current.identifier,
        capabilitiesReport: MediaCapabilities.shared.reportLines().joined(separator: "\n")
    )
}

// MARK: - File sources

/// Files given as (name, path) pairs (the logger's collectors), looked up for their size and date.
private func debugReportFileSources(section: DebugReportSection, files: [(String, String)], treatment: DebugReportTreatment, namePrefix: String = "") -> [DebugReportSource] {
    var result: [DebugReportSource] = []
    for (name, path) in files {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            continue
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date) ?? Date.distantPast
        result.append(DebugReportSource(section: section, name: namePrefix + name, path: path, treatment: treatment, modified: modified, size: size))
    }
    return result
}

/// The regular files of a directory that `treatmentFor` accepts (it returns nil to skip a name). A missing directory
/// is empty; nothing is created or read.
func debugReportDirectorySources(section: DebugReportSection, directory: String, namePrefix: String = "", treatmentFor: (String) -> DebugReportTreatment?) -> [DebugReportSource] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
    guard let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: directory, isDirectory: true), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
        return []
    }
    var result: [DebugReportSource] = []
    for url in urls {
        let name = url.lastPathComponent
        guard let treatment = treatmentFor(name) else {
            continue
        }
        let values = try? url.resourceValues(forKeys: Set(keys))
        if values?.isRegularFile == false {
            continue
        }
        result.append(DebugReportSource(section: section, name: namePrefix + name, path: url.path, treatment: treatment, modified: values?.contentModificationDate ?? Date.distantPast, size: Int64(values?.fileSize ?? 0)))
    }
    return result
}

/// Every account's folder under the container ("account-<record id>"), labelled acct1, acct2, ... in name order.
func debugReportAccountDirectories(basePath: String) -> [(label: String, path: String)] {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: basePath) else {
        return []
    }
    var result: [(label: String, path: String)] = []
    for name in names.filter({ $0.hasPrefix("account-") }).sorted() {
        result.append((label: "acct\(result.count + 1)", path: basePath + "/" + name))
    }
    return result
}

/// 1:1 call logs are "<call id>_<time>.log" (plus a rotated ".log.1" and the ".log.json" stats), in `calls`.
func debugReportCallLogTreatment(_ name: String) -> DebugReportTreatment? {
    if name.hasSuffix(".log.json") {
        return .unchanged
    }
    if name.hasSuffix(".log") || name.hasSuffix(".log.1") {
        return .redactedText
    }
    return nil
}

/// Group call logs are "log-*.log" with a ".log.json" stats file each, in `group-calls`.
func debugReportGroupCallLogTreatment(_ name: String) -> DebugReportTreatment? {
    if name.hasSuffix(".json") {
        return .unchanged
    }
    if name.hasPrefix("log-") {
        return .redactedText
    }
    return nil
}

private func debugReportTextLogTreatment(_ name: String) -> DebugReportTreatment? {
    return name.hasPrefix("log-") ? .redactedText : nil
}

private func debugReportCriticalLogTreatment(_ name: String) -> DebugReportTreatment? {
    return name.hasPrefix("critlog-") ? .unchanged : nil
}

private func debugReportProfileTreatment(_ name: String) -> DebugReportTreatment? {
    return name.hasPrefix("log-") ? .unchanged : nil
}

// MARK: - Generated texts

/// "[title]" and one "name = value" line per stored property of a settings value.
func debugReportMirrorLines(_ title: String, _ value: Any) -> [String] {
    var lines = ["[\(title)]"]
    for child in Mirror(reflecting: value).children {
        guard let label = child.label else {
            continue
        }
        lines.append("\(label) = \(String(describing: child.value))")
    }
    lines.append("")
    return lines
}

/// The settings that change how the app behaves: the logging switches, Debug Settings' experiments, the network engine,
/// Nanogram's feature switches.
func debugReportSettingsText(logToFile: Bool, logToConsole: Bool, redactSensitiveData: Bool, logNetworkDumps: Bool, experimental: ExperimentalUISettings, networkEngine: NetworkEngineSettings, nanogram: NanogramFeaturesSettings) -> String {
    var lines = ["[LoggingSettings]", "logToFile = \(logToFile)", "logToConsole = \(logToConsole)", "redactSensitiveData = \(redactSensitiveData)", "logNetworkDumps = \(logNetworkDumps)", ""]
    lines.append(contentsOf: debugReportMirrorLines("ExperimentalUISettings", experimental))
    lines.append(contentsOf: debugReportMirrorLines("NetworkEngineSettings", networkEngine))
    lines.append(contentsOf: debugReportMirrorLines("NanogramFeaturesSettings", nanogram))
    return lines.joined(separator: "\n")
}

/// The size of a folder in bytes from one `dirstat_np` call, which APFS answers from its own bookkeeping without
/// walking the files (the same call TelegramCore uses for its cache statistics). 0 when the call fails.
func debugReportDirectorySize(_ path: String) -> Int64 {
    var stat = darwin_dirstat()
    var result = dirstat_np(path, 1, &stat, MemoryLayout<darwin_dirstat>.size)
    if result == -1 {
        result = dirstat_np(path, 0, &stat, MemoryLayout<darwin_dirstat>.size)
    }
    return result == -1 ? 0 : Int64(stat.total_size)
}

/// How much room the device has and what the folders of the app data take. `basePath` is the telegram-data folder
/// (the accounts live in `basePath/account-*`). Folders are listed two levels deep, each with its total size from one
/// cheap call; nothing is walked below that, because the media cache can hold millions of files. The sandbox Documents
/// and Caches folders and the database files of every account are listed too.
func debugReportStorageText(basePath: String, containerPath: String, sandboxPaths: [(String, String)] = debugReportSandboxPaths()) -> String {
    var lines: [String] = []
    if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()) {
        let total = (attributes[.systemSize] as? NSNumber)?.int64Value ?? 0
        let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        lines.append("Device storage: \(debugReportSizeText(total)) total, \(debugReportSizeText(free)) free")
    }
    lines.append("Folder sizes are the total bytes under the folder; files show their own size. Folders are listed two levels deep.")
    lines.append("")
    for (label, path) in sandboxPaths + [("App group container", containerPath)] {
        lines.append("\(label): \(debugReportSizeText(debugReportDirectorySize(path)))")
    }
    lines.append("")
    lines.append("telegram-data:")
    let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey]
    func list(_ path: String, indent: String, depth: Int) {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path, isDirectory: true), includingPropertiesForKeys: keys, options: []) else {
            return
        }
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if lines.count > 800 {
                return
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                lines.append("\(indent)\(url.lastPathComponent)/: \(debugReportDirectorySize(url.path))")
                if depth == 0 {
                    list(url.path, indent: indent + "  ", depth: depth + 1)
                }
            } else {
                lines.append("\(indent)\(url.lastPathComponent): \(Int64(values?.fileSize ?? 0))")
            }
        }
    }
    list(basePath, indent: "  ", depth: 0)
    for (label, account) in debugReportAccountDirectories(basePath: basePath) {
        let database = account + "/postbox/db"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: database) {
            lines.append("")
            lines.append("\(label) database files:")
            for name in names.sorted() {
                let size = ((try? FileManager.default.attributesOfItem(atPath: database + "/" + name))?[.size] as? NSNumber)?.int64Value ?? 0
                lines.append("  \(name): \(size)")
            }
        }
    }
    lines.append("")
    return lines.joined(separator: "\n")
}

/// The sandbox Documents and Caches folders, as the old storage statistics listed them.
func debugReportSandboxPaths() -> [(String, String)] {
    var result: [(String, String)] = []
    if let documents = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first {
        result.append(("Documents", documents))
    }
    if let caches = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first {
        result.append(("System Cache", caches))
    }
    return result
}

// MARK: - Collecting

/// What the preparation reads from the app before it goes to the files.
private struct DebugReportInputs {
    var appLogs: [(String, String)]
    var appCriticalLogs: [(String, String)]
    var settingsText: String
    var watch: (files: [WatchReportFile], created: Date?, line: String)
}

/// The sources outside the app logger: folders on disk, the stores, and generated texts. Runs on the preparation queue.
private func debugReportCollectSources(sharedContext: SharedAccountContext, context: AccountContext?, inputs: DebugReportInputs, messageInfo: String?, now: Date) -> [DebugReportSource] {
    var sources: [DebugReportSource] = []
    let basePath = sharedContext.basePath
    let info = debugReportCurrentInfo(sharedContext: sharedContext, context: context)
    sources.append(DebugReportSource(section: .info, name: "device-and-app.txt", text: debugReportInfoText(info), modified: now))
    if let messageInfo, !messageInfo.isEmpty {
        sources.append(DebugReportSource(section: .info, name: "message-info.txt", text: messageInfo, modified: now))
    }
    sources.append(DebugReportSource(section: .settings, name: "settings.txt", text: inputs.settingsText, modified: now))
    sources.append(DebugReportSource(section: .storage, name: "storage.txt", text: debugReportStorageText(basePath: basePath, containerPath: sharedContext.applicationBindings.containerPath), modified: now))
    sources.append(DebugReportSource(section: .energy, name: "energy.txt", text: DebugEnergy.reportText(), modified: now))

    if let reports = try? CrashReportStore.shared.reports() {
        for report in reports {
            sources.append(DebugReportSource(section: .crashes, name: "crash-\(report.id.prefix(12)).txt", text: report.text, treatment: .plainText, modified: report.receivedAt))
            sources.append(DebugReportSource(section: .crashes, name: "crash-\(report.id.prefix(12)).json", text: String(decoding: report.diagnosticJSON, as: UTF8.self), treatment: .plainText, modified: report.receivedAt))
        }
    }

    // MetricKit: diagnostics (crashes, hangs, CPU and disk-write exceptions) apart from the daily metrics.
    let metricFiles = MetricReportStore.shared.reports().map { ($0.name, $0.path) }
    sources.append(contentsOf: debugReportFileSources(section: .metricKitDiagnostics, files: metricFiles.filter { $0.0.hasPrefix("diagnostics-") }, treatment: .unchanged))
    var metrics = metricFiles.filter { !$0.0.hasPrefix("diagnostics-") }
    if let reporter = DiskWriteAccountingReporting.current, let ledgerPath = DiskWriteAccountingReporting.ledgerPath {
        reporter.report(reason: "export")
        if FileManager.default.fileExists(atPath: ledgerPath) {
            metrics.append(("disk-writes.json", ledgerPath))
        }
        // The ledger's launch and resume histograms as text, split by app build (a day with an update mixes two).
        sources.append(DebugReportSource(section: .energy, name: "first-frame.txt", text: LaunchHistogram.reportText(reporter.currentLedger()), modified: now))
    }
    sources.append(contentsOf: debugReportFileSources(section: .metricKit, files: metrics, treatment: .unchanged))

    // The logs of the app (flushed by the logger) and of every extension.
    sources.append(contentsOf: debugReportFileSources(section: .appLogs, files: inputs.appLogs, treatment: .redactedText))
    sources.append(contentsOf: debugReportFileSources(section: .criticalLogs, files: inputs.appCriticalLogs, treatment: .unchanged, namePrefix: "app-"))
    let extensionLogs: [(section: DebugReportSection, type: String, critical: String)] = [
        (.notificationLogs, "notification-logs", "nse-"),
        (.shareLogs, "share-logs", "share-"),
        (.otherExtensionLogs, "broadcast-logs", "broadcast-"),
        (.otherExtensionLogs, "siri-logs", "siri-"),
        (.otherExtensionLogs, "widget-logs", "widget-"),
        (.otherExtensionLogs, "notificationcontent-logs", "notificationcontent-")
    ]
    for (section, type, criticalPrefix) in extensionLogs {
        let directory = basePath + "/logs/" + type
        sources.append(contentsOf: debugReportDirectorySources(section: section, directory: directory, namePrefix: section == .otherExtensionLogs ? type + "-" : "", treatmentFor: debugReportTextLogTreatment))
        sources.append(contentsOf: debugReportDirectorySources(section: .criticalLogs, directory: directory, namePrefix: criticalPrefix, treatmentFor: debugReportCriticalLogTreatment))
    }
    sources.append(contentsOf: debugReportDirectorySources(section: .cpuProfiles, directory: basePath + "/logs/profile-logs", treatmentFor: debugReportProfileTreatment))

    // Call logs and their stats of every account on the device, not only the active one.
    for (label, account) in debugReportAccountDirectories(basePath: basePath) {
        sources.append(contentsOf: debugReportDirectorySources(section: .callLogs, directory: account + "/calls", namePrefix: label + "-", treatmentFor: debugReportCallLogTreatment))
        sources.append(contentsOf: debugReportDirectorySources(section: .groupCallLogs, directory: account + "/group-calls", namePrefix: label + "-", treatmentFor: debugReportGroupCallLogTreatment))
    }

    sources.append(contentsOf: debugReportWatchSources(files: inputs.watch.files, created: inputs.watch.created ?? now))
    return sources
}

/// The paired watch's part: its files (or nothing) and the README line that says where they came from.
private func debugReportWatchSignal() -> Signal<(files: [WatchReportFile], created: Date?, line: String), NoError> {
    return Signal { subscriber in
        WatchReportClient.shared.fetch { result in
            subscriber.putNext((result.files, result.created, result.statusLine))
            subscriber.putCompletion()
        }
        return EmptyDisposable
    }
}

func debugReportWatchSources(files: [WatchReportFile], created: Date?) -> [DebugReportSource] {
    return files.map { DebugReportSource(section: .watch, name: $0.name, text: $0.text, modified: created ?? Date()) }
}

/// The prepare step of "Send Report": one zip with a README, written as a stream on the preparation queue. `messageInfo`
/// is added as `info/message-info.txt` (the chat message menu's entry names the media it was started from).
func debugReportPrepare(sharedContext: SharedAccountContext, context: AccountContext?, messageInfo: String? = nil) -> (URL, DebugLogExportSpec, DebugLogExportProgress) -> Signal<[DebugLogExportFile], NoError> {
    return { directory, spec, progress in
        let settingsSignal = sharedContext.accountManager.sharedData(keys: Set([SharedDataKeys.loggingSettings, ApplicationSpecificSharedDataKeys.experimentalUISettings, SharedDataKeys.networkEngineSettings]))
        |> take(1)
        |> map { sharedData -> String in
            let logging = sharedData.entries[SharedDataKeys.loggingSettings]?.get(LoggingSettings.self) ?? LoggingSettings.defaultSettings
            let experimental = sharedData.entries[ApplicationSpecificSharedDataKeys.experimentalUISettings]?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
            let networkEngine = sharedData.entries[SharedDataKeys.networkEngineSettings]?.get(NetworkEngineSettings.self) ?? NetworkEngineSettings.defaultSettings
            return debugReportSettingsText(logToFile: logging.logToFile, logToConsole: logging.logToConsole, redactSensitiveData: logging.redactSensitiveData, logNetworkDumps: logging.logNetworkDumps, experimental: experimental, networkEngine: networkEngine, nanogram: NanogramFeaturesSettings.current.with { $0 })
        }
        return combineLatest(
            Logger.shared.collectLogs() |> take(1),
            Logger.shared.collectShortLogFiles() |> take(1),
            settingsSignal,
            debugReportWatchSignal()
        )
        |> take(1)
        |> deliverOn(debugLogExportPreparationQueue())
        |> map { appLogs, appCriticalLogs, settingsText, watch -> [DebugLogExportFile] in
            let created = Date()
            let inputs = DebugReportInputs(appLogs: appLogs, appCriticalLogs: appCriticalLogs, settingsText: settingsText, watch: watch)
            let sources = debugReportCollectSources(sharedContext: sharedContext, context: context, inputs: inputs, messageInfo: messageInfo, now: created)
            let plan = debugReportPlan(sources: sources, now: created)
            let info = debugReportCurrentInfo(sharedContext: sharedContext, context: context)
            let logLine = debugReportLogLine(logToFile: info.logToFile, sources: sources)
            let archive = directory.appendingPathComponent("\(spec.fileBaseName).zip")
            progress.update(DebugLogExportProgress.State(fraction: 0.0, filesDone: 0, filesTotal: plan.entries.count))
            let result = debugReportWriteArchive(plan: plan, archivePath: archive.path, rootName: spec.fileBaseName, makeManifest: { written in
                return debugReportManifest(infoLines: debugReportInfoLines(info), logLine: logLine, watchLine: watch.line, plan: plan, result: written, created: created)
            }, progress: { update in
                progress.update(DebugLogExportProgress.State(fraction: update.fraction, filesDone: update.filesDone, filesTotal: update.filesTotal))
            }, isCancelled: {
                return progress.isCancelled
            })
            guard let result, !result.isCancelled else {
                return []
            }
            return [DebugLogExportFile(name: archive.lastPathComponent, path: archive.path, mimeType: "application/zip")]
        }
    }
}

/// Starts "Send Report" from a screen with an account: where to send it is asked next (a chat, an email or another app).
/// `messageInfo` is a line about what started it (the chat message menu), added to the report.
public func triggerDebugSendReportUI(context: AccountContext, messageInfo: String? = nil, pushController: @escaping (ViewController) -> Void) {
    let host = DebugLogExportHost(sharedContext: context.sharedContext, context: context, present: { [weak context] controller in
        context?.sharedContext.mainWindow?.present(controller, on: .root)
    }, push: pushController, rootViewController: { [weak context] in
        return context?.sharedContext.mainWindow?.hostView.containerView.window?.rootViewController
    })
    presentDebugLogExport(host: host, prepare: debugReportPrepare(sharedContext: context.sharedContext, context: context, messageInfo: messageInfo))
}
