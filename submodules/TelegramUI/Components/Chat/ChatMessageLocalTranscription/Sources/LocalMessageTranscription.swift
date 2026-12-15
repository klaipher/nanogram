import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import ConvertOpusToAAC
import ChatInputDictation
import ChatInputDictationEngine

func transcriptionLog(_ text: @autoclosure () -> String) {
    #if DEBUG
    NSLog("[Transcription] %@", text())
    #endif
}

/// Voice and video messages transcribed on the device with tinyasr
/// (`docs/superpowers/specs/2026-11-11-tinyasr-message-transcription-design.md`). The queue, the language route and
/// the transcription are `ChatInputDictationEngine`'s (`MessageTranscriptionScheduler`, `MessageTranscriber`); this
/// fetches the message's file, converts a voice message's Opus, decodes, and stores the text on the message
/// (`storeLocallyTranscribedAudio`, kept on this device). A message the device doesn't write is not sent to the server
/// (the user, 2026-11-24: with on-device transcription on, the server is never used): the reason is stored on it
/// (`failure`) and its bubble says it. App-wide and main-queue: a job outlives the node that asked for it.
public final class LocalMessageTranscription {
    public typealias Outcome = MessageTranscriptionScheduler<EngineMessage.Id>.Outcome

    public static let shared = LocalMessageTranscription()

    /// Whether Transcribe on a message of `peerId`'s chat takes the on-device path: the speech settings' switch (on by
    /// default without Premium), or always in a secret chat (the guide of 2026-11-24, §8.3: never the server there, and
    /// no Transcribe where this is false), with the models, a device that runs tinyasr, and no dictation killswitch. Any
    /// queue.
    ///
    /// Nanogram: the `speech_to_text` app config (enabled / premium / disabled) isn't read here (the owner, 2026-12-02:
    /// on the device costs Telegram nothing, so it is everyone's; `NanogramOnDeviceGate`); the killswitch and the rest
    /// are. The switch is on by default with Premium too (Settings ▸ Data and Storage ▸ Transcription (languages), Debug Settings (engine)).
    public static func isEnabled(context: AccountContext, peerId: EnginePeer.Id) -> Bool {
        return NanogramOnDeviceGate.isEnabled(
            setting: ChatInputDictationModels.speechSettings.transcribesLocally(isPremium: context.isPremium),
            isSecretChat: peerId.namespace == Namespaces.Peer.SecretChat,
            killswitchValue: context.getAppConfigValue(ChatInputDictationModels.killswitchKey),
            modelsAvailable: ChatInputDictationModels.isAvailable,
            deviceSupported: DictationDeviceCapability.supportsTinyASR
        )
    }

    /// 0...1 while the message's job downloads a speech model (spec 2026-11-16), nil otherwise; the bubble shows
    /// "Downloading… N%" where the transcription will be.
    public func downloadProgress(messageId: EngineMessage.Id) -> Signal<Double?, NoError> {
        return self.downloadProgressValues.get()
        |> map { values -> Double? in
            return values[messageId]
        }
        |> distinctUntilChanged
    }

    /// "Downloading… N%", whole percent (`ChatInputDictationDownloadText`).
    public static func downloadText(progress: Double, format: (String) -> String) -> String {
        return ChatInputDictationDownloadText.text(progress: progress, format: format)
    }

    private let downloadProgressValues = ValuePromise<[EngineMessage.Id: Double]>([:], ignoreRepeated: true)
    private var downloadProgressByMessage: [EngineMessage.Id: Double] = [:]

    private func setDownloadProgress(_ id: EngineMessage.Id, _ value: Double?) {
        // Whole percents: the bubble relays out on each change.
        let rounded = value.map { (min(max($0, 0.0), 1.0) * 100.0).rounded(.down) / 100.0 }
        if self.downloadProgressByMessage[id] == rounded {
            return
        }
        self.downloadProgressByMessage[id] = rounded
        self.downloadProgressValues.set(self.downloadProgressByMessage)
    }

    /// The message's local derived data key for the transcription's word times.
    static let wordTimingsKey = "tinyasr.wordTimings"
    /// The message's local derived data key for why the device didn't transcribe it.
    static let failureKey = "tinyasr.failure"
    /// The message's local derived data key for the mark that its transcription is the device's (`LocalTranscriptionMark`).
    static let markKey = "tinyasr.local"
    /// Nanogram: why the device's transcription may be wrong (`TranscriptionQualityNote`).
    static let qualityKey = "nanogram.quality"
    /// Nanogram: the server's transcription was asked for with "Transcribe on Telegram Server", and the device's text
    /// (`TranscriptionServerChoice`).
    static let serverChoiceKey = "nanogram.serverChoice"
    /// Nanogram: the server's text, kept when "Show On-Device Text" brings the device's back (`TranscriptionServerText`),
    /// so going back to it costs no request.
    static let serverTextKey = "nanogram.serverText"

    /// Whether the message's transcription was made on the device (the guide of 2026-11-24, §8.3): it has one, and the
    /// mark the device's path leaves, which a server request clears (`forgetOnDevice`). A transcription made before the
    /// mark (2026-11-25) counts by the keys only the device's path writes (its word times, its failure's reason).
    public static func isMadeOnDevice(_ message: EngineMessage) -> Bool {
        guard message.attributes.contains(where: { $0 is AudioTranscriptionMessageAttribute }) else {
            return false
        }
        for attribute in message.attributes {
            if let attribute = attribute as? DerivedDataMessageAttribute {
                if let mark = attribute.data[LocalMessageTranscription.markKey]?.get(LocalTranscriptionMark.self) {
                    return mark.onDevice
                }
                return attribute.data[LocalMessageTranscription.failureKey] != nil || attribute.data[LocalMessageTranscription.wordTimingsKey] != nil
            }
        }
        return false
    }

    /// The server is asked for the message's transcription: what the device kept of its own goes (the mark, the
    /// failure's reason, the word times), so none of it shows on the server's (a stale reason under its error, old times
    /// over its text: the review of phase 3).
    public static func forgetOnDevice(context: AccountContext, messageId: EngineMessage.Id) {
        for key in [LocalMessageTranscription.markKey, LocalMessageTranscription.failureKey, LocalMessageTranscription.wordTimingsKey, LocalMessageTranscription.qualityKey] {
            let _ = context.engine.messages.storeLocallyDerivedData(messageId: messageId, key: key, value: nil).startStandalone()
        }
    }

    /// Whether opening the message's transcription transcribes it anew because it was made the other way than the switch
    /// (or a secret chat) says now (`LocalTranscriptionWay.remakes`; the server's way needs `serverAllowed`).
    /// Main queue (`failedRemakes`).
    public static func makesAnew(_ message: EngineMessage, context: AccountContext, serverAllowed: @autoclosure () -> Bool) -> Bool {
        // Nanogram: the server's transcription the person asked for stays (the device's path being on would make it anew).
        if TranscribeOnServerRule.blocksRemakeOnDevice(serverChosen: LocalMessageTranscription.serverChoice(message) != nil) {
            return false
        }
        let switchSaysDevice = ChatInputDictationModels.speechSettings.transcribesLocally(isPremium: context.isPremium) || message.id.peerId.namespace == Namespaces.Peer.SecretChat
        return LocalTranscriptionWay.remakes(madeOnDevice: LocalMessageTranscription.isMadeOnDevice(message), switchSaysDevice: switchSaysDevice, deviceRuns: LocalMessageTranscription.isEnabled(context: context, peerId: message.id.peerId), fitsOnDevice: LocalMessageTranscription.fitsOnDevice(message), failedOnDeviceBefore: LocalMessageTranscription.shared.failedRemakes.contains(message.id), serverAllowed: serverAllowed())
    }

    /// Whether the message is short enough for the device (`LocalMessageTranscriptionGate.maximumDuration`; one of no
    /// known length is tried).
    public static func fitsOnDevice(_ message: EngineMessage) -> Bool {
        for media in message.media {
            if let file = media as? TelegramMediaFile, let duration = LocalMessageTranscription.duration(file) {
                return duration <= LocalMessageTranscriptionGate.maximumDuration
            }
        }
        return true
    }

    /// Whether the trial cooldown locks Transcribe on the message: never on the device's path
    /// (`LocalMessageTranscriptionGate.isLockedByTrialCooldown`).
    public static func isLockedByTrialCooldown(context: AccountContext, message: EngineMessage, hasText: Bool, cooldownUntil: Int32?, now: Int32) -> Bool {
        return LocalMessageTranscriptionGate.isLockedByTrialCooldown(onDevice: LocalMessageTranscription.isEnabled(context: context, peerId: message.id.peerId), hasText: hasText, cooldownUntil: cooldownUntil, now: now)
    }

    /// Whether Transcribe can act on the message: a cloud one, or any of a secret chat's.
    public static func isTranscribable(_ id: EngineMessage.Id) -> Bool {
        return LocalTranscriptionWay.isTranscribable(messageNamespace: id.namespace, isSecretChat: id.peerId.namespace == Namespaces.Peer.SecretChat)
    }

    private static func hasFinishedText(_ message: EngineMessage) -> Bool {
        for attribute in message.attributes {
            if let attribute = attribute as? AudioTranscriptionMessageAttribute {
                return !attribute.text.isEmpty && !attribute.isPending && attribute.error == nil
            }
        }
        return false
    }

    /// Debug Settings ▸ "Delete Local Transcriptions": every transcription this device made goes, with its mark, reason
    /// and word times (`deleteLocallyMadeTranscriptions`), and the launch's failed remakes are forgotten. The count of
    /// messages changed. Main queue.
    public static func deleteAllMadeOnDevice(context: AccountContext) -> Signal<Int, NoError> {
        LocalMessageTranscription.shared.failedRemakes.removeAll()
        return context.engine.messages.deleteLocallyMadeTranscriptions(derivedKeys: [LocalMessageTranscription.markKey, LocalMessageTranscription.failureKey, LocalMessageTranscription.wordTimingsKey, LocalMessageTranscription.qualityKey, LocalMessageTranscription.serverTextKey])
    }

    // MARK: - Nanogram: the server on request, and the quality hint

    /// Where Transcribe on the message goes (`TranscribeButtonRoute`): on the device; "isn't available on this phone"
    /// with the server line under it when On-Device Transcription is on but can't run here; or the server (the switch
    /// off, or the person asked the server for this message before). The server is never used by itself.
    public static func transcribeRoute(context: AccountContext, message: EngineMessage) -> TranscribeButtonRoute {
        return TranscribeButtonRoute.route(
            switchOn: ChatInputDictationModels.speechSettings.transcribesLocally(isPremium: context.isPremium),
            isSecretChat: message.id.peerId.namespace == Namespaces.Peer.SecretChat,
            deviceRuns: LocalMessageTranscription.isEnabled(context: context, peerId: message.id.peerId),
            serverChosen: LocalMessageTranscription.serverChoice(message) != nil
        )
    }

    /// Transcribe tapped while on-device transcription can't run on this phone: the message says so (a failure of the
    /// device's, so "Transcribe on Telegram Server" can be offered under it), and nothing is sent anywhere.
    public static func storeUnavailableOnDevice(context: AccountContext, messageId: EngineMessage.Id) {
        LocalMessageTranscription.storeFailure(.unavailable, context: context, messageId: messageId)
    }

    /// A server request asked with the button failed (a flood wait, an error): what the message showed before comes back
    /// (the device's text, or its failure), with its mark and quality signs, and the server choice goes.
    public static func rollBackServerChoice(context: AccountContext, messageId: EngineMessage.Id, choice: TranscriptionServerChoice, deviceFailure: LocalTranscriptionFailure?) {
        if !choice.deviceText.isEmpty {
            LocalMessageTranscription.restoreDeviceText(context: context, messageId: messageId, choice: choice)
            return
        }
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: messageId, key: LocalMessageTranscription.serverChoiceKey, value: nil).startStandalone()
        LocalMessageTranscription.storeFailure(deviceFailure ?? .failed, context: context, messageId: messageId)
    }

    /// The server's text kept beside the device's (after "Show On-Device Text").
    public static func keptServerText(_ message: EngineMessage) -> TranscriptionServerText? {
        return LocalMessageTranscription.derivedData(message, key: LocalMessageTranscription.serverTextKey)?.get(TranscriptionServerText.self)
    }

    /// "Show Server Text" tapped: the kept server text is the message's again, without a request (no trial used); the
    /// device's text is kept for "Show On-Device Text" as before. Its transcription id isn't kept, so it can't be rated.
    public static func showKeptServerText(context: AccountContext, message: EngineMessage, kept: TranscriptionServerText, deviceText: String) {
        LocalMessageTranscription.chooseServer(context: context, message: message, deviceText: deviceText)
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: message.id, key: LocalMessageTranscription.serverTextKey, value: nil).startStandalone()
        let _ = context.engine.messages.storeLocallyTranscribedAudio(messageId: message.id, text: kept.text, isFinal: true, error: nil).startStandalone()
    }

    // MARK: - Nanogram: the free trial's count

    /// What a server answer last said is left of an account's weekly trial, and when (Unix seconds, 64-bit).
    private struct TrialMemo: Codable, Equatable {
        var remaining: Int32
        var at: Int64
    }

    private static let trialMemoLock = NSLock()
    private static var trialMemos: [Int64: TrialMemo]?
    private static let trialMemoDefaultsKey = "nanogram.transcriptionTrialMemo"

    private static func loadedTrialMemos() -> [Int64: TrialMemo] {
        if let memos = LocalMessageTranscription.trialMemos {
            return memos
        }
        var memos: [Int64: TrialMemo] = [:]
        if let data = UserDefaults.standard.data(forKey: LocalMessageTranscription.trialMemoDefaultsKey), let decoded = try? JSONDecoder().decode([String: TrialMemo].self, from: data) {
            for (key, value) in decoded {
                if let id = Int64(key) {
                    memos[id] = value
                }
            }
        }
        LocalMessageTranscription.trialMemos = memos
        return memos
    }

    /// A server transcription answered (the button, or Transcribe with the switch off): TelegramCore's trial state now
    /// holds the server's count, which is kept so the bubble can show it as known. Any queue.
    public static func noteServerAnswer(context: AccountContext) {
        let accountId = context.account.peerId.toInt64()
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Configuration.AudioTranscriptionTrial())
        |> deliverOnMainQueue).startStandalone(next: { trial in
            let now = Int64(Date().timeIntervalSince1970)
            LocalMessageTranscription.trialMemoLock.lock()
            var memos = LocalMessageTranscription.loadedTrialMemos()
            if trial.cooldownUntilTime == nil && trial.remainingCount > 0 {
                memos[accountId] = TrialMemo(remaining: trial.remainingCount, at: now)
            } else {
                memos.removeValue(forKey: accountId)
            }
            LocalMessageTranscription.trialMemos = memos
            LocalMessageTranscription.trialMemoLock.unlock()
            var encoded: [String: TrialMemo] = [:]
            for (key, value) in memos {
                encoded[String(key)] = value
            }
            if let data = try? JSONEncoder().encode(encoded) {
                UserDefaults.standard.set(data, forKey: LocalMessageTranscription.trialMemoDefaultsKey)
            }
        })
    }

    /// Whether TelegramCore's trial count is a server answer's: the count kept when it answered, nothing having changed
    /// it since (an app-config refresh lifts 0 to 1, its default is 1), within a week (the trial's period; a refill
    /// within it isn't announced, so a count may still be low then). Any queue (bubble layout).
    public static func knownTrialRemaining(context: AccountContext, remaining: Int32, cooldownUntil: Int32?) -> Bool {
        guard cooldownUntil == nil else {
            return false
        }
        let accountId = context.account.peerId.toInt64()
        LocalMessageTranscription.trialMemoLock.lock()
        let memo = LocalMessageTranscription.loadedTrialMemos()[accountId]
        LocalMessageTranscription.trialMemoLock.unlock()
        guard let memo, memo.remaining == remaining else {
            return false
        }
        let now = Int64(Date().timeIntervalSince1970)
        return now - memo.at < 7 * 24 * 60 * 60
    }

    private static func derivedData(_ message: EngineMessage, key: String) -> EngineCodableEntry? {
        for attribute in message.attributes {
            if let attribute = attribute as? DerivedDataMessageAttribute {
                return attribute.data[key]
            }
        }
        return nil
    }

    /// Why the device's transcription of the message may be wrong: what the quality gate found when it was written
    /// (`TranscriptionQualityGate`), or `failed` when the device couldn't write it. Empty for a server's transcription.
    public static func qualitySigns(_ message: EngineMessage) -> TranscriptionQualitySigns {
        guard LocalMessageTranscription.isMadeOnDevice(message) else {
            return []
        }
        var signs = LocalMessageTranscription.derivedData(message, key: LocalMessageTranscription.qualityKey)?.get(TranscriptionQualityNote.self)?.qualitySigns ?? []
        if LocalMessageTranscription.failure(message) != nil {
            signs.insert(.failed)
        }
        return signs
    }

    /// Set when the person asked Telegram's server for the message's transcription with the button (the device's text
    /// kept in it).
    public static func serverChoice(_ message: EngineMessage) -> TranscriptionServerChoice? {
        return LocalMessageTranscription.derivedData(message, key: LocalMessageTranscription.serverChoiceKey)?.get(TranscriptionServerChoice.self)
    }

    /// "Transcribe on Telegram Server" tapped: the device's text is kept for "Show On-Device Text", and what the device
    /// kept of its own goes (`forgetOnDevice`); the caller then asks the server.
    public static func chooseServer(context: AccountContext, message: EngineMessage, deviceText: String) {
        let signs = LocalMessageTranscription.qualitySigns(message).subtracting(.failed)
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: message.id, key: LocalMessageTranscription.serverChoiceKey, value: EngineCodableEntry(TranscriptionServerChoice(deviceText: deviceText, signs: signs))).startStandalone()
        LocalMessageTranscription.forgetOnDevice(context: context, messageId: message.id)
    }

    /// "Show On-Device Text" tapped: the device's kept text is the message's transcription again (its word times are
    /// not kept), marked as the device's, with what the quality gate had found on it.
    public static func restoreDeviceText(context: AccountContext, messageId: EngineMessage.Id, choice: TranscriptionServerChoice, serverText: TranscriptionServerText? = nil) {
        // The server's text stays beside it, so "Show Server Text" goes back without a request.
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: messageId, key: LocalMessageTranscription.serverTextKey, value: serverText.flatMap { EngineCodableEntry($0) }).startStandalone()
        LocalMessageTranscription.storeMark(context: context, messageId: messageId)
        LocalMessageTranscription.storeQuality(choice.qualitySigns, context: context, messageId: messageId)
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: messageId, key: LocalMessageTranscription.serverChoiceKey, value: nil).startStandalone()
        let _ = context.engine.messages.storeLocallyTranscribedAudio(messageId: messageId, text: choice.deviceText, isFinal: true, error: nil).startStandalone()
    }

    private static func storeQuality(_ signs: TranscriptionQualitySigns, context: AccountContext, messageId: EngineMessage.Id) {
        let value = signs.isEmpty ? nil : EngineCodableEntry(TranscriptionQualityNote(signs: signs))
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: messageId, key: LocalMessageTranscription.qualityKey, value: value).startStandalone()
    }

    private static func storeMark(context: AccountContext, messageId: EngineMessage.Id) {
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: messageId, key: LocalMessageTranscription.markKey, value: EngineCodableEntry(LocalTranscriptionMark())).startStandalone()
    }

    /// Why the device didn't transcribe the message, when it didn't (and its transcription is the device's); its bubble
    /// says it in place of the text.
    public static func failure(_ message: EngineMessage) -> LocalTranscriptionFailure? {
        guard LocalMessageTranscription.isMadeOnDevice(message) else {
            return nil
        }
        for attribute in message.attributes {
            if let attribute = attribute as? DerivedDataMessageAttribute {
                return attribute.data[LocalMessageTranscription.failureKey]?.get(LocalTranscriptionFailure.self)
            }
        }
        return nil
    }

    /// The word times of the message's on-device transcription; nil for a server one, or none.
    public static func wordTimings(_ message: EngineMessage) -> TranscriptionWordTimings? {
        guard LocalMessageTranscription.isMadeOnDevice(message) else {
            return nil
        }
        for attribute in message.attributes {
            if let attribute = attribute as? DerivedDataMessageAttribute {
                return attribute.data[LocalMessageTranscription.wordTimingsKey]?.get(TranscriptionWordTimings.self)
            }
        }
        return nil
    }

    private struct Job {
        let context: AccountContext
        let message: EngineMessage
        let file: TelegramMediaFile
        /// The message carries the mark that its transcription is the device's (`markKey`), from this job's first store.
        var isMarked = false
    }

    private var scheduler: MessageTranscriptionScheduler<EngineMessage.Id>?
    /// Messages whose remake on the device failed this launch (the other way's text kept): not tried again at each open.
    private(set) var failedRemakes = Set<EngineMessage.Id>()
    private var jobs: [EngineMessage.Id: Job] = [:]
    private var dictationDisposable: Disposable?
    private var memoryWarningObserver: NSObjectProtocol?
    private let decodeQueue = Queue(name: "org.telegram.transcription.decode")

    private init() {
        self.scheduler = MessageTranscriptionScheduler(queue: DispatchQueue.main, work: { [weak self] id, update, completion in
            guard let self else {
                completion(.server(.failed))
                return {}
            }
            return self.work(id, update: update, completion: completion)
        }, store: { [weak self] id, text, words, isFinal in
            guard let self, let job = self.jobs[id] else {
                return
            }
            if !job.isMarked {
                self.jobs[id]?.isMarked = true
                LocalMessageTranscription.storeMark(context: job.context, messageId: id)
            }
            if isFinal {
                // The words' times, for highlighting while it plays (none on partial text); an earlier failure goes.
                let timings = words.isEmpty ? nil : EngineCodableEntry(TranscriptionWordTimings(words: words))
                let _ = job.context.engine.messages.storeLocallyDerivedData(messageId: id, key: LocalMessageTranscription.wordTimingsKey, value: timings).startStandalone()
                let _ = job.context.engine.messages.storeLocallyDerivedData(messageId: id, key: LocalMessageTranscription.failureKey, value: nil).startStandalone()
            }
            let _ = job.context.engine.messages.storeLocallyTranscribedAudio(messageId: id, text: text, isFinal: isFinal, error: nil).startStandalone()
        }, failed: { [weak self] id, reason in
            guard let job = self?.jobs[id] else {
                return
            }
            // A remake that failed leaves the other way's finished text as it was.
            guard LocalTranscriptionWay.failureReplaces(hasFinishedText: LocalMessageTranscription.hasFinishedText(job.message), madeOnDevice: LocalMessageTranscription.isMadeOnDevice(job.message)) else {
                transcriptionLog("\(id.id): not made anew on the device (\(reason)); the other way's text stays")
                self?.failedRemakes.insert(id)
                return
            }
            LocalMessageTranscription.storeFailure(LocalTranscriptionFailure(reason: reason), context: job.context, messageId: id)
        })
        // A dictation comes first: it cancels a running message job, which starts over when it ends.
        self.dictationDisposable = (ChatInputDictationModels.dictationActivity.get()
        |> deliverOnMainQueue).startStrict(next: { [weak self] active in
            self?.scheduler?.setDictationActive(active)
        })
        self.memoryWarningObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main, using: { _ in
            transcriptionLog("memory warning: the running transcription is cancelled")
            LocalMessageTranscription.shared.scheduler?.memoryWarning()
        })
    }

    /// Starts or joins the on-device transcription of `message`, a voice or video message. The text is stored on the
    /// message as it is written; a message the device doesn't write ends `.failed`, its reason stored on it, and is not
    /// sent to the server. Disposing of the signal doesn't stop the job.
    public func transcribe(context: AccountContext, message: EngineMessage) -> Signal<Outcome, NoError> {
        return Signal { [weak self] subscriber in
            guard let self, let scheduler = self.scheduler else {
                subscriber.putNext(.cancelled)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            guard let file = message.media.first(where: { $0 is TelegramMediaFile }) as? TelegramMediaFile else {
                transcriptionLog("\(message.id.id): no file: not transcribed (the server isn't used)")
                LocalMessageTranscription.storeFailure(.failed, context: context, messageId: message.id)
                subscriber.putNext(.failed)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            transcriptionLog("\(message.id.id): \(file.isInstantVideo ? "video" : "voice") message, \(LocalMessageTranscription.duration(file).map { String(format: "%.0f s", $0) } ?? "duration unknown"), on the device")
            self.jobs[message.id] = Job(context: context, message: message, file: file)
            ChatInputDictationModels.holdModels()
            scheduler.request(message.id, outcome: { [weak self] outcome in
                self?.ended(message.id)
                subscriber.putNext(outcome)
                subscriber.putCompletion()
            })
            return EmptyDisposable
        }
        |> runOn(Queue.mainQueue())
    }

    // MARK: - Main queue

    private func ended(_ id: EngineMessage.Id) {
        self.jobs.removeValue(forKey: id)
        if let scheduler = self.scheduler, scheduler.runningKey == nil, scheduler.queuedKeys.isEmpty {
            ChatInputDictationModels.releaseModelsWhenIdle()
        }
    }

    /// Keeps why the device didn't transcribe the message, then ends its transcription with the error its bubble shows
    /// (`failure` says which): too long, or anything else.
    private static func storeFailure(_ failure: LocalTranscriptionFailure, context: AccountContext, messageId: EngineMessage.Id) {
        transcriptionLog("\(messageId.id): not transcribed on the device (\(failure)); the server isn't used")
        LocalMessageTranscription.storeMark(context: context, messageId: messageId)
        let _ = context.engine.messages.storeLocallyDerivedData(messageId: messageId, key: LocalMessageTranscription.failureKey, value: EngineCodableEntry(failure)).startStandalone()
        let _ = context.engine.messages.storeLocallyTranscribedAudio(messageId: messageId, text: "", isFinal: true, error: failure == .tooLong ? .tooLong : .generic).startStandalone()
    }

    /// Fetches, converts and decodes the message's audio, then transcribes it; returns the cancel.
    private func work(_ id: EngineMessage.Id, update: @escaping (String) -> Void, completion: @escaping (MessageTranscriber.Outcome) -> Void) -> () -> Void {
        guard let job = self.jobs[id] else {
            completion(.server(.failed))
            return {}
        }
        if let duration = LocalMessageTranscription.duration(job.file), duration > LocalMessageTranscriptionGate.maximumDuration {
            transcriptionLog("\(id.id): \(Int(duration)) s, longer than \(Int(LocalMessageTranscriptionGate.maximumDuration)) s: too long")
            completion(.server(.tooLong))
            return {}
        }

        /// Main queue only. The download and decoding are disposed of however the run ends: `startStrict` traps on a
        /// disposable that goes away undisposed, and the scheduler drops the cancel of a run that finished.
        final class Run {
            var isDone = false
            var disposables: [Disposable] = []
            /// The message's length, once decoded (seconds).
            var audioSeconds: Double = 0.0
            /// The route the transcriber took (Nanogram's quality gate), set on its queue.
            let reportLock = NSLock()
            var report: TranscriptionRouteReport?

            func disposeAll() {
                let disposables = self.disposables
                self.disposables = []
                for disposable in disposables {
                    disposable.dispose()
                }
            }
        }
        let run = Run()
        let setProgress: (Double?) -> Void = { [weak self] value in
            self?.setDownloadProgress(id, value)
        }
        let context = job.context
        let finish: (MessageTranscriber.Outcome) -> Void = { outcome in
            Queue.mainQueue().async {
                setProgress(nil)
                guard !run.isDone else {
                    return
                }
                run.isDone = true
                run.disposeAll()
                // Nanogram: the quality gate over what the device wrote (its bubble offers the server more strongly).
                if case let .transcribed(_, text, _) = outcome {
                    run.reportLock.lock()
                    let report = run.report
                    run.reportLock.unlock()
                    let signs = TranscriptionQualityGate.assess(text: text, audioSeconds: run.audioSeconds, isUnsureLanguage: report?.isUnsure ?? false)
                    transcriptionLog("\(id.id): quality \(signs.isEmpty ? "fine" : "may be poor (\(signs.rawValue))")")
                    LocalMessageTranscription.storeQuality(signs, context: context, messageId: id)
                }
                completion(outcome)
            }
        }
        let messageTranscription = ChatInputDictationModels.makeMessageTranscriber(context: job.context, nanogramEngines: true, log: { line in
            transcriptionLog("\(id.id): \(line)")
        }, report: { report in
            run.reportLock.lock()
            run.report = report
            run.reportLock.unlock()
        })
        let transcriber = messageTranscription.transcriber

        let file = job.file
        let fetch = job.context.engine.resources.fetch(reference: FileMediaReference.message(message: MessageReference(job.message._asMessage()), media: file).resourceReference(file.resource), userLocation: .peer(id.peerId), userContentType: MediaResourceUserContentType(file: file))
        run.disposables.append(fetch.startStrict(error: { _ in
            transcriptionLog("\(id.id): the download failed")
            finish(.server(.failed))
        }))

        let decodeQueue = self.decodeQueue
        let start = CFAbsoluteTimeGetCurrent()
        let path: Signal<String?, NoError> = job.context.engine.resources.data(resource: EngineMediaResource(file.resource))
        |> filter { $0.isComplete }
        |> take(1)
        |> map { data -> String? in
            return data.path
        }
        |> timeout(120.0, queue: Queue.mainQueue(), alternate: .single(nil))
        /// The audio as the models hear it, with its level in dBFS (for the log), both worked out on the decoding queue.
        let decoded: Signal<(samples: [Float], level: Float)?, NoError> = path
        |> mapToSignal { path -> Signal<[Float]?, NoError> in
            guard let path else {
                return .single(nil)
            }
            if file.isVoice {
                // Telegram's voice messages are Ogg Opus: decoded straight at 16 kHz (`VoiceMessageAudio`). Anything else
                // sent as a voice message (a bot's MP3 or M4A) goes the general way: to AAC, then `MessageAudioDecoder`.
                return Signal<[Float]?, NoError> { subscriber in
                    subscriber.putNext(VoiceMessageAudio.decodeOggOpus(path: path))
                    subscriber.putCompletion()
                    return EmptyDisposable
                }
                |> runOn(decodeQueue)
                |> mapToSignal { samples -> Signal<[Float]?, NoError> in
                    if let samples {
                        return .single(samples)
                    }
                    transcriptionLog("\(id.id): not an Ogg Opus voice message: converted to AAC")
                    return convertOpusToAAC(sourcePath: path, allocateTempFile: {
                        return EngineTempBox.shared.tempFile(fileName: "audio.m4a").path
                    })
                    |> deliverOn(decodeQueue)
                    |> map { path -> [Float]? in
                        return path.flatMap { MessageAudioDecoder.decode(url: URL(fileURLWithPath: $0)) }
                    }
                }
            }
            // AVAudioFile tells the container by the extension; the downloaded resource has none.
            return Signal<String?, NoError> { subscriber in
                let copy = EngineTempBox.shared.tempFile(fileName: "video.mp4").path
                let _ = try? FileManager.default.removeItem(atPath: copy)
                let linked = (try? FileManager.default.linkItem(atPath: path, toPath: copy)) != nil || (try? FileManager.default.copyItem(atPath: path, toPath: copy)) != nil
                subscriber.putNext(linked ? copy : nil)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            |> runOn(decodeQueue)
            |> map { path -> [Float]? in
                return path.flatMap { MessageAudioDecoder.decode(url: URL(fileURLWithPath: $0)) }
            }
        }
        |> map { samples -> (samples: [Float], level: Float)? in
            guard let samples, !samples.isEmpty else {
                return nil
            }
            return (samples, VoiceMessageAudio.level(samples))
        }
        run.disposables.append((decoded
        |> deliverOnMainQueue).startStrict(next: { decoded in
            guard !run.isDone else {
                return
            }
            guard let decoded else {
                transcriptionLog("\(id.id): no audio (download, conversion or decoding)")
                finish(.server(.failed))
                return
            }
            let samples = decoded.samples
            let level = decoded.level
            run.audioSeconds = Double(samples.count) / Double(MessageAudioDecoder.sampleRate)
            transcriptionLog("\(id.id): audio ready in \(Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())) ms, \(String(format: "%.1f", Double(samples.count) / Double(MessageAudioDecoder.sampleRate))) s at \(String(format: "%.1f", level)) dBFS")
            transcriber.transcribe(samples, callbackQueue: DispatchQueue.main, downloadProgress: { value in
                if !run.isDone {
                    setProgress(value)
                }
            }, update: { text in
                if !run.isDone {
                    update(text)
                }
            }, completion: { outcome in
                finish(outcome)
            })
        }))

        return {
            run.isDone = true
            run.disposeAll()
            transcriber.cancel()
            setProgress(nil)
            messageTranscription.cancelPreparation()
        }
    }

    private static func duration(_ file: TelegramMediaFile) -> Double? {
        for attribute in file.attributes {
            switch attribute {
            case let .Audio(_, duration, _, _, _):
                return Double(duration)
            case let .Video(duration, _, _, _, _, _):
                return duration
            default:
                break
            }
        }
        return nil
    }
}
