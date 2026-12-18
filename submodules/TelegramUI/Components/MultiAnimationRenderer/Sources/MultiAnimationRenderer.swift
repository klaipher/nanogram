import Foundation
import UIKit
import SwiftSignalKit
import Display
import AnimationCache

public protocol MultiAnimationRenderer: AnyObject {
    func add(target: MultiAnimationRenderTarget, cache: AnimationCache, itemId: String, unique: Bool, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Disposable
    func loadFirstFrameSynchronously(target: MultiAnimationRenderTarget, cache: AnimationCache, itemId: String, size: CGSize) -> Bool
    func loadFirstFrame(target: MultiAnimationRenderTarget, cache: AnimationCache, itemId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (Bool, Bool) -> Void) -> Disposable
    func loadFirstFrameAsImage(cache: AnimationCache, itemId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (CGImage?, Bool) -> Void) -> Disposable
    func setFrameIndex(itemId: String, size: CGSize, frameIndex: Int, placeholder: UIImage)
}

public extension MultiAnimationRenderer {
    func loadFirstFrameAsImage(cache: AnimationCache, itemId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (CGImage?) -> Void) -> Disposable {
        return self.loadFirstFrameAsImage(cache: cache, itemId: itemId, size: size, fetch: fetch, completion: { image, _ in
            completion(image)
        })
    }
}

private var nextRenderTargetId: Int64 = 1

/// Every live render target and where its contents were set from, for the memory log's leak witnesses
/// (DCTBitmapHolderDiagnostics): a target that is alive but in no window, and contents set off the main thread (an
/// implicit Core Animation transaction there is committed late or never), are both ways a frame's bitmap outlives it.
public enum MultiAnimationRenderTargetDiagnostics {
    private static let lock = NSLock()
    // Weak: a target's lifetime is not changed by being counted. Swift weak boxes, not an NSHashTable of weak objects:
    // that one reads its entries through objc_loadWeak while it probes, which autoreleases every target it touches, so
    // targets made in one pool lived until it drained (a removed emoji's render context outlived it in the tests).
    // Targets are made on the main thread (asserted); entries of dead targets are dropped every few thousand additions.
    private static var targets: [ObjectIdentifier: Weak<MultiAnimationRenderTarget>] = [:]
    private static var additionsSinceCompaction = 0
    private static let maxTargets = 50_000
    private static var skippedTargets = 0
    private static var offMainContentsSets = 0
    private static var firstOffMainContentsSet: String?

    static func register(_ target: MultiAnimationRenderTarget) {
        lock.lock()
        if additionsSinceCompaction >= 4096 || targets.count >= maxTargets {
            targets = targets.filter { $0.value.value != nil }
            additionsSinceCompaction = 0
        }
        if targets.count < maxTargets {
            // An entry left by a dead target at the same address is replaced.
            targets[ObjectIdentifier(target)] = Weak(target)
            additionsSinceCompaction += 1
        } else {
            skippedTargets += 1
        }
        lock.unlock()
    }

    /// The live targets (presentation copies are not registered) and how many were not registered because the table
    /// was full. Main thread: the census reads their layer trees.
    public static func liveTargets() -> (targets: [MultiAnimationRenderTarget], skipped: Int) {
        lock.lock()
        let result = targets.values.compactMap { $0.value }
        let skipped = skippedTargets
        lock.unlock()
        return (result, skipped)
    }

    static func noteContentsSetOffMain() {
        lock.lock()
        offMainContentsSets += 1
        let isFirst = firstOffMainContentsSet == nil
        lock.unlock()
        guard isFirst else {
            return
        }
        // Once: the queue it came from and the return addresses (image+offset, as the bitmap sites print them).
        let label = String(cString: __dispatch_queue_get_label(nil))
        let frames = Thread.callStackReturnAddresses.prefix(14).dropFirst(2).map { describeReturnAddress($0.uintValue) }.joined(separator: " < ")
        let description = "queue \(label.isEmpty ? "?" : label) at \(frames)"
        lock.lock()
        if firstOffMainContentsSet == nil {
            firstOffMainContentsSet = description
        }
        lock.unlock()
    }

    /// How many times a target's contents were set off the main thread, and the first time's queue and stack.
    public static var offMainContentsSetsSummary: (count: Int, first: String?) {
        lock.lock()
        let result = (offMainContentsSets, firstOffMainContentsSet)
        lock.unlock()
        return result
    }

    /// "image+0xoffset(symbol)" for a return address, as ASCGImageBufferTopSites prints frames.
    public static func describeReturnAddress(_ address: UInt) -> String {
        var info = Dl_info()
        guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0, let fileName = info.dli_fname else {
            return String(format: "0x%lx", address)
        }
        let path = String(cString: fileName)
        let image = path.split(separator: "/").last.map(String.init) ?? path
        let base = UInt(bitPattern: info.dli_fbase)
        let offset = address >= base ? address - base : 0
        if let symbol = info.dli_sname {
            return "\(image)+0x\(String(offset, radix: 16))(\(String(cString: symbol)))"
        }
        return "\(image)+0x\(String(offset, radix: 16))"
    }
}

open class MultiAnimationRenderTarget: SimpleLayer {
    public let id: Int64
    public var numFrames: Int?

    public let deinitCallbacks = Bag<() -> Void>()
    public let updateStateCallbacks = Bag<() -> Void>()

    public final var shouldBeAnimating: Bool = false {
        didSet {
            if self.shouldBeAnimating != oldValue {
                for f in self.updateStateCallbacks.copyItems() {
                    f()
                }
            }
        }
    }

    // Set while the layer draws only the alpha of its contents, in a tint colour (a template emoji:
    // contentsSwizzle "AAAA" with contentsMultiplyColor). Under that swizzle Core Animation reads alpha
    // as 1 from a YUVA surface, so the whole frame became a square of the tint colour; renderers give
    // such a target images instead. Changes are reported through updateStateCallbacks.
    public final var contentsAlphaIsMask: Bool = false {
        didSet {
            if self.contentsAlphaIsMask != oldValue {
                for f in self.updateStateCallbacks.copyItems() {
                    f()
                }
            }
        }
    }

    // Whether the layer shows a CVPixelBuffer given as its contents (and its copies, mirror or clone layers, do too;
    // in the simulator the layer shows the buffer's IOSurface). The DCT renderer gives such a layer its RGBA frames as
    // pooled IOSurface-backed BGRA buffers rather than CGImages: on device Core Animation kept the data providers of
    // small frame images for good (DCTFrameSurfaces.swift). A tinted one (contentsAlphaIsMask) gets a buffer with the
    // alpha in every channel. Layers that hand their contents to code expecting a CGImage keep the default.
    open var acceptsPixelBufferContents: Bool {
        return false
    }

    public var blurredRepresentationBackgroundColor: UIColor?
    public var blurredRepresentationTarget: CALayer? {
        didSet {
            if self.blurredRepresentationTarget !== oldValue {
                for f in self.updateStateCallbacks.copyItems() {
                    f()
                }
            }
        }
    }

    public override init() {
        assert(Thread.isMainThread)

        self.id = nextRenderTargetId
        nextRenderTargetId += 1

        super.init()

        MultiAnimationRenderTargetDiagnostics.register(self)
    }

    public override init(layer: Any) {
        guard let layer = layer as? MultiAnimationRenderTarget else {
            preconditionFailure()
        }

        self.id = layer.id

        super.init(layer: layer)
    }

    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for f in self.deinitCallbacks.copyItems() {
            f()
        }
    }

    // Only counts a set off the main thread (MultiAnimationRenderTargetDiagnostics); subclasses that override contents
    // reach this through super.
    override open var contents: Any? {
        get {
            return super.contents
        }
        set {
            if !Thread.isMainThread {
                MultiAnimationRenderTargetDiagnostics.noteContentsSetOffMain()
            }
            super.contents = newValue
        }
    }

    /// Layers that show this target's frames besides itself (a blurred badge, a mirror or clone layer): the memory log's
    /// leak witnesses look for a frame's image on these too. Subclasses with such layers add theirs.
    open var diagnosticsLinkedLayers: [CALayer] {
        if let blurredRepresentationTarget = self.blurredRepresentationTarget {
            return [blurredRepresentationTarget]
        }
        return []
    }

    /// Whether the target has no frame to show yet. A renderer whose item becomes ready while it
    /// does not play gives such a target the item's first frame, once: nothing else would draw one.
    /// A target that shows a placeholder of its own overrides this, since a placeholder is not a frame.
    open var needsFrame: Bool {
        return self.contents == nil
    }

    open func updateDisplayPlaceholder(displayPlaceholder: Bool) {
    }

    open func transitionToContents(_ contents: AnyObject, didLoop: Bool) {
    }
}
