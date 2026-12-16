import Foundation
import UIKit
import MultiAnimationRenderer

// Who holds the bitmaps of the leaking allocation site (the r1215 device logs: 64x64 px frames made by the renderer's
// tick, `live == made` for that site, still growing after the chat closed). Printed with "Memory bitmap sites" in the
// memory log, so the next report says whether the renderer, the visible layer trees or something outside both holds them.

/// What the visible layer trees hold of one buffer length: layers whose `contents` is a CGImage whose bytes are exactly
/// that long (`bytesPerRow * height`), grouped by image size, layer class and the layer's owner (the superlayer's view,
/// or the superlayer). A pure accumulator; the walk is `DCTBitmapHolderDiagnostics.censusLayers`.
struct DCTLayerContentsCensus {
    struct Key: Hashable {
        var width: Int
        var height: Int
        var layerClass: String
        var owner: String
    }

    let bufferLength: Int
    private(set) var groups: [Key: Int] = [:]
    private(set) var layersScanned: Int = 0
    private(set) var matchingLayers: Int = 0
    private(set) var truncated: Bool = false
    private var images = Set<ObjectIdentifier>()

    init(bufferLength: Int) {
        self.bufferLength = bufferLength
    }

    var distinctImages: Int {
        return self.images.count
    }

    mutating func noteScanned() {
        self.layersScanned += 1
    }

    mutating func noteTruncated() {
        self.truncated = true
    }

    /// Whether an image of these dimensions is a buffer of the census's length.
    func matches(bytesPerRow: Int, height: Int) -> Bool {
        return self.bufferLength > 0 && bytesPerRow > 0 && height > 0 && bytesPerRow * height == self.bufferLength
    }

    mutating func add(imageId: ObjectIdentifier, width: Int, height: Int, layerClass: String, owner: String) {
        self.matchingLayers += 1
        self.images.insert(imageId)
        self.groups[Key(width: width, height: height, layerClass: layerClass, owner: owner), default: 0] += 1
    }

    /// "64x64 InlineStickerItemLayer in EmojiStatusComponent.View x3 | ...", the largest groups first (ties by name, so
    /// the line is stable).
    func topGroups(_ maxGroups: Int) -> String {
        let sorted = self.groups.sorted { lhs, rhs in
            if lhs.value != rhs.value {
                return lhs.value > rhs.value
            }
            if lhs.key.layerClass != rhs.key.layerClass {
                return lhs.key.layerClass < rhs.key.layerClass
            }
            return lhs.key.owner < rhs.key.owner
        }
        return sorted.prefix(max(0, maxGroups)).map { "\($0.key.width)x\($0.key.height) \($0.key.layerClass) in \($0.key.owner) x\($0.value)" }.joined(separator: " | ")
    }
}

/// The renderer side: item contexts, their frames and their targets.
struct DCTRendererCensus {
    var liveFrames: Int = 0
    var madeFrames: Int = 0
    var contexts: Int = 0
    var playing: Int = 0
    var withCurrentFrame: Int = 0
    var loading: Int = 0
    var targets: Int = 0
    var deadTargets: Int = 0
    var targetsOffWindow: Int = 0
    var animatingTargetsOffWindow: Int = 0
    /// Contexts by pixel size ("64x64"): how many, how many playing.
    var sizes: [String: (count: Int, playing: Int)] = [:]

    mutating func addContext(width: Int, height: Int, isPlaying: Bool, hasCurrentFrame: Bool, isLoading: Bool) {
        self.contexts += 1
        if isPlaying {
            self.playing += 1
        }
        if hasCurrentFrame {
            self.withCurrentFrame += 1
        }
        if isLoading {
            self.loading += 1
        }
        let key = "\(width)x\(height)"
        var value = self.sizes[key] ?? (count: 0, playing: 0)
        value.count += 1
        if isPlaying {
            value.playing += 1
        }
        self.sizes[key] = value
    }

    mutating func addTarget(isAlive: Bool, isOnWindow: Bool, isAnimating: Bool) {
        self.targets += 1
        if !isAlive {
            self.deadTargets += 1
            return
        }
        if !isOnWindow {
            self.targetsOffWindow += 1
            if isAnimating {
                self.animatingTargetsOffWindow += 1
            }
        }
    }

    /// "frames live 12 made 3400; contexts 5 (playing 2, with frame 5, loading 0) 64x64:3/1p 80x80:2/1p; targets 6 (dead 0,
    /// off-window 1, animating off-window 0)". Sizes by count, at most 4.
    var summary: String {
        let sizes = self.sizes.sorted { lhs, rhs in
            if lhs.value.count != rhs.value.count {
                return lhs.value.count > rhs.value.count
            }
            return lhs.key < rhs.key
        }.prefix(4).map { "\($0.key):\($0.value.count)/\($0.value.playing)p" }.joined(separator: " ")
        return "frames live \(self.liveFrames) made \(self.madeFrames); contexts \(self.contexts) (playing \(self.playing), with frame \(self.withCurrentFrame), loading \(self.loading))\(sizes.isEmpty ? "" : " " + sizes); targets \(self.targets) (dead \(self.deadTargets), off-window \(self.targetsOffWindow), animating off-window \(self.animatingTargetsOffWindow))"
    }
}

public enum DCTBitmapHolderDiagnostics {
    static func typeName(_ object: AnyObject) -> String {
        return String(reflecting: type(of: object))
    }

    /// Walks the layer trees under `roots` (sublayers and masks), at most `layerLimit` layers.
    static func censusLayers(roots: [CALayer], bufferLength: Int, layerLimit: Int) -> DCTLayerContentsCensus {
        var census = DCTLayerContentsCensus(bufferLength: bufferLength)
        var stack: [CALayer] = roots
        while let layer = stack.popLast() {
            if census.layersScanned >= layerLimit {
                census.noteTruncated()
                break
            }
            census.noteScanned()
            if let contents = layer.contents {
                let object = contents as AnyObject
                if CFGetTypeID(object) == CGImage.typeID {
                    let image = unsafeBitCast(object, to: CGImage.self)
                    if census.matches(bytesPerRow: image.bytesPerRow, height: image.height) {
                        let owner: String
                        if let superlayer = layer.superlayer {
                            if let view = superlayer.delegate as? UIView {
                                owner = typeName(view)
                            } else {
                                owner = typeName(superlayer)
                            }
                        } else {
                            owner = "no superlayer"
                        }
                        census.add(imageId: ObjectIdentifier(object), width: image.width, height: image.height, layerClass: typeName(layer), owner: owner)
                    }
                }
            }
            if let mask = layer.mask {
                stack.append(mask)
            }
            if let sublayers = layer.sublayers {
                stack.append(contentsOf: sublayers)
            }
        }
        return census
    }

    /// Whether `layer` hangs (through superlayers, at most 1024 up) under one of `roots`.
    static func isAttached(_ layer: CALayer, roots: Set<ObjectIdentifier>) -> Bool {
        var current: CALayer? = layer
        var depth = 0
        while let value = current, depth < 1024 {
            if roots.contains(ObjectIdentifier(value)) {
                return true
            }
            current = value.superlayer
            depth += 1
        }
        return false
    }

    /// The renderers' item contexts and targets. Main thread only.
    static func censusRenderers(windowLayers: [CALayer]) -> DCTRendererCensus {
        var census = DCTRendererCensus()
        census.liveFrames = DCTMultiAnimationRendererDiagnostics.liveFrames
        census.madeFrames = DCTMultiAnimationRendererDiagnostics.madeFrames
        let roots = Set(windowLayers.map { ObjectIdentifier($0) })
        for renderer in DCTMultiAnimationRendererDiagnostics.liveRenderers() {
            for (width, height, context) in renderer.itemContextsForDiagnostics() {
                census.addContext(width: width, height: height, isPlaying: context.isPlaying, hasCurrentFrame: context.hasCurrentFrameForDiagnostics, isLoading: context.isLoadingFrameForDiagnostics)
                for target in context.targets.copyItems() {
                    if let value = target.value {
                        census.addTarget(isAlive: true, isOnWindow: isAttached(value, roots: roots), isAnimating: value.shouldBeAnimating)
                    } else {
                        census.addTarget(isAlive: false, isOnWindow: false, isAnimating: false)
                    }
                }
            }
        }
        return census
    }

    /// One line for the memory log, after "Memory bitmap sites": the renderer's frames, contexts and targets, then what
    /// the layer trees of `windowLayers` hold of buffers `siteBufferLength` bytes long against the site's live estimate.
    /// Main thread only; walks at most `layerLimit` layers.
    public static func report(windowLayers: [CALayer], siteBufferLength: Int, siteLiveEstimate: Int64, layerLimit: Int = 200_000) -> String {
        let renderers = censusRenderers(windowLayers: windowLayers)
        let layers = censusLayers(roots: windowLayers, bufferLength: siteBufferLength, layerLimit: layerLimit)
        return formatReport(renderers: renderers, layers: layers, windows: windowLayers.count, siteLiveEstimate: siteLiveEstimate)
    }

    static func formatReport(renderers: DCTRendererCensus, layers: DCTLayerContentsCensus, windows: Int, siteLiveEstimate: Int64) -> String {
        let top = layers.topGroups(5)
        return "\(renderers.summary); layers scanned \(layers.layersScanned)\(layers.truncated ? "+ (cut)" : "") in \(windows) windows; \(layers.bufferLength) B images on layers \(layers.matchingLayers) (distinct \(layers.distinctImages)) of site live~\(siteLiveEstimate)\(top.isEmpty ? "" : "; top: " + top)"
    }
}
