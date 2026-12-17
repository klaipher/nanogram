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

/// A bitmap allocation site the memory log reports: its buffer length and estimated live buffers.
public struct DCTBitmapSite: Equatable {
    public var length: Int
    public var liveEstimate: Int64

    public init(length: Int, liveEstimate: Int64) {
        self.length = length
        self.liveEstimate = liveEstimate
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

    /// The memory log's leak lines for the bitmap sites holding the most (`sites`, largest first; the AppDelegate passes
    /// the top two from ASCGImageBufferTopSiteAtRank). Main thread; walks at most `layerLimit` layers per walk.
    ///
    /// - "Memory bitmap holders: ..." for the first site, as `report`.
    /// - "Memory bitmap holders <length>B: ..." for each further site: layers in the windows showing such an image.
    /// - "Memory bitmap targets: ..." every live render target by class (in a window, detached, no superlayer), the
    ///   roots of the detached trees, and how often a target's contents were set off the main thread.
    /// - "Memory bitmap witnesses <length>B: ..." per site length: what the kept frames turned out to be (see
    ///   DCTFrameLeakWitnesses) and, for each one still held, where it was found.
    /// - "Memory bitmap frame deaths: ..." the frames that died, grouped.
    public static func fullReport(windowLayers: [CALayer], sites: [DCTBitmapSite], layerLimit: Int = 200_000) -> [String] {
        return self.fullReport(windowLayers: windowLayers, sites: sites, layerLimit: layerLimit, witnesses: DCTFrameLeakWitnesses.shared, targets: MultiAnimationRenderTargetDiagnostics.liveTargets())
    }

    static func fullReport(windowLayers: [CALayer], sites: [DCTBitmapSite], layerLimit: Int, witnesses: DCTFrameLeakWitnesses, targets: (targets: [MultiAnimationRenderTarget], skipped: Int)) -> [String] {
        var lines: [String] = []
        var lengths: [Int] = []
        for site in sites where site.length > 0 && !lengths.contains(site.length) {
            lengths.append(site.length)
        }
        if let first = sites.first {
            lines.append("Memory bitmap holders: " + self.report(windowLayers: windowLayers, siteBufferLength: first.length, siteLiveEstimate: first.liveEstimate, layerLimit: layerLimit))
        }
        for site in sites.dropFirst() where site.length > 0 && site.length != sites.first?.length {
            let layers = self.censusLayers(roots: windowLayers, bufferLength: site.length, layerLimit: layerLimit)
            let top = layers.topGroups(5)
            lines.append("Memory bitmap holders \(site.length)B: layers scanned \(layers.layersScanned)\(layers.truncated ? "+ (cut)" : ""); images on layers \(layers.matchingLayers) (distinct \(layers.distinctImages)) of site live~\(site.liveEstimate)\(top.isEmpty ? "" : "; top: " + top)")
        }

        let windowRoots = Set(windowLayers.map { ObjectIdentifier($0) })
        let census = DCTTargetCensus.make(targets: targets.targets, windowRoots: windowRoots, siteLengths: Set(lengths))
        let offMain = MultiAnimationRenderTargetDiagnostics.offMainContentsSetsSummary
        var targetsLine = "Memory bitmap targets: " + census.summary(top: 6)
        if targets.skipped > 0 {
            targetsLine += "; not registered (table full) \(targets.skipped)"
        }
        targetsLine += "; contents set off main \(offMain.count)"
        if let first = offMain.first {
            targetsLine += ", first: " + first
        }
        lines.append(targetsLine)

        // Check the kept frames, then look for the ones still held.
        witnesses.evaluate()
        let held = witnesses.heldWitnesses()
        var search = DCTWitnessSearch(wanted: Set(held.compactMap { $0.image.map { ObjectIdentifier($0) } }), windowRoots: windowRoots, layerLimit: layerLimit)
        if !held.isEmpty {
            search.searchAll(windowLayers: windowLayers, targets: targets.targets)
            search.searchRenderers()
            for witness in held {
                if let image = witness.image {
                    witness.found = search.hits[ObjectIdentifier(image)] ?? []
                }
            }
        }
        let baseline = DCTImageRetainCounts.witnessBaseline
        let frameBaseline = DCTImageRetainCounts.frameBaseline
        for length in lengths.isEmpty ? witnesses.trackedLengths : lengths {
            lines.append(self.witnessLine(length: length, witnesses: witnesses, search: held.isEmpty ? nil : search, baseline: baseline, frameBaseline: frameBaseline))
        }
        let deaths = witnesses.deathsSummary(top: 8)
        if !deaths.isEmpty {
            lines.append("Memory bitmap frame deaths: " + deaths)
        }
        // RGBA frames for emoji layers are pooled surfaces (DCTFrameSurfaces.swift): alive stays near a few per item
        // on screen unless something keeps them.
        lines.append("Memory bitmap frame surfaces: \(DCTFrameSurfaceDiagnostics.summary); frames made as surfaces \(DCTMultiAnimationRendererDiagnostics.madeSurfaceFrames) of \(DCTMultiAnimationRendererDiagnostics.madeFrames)")
        return lines
    }

    static func witnessLine(length: Int, witnesses: DCTFrameLeakWitnesses, search: DCTWitnessSearch?, baseline: DCTImageCounts, frameBaseline: DCTImageCounts) -> String {
        var line = "Memory bitmap witnesses \(length)B: "
        guard let counters = witnesses.counters(length: length) else {
            return line + "no renderer image frame of this length died (not a renderer frame site)"
        }
        line += counters.summary
        line += "; baseline frame ui \(frameBaseline.uiImage) img \(frameBaseline.image) prov \(frameBaseline.provider), witness img \(baseline.image) prov \(baseline.provider)"
        let now = CACurrentMediaTime()
        let (held, bytesOutlive) = witnesses.witnesses(length: length)
        for (index, witness) in held.enumerated() {
            let place: String
            if witness.found.isEmpty {
                place = "NOT FOUND in any reachable layer, presentation layer, animation or image view (a holder that is not a layer: Core Animation internals or a Swift/ObjC object)"
            } else {
                place = "FOUND: " + witness.found.joined(separator: " ; ")
            }
            line += "; held #\(index + 1) \(witness.describe(now: now)) -> \(place)"
        }
        for (index, witness) in bytesOutlive.enumerated() {
            line += "; bytes-outlive #\(index + 1) \(witness.describe(now: now)) -> image freed, buffer still live (held under the image, by its data provider or data)"
        }
        if let search {
            line += "; searched \(search.layersScanned) layers\(search.truncated ? "+ (cut)" : ""), \(search.animationsScanned) animations, \(search.detachedRootsWalked) detached roots"
        }
        return line
    }

    static func formatReport(renderers: DCTRendererCensus, layers: DCTLayerContentsCensus, windows: Int, siteLiveEstimate: Int64) -> String {
        let top = layers.topGroups(5)
        return "\(renderers.summary); layers scanned \(layers.layersScanned)\(layers.truncated ? "+ (cut)" : "") in \(windows) windows; \(layers.bufferLength) B images on layers \(layers.matchingLayers) (distinct \(layers.distinctImages)) of site live~\(siteLiveEstimate)\(top.isEmpty ? "" : "; top: " + top)"
    }
}
