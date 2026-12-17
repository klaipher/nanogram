import Foundation
import SwiftSignalKit
import Compression
import Display
import AsyncDisplayKit
import YuvConversion
import MediaResources
import AnimationCompression
import UIKit

private let sharedQueue = Queue()

private class AnimatedStickerNodeDisplayEvents: ASDisplayNode {
    private var value: Bool = false
    var updated: ((Bool) -> Void)?
    
    override init() {
        super.init()
        
        self.isLayerBacked = true
    }
    
    override func didEnterHierarchy() {
        super.didEnterHierarchy()
        
        if !self.value {
            self.value = true
            self.updated?(true)
        }
    }
    
    override func didExitHierarchy() {
        super.didExitHierarchy()
        
        DispatchQueue.main.async { [weak self] in
            guard let strongSelf = self else {
                return
            }
            if !strongSelf.isInHierarchy {
                if strongSelf.value {
                    strongSelf.value = false
                    strongSelf.updated?(false)
                }
            }
        }
    }
}

public enum AnimatedStickerMode {
    case cached
    case direct(cachePathPrefix: String?)
}

public enum AnimatedStickerPlaybackPosition {
    case start
    case end
    case timestamp(Double)
    case frameIndex(Int)
}

public enum AnimatedStickerPlaybackMode {
    case once
    case count(Int)
    case loop
    case still(AnimatedStickerPlaybackPosition)
}

public final class AnimatedStickerFrame {
    public let data: Data
    public let type: AnimationRendererFrameType
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    let index: Int
    let isLastFrame: Bool
    let totalFrames: Int
    let multiplyAlpha: Bool
    
    init(data: Data, type: AnimationRendererFrameType, width: Int, height: Int, bytesPerRow: Int, index: Int, isLastFrame: Bool, totalFrames: Int, multiplyAlpha: Bool = false) {
        self.data = data
        self.type = type
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.index = index
        self.isLastFrame = isLastFrame
        self.totalFrames = totalFrames
        self.multiplyAlpha = multiplyAlpha
    }
}

public final class AnimatedStickerFrameQueue {
    private let queue: Queue
    private let length: Int
    private let source: AnimatedStickerFrameSource
    private var frames: [AnimatedStickerFrame] = []
    private var lastTakenEndedLoop = false
    /// Frames a skip could not pass because a frame that ends the loop was in the way: they are skipped right after that
    /// frame is shown, so the sticker keeps its speed across the loop boundary.
    private var pendingSkip = 0
    
    public init(queue: Queue, length: Int, source: AnimatedStickerFrameSource) {
        self.queue = queue
        self.length = length
        self.source = source
    }
    
    deinit {
        assert(self.queue.isCurrent())
    }
    
    public func take(draw: Bool) -> AnimatedStickerFrame? {
        if self.frames.isEmpty {
            if let frame = self.source.takeFrame(draw: draw) {
                self.frames.append(frame)
            }
        }
        if !self.frames.isEmpty {
            let frame = self.frames.removeFirst()
            self.lastTakenEndedLoop = frame.isLastFrame
            return frame
        } else {
            return nil
        }
    }
    
    /// Drops `count` frames of the sequence without showing them (a sticker that shows every second frame under power
    /// saving, or catches up after a late tick). The frame decoded ahead is the first to go; the ones after it are passed
    /// without decoding where the source can (`skipsWithoutDecoding`), else decoded and dropped. A frame that ends the loop
    /// is kept: its completion must reach the node. The frames that skip could not pass because of it are carried over and
    /// passed right after that frame is shown, and so is the skip that follows it, so the loop boundary costs no time:
    /// a loop of any length takes exactly its length in content intervals.
    public func skipFrames(_ count: Int) {
        var remaining = count
        if self.lastTakenEndedLoop {
            remaining += self.pendingSkip
            self.pendingSkip = 0
        }
        while remaining > 0 {
            if let first = self.frames.first {
                if first.isLastFrame {
                    self.pendingSkip += remaining
                    return
                }
                self.frames.removeFirst()
                remaining -= 1
                continue
            }
            if self.source.skipsWithoutDecoding && self.source.frameCount > 0 {
                if self.source.frameIndex == self.source.frameCount - 1 {
                    // The frame that ends the loop is decoded and kept.
                    if let frame = self.source.takeFrame(draw: true) {
                        self.frames.append(frame)
                    }
                    self.pendingSkip += remaining
                    return
                }
                let _ = self.source.takeFrame(draw: false)
                remaining -= 1
            } else if self.source.frameCount > 0 && self.source.frameIndex < self.source.frameCount - 1 {
                // The decoder has to move on (the next frame depends on this one), but nobody shows it: no frame is made.
                if let last = self.source.passFrame() {
                    // The data ended earlier than the header said: that frame ends the loop and is kept.
                    self.frames.append(last)
                    self.pendingSkip += remaining
                    return
                }
                remaining -= 1
            } else {
                guard let frame = self.source.takeFrame(draw: true) else {
                    return
                }
                if frame.isLastFrame {
                    self.frames.append(frame)
                    self.pendingSkip += remaining
                    return
                }
                remaining -= 1
            }
        }
    }
    
    public func generateFramesIfNeeded() {
        if self.frames.isEmpty {
            if let frame = self.source.takeFrame(draw: true) {
                self.frames.append(frame)
            }
        }
    }
}

public struct AnimatedStickerStatus: Equatable {
    public let playing: Bool
    public let duration: Double
    public let timestamp: Double
    
    public init(playing: Bool, duration: Double, timestamp: Double) {
        self.playing = playing
        self.duration = duration
        self.timestamp = timestamp
    }
}

public protocol AnimatedStickerNodeSource {
    var fitzModifier: EmojiFitzModifier? { get }
    var isVideo: Bool { get }
    
    func cachedDataPath(width: Int, height: Int) -> Signal<(String, Bool), NoError>
    func directDataPath(attemptSynchronously: Bool) -> Signal<String?, NoError>
}

public extension AnimatedStickerNode {
    var hasCurrentFrame: Bool {
        return self.currentFrameImage != nil
    }
}

public protocol AnimatedStickerNode: ASDisplayNode {
    var automaticallyLoadFirstFrame: Bool { get set }
    var automaticallyLoadLastFrame: Bool { get set }
    var playToCompletionOnStop: Bool { get set }
    var started: () -> Void { get set }
    
    var completed: (Bool) -> Void { get set }
    var frameUpdated: (Int, Int) -> Void { get set }
    var currentFrameIndex: Int { get }
    var currentFrameImage: UIImage? { get }
    /// Whether a frame was shown; unlike `currentFrameImage` it makes no bitmap of a frame that is shown as a surface.
    var hasCurrentFrame: Bool { get }
    var currentFrameCount: Int { get }
    var isPlaying: Bool { get }
    var stopAtNearestLoop: Bool { get set }
    
    var status: Signal<AnimatedStickerStatus, NoError> { get }
    
    var autoplay: Bool { get set }
    
    var visibility: Bool { get set }
    var overrideVisibility: Bool { get set }
    
    var isPlayingChanged: (Bool) -> Void { get set }
    
    func cloneCurrentFrame(from otherNode: AnimatedStickerNode?)
    func setup(source: AnimatedStickerNodeSource, width: Int, height: Int, playbackMode: AnimatedStickerPlaybackMode, mode: AnimatedStickerMode)
    func reset()
    func playOnce()
    func playLoop()
    func play(firstFrame: Bool, fromIndex: Int?)
    func pause()
    func stop()
    func seekTo(_ position: AnimatedStickerPlaybackPosition)
    func playIfNeeded() -> Bool
    func updateLayout(size: CGSize)
    func setOverlayColor(_ color: UIColor?, replace: Bool, animated: Bool)
}
    
public final class DefaultAnimatedStickerNodeImpl: ASDisplayNode, AnimatedStickerNode {
    private let queue: Queue
    private let disposable = MetaDisposable()
    private let fetchDisposable = MetaDisposable()
    private let eventsNode: AnimatedStickerNodeDisplayEvents
    
    public var automaticallyLoadFirstFrame: Bool = false
    public var automaticallyLoadLastFrame: Bool = false
    public var playToCompletionOnStop: Bool = false
    
    public var started: () -> Void = {}
    private var reportedStarted = false
    
    public var completed: (Bool) -> Void = { _ in }
    public var frameUpdated: (Int, Int) -> Void = { _, _ in }
    public private(set) var currentFrameIndex: Int = 0
    public private(set) var currentFrameCount: Int = 0
    public private(set) var currentFrameRate: Int = 0
    private var playFromIndex: Int?
    
    public var frameColorUpdated: ((UIColor) -> Void)?
    
    // The sticker's playback on the shared frame clock, while it plays (named for the per-sticker timer it replaced).
    private let timer = Atomic<AnimatedStickerFrameDriver.Playback?>(value: nil)
    private let frameSource = Atomic<QueueLocalObject<AnimatedStickerFrameSourceWrapper>?>(value: nil)
    
    private var directData: (Data, String, Int, Int, String?, EmojiFitzModifier?, Bool)?
    private var cachedData: (Data, Bool, EmojiFitzModifier?)?
    
    // Renderer selection (see AnimatedStickerRendererSelection.swift). The decision is made once,
    // as soon as it can be: in didLoad when it does not depend on size, else at the first setup.
    // The renderer and every frame source of the node take it from `useMetalCache`, so a Metal
    // renderer never gets the CPU cache's frames or the reverse.
    private let explicitlyUsesMetalCache: Bool
    private let rendererMode: AnimatedStickerRendererMode
    private var useMetalCache: Bool?
    private var renderer: AnimationRendererPool.Holder?
    
    /// The renderer decision, nil until it can be made (tests).
    var usesMetalRenderer: Bool? {
        return self.useMetalCache
    }
    
    public var isPlaying: Bool = false
    private var currentLoopCount: Int = 0
    private var canDisplayFirstFrame: Bool = false
    public var playbackMode: AnimatedStickerPlaybackMode = .loop
    
    public var stopAtNearestLoop: Bool = false
    
    private let playbackStatus = AnimatedStickerStatusPublisher()
    public var status: Signal<AnimatedStickerStatus, NoError> {
        return self.playbackStatus.signal
    }
    
    public var autoplay = false
    public var overrideVisibility: Bool = false
    
    public var currentFrameImage: UIImage? {
        return self.renderer?.renderer.currentFrameImage
    }
    
    public var hasCurrentFrame: Bool {
        return self.renderer?.renderer.hasCurrentFrame ?? false
    }
    
    public var visibility = false {
        didSet {
            if self.visibility != oldValue {
                self.updateIsPlaying()
            }
        }
    }
    
    private var isDisplaying = false {
        didSet {
            if self.isDisplaying != oldValue {
                self.updateIsPlaying()
            }
        }
    }
    
    public var isPlayingChanged: (Bool) -> Void = { _ in }
    
    private var overlayColor: (UIColor?, Bool)? = nil
    private var size: CGSize?
    
    public var dynamicColor: UIColor? {
        didSet {
            if let renderer = self.renderer?.renderer as? SoftwareAnimationRenderer {
                renderer.renderAsTemplateImage = self.dynamicColor != nil
            }
            self.renderer?.renderer.view.tintColor = self.dynamicColor
        }
    }
    
    
    public var forceSynchronous = false
    

    /// - Parameter rendererMode: nil follows the process-wide mode (Debug Settings ▸ "Stickers: renderer").
    ///   Reactions pass `.cpu`: they are drawn as upstream draws them, see `AnimatedStickerRendererMode.reactions`.
    public init(useMetalCache: Bool = false, rendererMode: AnimatedStickerRendererMode? = nil) {
        self.queue = sharedQueue
        self.eventsNode = AnimatedStickerNodeDisplayEvents()
        
        self.explicitlyUsesMetalCache = useMetalCache
        self.rendererMode = rendererMode ?? AnimatedStickerRendererMode.processWide
        
        super.init()
        
        self.eventsNode.updated = { [weak self] value in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isDisplaying = value
        }
        self.addSubnode(self.eventsNode)
    }
    
    deinit {
        self.disposable.dispose()
        self.fetchDisposable.dispose()
        self.timer.swap(nil)?.invalidate()
    }
    
    /// The one timer of all playing stickers (owner decision 2026-12-02), on their decode queue.
    private static let frameDriver = AnimatedStickerFrameDriver(queue: sharedQueue, didEnterBackground: UIApplication.didEnterBackgroundNotification, willEnterForeground: UIApplication.willEnterForegroundNotification)
    
    private static let hardwareRendererPool = AnimationRendererPool(generate: {
        if #available(iOS 10.0, *) {
            return CompressedAnimationRenderer()
        } else {
            return SoftwareAnimationRenderer(templateImageSupport: true)
        }
    })
    
    private static let softwareRendererPool = AnimationRendererPool(generate: {
        return SoftwareAnimationRenderer(templateImageSupport: true)
    })
    
    private weak var nodeToCopyFrameFrom: DefaultAnimatedStickerNodeImpl?
    override public func didLoad() {
        super.didLoad()
        
        // With `.gpuLarge` the node waits for setup, which gives its size, before taking a renderer.
        if self.resolveUseMetalCache(width: nil, height: nil) != nil {
            self.installRenderer()
        }
    }
    
    private func resolveUseMetalCache(width: Int?, height: Int?) -> Bool? {
        if let useMetalCache = self.useMetalCache {
            return useMetalCache
        }
        let useMetalCache = animatedStickerUsesMetalRenderer(mode: self.rendererMode, explicitlyRequested: self.explicitlyUsesMetalCache, width: width, height: height)
        self.useMetalCache = useMetalCache
        return useMetalCache
    }
    
    private func installRenderer() {
        guard let useMetalCache = self.useMetalCache, self.renderer == nil else {
            return
        }
        if #available(iOS 10.0, *), useMetalCache {
            self.renderer = DefaultAnimatedStickerNodeImpl.hardwareRendererPool.take()
        } else {
            self.renderer = DefaultAnimatedStickerNodeImpl.softwareRendererPool.take()
            
            if let renderer = self.renderer?.renderer as? SoftwareAnimationRenderer {
                renderer.renderAsTemplateImage = self.dynamicColor != nil
            }
            self.renderer?.renderer.view.tintColor = self.dynamicColor
            
            if let contents = self.nodeToCopyFrameFrom?.renderer?.renderer.snapshotContents {
                self.renderer?.renderer.contents = contents
            }
        }
        
        self.renderer?.renderer.frame = CGRect(origin: CGPoint(), size: self.size ?? self.bounds.size)
        if let (overlayColor, replace) = self.overlayColor {
            self.renderer?.renderer.setOverlayColor(overlayColor, replace: replace, animated: false)
        }
        self.nodeToCopyFrameFrom = nil
        self.addSubnode(self.renderer!.renderer)
    }
    
    public func cloneCurrentFrame(from otherNode: AnimatedStickerNode?) {
        guard let otherNode = otherNode as? DefaultAnimatedStickerNodeImpl else {
            self.nodeToCopyFrameFrom = nil
            return
        }

        if let renderer = self.renderer?.renderer as? SoftwareAnimationRenderer, let otherRenderer = otherNode.renderer?.renderer as? SoftwareAnimationRenderer {
            if let contents = otherRenderer.snapshotContents {
                renderer.contents = contents
            }
        } else {
            self.nodeToCopyFrameFrom = otherNode
        }
    }

    public func setup(source: AnimatedStickerNodeSource, width: Int, height: Int, playbackMode: AnimatedStickerPlaybackMode = .loop, mode: AnimatedStickerMode) {
        if width < 2 || height < 2 {
            return
        }
        if self.resolveUseMetalCache(width: width, height: height) != nil, self.isNodeLoaded {
            self.installRenderer()
        }
        self.playbackMode = playbackMode
        switch mode {
        case let .direct(cachePathPrefix):
            let f: (String) -> Void = { [weak self] path in
                guard let strongSelf = self else {
                    return
                }
                if let directData = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedRead]) {
                    strongSelf.directData = (directData, path, width, height, cachePathPrefix, source.fitzModifier, source.isVideo)
                }
                if case let .still(position) = strongSelf.playbackMode {
                    strongSelf.seekTo(position)
                } else if strongSelf.isPlaying || strongSelf.autoplay {
                    if strongSelf.autoplay {
                        strongSelf.isSetUpForPlayback = false
                        strongSelf.isPlaying = true
                    }
                    let fromIndex = strongSelf.playFromIndex
                    strongSelf.playFromIndex = nil
                    strongSelf.play(fromIndex: fromIndex)
                } else if strongSelf.canDisplayFirstFrame {
                    strongSelf.play(firstFrame: true)
                }
            }
            self.disposable.set((source.directDataPath(attemptSynchronously: self.forceSynchronous)
            |> filter { $0 != nil }
            |> deliverOnMainQueue).startStrict(next: { path in
                f(path!)
            }))
        case .cached:
            self.disposable.set((source.cachedDataPath(width: width, height: height)
            |> deliverOnMainQueue).startStrict(next: { [weak self] path, complete in
                guard let strongSelf = self else {
                    return
                }
                if let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedRead]) {
                    if let (_, currentComplete, _) = strongSelf.cachedData {
                        if !currentComplete {
                            strongSelf.cachedData = (data, complete, source.fitzModifier)
                            strongSelf.frameSource.with { frameSource in
                                frameSource?.with { frameSource in
                                    if let frameSource = frameSource.value as? AnimatedStickerCachedFrameSource {
                                        frameSource.updateData(data: data, complete: complete)
                                    }
                                }
                            }
                        }
                    } else {
                        strongSelf.cachedData = (data, complete, source.fitzModifier)
                        if strongSelf.isPlaying {
                            strongSelf.play()
                        } else if strongSelf.canDisplayFirstFrame {
                            strongSelf.play(firstFrame: true)
                        }
                    }
                }
            }))
        }
    }
    
    public func reset() {
        self.disposable.set(nil)
        self.fetchDisposable.set(nil)
    }
    
    private func updateIsPlaying() {
        if !self.autoplay {
            let isPlaying = self.visibility && (self.isDisplaying || self.overrideVisibility)
            if self.isPlaying != isPlaying {
                self.isPlaying = isPlaying
                if isPlaying {
                    self.play()
                } else{
                    self.pause()
                }
                
                self.isPlayingChanged(isPlaying)
            }
        }
        if self.automaticallyLoadLastFrame {
            if self.isDisplaying {
                self.seekTo(.end)
            }
        } else {
            let canDisplayFirstFrame = self.automaticallyLoadFirstFrame && self.isDisplaying
            if self.canDisplayFirstFrame != canDisplayFirstFrame {
                self.canDisplayFirstFrame = canDisplayFirstFrame
                if canDisplayFirstFrame {
                    self.play(firstFrame: true)
                }
            }
        }
    }
    
    private var isSetUpForPlayback = false
    
    public func playOnce() {
        self.playbackMode = .once
        self.play()
    }
    
    public func playLoop() {
        self.playbackMode = .loop
        self.play()
    }
        
    public func play(firstFrame: Bool = false, fromIndex: Int? = nil) {
        if !firstFrame {
            switch self.playbackMode {
            case .once:
                self.isPlaying = true
            case .count:
                self.currentLoopCount = 0
                self.isPlaying = true
            default:
                break
            }
        }
        // The sticker's part of each tick of the shared clock (`AnimatedStickerFrameDriver`): on the decode queue, the
        // frame decoded ahead and what the main thread does with it; then the next frame is decoded.
        let frameHandlers: (QueueLocalObject<AnimatedStickerFrameQueue>, Int, Double) -> (takeFrame: AnimatedStickerFrameDriver.TakeFrame, prepareNextFrame: () -> Void, skipFrames: (Int) -> Void) = { [weak self] frameQueue, frameRate, duration in
            let takeFrame: AnimatedStickerFrameDriver.TakeFrame = {
                let frame = frameQueue.syncWith { frameQueue in
                    return frameQueue.take(draw: true)
                }
                guard let frame else {
                    return nil
                }
                return { hopBatch in
                    guard let strongSelf = self else {
                        return
                    }
                    
                    strongSelf.renderer?.renderer.render(queue: strongSelf.queue, width: frame.width, height: frame.height, bytesPerRow: frame.bytesPerRow, data: frame.data, type: frame.type, mulAlpha: frame.multiplyAlpha, completion: {
                        guard let strongSelf = self else {
                            return
                        }
                        if !strongSelf.reportedStarted {
                            strongSelf.reportedStarted = true
                            strongSelf.started()
                        }
                    }, averageColor: strongSelf.frameColorUpdated == nil ? nil : { color in
                        guard let strongSelf = self else {
                            return
                        }
                        strongSelf.frameColorUpdated?(color)
                    }, hopBatch: hopBatch)
                    
                    strongSelf.frameUpdated(frame.index, frame.totalFrames)
                    strongSelf.currentFrameIndex = frame.index
                    strongSelf.currentFrameCount = frame.totalFrames
                    strongSelf.currentFrameRate = frameRate
                    
                    if frame.isLastFrame {
                        var stopped = false
                        var stopNow = false
                        if case .still = strongSelf.playbackMode {
                            stopNow = true
                        } else if case .once = strongSelf.playbackMode {
                            stopNow = true
                        } else if case let .count(count) = strongSelf.playbackMode {
                            strongSelf.currentLoopCount += 1
                            if count <= strongSelf.currentLoopCount {
                                stopNow = true
                            }
                        } else if strongSelf.stopAtNearestLoop {
                            stopNow = true
                        }
                        if stopNow {
                            strongSelf.stop()
                            strongSelf.isPlaying = false
                            stopped = true
                        }
                        
                        strongSelf.completed(stopped)
                    }
                    
                    let timestamp: Double = frameRate > 0 ? Double(frame.index) / Double(frameRate) : 0
                    strongSelf.playbackStatus.publish(AnimatedStickerStatus(playing: strongSelf.isPlaying, duration: duration, timestamp: timestamp))
                }
            }
            let prepareNextFrame: () -> Void = {
                frameQueue.with { frameQueue in
                    frameQueue.generateFramesIfNeeded()
                }
            }
            let skipFrames: (Int) -> Void = { count in
                frameQueue.with { frameQueue in
                    frameQueue.skipFrames(count)
                }
            }
            return (takeFrame, prepareNextFrame, skipFrames)
        }
        let frameDriver = DefaultAnimatedStickerNodeImpl.frameDriver
        if self.isSetUpForPlayback {
            let directData = self.directData
            let cachedData = self.cachedData
            let queue = self.queue
            let timerHolder = self.timer
            let frameSourceHolder = self.frameSource
            let useMetalCache = self.useMetalCache ?? false
            self.queue.async {
                var maybeFrameSource: AnimatedStickerFrameSource? = frameSourceHolder.with { $0 }?.syncWith { $0 }.value
                if maybeFrameSource == nil {
                    let notifyUpdated: (() -> Void)? = nil
                    if let directData = directData {
                        if directData.6 {
                            maybeFrameSource = VideoStickerDirectFrameSource(queue: queue, path: directData.1, width: directData.2, height: directData.3, cachePathPrefix: directData.4)
                        } else {
                            maybeFrameSource = AnimatedStickerDirectFrameSource(queue: queue, data: directData.0, width: directData.2, height: directData.3, cachePathPrefix: directData.4, useMetalCache: useMetalCache, fitzModifier: directData.5)
                        }
                    } else if let (cachedData, cachedDataComplete, _) = cachedData {
                        if #available(iOS 9.0, *) {
                            maybeFrameSource = AnimatedStickerCachedFrameSource(queue: queue, data: cachedData, complete: cachedDataComplete, notifyUpdated: {
                                notifyUpdated?()
                            })
                        }
                    }
                    let _ = frameSourceHolder.swap(maybeFrameSource.flatMap { maybeFrameSource in
                        return QueueLocalObject(queue: queue, generate: {
                            return AnimatedStickerFrameSourceWrapper(maybeFrameSource)
                        })
                    })
                }
                guard let frameSource = maybeFrameSource else {
                    return
                }
                if let fromIndex = fromIndex {
                    frameSource.skipToFrameIndex(fromIndex)
                }
                let frameQueue = QueueLocalObject<AnimatedStickerFrameQueue>(queue: queue, generate: {
                    return AnimatedStickerFrameQueue(queue: queue, length: 1, source: frameSource)
                })
                timerHolder.swap(nil)?.invalidate()
                
                let duration: Double = frameSource.frameRate > 0 ? Double(frameSource.frameCount) / Double(frameSource.frameRate) : 0
                let frameRate = frameSource.frameRate
                let (takeFrame, prepareNextFrame, skipFrames) = frameHandlers(frameQueue, frameRate, duration)
                
                // Held before the first frame goes out: a last frame stops the playback from the main thread.
                let _ = timerHolder.swap(frameDriver.add(framesPerSecond: frameRate, repeats: !firstFrame, canCatchUp: frameSource.skipsWithoutDecoding, canCatchUpNow: { frameSource.skipsWithoutDecoding }, takeFrame: takeFrame, prepareNextFrame: prepareNextFrame, skipFrames: skipFrames))
                // The first frame at once, on its own; the clock brings the next one an interval later (one more when only
                // the first frame was asked for, as the old one-shot timer did).
                if let work = takeFrame() {
                    Queue.mainQueue().async {
                        work(nil)
                    }
                }
                prepareNextFrame()
            }
        } else {
            self.isSetUpForPlayback = true
            let directData = self.directData
            let cachedData = self.cachedData
            if directData == nil && cachedData == nil {
                self.playFromIndex = fromIndex
            }
            let queue = self.queue
            let timerHolder = self.timer
            let frameSourceHolder = self.frameSource
            let useMetalCache = self.useMetalCache ?? false
            self.queue.async {
                var maybeFrameSource: AnimatedStickerFrameSource?
                let notifyUpdated: (() -> Void)? = nil
                if let directData = directData {
                    if directData.6 {
                        maybeFrameSource = VideoStickerDirectFrameSource(queue: queue, path: directData.1, width: directData.2, height: directData.3, cachePathPrefix: directData.4)
                    } else {
                        maybeFrameSource = AnimatedStickerDirectFrameSource(queue: queue, data: directData.0, width: directData.2, height: directData.3, cachePathPrefix: directData.4, useMetalCache: useMetalCache, fitzModifier: directData.5)
                    }
                } else if let (cachedData, cachedDataComplete, _) = cachedData {
                    if #available(iOS 9.0, *) {
                        maybeFrameSource = AnimatedStickerCachedFrameSource(queue: queue, data: cachedData, complete: cachedDataComplete, notifyUpdated: {
                            notifyUpdated?()
                        })
                    }
                }
                let _ = frameSourceHolder.swap(maybeFrameSource.flatMap { maybeFrameSource in
                    return QueueLocalObject(queue: queue, generate: {
                        return AnimatedStickerFrameSourceWrapper(maybeFrameSource)
                    })
                })
                guard let frameSource = maybeFrameSource else {
                    return
                }
                if let fromIndex = fromIndex {
                    frameSource.skipToFrameIndex(fromIndex)
                }
                let frameQueue = QueueLocalObject<AnimatedStickerFrameQueue>(queue: queue, generate: {
                    return AnimatedStickerFrameQueue(queue: queue, length: 1, source: frameSource)
                })
                timerHolder.swap(nil)?.invalidate()
                
                let duration: Double = frameSource.frameRate > 0 ? Double(frameSource.frameCount) / Double(frameSource.frameRate) : 0
                let frameRate = frameSource.frameRate
                let (takeFrame, prepareNextFrame, skipFrames) = frameHandlers(frameQueue, frameRate, duration)
                
                // The first frame comes with the clock, an interval from now.
                let _ = timerHolder.swap(frameDriver.add(framesPerSecond: frameRate, repeats: !firstFrame, canCatchUp: frameSource.skipsWithoutDecoding, canCatchUpNow: { frameSource.skipsWithoutDecoding }, takeFrame: takeFrame, prepareNextFrame: prepareNextFrame, skipFrames: skipFrames))
            }
        }
    }
    
    public func pause() {
        self.timer.swap(nil)?.invalidate()
        self.scheduleHardwareDecodingSuspension()
        self.scheduleRenderBufferRelease(keepsAFreeBuffer: true)
    }
    
    // A sticker that stays paused or stopped gives back the pooled frame buffers its renderer does not show (a pause
    // while scrolling is short and keeps them). A paused sticker keeps one free buffer, as it comes back to the screen
    // sooner than not; a stopped one (a finished one-shot) keeps only the frame it shows.
    private func scheduleRenderBufferRelease(keepsAFreeBuffer: Bool) {
        let timerHolder = self.timer
        Queue.mainQueue().after(2.0, { [weak self] in
            guard let self, timerHolder.with({ $0 }) == nil else {
                return
            }
            self.renderer?.renderer.releaseIdleResources(keepingAFreeBuffer: keepsAFreeBuffer)
        })
    }
    
    // A sticker that stays hidden gives its hardware VP9 sessions back after a while (see
    // `VideoStickerDirectFrameSource.suspendHardwareDecoding`). Scrolling a panel pauses stickers for a moment
    // only, and those keep their decoder.
    private func scheduleHardwareDecodingSuspension() {
        let frameSourceHolder = self.frameSource
        let timerHolder = self.timer
        self.queue.after(2.0, {
            if timerHolder.with({ $0 }) != nil {
                return
            }
            frameSourceHolder.with { $0 }?.with { wrapper in
                (wrapper.value as? VideoStickerDirectFrameSource)?.suspendHardwareDecoding()
            }
        })
    }
    
    public func stop() {
        self.isSetUpForPlayback = false
        self.reportedStarted = false
        self.timer.swap(nil)?.invalidate()
        self.scheduleHardwareDecodingSuspension()
        self.scheduleRenderBufferRelease(keepsAFreeBuffer: false)
        if self.playToCompletionOnStop {
            self.seekTo(.start)
        }
    }
    
    public func seekTo(_ position: AnimatedStickerPlaybackPosition) {
        self.isPlaying = false
        
        let directData = self.directData
        let cachedData = self.cachedData
        let queue = self.queue
        let frameSourceHolder = self.frameSource
        let timerHolder = self.timer
        let useMetalCache = self.useMetalCache ?? false
        
        let action = { [weak self] in
            var maybeFrameSource: AnimatedStickerFrameSource? = frameSourceHolder.with { $0 }?.syncWith { $0 }.value
            if case .timestamp = position {
            } else {
                if let directData = directData {
                    if directData.6 {
                        maybeFrameSource = VideoStickerDirectFrameSource(queue: queue, path: directData.1, width: directData.2, height: directData.3, cachePathPrefix: directData.4)
                    } else {
                        maybeFrameSource = AnimatedStickerDirectFrameSource(queue: queue, data: directData.0, width: directData.2, height: directData.3, cachePathPrefix: directData.4, useMetalCache: useMetalCache, fitzModifier: directData.5)
                    }
                    if case .end = position {
                        maybeFrameSource?.skipToEnd()
                    }
                } else if let (cachedData, cachedDataComplete, _) = cachedData {
                    if #available(iOS 9.0, *) {
                        maybeFrameSource = AnimatedStickerCachedFrameSource(queue: queue, data: cachedData, complete: cachedDataComplete, notifyUpdated: {})
                    }
                }
            }

            guard let frameSource = maybeFrameSource else {
                return
            }
            if frameSource.frameCount == 0 {
                return
            }
            
            let frameQueue = QueueLocalObject<AnimatedStickerFrameQueue>(queue: queue, generate: {
                return AnimatedStickerFrameQueue(queue: queue, length: 1, source: frameSource)
            })
            timerHolder.swap(nil)?.invalidate()
            
            let duration: Double = frameSource.frameRate > 0 ? Double(frameSource.frameCount) / Double(frameSource.frameRate) : 0
        
            var maybeFrame: AnimatedStickerFrame??
            if case let .timestamp(timestamp) = position {
                var stickerTimestamp = timestamp
                while stickerTimestamp > duration {
                    stickerTimestamp -= duration
                }
                let targetFrame = Int(stickerTimestamp / duration * Double(frameSource.frameCount))
                if targetFrame == frameSource.frameIndex {
                    return
                }
                
                var delta = targetFrame - frameSource.frameIndex
                if delta < 0 {
                    delta = frameSource.frameCount + delta
                }
                for i in 0 ..< delta {
                    maybeFrame = frameQueue.syncWith { frameQueue in
                        return frameQueue.take(draw: i == delta - 1)
                    }
                }
            } else if case let .frameIndex(frameIndex) = position {
                let targetFrame = frameIndex
                if targetFrame == frameSource.frameIndex {
                    return
                }

                var delta = targetFrame - frameSource.frameIndex
                if delta < 0 {
                    delta = frameSource.frameCount + delta
                }
                for i in 0 ..< delta {
                    maybeFrame = frameQueue.syncWith { frameQueue in
                        return frameQueue.take(draw: i == delta - 1)
                    }
                }
            } else {
                maybeFrame = frameQueue.syncWith { frameQueue in
                    return frameQueue.take(draw: true)
                }
            }
            if let maybeFrame = maybeFrame, let frame = maybeFrame {
                Queue.mainQueue().async {
                    guard let strongSelf = self else {
                        return
                    }
                    
                    strongSelf.renderer?.renderer.render(queue: strongSelf.queue, width: frame.width, height: frame.height, bytesPerRow: frame.bytesPerRow, data: frame.data, type: frame.type, mulAlpha: frame.multiplyAlpha, completion: {
                        guard let strongSelf = self else {
                            return
                        }
                        if !strongSelf.reportedStarted {
                            strongSelf.reportedStarted = true
                            strongSelf.started()
                        }
                    }, averageColor: strongSelf.frameColorUpdated == nil ? nil : { color in
                        guard let strongSelf = self else {
                            return
                        }
                        strongSelf.frameColorUpdated?(color)
                    })

                    strongSelf.playbackStatus.publish(AnimatedStickerStatus(playing: false, duration: duration, timestamp: 0.0))
                }
            }
            frameQueue.with { frameQueue in
                frameQueue.generateFramesIfNeeded()
            }
        }
        if self.forceSynchronous {
            action()
        } else {
            self.queue.async(action)
        }
    }
    
    public func playIfNeeded() -> Bool {
        if !self.isPlaying {
            self.isPlaying = true
            self.play()
            return true
        }
        return false
    }
    
    public func updateLayout(size: CGSize) {
        self.size = size
        self.renderer?.renderer.frame = CGRect(origin: CGPoint(), size: size)
    }
    
    public func setOverlayColor(_ color: UIColor?, replace: Bool, animated: Bool) {
        self.overlayColor = (color, replace)
        self.renderer?.renderer.setOverlayColor(color, replace: replace, animated: animated)
    }
}
