import Foundation
import UIKit
import SwiftSignalKit
import Display
import AsyncDisplayKit
import MultiAnimationRenderer

// Leak witnesses for the memory log (the r1215 device logs: 64x64 px emoji frames whose `ItemAnimationContext.Frame`
// dies while its bitmap stays alive, held by no layer in the windows). When a frame with an image dies, this records
// how many references its image still had and whether a target it was shown on still shows it; one frame every 5 s per
// buffer length is kept (the CGImage, strongly, at most 14 per length) and checked again by the next memory log:
//
// - released: nothing but us held the image; once we let go, its buffer was freed. Not a leak.
// - held: something besides us still holds the image. The report then searches every reachable layer (windows,
//   detached trees of live render targets), presentation layer, animation value and image view for it by identity.
// - bytes outlive image: nothing held the image, yet after we let it go its buffer stayed alive: the bytes are held
//   below the image (its data provider or data), inside CoreGraphics or Core Animation, by no object we can name.
//
// Everything here is diagnostics: it changes no frame, layer or lifetime other than the witnesses it keeps.

/// Who made a renderer frame.
enum DCTFrameOrigin: String {
    /// The animation tick (`ItemAnimationContext.update`).
    case tick
    /// `loadFirstFrame`, a target's first frame.
    case firstFrame = "first"
    /// `loadFirstFrameSynchronously`.
    case firstFrameSync = "first-sync"
    /// `loadFirstFrameAsImage`: the image goes to the caller, who keeps it as long as it wants.
    case asImage = "as-image"
    /// `setFrameIndex`.
    case frameIndex = "index"
    /// `showFirstFrameIfNothingDrawsOne`.
    case showFirst = "show-first"
    case other
}

/// The targets an image frame was shown on (at most four) and whether it was ever shown off the main thread.
struct DCTFrameShownState {
    struct Entry {
        let target: Weak<MultiAnimationRenderTarget>
        let targetClass: AnyClass
        let hostClass: AnyClass?
        let alphaIsMask: Bool
    }

    private(set) var entries: [Entry] = []
    private(set) var shownOffMain = false

    mutating func note(target: MultiAnimationRenderTarget, isMainThread: Bool) {
        if !isMainThread {
            self.shownOffMain = true
        }
        if self.entries.count >= 4 {
            return
        }
        for entry in self.entries {
            if entry.target.value === target {
                return
            }
        }
        self.entries.append(Entry(target: Weak(target), targetClass: type(of: target), hostClass: target.superlayer.map { type(of: $0) }, alphaIsMask: target.contentsAlphaIsMask))
    }
}

/// Whether, when a frame died, a target it was shown on still showed its image.
enum DCTOnTarget: String {
    /// A target (or its mirror, clone or badge layer) still had the image as its contents: it holds a reference.
    case yes = "on-target"
    /// No target still showed it.
    case no = "off-target"
    /// Never shown on a target.
    case never = "never-shown"
    /// Died off the main thread, where targets are not read.
    case unknown = "?"
}

/// Reference counts of a frame's image, against what an image nothing else holds has (`DCTImageRetainCounts`).
struct DCTImageCounts: Equatable {
    var uiImage: Int
    var image: Int
    var provider: Int

    static func -(lhs: DCTImageCounts, rhs: DCTImageCounts) -> DCTImageCounts {
        return DCTImageCounts(uiImage: lhs.uiImage - rhs.uiImage, image: lhs.image - rhs.image, provider: lhs.provider - rhs.provider)
    }
}

/// Retain counts measured the same way for the frames, the witnesses and their calibration, so the expected counts of an
/// image nothing else holds come from this build (optimisation changes the temporary references), not from a constant.
enum DCTImageRetainCounts {
    /// A frame's UIImage, its CGImage and the CGImage's data provider. The frame holds the UIImage, which holds the
    /// CGImage, which holds the provider; the reads below add their own temporary references.
    @inline(never)
    static func frameImageCounts(_ image: UIImage) -> DCTImageCounts {
        let uiCount = CFGetRetainCount(image)
        guard let cgImage = image.cgImage else {
            return DCTImageCounts(uiImage: uiCount, image: 0, provider: 0)
        }
        let imageCount = CFGetRetainCount(cgImage)
        let providerCount = cgImage.dataProvider.map { CFGetRetainCount($0) } ?? 0
        return DCTImageCounts(uiImage: uiCount, image: imageCount, provider: providerCount)
    }

    /// A witness's CGImage and its data provider.
    @inline(never)
    static func imageCounts(_ image: CGImage) -> DCTImageCounts {
        let imageCount = CFGetRetainCount(image)
        let providerCount = image.dataProvider.map { CFGetRetainCount($0) } ?? 0
        return DCTImageCounts(uiImage: 0, image: imageCount, provider: providerCount)
    }

    // Holds a UIImage the way a frame does (a stored property).
    private final class FrameLike {
        let contentsAsImage: UIImage?

        init(contentsAsImage: UIImage?) {
            self.contentsAsImage = contentsAsImage
        }

        func counts() -> DCTImageCounts? {
            if let image = self.contentsAsImage {
                return DCTImageRetainCounts.frameImageCounts(image)
            }
            return nil
        }
    }

    @inline(never)
    private static func makeImage() -> UIImage? {
        guard let context = DrawingContext(size: CGSize(width: 4.0, height: 4.0), scale: 1.0, opaque: false, clear: true) else {
            return nil
        }
        return context.generateImage()
    }

    @inline(never)
    private static func makeFrameLike() -> FrameLike {
        return FrameLike(contentsAsImage: makeImage())
    }

    @inline(never)
    private static func makeWitnessLike() -> DCTLeakWitness? {
        guard let cgImage = makeImage()?.cgImage else {
            return nil
        }
        return DCTLeakWitness(calibrationImage: cgImage)
    }

    // The calibration image is made inside a pool and counted after it drained: making it leaves autoreleased
    // references behind (UIImage's CGImage getter, for one), which a frame's image no longer has when the frame dies.

    /// What a frame's image nothing else holds counts when its frame dies.
    static let frameBaseline: DCTImageCounts = {
        let frameLike = autoreleasepool { makeFrameLike() }
        return frameLike.counts() ?? DCTImageCounts(uiImage: 1, image: 2, provider: 2)
    }()

    /// What a witness's image nothing but the witness holds counts.
    static let witnessBaseline: DCTImageCounts = {
        let witness = autoreleasepool { makeWitnessLike() }
        return witness?.currentCounts() ?? DCTImageCounts(uiImage: 0, image: 2, provider: 2)
    }()
}

/// One kept image of a frame that died, with what is known about it.
final class DCTLeakWitness {
    enum State {
        case probation
        case held
        case bytesOutliveImage
    }

    let length: Int
    let width: Int
    let height: Int
    let origin: DCTFrameOrigin
    let itemId: String
    /// "InlineStickerItemLayer in SimpleLayer mask", one per target it was shown on.
    let targets: [String]
    let shownOffMain: Bool
    let diedAt: Double
    let excessAtDeath: DCTImageCounts
    let onTargetAtDeath: DCTOnTarget
    private(set) var image: CGImage?
    private(set) var watchSlot: Int
    var state: State = .probation
    var evaluations: Int = 0
    var lastExcess: DCTImageCounts?
    var found: [String] = []

    init(image: CGImage, watchSlot: Int, origin: DCTFrameOrigin, itemId: String, targets: [String], shownOffMain: Bool, diedAt: Double, excessAtDeath: DCTImageCounts, onTargetAtDeath: DCTOnTarget) {
        self.image = image
        self.length = image.bytesPerRow * image.height
        self.width = image.width
        self.height = image.height
        self.watchSlot = watchSlot
        self.origin = origin
        self.itemId = itemId
        self.targets = targets
        self.shownOffMain = shownOffMain
        self.diedAt = diedAt
        self.excessAtDeath = excessAtDeath
        self.onTargetAtDeath = onTargetAtDeath
    }

    // For DCTImageRetainCounts.witnessBaseline only.
    fileprivate convenience init(calibrationImage: CGImage) {
        self.init(image: calibrationImage, watchSlot: -1, origin: .other, itemId: "", targets: [], shownOffMain: false, diedAt: 0.0, excessAtDeath: DCTImageCounts(uiImage: 0, image: 0, provider: 0), onTargetAtDeath: .never)
    }

    func currentCounts() -> DCTImageCounts? {
        if let image = self.image {
            return DCTImageRetainCounts.imageCounts(image)
        }
        return nil
    }

    /// Lets the image go (the buffer is freed now if nothing else holds it).
    func dropImage() {
        self.image = nil
    }

    /// 1 while the watched buffer lives, 2 once freed, 0 when it is not watched.
    var watchState: Int {
        return ASCGImageBufferWatchState(self.watchSlot)
    }

    /// Lets the image and the watch go.
    func release() {
        self.image = nil
        if self.watchSlot >= 0 {
            ASCGImageBufferWatchRelease(self.watchSlot)
            self.watchSlot = -1
        }
    }

    /// "64x64 tick …abcdef shown on [InlineStickerItemLayer in SimpleLayer] main died 12 s ago at death on-target
    /// img+1 prov+0 now img+1 prov+0".
    func describe(now: Double) -> String {
        let id = self.itemId.isEmpty ? "-" : "…" + String(self.itemId.suffix(16))
        let shownOn = self.targets.isEmpty ? "never shown" : "shown on [" + self.targets.joined(separator: ", ") + "]"
        var result = "\(self.width)x\(self.height) \(self.origin.rawValue) \(id) \(shownOn) \(self.shownOffMain ? "OFF-MAIN" : "main") died \(Int(max(0.0, now - self.diedAt))) s ago; at death \(self.onTargetAtDeath.rawValue) img+\(self.excessAtDeath.image) prov+\(self.excessAtDeath.provider) ui+\(self.excessAtDeath.uiImage)"
        if let lastExcess = self.lastExcess {
            result += "; now img+\(lastExcess.image) prov+\(lastExcess.provider)"
        }
        return result
    }
}

/// Frames that died, grouped: size, origin, the first target's class, whether a target still showed the image, whether
/// that target draws alpha only, and the extra references its image and provider had.
struct DCTFrameDeathKey: Hashable {
    var width: Int
    var height: Int
    var origin: DCTFrameOrigin
    var targetClass: String
    var onTarget: DCTOnTarget
    var alphaIsMask: Bool
    var imageExcess: Int
    var providerExcess: Int

    var description: String {
        return "\(self.width)x\(self.height) \(self.origin.rawValue) \(self.targetClass)\(self.alphaIsMask ? " mask" : "") \(self.onTarget.rawValue) img+\(self.imageExcess) prov+\(self.providerExcess)"
    }
}

/// Per buffer length: what died, what was kept and what the checks found.
struct DCTWitnessCounters: Equatable {
    var deaths = 0
    var deathsOnTarget = 0
    var deathsOffTarget = 0
    var deathsNeverShown = 0
    var deathsUnknown = 0
    var admitted = 0
    var notWatched = 0
    var released = 0
    var held = 0
    var bytesOutliveImage = 0
    var releasedLater = 0
    var bytesFreedLater = 0
    var heldExpired = 0
    var bytesStillLiveExpired = 0
    var evictedUnchecked = 0

    var summary: String {
        return "died \(self.deaths) (on-target \(self.deathsOnTarget), off-target \(self.deathsOffTarget), never shown \(self.deathsNeverShown), ? \(self.deathsUnknown)); kept \(self.admitted) (unwatched \(self.notWatched), dropped unchecked \(self.evictedUnchecked)); checked: released \(self.released), HELD \(self.held), BYTES OUTLIVE IMAGE \(self.bytesOutliveImage); later: held then released \(self.releasedLater), held to the end \(self.heldExpired), bytes freed later \(self.bytesFreedLater), bytes live to the end \(self.bytesStillLiveExpired)"
    }
}

final class DCTFrameLeakWitnesses {
    struct Config {
        /// Buffer lengths whose frames are kept: the range the bitmap sites sample (12-28 KB).
        var admitLengths: ClosedRange<Int> = 12_288 ... 28_672
        var maxLengths: Int = 4
        /// At most one frame kept per length per interval (seconds), so the kept frames span time at any frame rate: six
        /// kept frames cover the 30 s between two memory logs, and keeping them adds at most a buffer or two to a burst.
        var admissionInterval: Double = 5.0
        var probationCapacity: Int = 6
        var heldCapacity: Int = 4
        var bytesOutliveCapacity: Int = 4
        /// A kept frame is checked once it died at least this long ago (seconds).
        var minimumAge: Double = 3.0
        /// A held or bytes-outlive witness is let go after this many checks (one per memory log, every 30 s).
        var maximumChecks: Int = 4
        var maxDeathKeys: Int = 64
    }

    private final class LengthState {
        var lastAdmission: Double = -Double.greatestFiniteMagnitude
        var probation: [DCTLeakWitness] = []
        var held: [DCTLeakWitness] = []
        var bytesOutlive: [DCTLeakWitness] = []
        var counters = DCTWitnessCounters()
    }

    static let shared = DCTFrameLeakWitnesses(config: Config(), clock: { CACurrentMediaTime() })

    /// Where frames report their deaths: `shared`, or a test's own store.
    static var frameStore: DCTFrameLeakWitnesses {
        get {
            return frameStoreOverride.with { $0 } ?? shared
        }
        set {
            let _ = frameStoreOverride.swap(newValue === shared ? nil : newValue)
        }
    }
    private static let frameStoreOverride = Atomic<DCTFrameLeakWitnesses?>(value: nil)

    let config: Config
    private let clock: () -> Double
    private let lock = NSLock()
    private var lengths: [Int: LengthState] = [:]
    private var deaths: [DCTFrameDeathKey: Int] = [:]
    private var deathsNotGrouped = 0
    private var classNames: [ObjectIdentifier: String] = [:]

    init(config: Config, clock: @escaping () -> Double) {
        self.config = config
        self.clock = clock
    }

    /// "InlineStickerItemLayer", "EmojiStatusComponent.View", "PatternContentsTarget": the type's name without its
    /// module and private contexts.
    static func shortTypeName(_ type: Any.Type) -> String {
        // A private type reads "Module.(Name in _HASH)", a local one "Module.(unknown context at $addr).Name".
        let components = String(reflecting: type).split(separator: ".").compactMap { component -> Substring? in
            guard component.hasPrefix("(") else {
                return component
            }
            if let range = component.range(of: " in _") {
                return component[component.index(after: component.startIndex) ..< range.lowerBound]
            }
            return nil
        }
        if components.count >= 2 {
            return components.dropFirst().joined(separator: ".")
        }
        return components.first.map { String($0) } ?? "?"
    }

    private func className(_ type: AnyClass) -> String {
        let id = ObjectIdentifier(type)
        if let name = self.classNames[id] {
            return name
        }
        let name = DCTFrameLeakWitnesses.shortTypeName(type)
        if self.classNames.count < 256 {
            self.classNames[id] = name
        }
        return name
    }

    /// Called by every image frame's deinit, on whatever thread it dies. Cheap unless the frame is kept: three retain
    /// counts, up to four target reads on the main thread, one lock.
    func frameDied(image: UIImage, bytesAddress: UInt, origin: DCTFrameOrigin, itemId: String, shown: DCTFrameShownState) {
        // Counted first, before this function holds a reference of its own to the CGImage.
        let excess = DCTImageRetainCounts.frameImageCounts(image) - DCTImageRetainCounts.frameBaseline
        guard let cgImage = image.cgImage else {
            return
        }
        let onTarget: DCTOnTarget
        if shown.entries.isEmpty {
            onTarget = .never
        } else if !Thread.isMainThread {
            onTarget = .unknown
        } else {
            var isOnTarget = false
            for entry in shown.entries {
                guard let target = entry.target.value else {
                    continue
                }
                if let contents = target.contents, (contents as AnyObject) === cgImage {
                    isOnTarget = true
                    break
                }
                for layer in target.diagnosticsLinkedLayers {
                    if let contents = layer.contents, (contents as AnyObject) === cgImage {
                        isOnTarget = true
                        break
                    }
                }
                if isOnTarget {
                    break
                }
            }
            onTarget = isOnTarget ? .yes : .no
        }
        self.record(image: cgImage, bytesAddress: bytesAddress, origin: origin, itemId: itemId, shown: shown, excess: excess, onTarget: onTarget, now: self.clock())
    }

    /// The bookkeeping of `frameDied`, after the counts and the target reads (tests call it directly).
    func record(image: CGImage, bytesAddress: UInt, origin: DCTFrameOrigin, itemId: String, shown: DCTFrameShownState, excess: DCTImageCounts, onTarget: DCTOnTarget, now: Double) {
        let length = image.bytesPerRow * image.height
        var admit = false
        var shownOn: [String] = []

        self.lock.lock()
        let firstClass = shown.entries.first.map { self.className($0.targetClass) } ?? "-"
        let key = DCTFrameDeathKey(width: image.width, height: image.height, origin: origin, targetClass: firstClass, onTarget: onTarget, alphaIsMask: shown.entries.first?.alphaIsMask ?? false, imageExcess: max(-1, min(excess.image, 9)), providerExcess: max(-1, min(excess.provider, 9)))
        if self.deaths[key] != nil || self.deaths.count < self.config.maxDeathKeys {
            self.deaths[key, default: 0] += 1
        } else {
            self.deathsNotGrouped += 1
        }
        if self.config.admitLengths.contains(length) {
            var state = self.lengths[length]
            if state == nil && self.lengths.count < self.config.maxLengths {
                let value = LengthState()
                self.lengths[length] = value
                state = value
            }
            if let state {
                state.counters.deaths += 1
                switch onTarget {
                case .yes:
                    state.counters.deathsOnTarget += 1
                case .no:
                    state.counters.deathsOffTarget += 1
                case .never:
                    state.counters.deathsNeverShown += 1
                case .unknown:
                    state.counters.deathsUnknown += 1
                }
                if now - state.lastAdmission >= self.config.admissionInterval {
                    state.lastAdmission = now
                    admit = true
                    shownOn = shown.entries.map { entry in
                        let host = entry.hostClass.map { self.className($0) } ?? "no superlayer"
                        return "\(self.className(entry.targetClass)) in \(host)\(entry.alphaIsMask ? " mask" : "")"
                    }
                }
            }
        }
        self.lock.unlock()

        guard admit else {
            return
        }
        // The image still holds the buffer here, so the watch is on the live buffer.
        let slot = UnsafeRawPointer(bitPattern: bytesAddress).map { ASCGImageBufferWatchBytes($0) } ?? -1
        let witness = DCTLeakWitness(image: image, watchSlot: slot, origin: origin, itemId: itemId, targets: shownOn, shownOffMain: shown.shownOffMain, diedAt: now, excessAtDeath: excess, onTargetAtDeath: onTarget)
        var evicted: [DCTLeakWitness] = []
        self.lock.lock()
        if let state = self.lengths[length] {
            state.counters.admitted += 1
            if slot < 0 {
                state.counters.notWatched += 1
            }
            state.probation.append(witness)
            while state.probation.count > self.config.probationCapacity {
                evicted.append(state.probation.removeFirst())
                state.counters.evictedUnchecked += 1
            }
        } else {
            evicted.append(witness)
        }
        self.lock.unlock()
        for witness in evicted {
            witness.release()
        }
    }

    /// Checks the kept frames old enough (main thread, from the memory log): see the file's comment for the outcomes.
    func evaluate() {
        self.evaluate(now: self.clock())
    }

    func evaluate(now: Double) {
        let baseline = DCTImageRetainCounts.witnessBaseline
        self.lock.lock()
        let states = self.lengths.map { ($0.key, $0.value) }
        var due: [(Int, DCTLeakWitness)] = []
        for (length, state) in states {
            let ready = state.probation.filter { now - $0.diedAt >= self.config.minimumAge }
            state.probation.removeAll(where: { now - $0.diedAt >= self.config.minimumAge })
            for witness in ready + state.held + state.bytesOutlive {
                due.append((length, witness))
            }
            state.held.removeAll()
            state.bytesOutlive.removeAll()
        }
        self.lock.unlock()

        // Outside the lock: dropping an image frees its buffer, which takes ASCGImageBuffer's locks.
        var results: [(Int, DCTLeakWitness, Outcome)] = []
        for (length, witness) in due {
            results.append((length, witness, self.check(witness, baseline: baseline)))
        }

        var released: [DCTLeakWitness] = []
        self.lock.lock()
        for (length, witness, outcome) in results {
            guard let state = self.lengths[length] else {
                released.append(witness)
                continue
            }
            switch outcome {
            case .released(let wasHeld):
                if wasHeld {
                    state.counters.releasedLater += 1
                } else {
                    state.counters.released += 1
                }
                released.append(witness)
            case .held(let first):
                if first {
                    state.counters.held += 1
                }
                if witness.evaluations >= self.config.maximumChecks {
                    state.counters.heldExpired += 1
                    released.append(witness)
                } else {
                    state.held.append(witness)
                }
            case .bytesOutliveImage(let first):
                if first {
                    state.counters.bytesOutliveImage += 1
                }
                if witness.evaluations >= self.config.maximumChecks {
                    state.counters.bytesStillLiveExpired += 1
                    released.append(witness)
                } else {
                    state.bytesOutlive.append(witness)
                }
            case .bytesFreed:
                state.counters.bytesFreedLater += 1
                released.append(witness)
            }
            while state.held.count > self.config.heldCapacity {
                released.append(state.held.removeFirst())
            }
            while state.bytesOutlive.count > self.config.bytesOutliveCapacity {
                released.append(state.bytesOutlive.removeFirst())
            }
        }
        self.lock.unlock()
        for witness in released {
            witness.release()
        }
    }

    private enum Outcome {
        case released(wasHeld: Bool)
        case held(first: Bool)
        case bytesOutliveImage(first: Bool)
        case bytesFreed
    }

    private func check(_ witness: DCTLeakWitness, baseline: DCTImageCounts) -> Outcome {
        witness.evaluations += 1
        switch witness.state {
        case .bytesOutliveImage:
            return witness.watchState == 1 ? .bytesOutliveImage(first: false) : .bytesFreed
        case .probation, .held:
            let wasHeld = witness.state == .held
            guard let counts = autoreleasepool(invoking: { witness.currentCounts() }) else {
                return .released(wasHeld: wasHeld)
            }
            let excess = counts - baseline
            witness.lastExcess = excess
            if excess.image > 0 {
                witness.state = .held
                return .held(first: !wasHeld)
            }
            // Nothing else holds the image: let it go and see whether its buffer goes with it.
            witness.dropImage()
            if witness.watchState == 1 {
                witness.state = .bytesOutliveImage
                return .bytesOutliveImage(first: true)
            }
            return .released(wasHeld: wasHeld)
        }
    }

    /// The witnesses whose image something else holds, for the search (main thread).
    func heldWitnesses() -> [DCTLeakWitness] {
        self.lock.lock()
        let result = self.lengths.values.flatMap { $0.held }
        self.lock.unlock()
        return result
    }

    func counters(length: Int) -> DCTWitnessCounters? {
        self.lock.lock()
        let result = self.lengths[length]?.counters
        self.lock.unlock()
        return result
    }

    func witnesses(length: Int) -> (held: [DCTLeakWitness], bytesOutlive: [DCTLeakWitness]) {
        self.lock.lock()
        let result = (self.lengths[length]?.held ?? [], self.lengths[length]?.bytesOutlive ?? [])
        self.lock.unlock()
        return result
    }

    /// The most frequent groups of frames that died, "64x64 tick InlineStickerItemLayer on-target img+1 prov+0 x900 | ...".
    func deathsSummary(top: Int) -> String {
        self.lock.lock()
        let all = self.deaths
        let notGrouped = self.deathsNotGrouped
        self.lock.unlock()
        let groups = all.sorted { lhs, rhs in
            if lhs.value != rhs.value {
                return lhs.value > rhs.value
            }
            return lhs.key.description < rhs.key.description
        }.prefix(max(0, top)).map { "\($0.key.description) x\($0.value)" }
        var result = groups.joined(separator: " | ")
        if notGrouped > 0 {
            result += " | other groups x\(notGrouped)"
        }
        return result
    }

    /// The lengths kept (for the report when no site names one).
    var trackedLengths: [Int] {
        self.lock.lock()
        let result = Array(self.lengths.keys).sorted()
        self.lock.unlock()
        return result
    }
}

/// Where the held witnesses are: every layer reachable from the windows and from the live render targets (their
/// detached trees), with masks, presentation layers, animation values and image views. Main thread.
struct DCTWitnessSearch {
    private let wanted: Set<ObjectIdentifier>
    private let windowRoots: Set<ObjectIdentifier>
    private let layerLimit: Int
    private var visited = Set<ObjectIdentifier>()
    private(set) var hits: [ObjectIdentifier: [String]] = [:]
    private(set) var layersScanned = 0
    private(set) var animationsScanned = 0
    private(set) var detachedRootsWalked = 0
    private(set) var truncated = false

    init(wanted: Set<ObjectIdentifier>, windowRoots: Set<ObjectIdentifier>, layerLimit: Int) {
        self.wanted = wanted
        self.windowRoots = windowRoots
        self.layerLimit = layerLimit
    }

    static func root(of layer: CALayer) -> CALayer {
        var current = layer
        var depth = 0
        while let superlayer = current.superlayer, depth < 1024 {
            current = superlayer
            depth += 1
        }
        return current
    }

    static func layerName(_ layer: CALayer) -> String {
        let name = DCTFrameLeakWitnesses.shortTypeName(type(of: layer))
        if let view = layer.delegate as? UIView {
            return "\(name)(\(DCTFrameLeakWitnesses.shortTypeName(type(of: view))))"
        }
        return name
    }

    /// "InlineStickerItemLayer < SimpleLayer < CALayer(ChatTitleView) < … < window UIWindow", or ending in
    /// "detached root <name>" for a tree in no window.
    static func ownerChain(_ layer: CALayer, windowRoots: Set<ObjectIdentifier>) -> String {
        var names: [String] = []
        var current: CALayer? = layer
        var last = layer
        var depth = 0
        while let value = current, depth < 1024 {
            names.append(self.layerName(value))
            last = value
            current = value.superlayer
            depth += 1
        }
        let rootName = names.removeLast()
        if names.count > 7 {
            names = Array(names.prefix(4)) + ["…"] + Array(names.suffix(2))
        }
        let end = windowRoots.contains(ObjectIdentifier(last)) ? "window \(rootName)" : "detached root \(rootName)"
        return (names + [end]).joined(separator: " < ")
    }

    private mutating func check(_ value: Any?, how: String, on layer: CALayer) {
        guard let value else {
            return
        }
        let id = ObjectIdentifier(value as AnyObject)
        guard self.wanted.contains(id) else {
            return
        }
        var list = self.hits[id] ?? []
        if list.count < 3 {
            let entry = "\(how) of \(DCTWitnessSearch.ownerChain(layer, windowRoots: self.windowRoots))"
            if !list.contains(entry) {
                list.append(entry)
            }
            self.hits[id] = list
        }
    }

    private mutating func checkAnimation(_ animation: CAAnimation, key: String, on layer: CALayer, depth: Int) {
        self.animationsScanned += 1
        let name = "animation \"\(key)\" \(DCTFrameLeakWitnesses.shortTypeName(type(of: animation)))"
        if let basic = animation as? CABasicAnimation {
            let keyPath = basic.keyPath ?? "?"
            self.check(basic.fromValue, how: "\(name)(\(keyPath)).fromValue", on: layer)
            self.check(basic.toValue, how: "\(name)(\(keyPath)).toValue", on: layer)
            self.check(basic.byValue, how: "\(name)(\(keyPath)).byValue", on: layer)
        } else if let keyframe = animation as? CAKeyframeAnimation {
            let keyPath = keyframe.keyPath ?? "?"
            for value in keyframe.values ?? [] {
                self.check(value, how: "\(name)(\(keyPath)).values", on: layer)
            }
        } else if let group = animation as? CAAnimationGroup, depth < 4 {
            for child in group.animations ?? [] {
                self.checkAnimation(child, key: key, on: layer, depth: depth + 1)
            }
        }
    }

    /// Walks the tree under `root` (sublayers and masks) unless it was walked already.
    mutating func walk(root: CALayer) {
        guard !self.visited.contains(ObjectIdentifier(root)) else {
            return
        }
        var stack: [CALayer] = [root]
        while let layer = stack.popLast() {
            let id = ObjectIdentifier(layer)
            if self.visited.contains(id) {
                continue
            }
            if self.layersScanned >= self.layerLimit {
                self.truncated = true
                return
            }
            self.visited.insert(id)
            self.layersScanned += 1
            self.check(layer.contents, how: "contents", on: layer)
            // Never `layer.presentation()`: it makes Core Animation copy the layer through `init(layer:)`, which
            // layer classes such as MediaPlayerNodeLayer do not implement, so the copy traps (TestFlight
            // 202612170103 crashed in a video preview here). Model contents and the animations below are enough.
            for key in layer.animationKeys() ?? [] {
                if let animation = layer.animation(forKey: key) {
                    self.checkAnimation(animation, key: key, on: layer, depth: 0)
                }
            }
            if let imageView = layer.delegate as? UIImageView {
                self.check(imageView.image?.cgImage, how: "UIImageView.image", on: layer)
                self.check(imageView.highlightedImage?.cgImage, how: "UIImageView.highlightedImage", on: layer)
            }
            if let mask = layer.mask {
                stack.append(mask)
            }
            if let sublayers = layer.sublayers {
                stack.append(contentsOf: sublayers)
            }
        }
    }

    /// The windows, then the trees of every live render target and the layers linked to it that hang in no window.
    mutating func searchAll(windowLayers: [CALayer], targets: [MultiAnimationRenderTarget]) {
        for layer in windowLayers {
            self.walk(root: layer)
        }
        for target in targets {
            let layers: [CALayer] = [target] + target.diagnosticsLinkedLayers
            for layer in layers {
                let root = DCTWitnessSearch.root(of: layer)
                if !self.visited.contains(ObjectIdentifier(root)) {
                    self.detachedRootsWalked += 1
                    self.walk(root: root)
                }
            }
        }
    }

    /// The renderers' current frames (a frame alive is not a leak; listed so a hit there is not missed).
    mutating func searchRenderers() {
        for renderer in DCTMultiAnimationRendererDiagnostics.liveRenderers() {
            for (_, _, context) in renderer.itemContextsForDiagnostics() {
                if let image = context.currentFrameImageForDiagnostics, self.wanted.contains(ObjectIdentifier(image)) {
                    var list = self.hits[ObjectIdentifier(image)] ?? []
                    list.append("renderer current frame")
                    self.hits[ObjectIdentifier(image)] = list
                }
            }
        }
    }
}

/// The live render targets by class: in a window, in a tree that hangs in no window, or without a superlayer, and how
/// many show an image of one of the site lengths.
struct DCTTargetCensus {
    struct Counts: Equatable {
        var total = 0
        var inWindow = 0
        var detached = 0
        var noSuperlayer = 0
        var siteLengthContents = 0
    }

    private(set) var classes: [String: Counts] = [:]
    private(set) var detachedRoots: [String: Int] = [:]
    private(set) var total = 0

    mutating func add(className: String, inWindow: Bool, hasSuperlayer: Bool, detachedRoot: String?, showsSiteLength: Bool) {
        self.total += 1
        var counts = self.classes[className] ?? Counts()
        counts.total += 1
        if inWindow {
            counts.inWindow += 1
        } else if !hasSuperlayer {
            counts.noSuperlayer += 1
        } else {
            counts.detached += 1
            if let detachedRoot {
                self.detachedRoots[detachedRoot, default: 0] += 1
            }
        }
        if showsSiteLength {
            counts.siteLengthContents += 1
        }
        self.classes[className] = counts
    }

    /// "InlineStickerItemLayer 300 (window 120, detached 150, no superlayer 30, site-length contents 40) | ...;
    /// detached roots: CALayer(ChatMessageBubbleView) x30 | ...".
    func summary(top: Int) -> String {
        let classes = self.classes.sorted { lhs, rhs in
            if lhs.value.total != rhs.value.total {
                return lhs.value.total > rhs.value.total
            }
            return lhs.key < rhs.key
        }.prefix(max(0, top)).map { "\($0.key) \($0.value.total) (window \($0.value.inWindow), detached \($0.value.detached), no superlayer \($0.value.noSuperlayer), site-length contents \($0.value.siteLengthContents))" }
        let roots = self.detachedRoots.sorted { lhs, rhs in
            if lhs.value != rhs.value {
                return lhs.value > rhs.value
            }
            return lhs.key < rhs.key
        }.prefix(max(0, top)).map { "\($0.key) x\($0.value)" }
        var result = "live \(self.total)"
        if !classes.isEmpty {
            result += ": " + classes.joined(separator: " | ")
        }
        if !roots.isEmpty {
            result += "; detached roots: " + roots.joined(separator: " | ")
        }
        return result
    }

    static func make(targets: [MultiAnimationRenderTarget], windowRoots: Set<ObjectIdentifier>, siteLengths: Set<Int>) -> DCTTargetCensus {
        var census = DCTTargetCensus()
        for target in targets {
            let root = DCTWitnessSearch.root(of: target)
            let inWindow = windowRoots.contains(ObjectIdentifier(root))
            var showsSiteLength = false
            if let contents = target.contents {
                let object = contents as AnyObject
                if CFGetTypeID(object) == CGImage.typeID {
                    let image = unsafeBitCast(object, to: CGImage.self)
                    showsSiteLength = siteLengths.contains(image.bytesPerRow * image.height)
                }
            }
            census.add(className: DCTFrameLeakWitnesses.shortTypeName(type(of: target)), inWindow: inWindow, hasSuperlayer: target.superlayer != nil, detachedRoot: inWindow || target.superlayer == nil ? nil : DCTWitnessSearch.layerName(root), showsSiteLength: showsSiteLength)
        }
        return census
    }
}
