import Foundation
import UIKit
import SwiftSignalKit
import AVFoundation

private var managedAudioSessionLogger: (String) -> Void = { _ in }

public func setManagedAudioSessionLogger(_ f: @escaping (String) -> Void) {
    managedAudioSessionLogger = f
}

func managedAudioSessionLog(_ what: @autoclosure () -> String) {
    managedAudioSessionLogger(what())
}

/// One line in the short log for a route request: what was asked and where the audio went. The loudspeaker request is the
/// one that silently does nothing on some devices, so a miss is named. Both session implementations log it.
func logOutputRequestResult(_ outputMode: AudioSessionOutputMode, where place: String) {
    let outputTypes = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }
    let destination = audioRouteDestination(outputPortTypes: outputTypes)
    var line = "ManagedAudioSession output request \(outputMode) (\(place)) -> route \(destination) outputs=\(outputTypes)"
    if case .custom(.speaker) = outputMode, loudspeakerRequestMissedRoute(outputPortTypes: outputTypes) {
        line += " MISSED: the loudspeaker was requested but the route is not on it"
    }
    managedAudioSessionLog(line)
}

/// A call's output selection applied to the session CallKit activated (`applyVoiceChatOutputModeInCurrentAudioSession`),
/// for both session implementations. Some devices leave the audio on the receiver after an override to the loudspeaker
/// (owner report: iPhone 14, 1:1 call, no Bluetooth), so a loudspeaker request is applied once more 0.3 s later if it is
/// still the latest one and still missed (533570d40).
final class VoiceChatOutputModeRequests {
    private let generation = Atomic<Int>(value: 0)

    func apply(_ outputMode: AudioSessionOutputMode) {
        let generation = self.generation.modify { $0 + 1 }
        self.apply(outputMode, generation: generation, attempt: 0)
    }

    private func apply(_ outputMode: AudioSessionOutputMode, generation: Int, attempt: Int) {
        if attempt != 0 {
            managedAudioSessionLog("applyVoiceChatOutputModeInCurrentAudioSession \(outputMode) attempt \(attempt)")
        }
        applyVoiceChatOutputModeToAudioSession(outputMode: outputMode)
        logOutputRequestResult(outputMode, where: "CallKit session")

        if case .custom(.speaker) = outputMode {
            let outputTypes = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }
            let isLatest = self.generation.with { $0 } == generation
            if loudspeakerRequestShouldBeRetried(outputPortTypes: outputTypes, attempt: attempt, isLatestRequest: isLatest) {
                managedAudioSessionLog("ManagedAudioSession loudspeaker request missed, applying it again in 0.3 s")
                Queue.mainQueue().after(0.3, { [weak self] in
                    guard let self, self.generation.with({ $0 }) == generation else {
                        return
                    }
                    self.apply(outputMode, generation: generation, attempt: attempt + 1)
                })
            }
        }
    }
}

// Nanogram additions to the shared value types (upstream 13.5 moved the types to `ManagedAudioSessionTypes.swift`).
public extension ManagedAudioSessionType {
    /// The session a round-video message recording asks for, in the chat (`VideoMessageCameraScreen`)
    /// and in story replies (the legacy `TGVideoMessageCaptureController`).
    ///
    /// It is a non-video `.record`: round videos keep `AVAudioSession.Mode.default`, the only mode
    /// that allows full-bandwidth Bluetooth recording, so AirPods are not narrowband.
    static func videoMessageRecording(pauseMusicOnRecording: Bool) -> ManagedAudioSessionType {
        return .record(speaker: false, video: false, withOthers: !pauseMusicOnRecording)
    }

    /// Whether the session asks for full-bandwidth Bluetooth recording (iOS 26+, e.g. AirPods with
    /// H2), with HFP as the fallback on routes that do not support it.
    ///
    /// Only non-video recording (voice and round-video messages) qualifies: the option is compatible
    /// only with `AVAudioSession.Mode.default` (video recording uses `.videoRecording`), and calls
    /// (`.voiceChat`/`.videoChat`) must not take its added input latency.
    var usesBluetoothHighQualityRecording: Bool {
        if case .record(_, false, _) = self {
            return true
        }
        return false
    }
}

/// How a port picked in the call's audio menu appears in text: its kind and the tag of its uid (`bluetooth#539f39`), never
/// its name ("<first name>'s AirPods Pro") or its uid (a Bluetooth address). Without this, Swift's default description
/// lists every stored field, and `AudioSessionOutputMode` values are put into the session's log lines, which go to the
/// always-on critical log.
extension AudioSessionPort: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        return "\(self.type)#\(audioPortLogTag(uid: self.uid))"
    }

    public var debugDescription: String {
        return self.description
    }

    /// `dump` and debuggers read a value's fields through its mirror; it shows the same two things.
    public var customMirror: Mirror {
        return Mirror(self, children: ["type": self.type, "tag": audioPortLogTag(uid: self.uid)], displayStyle: .struct)
    }
}

extension AudioSessionOutput: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .builtin:
            return "builtin"
        case .speaker:
            return "speaker"
        case .headphones:
            return "headphones"
        case let .port(port):
            return "port(\(port))"
        }
    }

    public var debugDescription: String {
        return self.description
    }
}

/// The log lines put the mode in as it is ("setup custom(port(bluetooth#539f39)) for voiceCall"); see `AudioSessionPort`.
extension AudioSessionOutputMode: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .system:
            return "system"
        case .speakerIfNoHeadphones:
            return "speakerIfNoHeadphones"
        case let .custom(output):
            return "custom(\(output))"
        }
    }

    public var debugDescription: String {
        return self.description
    }
}

private final class HolderRecord {
    let id: Int32
    var audioSessionType: ManagedAudioSessionType
    let control: ManagedAudioSessionControl
    let activate: (ManagedAudioSessionControl) -> Void
    let deactivate: (Bool) -> Signal<Void, NoError>
    let headsetConnectionStatusChanged: (Bool) -> Void
    let availableOutputsChanged: ([AudioSessionOutput], AudioSessionOutput?) -> Void
    let once: Bool
    var outputMode: AudioSessionOutputMode
    var active: Bool = false
    var deactivatingDisposable: Disposable? = nil
    
    init(id: Int32, audioSessionType: ManagedAudioSessionType, control: ManagedAudioSessionControl, activate: @escaping (ManagedAudioSessionControl) -> Void, deactivate: @escaping (Bool) -> Signal<Void, NoError>, headsetConnectionStatusChanged: @escaping (Bool) -> Void, availableOutputsChanged: @escaping ([AudioSessionOutput], AudioSessionOutput?) -> Void, once: Bool, outputMode: AudioSessionOutputMode) {
        self.id = id
        self.audioSessionType = audioSessionType
        self.control = control
        self.activate = activate
        self.deactivate = deactivate
        self.headsetConnectionStatusChanged = headsetConnectionStatusChanged
        self.availableOutputsChanged = availableOutputsChanged
        self.once = once
        self.outputMode = outputMode
    }
}

private final class ManagedAudioSessionControlActivate {
    let f: (AudioSessionActivationState) -> Void
    
    init(_ f: @escaping (AudioSessionActivationState) -> Void) {
        self.f = f
    }
}

/// What the session found once it activated: `isHeadsetConnected` is read after the holder's
/// category has been applied, so it reflects the route the call will actually use.
public struct AudioSessionActivationState {
    public let isHeadsetConnected: Bool
    
    /// Public so another `ManagedAudioSession` implementation can complete an activation.
    public init(isHeadsetConnected: Bool) {
        self.isHeadsetConnected = isHeadsetConnected
    }
}

public class ManagedAudioSessionControl {
    private let setupImpl: (Bool) -> Void
    private let activateImpl: (ManagedAudioSessionControlActivate) -> Void
    private let setupAndActivateImpl: (Bool, ManagedAudioSessionControlActivate) -> Void
    private let setOutputModeImpl: (AudioSessionOutputMode) -> Void
    private let setTypeImpl: (ManagedAudioSessionType, @escaping () -> Void) -> Void
    
    fileprivate init(setupImpl: @escaping (Bool) -> Void, activateImpl: @escaping (ManagedAudioSessionControlActivate) -> Void, setOutputModeImpl: @escaping (AudioSessionOutputMode) -> Void, setupAndActivateImpl: @escaping (Bool, ManagedAudioSessionControlActivate) -> Void, setTypeImpl: @escaping (ManagedAudioSessionType, @escaping () -> Void) -> Void) {
        self.setupImpl = setupImpl
        self.activateImpl = activateImpl
        self.setOutputModeImpl = setOutputModeImpl
        self.setupAndActivateImpl = setupAndActivateImpl
        self.setTypeImpl = setTypeImpl
    }
    
    /// Lets another `ManagedAudioSession` implementation (a test double, for one) hand out
    /// controls. The closures mirror the public methods one to one.
    public convenience init(
        setup: @escaping (Bool) -> Void,
        activate: @escaping (@escaping (AudioSessionActivationState) -> Void) -> Void,
        setOutputMode: @escaping (AudioSessionOutputMode) -> Void,
        setupAndActivate: @escaping (Bool, @escaping (AudioSessionActivationState) -> Void) -> Void,
        setType: @escaping (ManagedAudioSessionType, @escaping () -> Void) -> Void
    ) {
        self.init(setupImpl: setup, activateImpl: { completion in
            activate(completion.f)
        }, setOutputModeImpl: setOutputMode, setupAndActivateImpl: { synchronous, completion in
            setupAndActivate(synchronous, completion.f)
        }, setTypeImpl: setType)
    }
    
    public func setup(synchronous: Bool = false) {
        self.setupImpl(synchronous)
    }
    
    public func activate(_ completion: @escaping (AudioSessionActivationState) -> Void) {
        self.activateImpl(ManagedAudioSessionControlActivate(completion))
    }
    
    public func setupAndActivate(synchronous: Bool = false, _ completion: @escaping (AudioSessionActivationState) -> Void) {
        self.setupAndActivateImpl(synchronous, ManagedAudioSessionControlActivate(completion))
    }
    
    public func setOutputMode(_ mode: AudioSessionOutputMode) {
        self.setOutputModeImpl(mode)
    }
    
    public func setType(_ audioSessionType: ManagedAudioSessionType, completion: @escaping () -> Void) {
        self.setTypeImpl(audioSessionType, completion)
    }
}

public final class ManagedAudioSessionClientParams {
    public let audioSessionType: ManagedAudioSessionType
    public let outputMode: AudioSessionOutputMode
    public let once: Bool
    public let activateImmediately: Bool
    /// Re-running `manualActivate` while this client is already active is safe and restarts its audio.
    /// `ConcurrentManagedAudioSession` then hands the session straight back when CallKit deactivates its
    /// session at a call's end, instead of deactivating the client (which would pause it).
    public let restartsAudioOnActivation: Bool
    /// The client records voice messages, which may record during a call: `ConcurrentManagedAudioSession` admits
    /// it next to a call instead of making it wait (the call mutes itself meanwhile, `isRecordingDuringCall`).
    /// A video message pushes the same type and does not set it.
    public let recordsDuringCalls: Bool
    public let manualActivate: (ManagedAudioSessionControl) -> Void
    public let deactivate: (Bool) -> Signal<Void, NoError>
    public let headsetConnectionStatusChanged: (Bool) -> Void
    public let availableOutputsChanged: ([AudioSessionOutput], AudioSessionOutput?) -> Void
    
    public init(
        audioSessionType: ManagedAudioSessionType,
        outputMode: AudioSessionOutputMode = .system,
        once: Bool = false,
        activateImmediately: Bool = false,
        restartsAudioOnActivation: Bool = false,
        recordsDuringCalls: Bool = false,
        manualActivate: @escaping (ManagedAudioSessionControl) -> Void,
        deactivate: @escaping (Bool) -> Signal<Void, NoError>,
        headsetConnectionStatusChanged: @escaping (Bool) -> Void,
        availableOutputsChanged: @escaping ([AudioSessionOutput], AudioSessionOutput?) -> Void
    ) {
        self.audioSessionType = audioSessionType
        self.outputMode = outputMode
        self.once = once
        self.activateImmediately = activateImmediately
        self.restartsAudioOnActivation = restartsAudioOnActivation
        self.recordsDuringCalls = recordsDuringCalls
        self.manualActivate = manualActivate
        self.deactivate = deactivate
        self.headsetConnectionStatusChanged = headsetConnectionStatusChanged
        self.availableOutputsChanged = availableOutputsChanged
    }
}

public protocol ManagedAudioSession: AnyObject {
    func getIsHeadsetPluggedIn() -> Bool
    /// Synchronously reports whether the audio session is currently set up for recording.
    /// Callers on the main thread use this to avoid pushing a playback session on top of an
    /// active recorder, which would deactivate and therefore stop it.
    func getIsRecordingActive() -> Bool
    func headsetConnected() -> Signal<Bool, NoError>
    func isActive() -> Signal<Bool, NoError>
    func isPlaybackActive() -> Signal<Bool, NoError>
    func isOtherAudioPlaying() -> Bool
    func didActivateWithZeroVolume() -> Signal<Void, NoError>
    
    func push(params: ManagedAudioSessionClientParams) -> Disposable
    func dropAll()
    func applyVoiceChatOutputModeInCurrentAudioSession(outputMode: AudioSessionOutputMode)
    func callKitActivatedAudioSession()
    func callKitDeactivatedAudioSession()
    /// True while a recorder that records during calls runs next to a call (concurrent session only). Calls mute
    /// themselves meanwhile.
    func isRecordingDuringCall() -> Signal<Bool, NoError>
    /// Whether a voice message may record during a call (`recordsDuringCalls`): only the concurrent session admits
    /// one next to a call. The chat asks before it refuses a recording because a call is in progress.
    var admitsVoiceMessagesDuringCalls: Bool { get }
}

public extension ManagedAudioSession {
    func isRecordingDuringCall() -> Signal<Bool, NoError> {
        return .single(false)
    }

    var admitsVoiceMessagesDuringCalls: Bool {
        return false
    }

    func push(
        audioSessionType: ManagedAudioSessionType,
        outputMode: AudioSessionOutputMode = .system,
        once: Bool = false,
        recordsDuringCalls: Bool = false,
        activate: @escaping (AudioSessionActivationState) -> Void,
        deactivate: @escaping (Bool) -> Signal<Void, NoError>
    ) -> Disposable {
        return self.push(audioSessionType: audioSessionType, once: once, recordsDuringCalls: recordsDuringCalls, manualActivate: { control in
            control.setupAndActivate(synchronous: false, { state in
                activate(state)
            })
        }, deactivate: deactivate)
    }
    
    func push(
        audioSessionType: ManagedAudioSessionType,
        outputMode: AudioSessionOutputMode = .system,
        once: Bool = false,
        recordsDuringCalls: Bool = false,
        activateImmediately: Bool = false,
        restartsAudioOnActivation: Bool = false,
        manualActivate: @escaping (ManagedAudioSessionControl) -> Void,
        deactivate: @escaping (Bool) -> Signal<Void, NoError>,
        headsetConnectionStatusChanged: @escaping (Bool) -> Void = { _ in },
        availableOutputsChanged: @escaping ([AudioSessionOutput], AudioSessionOutput?) -> Void = { _, _ in }
    ) -> Disposable {
        return self.push(params: ManagedAudioSessionClientParams(
            audioSessionType: audioSessionType,
            outputMode: outputMode,
            once: once,
            activateImmediately: activateImmediately,
            restartsAudioOnActivation: restartsAudioOnActivation,
            recordsDuringCalls: recordsDuringCalls,
            manualActivate: manualActivate,
            deactivate: deactivate,
            headsetConnectionStatusChanged: headsetConnectionStatusChanged,
            availableOutputsChanged: availableOutputsChanged
        ))
    }
}

var sharedManagedAudioSessionValue: ManagedAudioSession?
public var sharedManagedAudioSession: ManagedAudioSession? {
    return sharedManagedAudioSessionValue
}

/// Guards the delayed retry of a failed `setActive(false)`: the retry may only run while the session is still idle
/// and no later request has activated, reconfigured or deactivated it since the retry was scheduled.
public struct ManagedAudioSessionDeactivationRetryGate {
    public private(set) var generation: Int = 0
    
    public init() {
    }
    
    /// Any session state change; returns the token a retry scheduled now must carry.
    @discardableResult
    public mutating func advance() -> Int {
        self.generation += 1
        return self.generation
    }
    
    public func allowsRetry(token: Int, sessionIsIdle: Bool) -> Bool {
        return sessionIsIdle && token == self.generation
    }
}

public final class ManagedAudioSessionImpl: NSObject, ManagedAudioSession {
    /// When enabled, recording sessions (voice messages, video messages, the story camera) never pin
    /// a preferred input port, do not allow Bluetooth HFP and do not override the output to the speaker,
    /// and instead follow the system-wide microphone selection
    /// (Settings ▸ Sounds & Haptics ▸ Input, or the iOS 26 Control Center input picker).
    /// Both sessions pass it to the policy (`audioSessionOptions`) and the backend reads it
    /// (`applyAudioSessionOutputMode`); a change applies from the next configuration a session writes.
    /// Set from Debug Settings ▸ "Recording: respect system microphone".
    public static var respectsSystemRecordingInput: Bool = false

    private var nextId: Int32 = 0
    private let queue: Queue
    private let hasLoudspeaker: Bool
    private var holders: [HolderRecord] = []
    private let isRecordingActiveSync = Atomic<Bool>(value: false)
    private let voiceChatOutputRequests = VoiceChatOutputModeRequests()
    private var currentTypeAndOutputMode: (ManagedAudioSessionType, AudioSessionOutputMode)? {
        didSet {
            let _ = self.isRecordingActiveSync.swap(self.currentTypeAndOutputMode?.0.isRecord ?? false)
        }
    }
    private var deactivateTimer: SwiftSignalKit.Timer?
    private var deactivationRetryGate = ManagedAudioSessionDeactivationRetryGate()
    /// Touched only on `queue`.
    private var routeLogDeduplicator = AudioRouteLogDeduplicator()
    
    private let isHeadsetPluggedInSync = Atomic<Bool>(value: false)
    private var isHeadsetPluggedInValue = false {
        didSet {
            if self.isHeadsetPluggedInValue != oldValue {
                let _ = self.isHeadsetPluggedInSync.swap(self.isHeadsetPluggedInValue)
            }
        }
    }
    
    public func getIsHeadsetPluggedIn() -> Bool {
        return self.isHeadsetPluggedInSync.with { $0 }
    }
    
    public func getIsRecordingActive() -> Bool {
        return self.isRecordingActiveSync.with { $0 }
    }
    
    private let outputsToHeadphonesSubscribers = Bag<(Bool) -> Void>()
    
    private var availableOutputsValue: [AudioSessionOutput] = []
    private var currentOutputValue: AudioSessionOutput?
    
    private let isActiveSubscribers = Bag<(Bool) -> Void>()
    private let isPlaybackActiveSubscribers = Bag<(Bool) -> Void>()
    
    private var isActiveValue: Bool = false
    private var callKitAudioSessionIsActive: Bool = false
    
    private var outputVolumeObservation: NSKeyValueObservation?
    // Coalesces a burst of volume changes (a Control Center slider drag) into one log line with the level it settles at.
    private var outputVolumeLogTimer: SwiftSignalKit.Timer?

    private let zeroVolumeEvents = ValuePipe<Void>()
    public func didActivateWithZeroVolume() -> Signal<Void, NoError> {
        return self.zeroVolumeEvents.signal()
    }
    
    override public init() {
        self.queue = Queue()
        
        self.hasLoudspeaker = UIDevice.current.model == "iPhone"
        
        super.init()
        
        let queue = self.queue
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(), queue: nil, using: { [weak self] notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            queue.async {
                if let reason {
                    managedAudioSessionLog("ManagedAudioSession route change: \(audioSessionRouteChangeReasonDescription(reason))")
                }
                self?.updateCurrentAudioRouteInfo()
            }
        })

        // The hardware volume buttons during a call: whether they reach the session at all, and the level they leave
        // the call at, which a call log otherwise never shows.
        self.outputVolumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new], changeHandler: { [weak self] _, _ in
            queue.async {
                guard let self, let (type, _) = self.currentTypeAndOutputMode else {
                    return
                }
                switch type {
                case .voiceCall, .videoCall:
                    break
                default:
                    return
                }
                self.outputVolumeLogTimer?.invalidate()
                let outputVolumeLogTimer = SwiftSignalKit.Timer(timeout: 0.5, repeat: false, completion: { [weak self] in
                    guard let self else {
                        return
                    }
                    self.outputVolumeLogTimer = nil
                    guard let (type, _) = self.currentTypeAndOutputMode else {
                        return
                    }
                    switch type {
                    case .voiceCall, .videoCall:
                        managedAudioSessionLog("ManagedAudioSession output volume changed during \(type): \(audioOutputStateDescription())")
                    default:
                        break
                    }
                }, queue: queue)
                self.outputVolumeLogTimer = outputVolumeLogTimer
                outputVolumeLogTimer.start()
            }
        })
        
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: nil, using: { [weak self] notification in
            managedAudioSessionLog("Interruption received")

            guard let info = notification.userInfo,
                let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
                    return
            }

            managedAudioSessionLog("Interruption type: \(type)")
            
            queue.async {
                if let strongSelf = self {
                    if type == .began {
                        strongSelf.updateHolders(interruption: true)
                    }
                }
            }
        })

        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereLostNotification, object: AVAudioSession.sharedInstance(), queue: nil, using: { [weak self] _ in
            managedAudioSessionLog("Media Services were lost")
            queue.after(1.0, {
                if let strongSelf = self {
                    if let (type, outputMode) = strongSelf.currentTypeAndOutputMode {
                        strongSelf.setup(type: type, outputMode: outputMode, activateNow: true)
                    }
                }
            })
        })
        
        queue.async {
            self.isHeadsetPluggedInValue = self.isHeadsetPluggedIn()
            self.updateCurrentAudioRouteInfo()
        }
        
        sharedManagedAudioSessionValue = self
    }
    
    deinit {
        self.deactivateTimer?.invalidate()
    }
    
    private func updateCurrentAudioRouteInfo() {
        // Logged only when the route changed (`AudioRouteLogDeduplicator`). The hardware volume (upstream 13.5 logs
        // it here through `audioOutputStateDescription`, which also names the ports) is appended without port names;
        // a volume change alone does not repeat the line, `outputVolumeObservation` logs those during calls.
        let routeDescription = audioInputStateDescription()
        if self.routeLogDeduplicator.shouldLog(routeDescription) {
            managedAudioSessionLog("ManagedAudioSession current route: \(routeDescription) outputVolume=\(String(format: "%.3f", AVAudioSession.sharedInstance().outputVolume))")
        }

        let value = self.isHeadsetPluggedIn()
        if self.isHeadsetPluggedInValue != value {
            self.isHeadsetPluggedInValue = value
            if let (_, outputMode) = self.currentTypeAndOutputMode {
                if case .speakerIfNoHeadphones = outputMode {
                    self.updateOutputMode(outputMode)
                }
            }
            for subscriber in self.outputsToHeadphonesSubscribers.copyItems() {
                subscriber(value)
            }
            for i in 0 ..< self.holders.count {
                if self.holders[i].active {
                    self.holders[i].headsetConnectionStatusChanged(value)
                    break
                }
            }
        }
        
        let (availableOutputs, activeOutput) = readAudioSessionOutputs(hasLoudspeaker: self.hasLoudspeaker)
        
        if self.availableOutputsValue != availableOutputs || self.currentOutputValue != activeOutput {
            self.availableOutputsValue = availableOutputs
            self.currentOutputValue = activeOutput
            for i in 0 ..< self.holders.count {
                if self.holders[i].active {
                    self.holders[i].availableOutputsChanged(availableOutputs, activeOutput)
                    break
                }
            }
        }
    }
    
    public func headsetConnected() -> Signal<Bool, NoError> {
        let queue = self.queue
        return Signal { [weak self] subscriber in
            if let strongSelf = self {
                subscriber.putNext(strongSelf.isHeadsetPluggedInValue)
                
                let index = strongSelf.outputsToHeadphonesSubscribers.add({ value in
                    subscriber.putNext(value)
                })
                
                return ActionDisposable {
                    queue.async {
                        if let strongSelf = self {
                            strongSelf.outputsToHeadphonesSubscribers.remove(index)
                        }
                    }
                }
            } else {
                return EmptyDisposable
            }
        } |> runOn(queue)
    }
    
    public func isActive() -> Signal<Bool, NoError> {
        let queue = self.queue
        return Signal { [weak self] subscriber in
            if let strongSelf = self {
                subscriber.putNext(strongSelf.isActiveValue || strongSelf.callKitAudioSessionIsActive)
                
                let index = strongSelf.isActiveSubscribers.add({ value in
                    subscriber.putNext(value)
                })
                
                return ActionDisposable {
                    queue.async {
                        if let strongSelf = self {
                            strongSelf.isActiveSubscribers.remove(index)
                        }
                    }
                }
            } else {
                return EmptyDisposable
            }
        } |> runOn(queue)
    }
    
    public func isPlaybackActive() -> Signal<Bool, NoError> {
        let queue = self.queue
        return Signal { [weak self] subscriber in
            if let strongSelf = self {
                subscriber.putNext(strongSelf.currentTypeAndOutputMode?.0.isPlay ?? false)
                
                let index = strongSelf.isPlaybackActiveSubscribers.add({ value in
                    subscriber.putNext(value)
                })
                
                return ActionDisposable {
                    queue.async {
                        if let strongSelf = self {
                            strongSelf.isPlaybackActiveSubscribers.remove(index)
                        }
                    }
                }
            } else {
                return EmptyDisposable
            }
        } |> runOn(queue)
    }
    
    public func isOtherAudioPlaying() -> Bool {
        return AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint
    }
    
    public func push(params: ManagedAudioSessionClientParams) -> Disposable {
        let audioSessionType = params.audioSessionType
        let outputMode = params.outputMode
        let once = params.once
        let activateImmediately = params.activateImmediately
        let manualActivate = params.manualActivate
        let deactivate = params.deactivate
        let headsetConnectionStatusChanged = params.headsetConnectionStatusChanged
        let availableOutputsChanged = params.availableOutputsChanged
        
        let id = OSAtomicIncrement32(&self.nextId)
        let queue = self.queue
        queue.async { [self] in
            self.holders.append(HolderRecord(id: id, audioSessionType: audioSessionType, control: ManagedAudioSessionControl(setupImpl: { [weak self] synchronous in
                let f: () -> Void = {
                    if let strongSelf = self {
                        for holder in strongSelf.holders {
                            if holder.id == id && holder.active {
                                strongSelf.setup(type: audioSessionType, outputMode: holder.outputMode, activateNow: activateImmediately)
                                break
                            }
                        }
                    }
                }
                
                if synchronous {
                    queue.sync(f)
                } else {
                    queue.async(f)
                }
            }, activateImpl: { [weak self] completion in
                if let strongSelf = self {
                    strongSelf.queue.async {
                        for holder in strongSelf.holders {
                            if holder.id == id && holder.active {
                                if strongSelf.currentTypeAndOutputMode?.0 != holder.audioSessionType || strongSelf.currentTypeAndOutputMode?.1 != holder.outputMode {
                                    strongSelf.setup(type: holder.audioSessionType, outputMode: holder.outputMode, activateNow: true)
                                } else {
                                    strongSelf.activate()
                                }
                                completion.f(AudioSessionActivationState(isHeadsetConnected: strongSelf.isHeadsetPluggedInValue))
                                break
                            }
                        }
                    }
                }
            }, setOutputModeImpl: { [weak self] value in
                if let strongSelf = self {
                    strongSelf.queue.async {
                        for holder in strongSelf.holders {
                            if holder.id == id {
                                if holder.outputMode != value {
                                    holder.outputMode = value
                                }
                                
                                if holder.active {
                                    strongSelf.updateOutputMode(value)
                                }
                            }
                        }
                    }
                }
            }, setupAndActivateImpl: { [weak self] synchronous, completion in
                queue.async {
                    let f: () -> Void = {
                        if let strongSelf = self {
                            for holder in strongSelf.holders {
                                if holder.id == id && holder.active {
                                    strongSelf.setup(type: audioSessionType, outputMode: holder.outputMode, activateNow: true)
                                    completion.f(AudioSessionActivationState(isHeadsetConnected: strongSelf.isHeadsetPluggedInValue))
                                    break
                                }
                            }
                        }
                    }
                    
                    if synchronous {
                        queue.sync(f)
                    } else {
                        queue.async(f)
                    }
                }
            }, setTypeImpl: { [weak self] audioSessionType, completion in
                queue.async {
                    if let strongSelf = self {
                        for holder in strongSelf.holders {
                            if holder.id == id {
                                if holder.audioSessionType != audioSessionType {
                                    holder.audioSessionType = audioSessionType
                                }
                                
                                if holder.active {
                                    strongSelf.updateAudioSessionType(audioSessionType)
                                }
                            }
                        }
                    }
                    
                    completion()
                }
            }), activate: { [weak self] state in
                manualActivate(state)
                queue.async {
                    if let strongSelf = self {
                        strongSelf.updateCurrentAudioRouteInfo()
                        availableOutputsChanged(strongSelf.availableOutputsValue, strongSelf.currentOutputValue)
                    }
                }
            }, deactivate: deactivate, headsetConnectionStatusChanged: headsetConnectionStatusChanged, availableOutputsChanged: availableOutputsChanged, once: once, outputMode: outputMode))
            self.updateHolders()
        }
        return ActionDisposable { [weak self] in
            if let strongSelf = self {
                strongSelf.queue.async {
                    strongSelf.removeDeactivatedHolder(id: id)
                }
            }
        }
    }

    public func dropAll() {
        self.queue.async {
            self.updateHolders(interruption: true)
        }
    }
    
    private func removeDeactivatedHolder(id: Int32) {
        assert(self.queue.isCurrent())
        
        for i in 0 ..< self.holders.count {
            if self.holders[i].id == id {
                self.holders[i].deactivatingDisposable?.dispose()
                self.holders.remove(at: i)
                self.updateHolders()
                break
            }
        }
    }
    
    private func updateHolders(interruption: Bool = false) {
        assert(self.queue.isCurrent())
        
        managedAudioSessionLog("holder count \(self.holders.count)")
        
        if !self.holders.isEmpty {
            var activeIndex: Int?
            var deactivating = false
            var index = 0
            for record in self.holders {
                if record.active {
                    activeIndex = index
                    break
                }
                else if record.deactivatingDisposable != nil {
                    deactivating = true
                }
                index += 1
            }
            
            var lastIsRecordWithOthers = false
            if let lastHolder = self.holders.last {
                if case let .record(_, _, withOthers) = lastHolder.audioSessionType {
                    lastIsRecordWithOthers = withOthers
                }
            }
            if !deactivating {
                if let activeIndex = activeIndex {
                    var deactivate = false
                    var temporary = false
                    
                    if interruption {
                        if self.holders[activeIndex].audioSessionType != .voiceCall {
                            deactivate = true
                        }
                    } else {
                        if activeIndex != self.holders.count - 1 {
                            if self.holders[activeIndex].audioSessionType == .voiceCall {
                                // A call keeps its session against anything pushed on top of it,
                                // including a recording that mixes with other audio: deactivating the
                                // call's holder, even temporarily, makes PresentationCall drop its
                                // audio-session control and tear down the call's audio device.
                                deactivate = false
                            } else if lastIsRecordWithOthers {
                                deactivate = true
                                temporary = true
                            } else {
                                deactivate = true
                            }
                        }
                    }
                    
                    if deactivate {
                        let record = self.holders[activeIndex]
                        record.active = false
                        let id = record.id
                        // Bookkept before the client's signal starts: `deliverOn(self.queue)` runs
                        // inline on this queue, so a `.complete()` / `.single(Void())` deactivation
                        // finishes inside `start()`. Storing the disposable afterwards left a stale
                        // "deactivating" marker that blocked every later activation, and for a
                        // `once` holder (removed by the completion) wrote through a shifted index.
                        let disposable = MetaDisposable()
                        record.deactivatingDisposable = disposable
                        disposable.set((record.deactivate(temporary)
                        |> deliverOn(self.queue)).start(completed: { [weak self] in
                            guard let strongSelf = self else {
                                return
                            }
                            var index = 0
                            for currentRecord in strongSelf.holders {
                                if currentRecord.id == id {
                                    currentRecord.deactivatingDisposable = nil
                                    if currentRecord.once {
                                        strongSelf.holders.remove(at: index)
                                    }
                                    break
                                }
                                index += 1
                            }
                            strongSelf.updateHolders()
                        }))
                    }
                } else if activeIndex == nil {
                    let lastIndex = self.holders.count - 1
                    
                    self.deactivateTimer?.invalidate()
                    self.deactivateTimer = nil
                    
                    self.holders[lastIndex].active = true
                    self.holders[lastIndex].activate(self.holders[lastIndex].control)
                }
            }
        } else {
            self.applyNoneDelayed()
        }
    }
    
    private func applyNoneDelayed() {
        self.deactivateTimer?.invalidate()
        
        var immediately = false
        if let mode = self.currentTypeAndOutputMode?.0 {
            switch mode {
                case .voiceCall, .record:
                    immediately = true
                default:
                    break
            }
        }
        
        if immediately {
            self.applyNone()
        } else {
            let deactivateTimer = SwiftSignalKit.Timer(timeout: 1.0, repeat: false, completion: { [weak self] in
                if let strongSelf = self {
                    strongSelf.applyNone()
                }
            }, queue: self.queue)
            self.deactivateTimer = deactivateTimer
            deactivateTimer.start()
        }
    }
    
    private func isHeadsetPluggedIn() -> Bool {
        assert(self.queue.isCurrent())
        
        return isAudioSessionHeadsetConnected()
    }
    
    private func applyNone() {
        self.deactivateTimer?.invalidate()
        self.deactivateTimer = nil
        
        let retryToken = self.deactivationRetryGate.advance()
        
        let wasPlaybackActive = self.currentTypeAndOutputMode?.0.isPlay ?? false
        self.currentTypeAndOutputMode = nil
        
        managedAudioSessionLog("ManagedAudioSession setting active false")
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(.none)
            try AVAudioSession.sharedInstance().setPreferredInput(nil)
        } catch let error {
            managedAudioSessionLog("ManagedAudioSession applyNone error \(error), retrying in 2.0 s")
            
            self.queue.after(2.0, { [weak self] in
                guard let self else {
                    return
                }
                guard self.deactivationRetryGate.allowsRetry(token: retryToken, sessionIsIdle: self.currentTypeAndOutputMode == nil && !self.callKitAudioSessionIsActive) else {
                    managedAudioSessionLog("ManagedAudioSession applyNone retry dropped, the session was used in the meantime")
                    return
                }
                do {
                    try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
                    try AVAudioSession.sharedInstance().overrideOutputAudioPort(.none)
                    try AVAudioSession.sharedInstance().setPreferredInput(nil)
                } catch let error {
                    managedAudioSessionLog("ManagedAudioSession applyNone repeated error \(error), giving up")
                }
            })
        }
        
        self.isActiveValue = false
        for subscriber in self.isActiveSubscribers.copyItems() {
            subscriber(self.isActiveValue || self.callKitAudioSessionIsActive)
        }
        if wasPlaybackActive {
            for subscriber in self.isPlaybackActiveSubscribers.copyItems() {
                subscriber(false)
            }
        }
    }
    
    private func setup(type: ManagedAudioSessionType, outputMode: AudioSessionOutputMode, activateNow: Bool) {
        self.deactivateTimer?.invalidate()
        self.deactivateTimer = nil
        self.deactivationRetryGate.advance()
        
        let wasPlaybackActive = self.currentTypeAndOutputMode?.0.isPlay ?? false
        
        if self.currentTypeAndOutputMode == nil || self.currentTypeAndOutputMode! != (type, outputMode) {
            self.currentTypeAndOutputMode = (type, outputMode)
            
            do {
                let configuration = audioSessionConfiguration(
                    for: type,
                    outputMode: outputMode,
                    headphones: self.isHeadsetPluggedInValue,
                    respectsSystemRecordingInput: ManagedAudioSessionImpl.respectsSystemRecordingInput
                )
                let nativeCategory = nativeAudioSessionCategory(configuration.category)
                
                managedAudioSessionLog("ManagedAudioSession setting category for \(type) (native: \(nativeCategory)) activateNow: \(activateNow)")
                var options = nativeAudioSessionCategoryOptions(configuration.options)
                let optionsWithoutHighQualityBluetooth = options
                #if canImport(AlarmKit) //Xcode 26
                if type.usesBluetoothHighQualityRecording, #available(iOS 26.0, *) {
                    options.insert(.bluetoothHighQualityRecording)
                }
                #endif
                managedAudioSessionLog("ManagedAudioSession setting category and options")
                let mode = nativeAudioSessionMode(configuration.mode)
                
                if configuration.bouncesBeforeApplying {
                    do {
                        try AVAudioSession.sharedInstance().setActive(false)
                    } catch let error {
                        managedAudioSessionLog("ManagedAudioSession setActive error \(error)")
                    }
                }
                
                if options != optionsWithoutHighQualityBluetooth {
                    // High-quality Bluetooth recording is compatible only with mode .default, so set
                    // the mode together with the category: the session may still hold a previous
                    // .videoRecording/.voiceChat mode.
                    do {
                        try AVAudioSession.sharedInstance().setCategory(nativeCategory, mode: mode, options: options)
                    } catch let error {
                        managedAudioSessionLog("ManagedAudioSession high-quality Bluetooth recording rejected, retrying without it: \(error)")
                        options = optionsWithoutHighQualityBluetooth
                        try AVAudioSession.sharedInstance().setCategory(nativeCategory, options: options)
                    }
                } else {
                    try AVAudioSession.sharedInstance().setCategory(nativeCategory, options: options)
                }
                try AVAudioSession.sharedInstance().setMode(mode)
                if AVAudioSession.sharedInstance().categoryOptions != options {
                    if configuration.isCall {
                        managedAudioSessionLog("ManagedAudioSession resetting options")
                        try AVAudioSession.sharedInstance().setCategory(nativeCategory, options: options)
                    }
                }
            } catch let error {
                managedAudioSessionLog("ManagedAudioSession setup error \(error)")
            }
        }
        
        self.isActiveValue = true
        for subscriber in self.isActiveSubscribers.copyItems() {
            subscriber(self.isActiveValue || self.callKitAudioSessionIsActive)
        }
        if !wasPlaybackActive && (self.currentTypeAndOutputMode?.0.isPlay ?? false) {
            for subscriber in self.isPlaybackActiveSubscribers.copyItems() {
                subscriber(true)
            }
        }
        
        if activateNow {
            self.activate()
        }
    }
    
    public func applyVoiceChatOutputModeInCurrentAudioSession(outputMode: AudioSessionOutputMode) {
        self.voiceChatOutputRequests.apply(outputMode)
    }
    
    private func setupOutputMode(_ outputMode: AudioSessionOutputMode, type: ManagedAudioSessionType) throws {
        defer {
            logOutputRequestResult(outputMode, where: "\(type)")
        }
        try applyAudioSessionOutputMode(outputMode, type: type, isHeadsetPluggedIn: self.isHeadsetPluggedInValue)
    }
    
    private func activate() {
        self.deactivationRetryGate.advance()
        if let (type, outputMode) = self.currentTypeAndOutputMode {
            do {
                let startTime = CFAbsoluteTimeGetCurrent()
                
                try AVAudioSession.sharedInstance().setActive(true, options: [.notifyOthersOnDeactivation])
                
                managedAudioSessionLog("\(CFAbsoluteTimeGetCurrent()) AudioSession activate: \((CFAbsoluteTimeGetCurrent() - startTime) * 1000.0) ms")
                
                try self.setupOutputMode(outputMode, type: type)
                
                managedAudioSessionLog("\(CFAbsoluteTimeGetCurrent()) AudioSession setupOutputMode: \((CFAbsoluteTimeGetCurrent() - startTime) * 1000.0) ms")
                
                self.updateCurrentAudioRouteInfo()
                
                managedAudioSessionLog("\(CFAbsoluteTimeGetCurrent()) AudioSession updateCurrentAudioRouteInfo: \((CFAbsoluteTimeGetCurrent() - startTime) * 1000.0) ms")
                
                if case .voiceCall = type {
                    //try AVAudioSession.sharedInstance().setPreferredIOBufferDuration(0.005)
                }
                
                if AVAudioSession.sharedInstance().outputVolume <= 0.01 {
                    let queue = self.queue
                    DispatchQueue.main.asyncAfter(deadline: DispatchTime.now() + 0.1, execute: { [weak self] in
                        queue.async {
                            guard let self else {
                                return
                            }
                            if self.currentTypeAndOutputMode != nil {
                                if AVAudioSession.sharedInstance().outputVolume <= 0.01 {
                                    self.zeroVolumeEvents.putNext(Void())
                                }
                            }
                        }
                    })
                }
            } catch let error {
                managedAudioSessionLog("ManagedAudioSession activate error \(error)")
            }
        }
    }
    
    private func updateAudioSessionType(_ audioSessionType: ManagedAudioSessionType) {
        if let (_, outputMode) = self.currentTypeAndOutputMode {
            self.setup(type: audioSessionType, outputMode: outputMode, activateNow: true)
        }
    }
    
    private func updateOutputMode(_ outputMode: AudioSessionOutputMode) {
        if let (type, _) = self.currentTypeAndOutputMode {
            self.setup(type: type, outputMode: outputMode, activateNow: true)
        }
    }
    
    public func callKitActivatedAudioSession() {
        self.queue.async {
            managedAudioSessionLog("ManagedAudioSession callKitActivatedAudioSession")
            self.callKitAudioSessionIsActive = true
            self.deactivationRetryGate.advance()
            self.updateHolders()
            
            for subscriber in self.isActiveSubscribers.copyItems() {
                subscriber(self.isActiveValue || self.callKitAudioSessionIsActive)
            }
        }
    }
    
    public func callKitDeactivatedAudioSession() {
        self.queue.async {
            managedAudioSessionLog("ManagedAudioSession callKitDeactivatedAudioSession")
            self.callKitAudioSessionIsActive = false
            self.updateHolders()
            
            for subscriber in self.isActiveSubscribers.copyItems() {
                subscriber(self.isActiveValue || self.callKitAudioSessionIsActive)
            }
        }
    }
}
