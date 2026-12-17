import Foundation
import BackgroundTasks
import AVFAudio
import UIKit
import SwiftSignalKit
import TelegramCore
import TelegramCallsUI
import AccountContext
import UniversalMediaPlayer
import TelegramAudio
import TelegramPresentationData
import BackgroundDiagnostics
import DiskWriteAccounting
import DebugSettingsUI

private struct AccountTasks {
    let stateSynchronization: Bool
    let importantTasks: AccountRunningImportantTasks
    let backgroundLocation: Bool
    let backgroundDownloads: Bool
    let backgroundAudio: Bool
    let activeCalls: Bool
    let watchTasks: Bool
    let userInterfaceInUse: Bool
    
    var isEmpty: Bool {
        if self.stateSynchronization {
            return false
        }
        if !self.importantTasks.isEmpty {
            return false
        }
        if self.backgroundLocation {
            return false
        }
        if self.backgroundDownloads {
            return false
        }
        if self.backgroundAudio {
            return false
        }
        if self.activeCalls {
            return false
        }
        if self.watchTasks {
            return false
        }
        if self.userInterfaceInUse {
            return false
        }
        return true
    }
}

private let backgroundTaskSubmissionDelay: Double = 10.0

private struct PendingMediaUploadKey: Hashable {
    let accountId: AccountRecordId
    let messageId: EngineMessage.Id
}

private struct PendingStoryUploadKey: Hashable {
    let accountId: AccountRecordId
    let stableId: Int32
}

public final class SharedWakeupManager {
    private let beginBackgroundTask: (String, @escaping () -> Void) -> UIBackgroundTaskIdentifier?
    private let endBackgroundTask: (UIBackgroundTaskIdentifier) -> Void
    private let backgroundTimeRemaining: () -> Double
    private let acquireIdleExtension: () -> Disposable?
    
    private var enableBackgroundTasks: Bool = false
    private let presentationData: () -> PresentationData?
    
    private var inForeground: Bool = false
    private var hasActiveAudioSession: Bool = false
    private var activeExplicitExtensionTimer: SwiftSignalKit.Timer?
    private var activeExplicitExtensionTask: UIBackgroundTaskIdentifier?
    private var allowBackgroundTimeExtensionDeadline: Double?
    private var allowBackgroundTimeExtensionDeadlineTimer: SwiftSignalKit.Timer?
    /// Held while `allowBackgroundTimeExtension`'s window keeps transactions enabled, so no write runs without a
    /// background task (a push's completion handler can be called long before the window closes).
    private var transactionWindowTask: UIBackgroundTaskIdentifier?
    private var isInBackgroundExtension: Bool = false
    /// Ends background tasks and push/fetch completions only after database writes stopped (0xdead10cc).
    private var taskRelease: BackgroundTaskRelease?
    /// Tasks begun through `beginManagedBackgroundTask` that `releaseBackgroundTask` is draining: their expiration
    /// ends them at once (a task held past its expiration is a task-timeout kill).
    private var releasingTasks: [UIBackgroundTaskIdentifier: BackgroundTaskRelease.Drain] = [:]
    
    private var accountSettingsDisposable: Disposable?
    private var inForegroundDisposable: Disposable?
    private var hasActiveAudioSessionDisposable: Disposable?
    private var tasksDisposable: Disposable?
    private var pendingMediaUploadsDisposable: Disposable?
    private var pendingStoryUploadsDisposable: Disposable?
    private var currentTask: (UIBackgroundTaskIdentifier, Double, SwiftSignalKit.Timer)?
    private var currentExternalCompletion: (() -> Void, SwiftSignalKit.Timer)?
    /// `systemUptime` by which the current push completion must have been called (its handler's own deadline).
    private var currentExternalCompletionDeadline: Double?
    private var currentExternalCompletionValidationTimer: SwiftSignalKit.Timer?
    
    private var managedPausedInBackgroundPlayer: Disposable?
    private var keepIdleDisposable: Disposable?
    private var silenceAudioRenderer: MediaPlayerAudioRenderer?
    
    /// Its database is gated like the account ones (see `pauseTransactions`).
    private let accountManager: AccountManager<TelegramAccountManagerTypes>?
    private var accountsAndTasks: [(Account, Bool, AccountTasks)] = []
    /// What `updateAccounts` last decided: whether database transactions stay enabled.
    private var transactionsEnabled = true
    
    private var pendingMediaUploadsByKey: [PendingMediaUploadKey: Float] = [:]
    private var backgroundProcessingTaskProgressByKey: [PendingMediaUploadKey: Float] = [:]
    private var nextBackgroundProcessingTaskId: Int = 0
    /// True while the nightly cleanup BGProcessingTask runs (see `beginCleanupProcessingTask`).
    private var cleanupProcessingTaskActive = false
    private var backgroundProcessingTaskId: String?
    private var backgroundProcessingTaskLaunched: Bool = false
    private var backgroundProcessingTaskCancellationRequestedByApp: Bool = false
    private var pendingBackgroundProcessingTaskTimer: SwiftSignalKit.Timer?

    private var pendingStoryUploadsByKey: [PendingStoryUploadKey: Float] = [:]
    private var pendingStoryUploadStatusesByKey: [PendingStoryUploadKey: PendingStoryUploadStatus] = [:]
    private var backgroundStoryProcessingTaskProgressByKey: [PendingStoryUploadKey: Float] = [:]
    private var nextBackgroundStoryProcessingTaskId: Int = 0
    private var backgroundStoryProcessingTaskId: String?
    private var backgroundStoryProcessingTaskLaunched: Bool = false
    private var backgroundStoryProcessingTaskCancellationRequestedByApp: Bool = false
    private var pendingBackgroundStoryProcessingTaskTimer: SwiftSignalKit.Timer?

    public init(beginBackgroundTask: @escaping (String, @escaping () -> Void) -> UIBackgroundTaskIdentifier?, endBackgroundTask: @escaping (UIBackgroundTaskIdentifier) -> Void, backgroundTimeRemaining: @escaping () -> Double, acquireIdleExtension: @escaping () -> Disposable?, activeAccounts: Signal<(primary: Account?, accounts: [(AccountRecordId, Account)]), NoError>, accountManager: AccountManager<TelegramAccountManagerTypes>?, liveLocationPolling: Signal<AccountRecordId?, NoError>, watchTasks: Signal<AccountRecordId?, NoError>, inForeground: Signal<Bool, NoError>, hasActiveAudioSession: Signal<Bool, NoError>, notificationManager: SharedNotificationManager?, mediaManager: MediaManager, callManager: PresentationCallManager?, accountUserInterfaceInUse: @escaping (AccountRecordId) -> Signal<Bool, NoError>, presentationData: @escaping () -> PresentationData?) {
        assert(Queue.mainQueue().isCurrent())
        
        self.beginBackgroundTask = beginBackgroundTask
        self.endBackgroundTask = endBackgroundTask
        self.backgroundTimeRemaining = backgroundTimeRemaining
        self.acquireIdleExtension = acquireIdleExtension
        self.presentationData = presentationData
        self.accountManager = accountManager
        
        self.taskRelease = BackgroundTaskRelease(pauseWrites: { [weak self] paused in
            self?.pauseTransactions(paused)
        }, schedule: { delay, action in
            Queue.mainQueue().after(delay, action)
        })
        
        #if !targetEnvironment(macCatalyst)
        self.accountSettingsDisposable = (activeAccounts
        |> mapToSignal { activeAccounts -> Signal<Bool, NoError> in
            guard let account = activeAccounts.primary else {
                return .single(false)
            }
            return account.postbox.transaction { transaction -> Bool in
                guard let data = currentAppConfiguration(transaction: transaction).data else {
                    return false
                }
                if data["ios_killswitch_disable_bgtasks"] != nil {
                    return false
                }
                return true
            }
        }
        |> deliverOnMainQueue
        |> distinctUntilChanged).startStrict(next: { [weak self] isEnabled in
            guard let self else {
                return
            }
            self.enableBackgroundTasks = isEnabled
        })
        #endif
        
        self.inForegroundDisposable = (inForeground
        |> deliverOnMainQueue).startStrict(next: { [weak self] value in
            guard let strongSelf = self else {
                return
            }
            strongSelf.inForeground = value
            // In the short log: with "Log to File" off it is what dates a background kill.
            Logger.shared.shortLog("Wakeup", "app \(value ? "foreground" : "background")")
            if value {
                strongSelf.activeExplicitExtensionTimer?.invalidate()
                strongSelf.activeExplicitExtensionTimer = nil
                if let activeExplicitExtensionTask = strongSelf.activeExplicitExtensionTask {
                    strongSelf.activeExplicitExtensionTask = nil
                    strongSelf.endBackgroundTask(activeExplicitExtensionTask)
                }
                strongSelf.allowBackgroundTimeExtensionDeadlineTimer?.invalidate()
                strongSelf.allowBackgroundTimeExtensionDeadlineTimer = nil
                // In the foreground nothing suspends the app: the window's task can end at once.
                if let transactionWindowTask = strongSelf.transactionWindowTask {
                    strongSelf.transactionWindowTask = nil
                    strongSelf.endBackgroundTask(transactionWindowTask)
                }
                strongSelf.pendingBackgroundProcessingTaskTimer?.invalidate()
                strongSelf.pendingBackgroundProcessingTaskTimer = nil
                strongSelf.pendingBackgroundStoryProcessingTaskTimer?.invalidate()
                strongSelf.pendingBackgroundStoryProcessingTaskTimer = nil
            }
            #if !targetEnvironment(macCatalyst)
            strongSelf.updateBackgroundProcessingTaskStateFromPendingMediaUploads()
            strongSelf.updateBackgroundProcessingTaskStateFromPendingStoryUploads()
            #endif
            strongSelf.checkTasks()
        })
        
        self.hasActiveAudioSessionDisposable = (hasActiveAudioSession
        |> deliverOnMainQueue).startStrict(next: { [weak self] value in
            guard let strongSelf = self else {
                return
            }
            let audioEnded = strongSelf.hasActiveAudioSession && !value
            strongSelf.hasActiveAudioSession = value
            if audioEnded && !strongSelf.inForeground {
                strongSelf.drainAfterAudioEnded()
            } else {
                strongSelf.checkTasks()
            }
        })
        
        // Wait a moment before dropping: when a playlist moves on to its next item, the finished item
        // reports paused until the next one starts, and dropping right away closed the audio output
        // between two items (on CarPlay with the device locked, the next item then stayed silent).
        self.managedPausedInBackgroundPlayer = (combineLatest(queue: .mainQueue(), mediaManager.activeGlobalMediaPlayerAccountId, inForeground)
        |> mapToSignal { accountAndActive, inForeground -> Signal<Void, NoError> in
            if !inForeground, let accountAndActive = accountAndActive, !accountAndActive.1 {
                return .single(Void()) |> delay(0.5, queue: .mainQueue())
            } else {
                return .complete()
            }
        }).startStrict(next: { [weak mediaManager] _ in
            guard let mediaManager = mediaManager else {
                return
            }
            mediaManager.audioSession.dropAll()
        })
        
        self.tasksDisposable = (activeAccounts
        |> deliverOnMainQueue
        |> mapToSignal { primary, accounts -> Signal<[(Account, Bool, AccountTasks)], NoError> in
            let signals: [Signal<(Account, Bool, AccountTasks), NoError>] = accounts.map { _, account in
                let hasActiveMedia = mediaManager.activeGlobalMediaPlayerAccountId
                |> map { idAndStatus -> Bool in
                    if let (id, isPlaying) = idAndStatus {
                        return id == account.id && isPlaying
                    } else {
                        return false
                    }
                }
                |> distinctUntilChanged
                let isPlayingBackgroundAudio = combineLatest(queue: .mainQueue(), hasActiveMedia, hasActiveAudioSession)
                |> map { hasActiveMedia, hasActiveAudioSession -> Bool in
                    return hasActiveMedia && hasActiveAudioSession
                }
                |> distinctUntilChanged
                
                let hasActiveCalls = (callManager?.currentCallSignal ?? .single(nil))
                |> map { call in
                    return call?.context.account.id == account.id
                }
                |> distinctUntilChanged
                
                let hasActiveGroupCalls = (callManager?.currentGroupCallSignal ?? .single(nil))
                |> map { call -> Bool in
                    guard let call else {
                        return false
                    }
                    switch call {
                    case let .conferenceSource(conferenceSource):
                        return conferenceSource.context.account.id == account.id
                    case let .group(groupCall):
                        return groupCall.accountContext.account.id == account.id
                    }
                }
                |> distinctUntilChanged
                
                let keepUpdatesForCalls = combineLatest(queue: .mainQueue(), hasActiveCalls, hasActiveGroupCalls)
                |> map { hasActiveCalls, hasActiveGroupCalls -> Bool in
                    return hasActiveCalls || hasActiveGroupCalls
                }
                |> distinctUntilChanged
                
                let isPlayingBackgroundActiveCall = combineLatest(queue: .mainQueue(), hasActiveCalls, hasActiveGroupCalls, hasActiveAudioSession)
                |> map { hasActiveCalls, hasActiveGroupCalls, hasActiveAudioSession -> Bool in
                    return (hasActiveCalls || hasActiveGroupCalls) && hasActiveAudioSession
                }
                |> distinctUntilChanged
                
                let hasActiveAudio = combineLatest(queue: .mainQueue(), isPlayingBackgroundAudio, isPlayingBackgroundActiveCall)
                |> map { isPlayingBackgroundAudio, isPlayingBackgroundActiveCall in
                    return isPlayingBackgroundAudio || isPlayingBackgroundActiveCall
                }
                |> distinctUntilChanged
                
                let hasActiveLiveLocationPolling = liveLocationPolling
                |> map { id in
                    return id == account.id
                }
                |> distinctUntilChanged
                
                let hasWatchTasks = watchTasks
                |> map { id in
                    return id == account.id
                }
                |> distinctUntilChanged
                
                let userInterfaceInUse = accountUserInterfaceInUse(account.id)
                
                return combineLatest(queue: .mainQueue(), account.importantTasksRunning, notificationManager?.isPollingState(accountId: account.id) ?? .single(false), hasActiveAudio, keepUpdatesForCalls, hasActiveLiveLocationPolling, hasWatchTasks, userInterfaceInUse)
                |> map { importantTasksRunning, isPollingState, hasActiveAudio, keepUpdatesForCalls, hasActiveLiveLocationPolling, hasWatchTasks, userInterfaceInUse -> (Account, Bool, AccountTasks) in
                    return (account, primary?.id == account.id, AccountTasks(stateSynchronization: isPollingState, importantTasks: importantTasksRunning, backgroundLocation: hasActiveLiveLocationPolling, backgroundDownloads: false, backgroundAudio: hasActiveAudio, activeCalls: keepUpdatesForCalls, watchTasks: hasWatchTasks, userInterfaceInUse: userInterfaceInUse))
                }
            }
            return combineLatest(signals)
        }
        |> deliverOnMainQueue).startStrict(next: { [weak self] accountsAndTasks in
            guard let strongSelf = self else {
                return
            }
            strongSelf.accountsAndTasks = accountsAndTasks
            strongSelf.checkTasks()
        })
        
        #if !targetEnvironment(macCatalyst)
        self.pendingMediaUploadsDisposable = (activeAccounts
        |> deliverOnMainQueue
        |> mapToSignal { _, accounts -> Signal<[PendingMediaUploadKey: Float], NoError> in
            if accounts.isEmpty {
                return .single([:])
            }
            let signals: [Signal<[PendingMediaUploadKey: Float], NoError>] = accounts.map { accountId, account in
                return account.pendingMessageManager.pendingMediaUploads
                |> map { pendingMediaUploads in
                    var result: [PendingMediaUploadKey: Float] = [:]
                    result.reserveCapacity(pendingMediaUploads.count)
                    for (messageId, progress) in pendingMediaUploads {
                        result[PendingMediaUploadKey(accountId: accountId, messageId: messageId)] = progress
                    }
                    return result
                }
            }
            return combineLatest(signals)
            |> map { values in
                var result: [PendingMediaUploadKey: Float] = [:]
                for value in values {
                    for (key, progress) in value {
                        result[key] = progress
                    }
                }
                return result
            }
        }
        |> distinctUntilChanged
        |> deliverOnMainQueue).startStrict(next: { [weak self] pendingMediaUploadsByKey in
            guard let strongSelf = self else {
                return
            }
            strongSelf.pendingMediaUploadsByKey = pendingMediaUploadsByKey
            strongSelf.updateBackgroundProcessingTaskStateFromPendingMediaUploads()
        })
        
        self.pendingStoryUploadsDisposable = (activeAccounts
        |> deliverOnMainQueue
        |> mapToSignal { _, accounts -> Signal<[PendingStoryUploadKey: PendingStoryUploadStatus], NoError> in
            if accounts.isEmpty {
                return .single([:])
            }
            let signals: [Signal<[PendingStoryUploadKey: PendingStoryUploadStatus], NoError>] = accounts.map { accountId, account in
                return TelegramEngine(account: account).messages.pendingStoryUploadStatuses()
                |> map { pendingStoryUploadStatuses in
                    var result: [PendingStoryUploadKey: PendingStoryUploadStatus] = [:]
                    result.reserveCapacity(pendingStoryUploadStatuses.count)
                    for (stableId, status) in pendingStoryUploadStatuses {
                        result[PendingStoryUploadKey(accountId: accountId, stableId: stableId)] = status
                    }
                    return result
                }
            }
            return combineLatest(signals)
            |> map { values in
                var result: [PendingStoryUploadKey: PendingStoryUploadStatus] = [:]
                for value in values {
                    for (key, status) in value {
                        result[key] = status
                    }
                }
                return result
            }
        }
        |> distinctUntilChanged
        |> deliverOnMainQueue).startStrict(next: { [weak self] pendingStoryUploadStatusesByKey in
            guard let strongSelf = self else {
                return
            }
            strongSelf.pendingStoryUploadStatusesByKey = pendingStoryUploadStatusesByKey
            
            var pendingStoryUploadsByKey: [PendingStoryUploadKey: Float] = [:]
            pendingStoryUploadsByKey.reserveCapacity(pendingStoryUploadStatusesByKey.count)
            for (key, status) in pendingStoryUploadStatusesByKey {
                pendingStoryUploadsByKey[key] = status.progress
            }
            strongSelf.pendingStoryUploadsByKey = pendingStoryUploadsByKey
            strongSelf.updateBackgroundProcessingTaskStateFromPendingStoryUploads()
        })
        #endif
    }
    
    deinit {
        self.accountSettingsDisposable?.dispose()
        self.inForegroundDisposable?.dispose()
        self.hasActiveAudioSessionDisposable?.dispose()
        self.tasksDisposable?.dispose()
        self.pendingMediaUploadsDisposable?.dispose()
        self.pendingStoryUploadsDisposable?.dispose()
        self.managedPausedInBackgroundPlayer?.dispose()
        self.keepIdleDisposable?.dispose()
        self.pendingBackgroundProcessingTaskTimer?.invalidate()
        self.pendingBackgroundStoryProcessingTaskTimer?.invalidate()
        if let (taskId, _, timer) = self.currentTask {
            timer.invalidate()
            self.endBackgroundTask(taskId)
        }
    }
    
    // Continued-processing tasks for media and story uploads are available only on iOS.
    #if !targetEnvironment(macCatalyst)
    private func updateBackgroundProcessingTaskStateFromPendingMediaUploads() {
        if !self.enableBackgroundTasks {
            return
        }
        
        let shouldHaveTask = !self.pendingMediaUploadsByKey.isEmpty && !self.inForeground
        let hadTask = self.backgroundProcessingTaskId != nil

        if shouldHaveTask {
            if !hadTask && self.pendingBackgroundProcessingTaskTimer == nil {
                let timer = SwiftSignalKit.Timer(timeout: backgroundTaskSubmissionDelay, repeat: false, completion: { [weak self] in
                    guard let self else {
                        return
                    }
                    self.pendingBackgroundProcessingTaskTimer = nil
                    self.startBackgroundProcessingTaskIfNeeded()
                }, queue: .mainQueue())
                self.pendingBackgroundProcessingTaskTimer = timer
                timer.start()
            }
        } else {
            self.pendingBackgroundProcessingTaskTimer?.invalidate()
            self.pendingBackgroundProcessingTaskTimer = nil

            if let backgroundProcessingTaskId = self.backgroundProcessingTaskId {
                if !self.backgroundProcessingTaskCancellationRequestedByApp {
                    self.backgroundProcessingTaskCancellationRequestedByApp = true
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundProcessingTaskId)
                    Logger.shared.log("Wakeup", "Requested BG task cancellation by app: \(backgroundProcessingTaskId)")
                }

                if !self.backgroundProcessingTaskLaunched {
                    self.backgroundProcessingTaskId = nil
                    self.backgroundProcessingTaskProgressByKey = [:]
                    self.backgroundProcessingTaskCancellationRequestedByApp = false
                    self.checkTasks()
                }
            }
        }
    }
    
    private func updateBackgroundProcessingTaskStateFromPendingStoryUploads() {
        if !self.enableBackgroundTasks {
            return
        }
        
        let shouldHaveTask = !self.pendingStoryUploadStatusesByKey.isEmpty && !self.inForeground
        let hadTask = self.backgroundStoryProcessingTaskId != nil

        if shouldHaveTask {
            if !hadTask && self.pendingBackgroundStoryProcessingTaskTimer == nil {
                let timer = SwiftSignalKit.Timer(timeout: backgroundTaskSubmissionDelay, repeat: false, completion: { [weak self] in
                    guard let self else {
                        return
                    }
                    self.pendingBackgroundStoryProcessingTaskTimer = nil
                    self.startBackgroundStoryProcessingTaskIfNeeded()
                }, queue: .mainQueue())
                self.pendingBackgroundStoryProcessingTaskTimer = timer
                timer.start()
            }
        } else {
            self.pendingBackgroundStoryProcessingTaskTimer?.invalidate()
            self.pendingBackgroundStoryProcessingTaskTimer = nil

            if let backgroundStoryProcessingTaskId = self.backgroundStoryProcessingTaskId {
                if !self.backgroundStoryProcessingTaskCancellationRequestedByApp {
                    self.backgroundStoryProcessingTaskCancellationRequestedByApp = true
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundStoryProcessingTaskId)
                    Logger.shared.log("Wakeup", "Requested story BG task cancellation by app: \(backgroundStoryProcessingTaskId)")
                }

                if !self.backgroundStoryProcessingTaskLaunched {
                    self.backgroundStoryProcessingTaskId = nil
                    self.backgroundStoryProcessingTaskProgressByKey = [:]
                    self.backgroundStoryProcessingTaskCancellationRequestedByApp = false
                    self.checkTasks()
                }
            }
        }
    }
    
    private func cancelUploadingMessagesForCurrentTask() {
        let keys = Array(self.pendingMediaUploadsByKey.keys)
        if keys.isEmpty {
            Logger.shared.log("Wakeup", "BG task external cancel: no pending uploads to delete")
            return
        }
        
        var messageIdsByAccount: [AccountRecordId: [EngineMessage.Id]] = [:]
        for key in keys {
            if messageIdsByAccount[key.accountId] == nil {
                messageIdsByAccount[key.accountId] = []
            }
            messageIdsByAccount[key.accountId]?.append(key.messageId)
        }
        
        for key in keys {
            self.pendingMediaUploadsByKey.removeValue(forKey: key)
        }
        
        Logger.shared.log("Wakeup", "BG task external cancel: deleting \(keys.count) uploading messages across \(messageIdsByAccount.count) accounts")
        
        for (accountId, messageIds) in messageIdsByAccount {
            guard let account = self.accountsAndTasks.first(where: { $0.0.id == accountId })?.0 else {
                Logger.shared.log("Wakeup", "BG task external cancel: missing account \(accountId.int64), skip \(messageIds.count) messages")
                continue
            }
            Logger.shared.log("Wakeup", "BG task external cancel: deleting \(messageIds.count) messages in account \(accountId.int64)")
            let _ = TelegramEngine(account: account).messages.deleteMessagesInteractively(messageIds: messageIds, type: .forLocalPeer).startStandalone()
        }
    }
    
    private func cancelUploadingStoriesForCurrentTask() {
        let keys = Array(self.pendingStoryUploadsByKey.keys)
        if keys.isEmpty {
            Logger.shared.log("Wakeup", "Story BG task external cancel: no pending uploads to cancel")
            return
        }
        
        var stableIdsByAccount: [AccountRecordId: [Int32]] = [:]
        for key in keys {
            if stableIdsByAccount[key.accountId] == nil {
                stableIdsByAccount[key.accountId] = []
            }
            stableIdsByAccount[key.accountId]?.append(key.stableId)
        }
        
        for key in keys {
            self.pendingStoryUploadsByKey.removeValue(forKey: key)
            self.pendingStoryUploadStatusesByKey.removeValue(forKey: key)
        }
        
        Logger.shared.log("Wakeup", "Story BG task external cancel: cancelling \(keys.count) uploading stories across \(stableIdsByAccount.count) accounts")
        
        for (accountId, stableIds) in stableIdsByAccount {
            guard let account = self.accountsAndTasks.first(where: { $0.0.id == accountId })?.0 else {
                Logger.shared.log("Wakeup", "Story BG task external cancel: missing account \(accountId.int64), skip \(stableIds.count) stories")
                continue
            }
            Logger.shared.log("Wakeup", "Story BG task external cancel: cancelling \(stableIds.count) stories in account \(accountId.int64)")
            let engineMessages = TelegramEngine(account: account).messages
            for stableId in stableIds {
                engineMessages.cancelStoryUpload(stableId: stableId)
            }
        }
    }
    
    private func startBackgroundProcessingTaskIfNeeded() {
        guard #available(iOS 26.0, *) else {
            return
        }
        guard !self.inForeground else {
            return
        }
        guard self.backgroundProcessingTaskId == nil else {
            return
        }
        guard let presentationData = self.presentationData() else {
            return
        }
        
        let baseAppBundleId = Bundle.main.bundleIdentifier!
        let uploadTaskId = "\(baseAppBundleId).upload.message\(self.nextBackgroundProcessingTaskId)"
        self.nextBackgroundProcessingTaskId += 1
        self.backgroundProcessingTaskProgressByKey = [:]
        self.backgroundProcessingTaskLaunched = false
        self.backgroundProcessingTaskCancellationRequestedByApp = false
        
        BGTaskScheduler.shared.register(forTaskWithIdentifier: uploadTaskId, using: nil, launchHandler: { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else {
                return
            }
            guard let self else {
                task.updateTitle(task.title, subtitle: presentationData.strings.BackgroundTasks_MediaFinished)
                task.setTaskCompleted(success: true)
                return
            }
            
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                if self.backgroundProcessingTaskId == task.identifier {
                    self.backgroundProcessingTaskLaunched = true
                }
            }
            
            var wasExpired = false
            
            task.expirationHandler = { [weak self] in
                wasExpired = true
                
                Queue.mainQueue().async {
                    guard let self else {
                        return
                    }
                    if self.backgroundProcessingTaskId == task.identifier {
                        let cancelledByApp = self.backgroundProcessingTaskCancellationRequestedByApp
                        self.backgroundProcessingTaskCancellationRequestedByApp = false
                        if cancelledByApp {
                            Logger.shared.log("Wakeup", "BG task expired after app cancellation: \(task.identifier)")
                        } else {
                            Logger.shared.log("Wakeup", "BG task expired externally, will delete uploading messages: \(task.identifier)")
                            self.cancelUploadingMessagesForCurrentTask()
                        }
                        self.backgroundProcessingTaskId = nil
                        self.backgroundProcessingTaskProgressByKey = [:]
                        self.backgroundProcessingTaskLaunched = false
                        self.checkTasks()
                        self.updateBackgroundProcessingTaskStateFromPendingMediaUploads()
                    } else if !self.backgroundProcessingTaskCancellationRequestedByApp {
                        Logger.shared.log("Wakeup", "Non-current BG task expired externally, will delete uploading messages: \(task.identifier)")
                        self.cancelUploadingMessagesForCurrentTask()
                        self.checkTasks()
                        self.updateBackgroundProcessingTaskStateFromPendingMediaUploads()
                    }
                }
            }
            
            let _ = Task { @MainActor [weak self] in
                guard let self else {
                    task.updateTitle(task.title, subtitle: presentationData.strings.BackgroundTasks_MediaFinished)
                    task.setTaskCompleted(success: true)
                    return
                }
                
                var foregroundCancellationRequested = false
                
                while true {
                    if wasExpired {
                        break
                    }
                    
                    if self.backgroundProcessingTaskId != task.identifier || self.pendingMediaUploadsByKey.isEmpty {
                        self.backgroundProcessingTaskProgressByKey = [:]
                        task.updateTitle(task.title, subtitle: presentationData.strings.BackgroundTasks_MediaFinished)
                        if self.backgroundProcessingTaskId == task.identifier {
                            self.backgroundProcessingTaskId = nil
                            self.backgroundProcessingTaskLaunched = false
                            self.backgroundProcessingTaskCancellationRequestedByApp = false
                            self.checkTasks()
                            self.updateBackgroundProcessingTaskStateFromPendingMediaUploads()
                        }
                        // Completing the task lets iOS suspend the app: writes stop first. A BG task's deadline is its
                        // own, not `backgroundTimeRemaining`: the completion cap.
                        self.releaseBackgroundTime(maximumWait: BackgroundTaskRelease.completionMaximumWait) {
                            task.setTaskCompleted(success: true)
                        }
                        return
                    }
                    
                    if self.inForeground {
                        if !foregroundCancellationRequested {
                            foregroundCancellationRequested = true
                            if !self.backgroundProcessingTaskCancellationRequestedByApp {
                                self.backgroundProcessingTaskCancellationRequestedByApp = true
                                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: task.identifier)
                                Logger.shared.log("Wakeup", "Requested BG task cancellation due to foreground: \(task.identifier)")
                            }
                            self.backgroundProcessingTaskProgressByKey = [:]
                        }
                        try await Task.sleep(for: .seconds(1.0))
                        continue
                    } else {
                        foregroundCancellationRequested = false
                    }
                    
                    if self.backgroundProcessingTaskId != task.identifier {
                        return
                    }
                    
                    var currentKeys = Set<PendingMediaUploadKey>()
                    for (key, progress) in self.pendingMediaUploadsByKey {
                        currentKeys.insert(key)
                        let clampedProgress = min(1.0, max(0.0, progress))
                        if let currentProgress = self.backgroundProcessingTaskProgressByKey[key] {
                            self.backgroundProcessingTaskProgressByKey[key] = max(currentProgress, clampedProgress)
                        } else {
                            self.backgroundProcessingTaskProgressByKey[key] = clampedProgress
                        }
                    }
                    for key in self.backgroundProcessingTaskProgressByKey.keys where !currentKeys.contains(key) {
                        self.backgroundProcessingTaskProgressByKey[key] = 1.0
                    }
                    
                    let progressPrecision: Int64 = 1000
                    let totalItemCount = max(1, self.backgroundProcessingTaskProgressByKey.count)
                    let totalUnitCount = Int64(totalItemCount) * progressPrecision
                    
                    var completedUnitCount: Int64 = 0
                    for progress in self.backgroundProcessingTaskProgressByKey.values {
                        completedUnitCount += Int64((progress * Float(progressPrecision)).rounded(.down))
                    }
                    completedUnitCount = min(totalUnitCount, max(0, completedUnitCount))
                    
                    task.progress.totalUnitCount = totalUnitCount
                    task.progress.completedUnitCount = completedUnitCount
                    
                    let title: String = presentationData.strings.BackgroundTasks_UploadingMedia(Int32(self.pendingMediaUploadsByKey.count))
                    if task.title != title {
                        task.updateTitle(title, subtitle: presentationData.strings.BackgroundTasks_MediaSubtitle)
                    }
                    
                    try await Task.sleep(for: .seconds(1.0))
                }
            }
        })
        
        let title: String = presentationData.strings.BackgroundTasks_UploadingMedia(Int32(self.pendingMediaUploadsByKey.count))
        
        let request = BGContinuedProcessingTaskRequest(
            identifier: uploadTaskId,
            title: title,
            subtitle: presentationData.strings.BackgroundTasks_MediaSubtitle
        )
        request.strategy = .fail
        
        do {
            try BGTaskScheduler.shared.submit(request)
            self.backgroundProcessingTaskId = uploadTaskId
            self.backgroundProcessingTaskLaunched = false
            self.checkTasks()
        } catch let e {
            Logger.shared.log("Wakeup", "BGTaskScheduler submit error: \(e)")
        }
    }
    
    private func startBackgroundStoryProcessingTaskIfNeeded() {
        guard #available(iOS 26.0, *) else {
            return
        }
        guard !self.inForeground else {
            return
        }
        guard self.backgroundStoryProcessingTaskId == nil else {
            return
        }
        guard let presentationData = self.presentationData() else {
            return
        }
        
        let baseAppBundleId = Bundle.main.bundleIdentifier!
        let uploadTaskId = "\(baseAppBundleId).upload.story\(self.nextBackgroundStoryProcessingTaskId)"
        self.nextBackgroundStoryProcessingTaskId += 1
        self.backgroundStoryProcessingTaskProgressByKey = [:]
        self.backgroundStoryProcessingTaskLaunched = false
        self.backgroundStoryProcessingTaskCancellationRequestedByApp = false
        
        BGTaskScheduler.shared.register(forTaskWithIdentifier: uploadTaskId, using: nil, launchHandler: { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else {
                return
            }
            guard let self else {
                task.updateTitle(task.title, subtitle: presentationData.strings.BackgroundTasks_StoryFinished)
                task.setTaskCompleted(success: true)
                return
            }
            
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                if self.backgroundStoryProcessingTaskId == task.identifier {
                    self.backgroundStoryProcessingTaskLaunched = true
                }
            }
            
            var wasExpired = false
            
            task.expirationHandler = { [weak self] in
                wasExpired = true
                
                Queue.mainQueue().async {
                    guard let self else {
                        return
                    }
                    if self.backgroundStoryProcessingTaskId == task.identifier {
                        let cancelledByApp = self.backgroundStoryProcessingTaskCancellationRequestedByApp
                        self.backgroundStoryProcessingTaskCancellationRequestedByApp = false
                        if cancelledByApp {
                            Logger.shared.log("Wakeup", "Story BG task expired after app cancellation: \(task.identifier)")
                        } else {
                            Logger.shared.log("Wakeup", "Story BG task expired externally, will cancel uploading stories: \(task.identifier)")
                            self.cancelUploadingStoriesForCurrentTask()
                        }
                        self.backgroundStoryProcessingTaskId = nil
                        self.backgroundStoryProcessingTaskProgressByKey = [:]
                        self.backgroundStoryProcessingTaskLaunched = false
                        self.checkTasks()
                        self.updateBackgroundProcessingTaskStateFromPendingStoryUploads()
                    } else if !self.backgroundStoryProcessingTaskCancellationRequestedByApp {
                        Logger.shared.log("Wakeup", "Non-current story BG task expired externally, will cancel uploading stories: \(task.identifier)")
                        self.cancelUploadingStoriesForCurrentTask()
                        self.checkTasks()
                        self.updateBackgroundProcessingTaskStateFromPendingStoryUploads()
                    }
                }
            }
            
            let _ = Task { @MainActor [weak self] in
                guard let self else {
                    task.updateTitle(task.title, subtitle: presentationData.strings.BackgroundTasks_StoryFinished)
                    task.setTaskCompleted(success: true)
                    return
                }
                
                var foregroundCancellationRequested = false
                var currentDisplayedTitle: String?
                var currentDisplayedSubtitle: String?
                
                while true {
                    if wasExpired {
                        break
                    }
                    
                    if self.backgroundStoryProcessingTaskId != task.identifier || self.pendingStoryUploadStatusesByKey.isEmpty {
                        self.backgroundStoryProcessingTaskProgressByKey = [:]
                        task.updateTitle(task.title, subtitle: presentationData.strings.BackgroundTasks_StoryFinished)
                        if self.backgroundStoryProcessingTaskId == task.identifier {
                            self.backgroundStoryProcessingTaskId = nil
                            self.backgroundStoryProcessingTaskLaunched = false
                            self.backgroundStoryProcessingTaskCancellationRequestedByApp = false
                            self.checkTasks()
                            self.updateBackgroundProcessingTaskStateFromPendingStoryUploads()
                        }
                        // Completing the task lets iOS suspend the app: writes stop first. A BG task's deadline is its
                        // own, not `backgroundTimeRemaining`: the completion cap.
                        self.releaseBackgroundTime(maximumWait: BackgroundTaskRelease.completionMaximumWait) {
                            task.setTaskCompleted(success: true)
                        }
                        return
                    }
                    
                    if self.inForeground {
                        if !foregroundCancellationRequested {
                            foregroundCancellationRequested = true
                            if !self.backgroundStoryProcessingTaskCancellationRequestedByApp {
                                self.backgroundStoryProcessingTaskCancellationRequestedByApp = true
                                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: task.identifier)
                                Logger.shared.log("Wakeup", "Requested story BG task cancellation due to foreground: \(task.identifier)")
                            }
                            self.backgroundStoryProcessingTaskProgressByKey = [:]
                        }
                        try await Task.sleep(for: .seconds(1.0))
                        continue
                    } else {
                        foregroundCancellationRequested = false
                    }
                    
                    if self.backgroundStoryProcessingTaskId != task.identifier {
                        return
                    }
                    
                    var currentKeys = Set<PendingStoryUploadKey>()
                    for (key, status) in self.pendingStoryUploadStatusesByKey {
                        currentKeys.insert(key)
                        let clampedProgress = min(1.0, max(0.0, status.progress))
                        if let currentProgress = self.backgroundStoryProcessingTaskProgressByKey[key] {
                            self.backgroundStoryProcessingTaskProgressByKey[key] = max(currentProgress, clampedProgress)
                        } else {
                            self.backgroundStoryProcessingTaskProgressByKey[key] = clampedProgress
                        }
                    }
                    for key in self.backgroundStoryProcessingTaskProgressByKey.keys where !currentKeys.contains(key) {
                        self.backgroundStoryProcessingTaskProgressByKey[key] = 1.0
                    }
                    
                    let progressPrecision: Int64 = 1000
                    let totalItemCount = max(1, self.backgroundStoryProcessingTaskProgressByKey.count)
                    let totalUnitCount = Int64(totalItemCount) * progressPrecision
                    
                    var completedUnitCount: Int64 = 0
                    for progress in self.backgroundStoryProcessingTaskProgressByKey.values {
                        completedUnitCount += Int64((progress * Float(progressPrecision)).rounded(.down))
                    }
                    completedUnitCount = min(totalUnitCount, max(0, completedUnitCount))
                    
                    task.progress.totalUnitCount = totalUnitCount
                    task.progress.completedUnitCount = completedUnitCount
                    
                    let title: String = presentationData.strings.BackgroundTasks_UploadingStories(Int32(self.pendingStoryUploadsByKey.count))
                    let subtitle: String
                    if self.pendingStoryUploadStatusesByKey.values.contains(where: { $0.phase == .processing }) {
                        subtitle = presentationData.strings.BackgroundTasks_StoryOpenAppToContinue
                    } else {
                        subtitle = presentationData.strings.BackgroundTasks_StorySubtitle
                    }
                    if currentDisplayedTitle != title || currentDisplayedSubtitle != subtitle {
                        task.updateTitle(title, subtitle: subtitle)
                        currentDisplayedTitle = title
                        currentDisplayedSubtitle = subtitle
                    }
                    
                    try await Task.sleep(for: .seconds(1.0))
                }
            }
        })
        
        let title: String = presentationData.strings.BackgroundTasks_UploadingStories(Int32(self.pendingStoryUploadsByKey.count))
        let subtitle: String
        if self.pendingStoryUploadStatusesByKey.values.contains(where: { $0.phase == .processing }) {
            subtitle = presentationData.strings.BackgroundTasks_StoryOpenAppToContinue
        } else {
            subtitle = presentationData.strings.BackgroundTasks_StorySubtitle
        }
        
        let request = BGContinuedProcessingTaskRequest(
            identifier: uploadTaskId,
            title: title,
            subtitle: subtitle
        )
        request.strategy = .fail
        /*if BGTaskScheduler.supportedResources.contains(.gpu) {
            request.requiredResources = .gpu
        }*/
        
        do {
            try BGTaskScheduler.shared.submit(request)
            self.backgroundStoryProcessingTaskId = uploadTaskId
            self.backgroundStoryProcessingTaskLaunched = false
            self.checkTasks()
        } catch let e {
            Logger.shared.log("Wakeup", "Story BGTaskScheduler submit error: \(e)")
        }
    }
    #endif
    
    /// For the background diagnostic: the background tasks this manager holds, and what keeps it extending.
    var diagnosticHeldTasks: [String] {
        var result: [String] = []
        if self.currentTask != nil {
            result.append("background-wakeup")
        }
        if self.transactionWindowTask != nil {
            result.append("transaction-window")
        }
        if self.activeExplicitExtensionTask != nil {
            result.append("explicit-extension")
        }
        if self.currentExternalCompletion != nil {
            result.append("external-completion")
        }
        if self.keepIdleDisposable != nil {
            result.append("idle-timer-extension (pending messages)")
        }
        return result
    }

    func allowBackgroundTimeExtension(timeout: Double, extendNow: Bool = false) {
        let shouldCheckTasks = self.allowBackgroundTimeExtensionDeadline == nil
        self.allowBackgroundTimeExtensionDeadline = CFAbsoluteTimeGetCurrent() + timeout
        
        if self.transactionWindowTask == nil {
            // Writes are enabled for the window only while this task is held (`updateAccounts`).
            self.transactionWindowTask = self.beginManagedBackgroundTask("transaction-window", { [weak self] in
                self?.endTransactionWindow()
            })
        }
        self.allowBackgroundTimeExtensionDeadlineTimer?.invalidate()
        self.allowBackgroundTimeExtensionDeadlineTimer = SwiftSignalKit.Timer(timeout: timeout, repeat: false, completion: { [weak self] in
            self?.endTransactionWindow()
        }, queue: .mainQueue())
        self.allowBackgroundTimeExtensionDeadlineTimer?.start()
        
        if extendNow {
            if self.activeExplicitExtensionTimer == nil {
                // The timer keeps writes enabled (`updateAccounts`), so it runs only while the task it ends keeps the
                // app awake: without one, iOS may suspend the app in the middle of a write (0xdead10cc).
                let activeExplicitExtensionTimer = SwiftSignalKit.Timer(timeout: 20.0, repeat: false, completion: { [weak self] in
                    guard let strongSelf = self else {
                        return
                    }
                    strongSelf.activeExplicitExtensionTimer?.invalidate()
                    strongSelf.activeExplicitExtensionTimer = nil
                    let activeExplicitExtensionTask = strongSelf.activeExplicitExtensionTask
                    strongSelf.activeExplicitExtensionTask = nil
                    // Writes stop first (checkTasks pauses them unless something else keeps the app awake).
                    strongSelf.checkTasks()
                    if let activeExplicitExtensionTask {
                        strongSelf.releaseBackgroundTask(activeExplicitExtensionTask)
                    }
                }, queue: .mainQueue())
                
                // Once its timer fired the task is draining, and its expiration ends it in `beginManagedBackgroundTask`.
                let activeExplicitExtensionTask = self.beginManagedBackgroundTask("explicit-extension") { [weak self, weak activeExplicitExtensionTimer] in
                    guard let self, let activeExplicitExtensionTimer else {
                        return
                    }
                    if self.activeExplicitExtensionTimer === activeExplicitExtensionTimer {
                        self.activeExplicitExtensionTimer?.invalidate()
                        self.activeExplicitExtensionTimer = nil
                        let activeExplicitExtensionTask = self.activeExplicitExtensionTask
                        self.activeExplicitExtensionTask = nil
                        self.checkTasks()
                        if let activeExplicitExtensionTask {
                            self.releaseBackgroundTask(activeExplicitExtensionTask)
                        }
                    }
                }
                if let activeExplicitExtensionTask {
                    self.activeExplicitExtensionTask = activeExplicitExtensionTask
                    self.activeExplicitExtensionTimer = activeExplicitExtensionTimer
                    activeExplicitExtensionTimer.start()
                } else {
                    Logger.shared.shortLog("Wakeup", "explicit-extension not granted: writes are not kept enabled for it")
                }
            }
        }
        if shouldCheckTasks || extendNow {
            self.checkTasks()
        }
    }
    
    /// How long a released push completion may wait for a running transaction: until `expirationMargin` before the
    /// handler's deadline (`BackgroundTaskRelease.completionWait`), not a fixed 3 s.
    private func currentExternalCompletionWait() -> Double {
        let secondsToDeadline = self.currentExternalCompletionDeadline.map { $0 - ProcessInfo.processInfo.systemUptime }
        return BackgroundTaskRelease.completionWait(secondsToDeadline: secondsToDeadline)
    }
    
    func replaceCurrentExtensionWithExternalTime(completion: @escaping () -> Void, timeout: Double, handlerEntryUptime: Double? = nil) {
        if let (currentCompletion, timer) = self.currentExternalCompletion {
            currentCompletion()
            timer.invalidate()
            self.currentExternalCompletion = nil
        }
        // The deadline counts from the handler's entry when the caller knows it, else from this call; the release timer
        // counts from this call to that deadline (a late replacement has less than `timeout` left).
        let now = ProcessInfo.processInfo.systemUptime
        let deadline = (handlerEntryUptime ?? now) + timeout
        self.currentExternalCompletionDeadline = deadline
        let timer = SwiftSignalKit.Timer(timeout: BackgroundTaskRelease.pushReleaseTimerDelay(secondsToDeadline: deadline - now), repeat: false, completion: { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.currentExternalCompletionValidationTimer?.invalidate()
            strongSelf.currentExternalCompletionValidationTimer = nil
            let completion = strongSelf.currentExternalCompletion
            strongSelf.currentExternalCompletion = nil
            completion?.1.invalidate()
            // The push's completion lets iOS suspend the app: writes stop first.
            strongSelf.checkTasks()
            if let completion = completion?.0 {
                strongSelf.releaseBackgroundTime(maximumWait: strongSelf.currentExternalCompletionWait(), completion)
            }
        }, queue: Queue.mainQueue())
        self.currentExternalCompletion = (completion, timer)
        timer.start()
        
        self.currentExternalCompletionValidationTimer?.invalidate()
        let validationTimer = SwiftSignalKit.Timer(timeout: 1.0, repeat: false, completion: { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.currentExternalCompletionValidationTimer?.invalidate()
            strongSelf.currentExternalCompletionValidationTimer = nil
            strongSelf.checkTasks()
        }, queue: Queue.mainQueue())
        self.currentExternalCompletionValidationTimer = validationTimer
        validationTimer.start()
        self.checkTasks()
    }
    
    func checkTasks() {
        var hasTasksForBackgroundExtension = false
        
        var hasActiveCalls = false
        var pendingMessageCount = 0
        for (_, _, tasks) in self.accountsAndTasks {
            if tasks.activeCalls {
                hasActiveCalls = true
            }
            pendingMessageCount += tasks.importantTasks.pendingMessageCount
        }
        
        // Ended only after `updateAccounts` decided whether writes stay enabled (see `releaseBackgroundTime`).
        var endTaskAfterTransactionsComplete: UIBackgroundTaskIdentifier?
        var externalCompletionToRelease: (() -> Void)?
        
        if self.inForeground || self.hasActiveAudioSession || hasActiveCalls {
            if let (completion, timer) = self.currentExternalCompletion {
                self.currentExternalCompletion = nil
                externalCompletionToRelease = completion
                timer.invalidate()
            }
            
            if let (taskId, _, timer) = self.currentTask {
                self.currentTask = nil
                timer.invalidate()
                self.endBackgroundTask(taskId)
                self.isInBackgroundExtension = false
            }
        } else {
            for (_, _, tasks) in self.accountsAndTasks {
                if !tasks.isEmpty {
                    hasTasksForBackgroundExtension = true
                    break
                }
            }
            
            if !hasTasksForBackgroundExtension && self.currentExternalCompletionValidationTimer == nil {
                if let (completion, timer) = self.currentExternalCompletion {
                    self.currentExternalCompletion = nil
                    externalCompletionToRelease = completion
                    timer.invalidate()
                }
            }
            
            if self.activeExplicitExtensionTimer != nil {
                hasTasksForBackgroundExtension = true
            }
            
            let canBeginBackgroundExtensionTasks = self.allowBackgroundTimeExtensionDeadline.flatMap({ CFAbsoluteTimeGetCurrent() < $0 }) ?? false
            if hasTasksForBackgroundExtension {
                if canBeginBackgroundExtensionTasks {
                    var endTaskId: UIBackgroundTaskIdentifier?
                    
                    let currentTime = CFAbsoluteTimeGetCurrent()
                    if let (taskId, startTime, timer) = self.currentTask {
                        if startTime < currentTime + 1.0 {
                            self.currentTask = nil
                            timer.invalidate()
                            endTaskId = taskId
                        }
                    }
                    
                    if self.currentTask == nil {
                        var actualTaskId: UIBackgroundTaskIdentifier?
                        let handleExpiration: () -> Void = { [weak self] in
                            guard let strongSelf = self, let actualTaskId else {
                                return
                            }
                            // Only the task still held: its timer and the system's expiration both
                            // come here, and a task checkTasks already let go is being released.
                            guard let (taskId, _, timer) = strongSelf.currentTask, taskId == actualTaskId else {
                                return
                            }
                            timer.invalidate()
                            strongSelf.currentTask = nil
                            
                            strongSelf.isInBackgroundExtension = false
                            strongSelf.checkTasks()
                            
                            // Ending the task first let the app suspend in the middle of a database
                            // write in the shared container, and iOS kills an app that suspends
                            // holding a file lock (0xdead10cc).
                            strongSelf.releaseBackgroundTask(actualTaskId)
                        }
                        // nil when not granted: an invalid id keeps nothing awake, so it is not held (holding it
                        // would keep writes enabled through isInBackgroundExtension).
                        let grantedTaskId = self.beginManagedBackgroundTask("background-wakeup", {
                            handleExpiration()
                        })
                        if let grantedTaskId {
                            actualTaskId = grantedTaskId
                            let timer = SwiftSignalKit.Timer(timeout: min(30.0, max(0.0, self.backgroundTimeRemaining() - 5.0)), repeat: false, completion: {
                                handleExpiration()
                            }, queue: Queue.mainQueue())
                            self.currentTask = (grantedTaskId, currentTime, timer)
                            timer.start()
                        }
                        // The replaced task ends at once only when the new one keeps the app awake; otherwise it
                        // goes through the release after `updateAccounts`, and writes are not kept enabled for it.
                        let rotation = BackgroundTaskRotation<UIBackgroundTaskIdentifier>.rotate(replaced: endTaskId, granted: grantedTaskId)
                        rotation.endNow.flatMap(self.endBackgroundTask)
                        if let releasedTaskId = rotation.release {
                            endTaskAfterTransactionsComplete = releasedTaskId
                        }
                        self.isInBackgroundExtension = rotation.held != nil
                    }
                }
            } else if let (taskId, _, timer) = self.currentTask {
                self.currentTask = nil
                
                timer.invalidate()
                
                endTaskAfterTransactionsComplete = taskId
                
                self.isInBackgroundExtension = false
            }
        }
        
        if pendingMessageCount != 0 && !self.inForeground {
            if self.keepIdleDisposable == nil {
                self.keepIdleDisposable = self.acquireIdleExtension()
            }
        } else {
            if let keepIdleDisposable = self.keepIdleDisposable {
                self.keepIdleDisposable = nil
                keepIdleDisposable.dispose()
            }
        }
        
        self.updateAccounts(hasTasks: hasTasksForBackgroundExtension)
        
        if let endTaskAfterTransactionsComplete {
            self.releaseBackgroundTask(endTaskAfterTransactionsComplete)
        }
        if let externalCompletionToRelease {
            self.releaseBackgroundTime(maximumWait: self.currentExternalCompletionWait(), externalCompletionToRelease)
        }
        
        /*if !self.inForeground && pendingMessageCount != 0 && !self.hasActiveAudioSession {
            if self.silenceAudioRenderer == nil {
                let audioSession = AVAudioSession()
                let _ = try? audioSession.setCategory(.ambient)
                let _ = try? audioSession.setMode(.default)
                let silenceAudioRenderer = MediaPlayerAudioRenderer(
                    audioSession: .custom({ control in
                        let _ = try? audioSession.setActive(true)
                        control.activate()
                        
                        return EmptyDisposable
                    }),
                    forAudioVideoMessage: false,
                    playAndRecord: false,
                    useVoiceProcessingMode: false,
                    soundMuted: false,
                    ambient: true,
                    mixWithOthers: true,
                    forceAudioToSpeaker: false,
                    baseRate: 1.0,
                    audioLevelPipe: ValuePipe(),
                    updatedRate: {},
                    audioPaused: {}
                )
                self.silenceAudioRenderer = silenceAudioRenderer
                silenceAudioRenderer.start()
            }
        } else if let silenceAudioRenderer = self.silenceAudioRenderer {
            self.silenceAudioRenderer = nil
            silenceAudioRenderer.stop()
        }*/
    }
    
    /// Ends a background task, or calls a push/fetch completion, the last thing before iOS may suspend the app.
    /// Call it after the state that held the task was dropped and `checkTasks` ran: unless writes stay enabled
    /// (something else keeps the app awake), it pauses database transactions and ends the task once the running
    /// one committed, or at `BackgroundTaskRelease.drainTimeout` at the latest (capped at `maximumWait`: pass
    /// `BackgroundTaskRelease.completionMaximumWait` for a completion handler, whose deadline is its own). A drain that
    /// times out is written to the short log with the transactions still running. A background task this manager
    /// began goes through `releaseBackgroundTask` instead, so its expiration ends it at once. Main queue only.
    @discardableResult
    func releaseBackgroundTime(maximumWait: Double = BackgroundTaskRelease.taskMaximumWait, noDeadlineWait: Double = BackgroundTaskRelease.noDeadlineWait, _ end: @escaping () -> Void) -> BackgroundTaskRelease.Drain? {
        assert(Queue.mainQueue().isCurrent())
        guard let taskRelease = self.taskRelease else {
            end()
            return nil
        }
        let writesStayEnabled = self.transactionsEnabled
        let remaining = self.backgroundTimeRemaining()
        return taskRelease.release(writesStayEnabled: writesStayEnabled, backgroundTimeRemaining: remaining, maximumWait: maximumWait, noDeadlineWait: noDeadlineWait, timedOut: { [weak self] waited in
            // The task ends while a transaction may still hold the lock: if iOS kills the suspended app, this line
            // (flushed by `end` below) says which one.
            Logger.shared.shortLog("Wakeup", "drain timeout after \(waited) s (remaining at release \(remaining) s): writes not paused, running: \(self?.runningTransactionsDescription() ?? "?")")
        }, end: writesStayEnabled ? end : {
            // iOS may suspend the app once this ends and kill it while suspended, with no later report: a process
            // the system launched for a push never gets an hourly or a foreground one. What it wrote reaches the
            // per-day ledger first (from 1 MB, so short wakeups do not rewrite the ledger every time).
            if let reporter = DiskWriteAccountingReporting.current, let line = reporter.reportIfPending(atLeast: 1024 * 1024, reason: "suspend") {
                Logger.shared.log("Wakeup", line)
            }
            // The logs are batched (log 1 s, short log 0.5 s) and the batch timers do not run while suspended: write
            // the last lines now, they usually explain a kill that happens while suspended. Waits for the write (a few
            // ms): an asynchronous flush lost the race with the suspension on 14 Dec 2026 and the whole last wake
            // was missing from the log of a 0xdead10cc kill.
            Logger.shared.flushPendingLogsAndWait()
            end()
        })
    }
    
    /// The cleanup BGProcessingTask started: writes stay enabled while it runs, otherwise its first transaction
    /// would wait in the queue of a database that is paused in the background. Main queue only.
    func beginCleanupProcessingTask() {
        assert(Queue.mainQueue().isCurrent())
        if self.cleanupProcessingTaskActive {
            return
        }
        self.cleanupProcessingTaskActive = true
        self.checkTasks()
    }
    
    /// The cleanup task finished or expired: stops holding writes open, pauses transactions (unless something else
    /// keeps the app awake) and calls `end` (which completes the BG task) once the running one has committed.
    /// Call it for the expiry path as well, after interrupting a running VACUUM. Main queue only.
    /// `maximumWait` caps the wait (also when the background time is no deadline); the returned drain lets the task's
    /// expiration end it at once.
    @discardableResult
    func endCleanupProcessingTask(maximumWait: Double = BackgroundTaskRelease.completionMaximumWait, _ end: @escaping () -> Void) -> BackgroundTaskRelease.Drain? {
        assert(Queue.mainQueue().isCurrent())
        self.cleanupProcessingTaskActive = false
        self.checkTasks()
        return self.releaseBackgroundTime(maximumWait: maximumWait, noDeadlineWait: maximumWait, end)
    }
    
    /// The account transactions running now ("none" when only the media storage or accounts-metadata databases are
    /// still busy), for the drain-timeout line.
    private func runningTransactionsDescription() -> String {
        let now = CFAbsoluteTimeGetCurrent()
        let running = self.accountsAndTasks.compactMap { entry -> String? in
            return entry.0.postbox.runningTransaction()?.logDescription(now: now)
        }
        return running.isEmpty ? "none" : running.joined(separator: ", ")
    }
    
    /// The audio session ended in the background. It kept the app awake with writes enabled, and iOS may suspend the
    /// app as soon as it is gone: a short task holds the app until writes are paused and the running transaction
    /// committed (0xdead10cc), unless something else keeps it awake.
    private func drainAfterAudioEnded() {
        // Its expiration, while the release waits, ends it in `beginManagedBackgroundTask`; it reaches this handler
        // only after the release ended the task, so there is nothing left to do.
        let drainTask = self.beginManagedBackgroundTask("audio-end-drain", {})
        self.checkTasks()
        if let drainTask {
            // `backgroundTimeRemaining` can still read DBL_MAX while the audio assertion is let go. The task's own
            // expiration bounds this drain, so it does not need the short no-deadline cap.
            self.releaseBackgroundTask(drainTask, noDeadlineWait: BackgroundTaskRelease.taskMaximumWait)
        }
    }
    
    /// Begins a background task whose release goes through `releaseBackgroundTask`. Nil when iOS did not grant it
    /// (`.invalid`): an invalid id keeps nothing awake and must not be held. If the system's expiration comes while
    /// the task is draining, the task ends at once (a task held past its expiration is a task-timeout kill, and the
    /// task's own handler may no longer know it); otherwise `expiration` runs.
    private func beginManagedBackgroundTask(_ name: String, _ expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier? {
        var taskId: UIBackgroundTaskIdentifier?
        let begun = self.beginBackgroundTask(name, { [weak self] in
            if let self, let taskId, let drain = self.releasingTasks.removeValue(forKey: taskId) {
                if drain.isPending {
                    // Ending it flushes the logs, so this line is there if iOS kills the suspended app.
                    Logger.shared.shortLog("Wakeup", "background task \(name) expired while draining: ended now, running: \(self.runningTransactionsDescription())")
                }
                drain.endNow()
                return
            }
            expiration()
        })
        guard let begun, begun != .invalid else {
            return nil
        }
        taskId = begun
        return begun
    }
    
    /// Ends a task begun through `beginManagedBackgroundTask` through `releaseBackgroundTime`, and keeps the drain
    /// so the task's expiration can end it at once. Main queue only.
    private func releaseBackgroundTask(_ taskId: UIBackgroundTaskIdentifier, noDeadlineWait: Double = BackgroundTaskRelease.noDeadlineWait) {
        let endBackgroundTask = self.endBackgroundTask
        let drain = self.releaseBackgroundTime(noDeadlineWait: noDeadlineWait, { [weak self] in
            self?.releasingTasks.removeValue(forKey: taskId)
            endBackgroundTask(taskId)
        })
        if let drain, drain.isPending {
            self.releasingTasks[taskId] = drain
        }
    }
    
    /// Stops new transactions on every account database (Postbox, media storage and cache statistics) and calls
    /// `paused` on the main queue once the running ones have committed. Queued transactions run when writes are
    /// enabled again.
    private func pauseTransactions(_ paused: @escaping () -> Void) {
        let accounts = self.accountsAndTasks.map(\.0)
        let accountManager = self.accountManager
        let total = accounts.count + (accountManager != nil ? 1 : 0)
        if total == 0 {
            paused()
            return
        }
        let remaining = Atomic<Int>(value: total)
        let completeOne: () -> Void = {
            if remaining.modify({ $0 - 1 }) == 0 {
                Queue.mainQueue().async {
                    paused()
                }
            }
        }
        // The accounts-metadata database is in the shared container too (0xdead10cc).
        accountManager?.setCanBeginTransactions(false, afterTransactionIfRunning: {
            completeOne()
        })
        for account in accounts {
            account.postbox.setCanBeginTransactions(false, afterTransactionIfRunning: {
                completeOne()
            })
        }
    }
    
    /// Closes `allowBackgroundTimeExtension`'s window: transactions are paused (unless something else keeps the
    /// app awake) before the window's background task is ended.
    private func endTransactionWindow() {
        self.allowBackgroundTimeExtensionDeadlineTimer?.invalidate()
        self.allowBackgroundTimeExtensionDeadlineTimer = nil
        let transactionWindowTask = self.transactionWindowTask
        self.transactionWindowTask = nil
        self.checkTasks()
        if let transactionWindowTask {
            self.releaseBackgroundTask(transactionWindowTask)
        }
    }
    
    private func updateAccounts(hasTasks: Bool) {
        let hasBackgroundLocationTask = self.accountsAndTasks.contains(where: { $0.2.backgroundLocation })
        
        if self.inForeground || self.hasActiveAudioSession || self.isInBackgroundExtension || self.backgroundProcessingTaskId != nil || self.backgroundStoryProcessingTaskId != nil || self.cleanupProcessingTaskActive || hasBackgroundLocationTask || (hasTasks && self.currentExternalCompletion != nil) || self.activeExplicitExtensionTimer != nil || self.silenceAudioRenderer != nil {
            Logger.shared.log("Wakeup", "enableBeginTransactions: true (active)")
            if !self.transactionsEnabled {
                Logger.shared.shortLog("Wakeup", "enableBeginTransactions: true (\(self.transactionsHolderDescription(hasTasks: hasTasks, hasBackgroundLocationTask: hasBackgroundLocationTask)))")
                if !self.inForeground {
                    // Writes re-enabled in the background: if the app is suspended inside the queued transactions that
                    // run now, this line is the only trace of what woke it (the batch timers do not run suspended).
                    Logger.shared.flushPendingLogsAndWait()
                }
            }
            self.transactionsEnabled = true
            self.accountManager?.setCanBeginTransactions(true)
            
            for (account, primary, tasks) in self.accountsAndTasks {
                account.postbox.setCanBeginTransactions(true)
                
                if (self.inForeground && primary) || !tasks.isEmpty || (self.activeExplicitExtensionTimer != nil && primary) {
                    account.shouldBeServiceTaskMaster.set(.single(.always))
                } else {
                    account.shouldBeServiceTaskMaster.set(.single(.never))
                }
                account.shouldExplicitelyKeepWorkerConnections.set(.single(tasks.backgroundAudio || tasks.backgroundLocation || tasks.importantTasks.pendingStoryCount != 0 || tasks.importantTasks.pendingMessageCount != 0))
                account.shouldKeepOnlinePresence.set(.single(primary && self.inForeground))
                account.applicationInForeground.set(.single(self.inForeground))
                account.shouldKeepBackgroundDownloadConnections.set(.single(tasks.backgroundDownloads))
            }
        } else {
            // The window keeps writes enabled only while its "transaction-window" task keeps the app awake: iOS can
            // refuse that task, and then nothing would hold the app while a write runs (0xdead10cc).
            var enableBeginTransactions = false
            if self.allowBackgroundTimeExtensionDeadlineTimer != nil && self.transactionWindowTask != nil {
                enableBeginTransactions = true
            }
            Logger.shared.log("Wakeup", "enableBeginTransactions: \(enableBeginTransactions)")
            if self.transactionsEnabled != enableBeginTransactions {
                Logger.shared.shortLog("Wakeup", "enableBeginTransactions: \(enableBeginTransactions)\(enableBeginTransactions ? " (transaction-window)" : "")")
            }
            self.transactionsEnabled = enableBeginTransactions
            self.accountManager?.setCanBeginTransactions(enableBeginTransactions)
            
            for (account, _, _) in self.accountsAndTasks {
                account.postbox.setCanBeginTransactions(enableBeginTransactions)
                account.shouldBeServiceTaskMaster.set(.single(.never))
                account.shouldKeepOnlinePresence.set(.single(false))
                account.applicationInForeground.set(.single(false))
                account.shouldKeepBackgroundDownloadConnections.set(.single(false))
            }
        }
        // Send Report's energy numbers split the launch into foreground, background-awake (something keeps writes
        // enabled) and suspended/asleep time, from the same state as the short log's "app foreground/background" and
        // "enableBeginTransactions" lines. A lock and a comparison when nothing changed.
        debugEnergyNoteAppActivity(inForeground: self.inForeground, holdsBackgroundTime: self.transactionsEnabled)
    }
    
    /// What keeps writes enabled, for the short-log line of the transition.
    private func transactionsHolderDescription(hasTasks: Bool, hasBackgroundLocationTask: Bool) -> String {
        var holders: [String] = []
        if self.inForeground {
            holders.append("foreground")
        }
        if self.hasActiveAudioSession {
            holders.append("audio")
        }
        if self.isInBackgroundExtension {
            holders.append("background-wakeup")
        }
        if self.backgroundProcessingTaskId != nil || self.backgroundStoryProcessingTaskId != nil {
            holders.append("upload processing task")
        }
        if self.cleanupProcessingTaskActive {
            holders.append("cleanup task")
        }
        if hasBackgroundLocationTask {
            holders.append("location")
        }
        if hasTasks && self.currentExternalCompletion != nil {
            holders.append("push")
        }
        if self.activeExplicitExtensionTimer != nil {
            holders.append("explicit-extension")
        }
        if self.silenceAudioRenderer != nil {
            holders.append("silence audio")
        }
        return holders.joined(separator: ", ")
    }
}
