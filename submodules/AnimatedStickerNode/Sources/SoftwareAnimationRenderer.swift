import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import YuvConversion
import Accelerate
import CoreVideo
import IOSurface

// The renderer's view. A frame without a tint goes straight into the layer (see displayFrame), and
// UIImageView clears its layer's contents when it changes size, content mode or highlight while it
// has no image: a still, paused or finished sticker then stayed empty until a next frame that may
// never come. The frame is put back after each of those.
private final class DirectFrameImageView: UIImageView {
    // `render(in:)` of the layer draws the surface it shows (SoftwareAnimationSnapshot.swift).
    override class var layerClass: AnyClass {
        return SurfaceSnapshotLayer.self
    }
    
    var directContents: AnyObject? {
        didSet {
            self.restoreDirectContents()
        }
    }
    
    override var frame: CGRect {
        didSet {
            if oldValue.size != self.frame.size {
                self.restoreDirectContents()
            }
        }
    }
    
    override var bounds: CGRect {
        didSet {
            if oldValue.size != self.bounds.size {
                self.restoreDirectContents()
            }
        }
    }
    
    override var contentMode: UIView.ContentMode {
        didSet {
            self.restoreDirectContents()
        }
    }
    
    override var isHighlighted: Bool {
        didSet {
            self.restoreDirectContents()
        }
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        self.restoreDirectContents()
    }
    
    private func restoreDirectContents() {
        guard self.image == nil, let directContents = self.directContents else {
            return
        }
        if (self.layer.contents as AnyObject?) !== directContents {
            self.layer.contents = directContents
        }
    }
}

final class SoftwareAnimationRenderer: ASDisplayNode, AnimationRenderer {
    private let templateImageSupport: Bool
    
    // What the image view's layer shows without an image: the last untinted frame, or contents
    // copied from another node (cloneCurrentFrame).
    private var directContents: AnyObject? {
        didSet {
            if self.isNodeLoaded, let imageView = self.view as? DirectFrameImageView {
                imageView.directContents = self.directContents
            }
        }
    }
    
    // The frames of this renderer's surface path (SoftwareAnimationSurfaces.swift): a few IOSurface buffers that rotate.
    private let surfacePool = SoftwareFrameSurfacePool()
    // The buffer the layer shows now, when it shows one of the pool's, and the bitmap of it once someone asked.
    private var shownSurfaceSlot: SoftwareFrameSurfacePool.Slot?
    private var shownSurfaceImage: UIImage?
    
    /// Whether frames that can go into a surface do (untinted YUVA and small direct frames). Off: every frame is a bitmap, as before.
    /// Read once, when the renderer is made (the sticker starts), so a layer never mixes the two paths during one
    /// playback; `SoftwareAnimationSurfaceSettings.usesSurfaceContents` is the public switch.
    private let usesSurfaces: Bool
    
    /// What the layer holds now: for a frame shown as a surface, the surface itself (its buffer), as Texture reads it in
    /// `__enterHierarchy` (`contents == nil`) on every re-entry of a node into the hierarchy; a getter that made a
    /// bitmap of the frame copied the whole frame on the main thread each time. Whoever needs the picture itself
    /// (a clone of the frame, a placeholder) asks for `snapshotContents`.
    override var contents: Any? {
        get {
            return super.contents
        }
        set {
            if let slot = self.shownSurfaceSlot, (newValue as AnyObject?) !== slot.layerContents {
                self.surfacePool.clearShown()
                self.shownSurfaceSlot = nil
                self.shownSurfaceImage = nil
            }
            super.contents = newValue
            if self.templateImageSupport {
                self.directContents = newValue as AnyObject?
            }
        }
    }
    
    /// The contents as something that stays what it is: a frame shown as a surface is a pooled buffer that is rewritten
    /// later, so whoever copies the frame (`cloneCurrentFrame`, a transition) gets a bitmap of it, made when asked.
    var snapshotContents: Any? {
        if let slot = self.shownSurfaceSlot, let current = super.contents as AnyObject?, current === slot.layerContents {
            return self.currentFrameImage?.cgImage ?? super.contents
        }
        return super.contents
    }
    
    /// Whether a frame was shown: no bitmap is made to answer.
    var hasCurrentFrame: Bool {
        return self.currentFrameImageStorage != nil || self.shownSurfaceSlot != nil
    }
    
    private var highlightedContentNode: ASDisplayNode?
    private var highlightedColor: UIColor?
    private var highlightReplacesContent = false
    public var renderAsTemplateImage: Bool = false
    
    private var currentFrameImageStorage: UIImage?
    
    /// The last frame as an image. A frame shown as a surface has none until asked for: it is made then, once per frame.
    public var currentFrameImage: UIImage? {
        if let image = self.currentFrameImageStorage {
            return image
        }
        if let slot = self.shownSurfaceSlot {
            if self.shownSurfaceImage == nil {
                self.shownSurfaceImage = makeImage(fromSurface: slot.buffer)
            }
            return self.shownSurfaceImage
        }
        return nil
    }
    
    init(templateImageSupport: Bool) {
        self.templateImageSupport = templateImageSupport
        self.usesSurfaces = SoftwareAnimationSurfaceSettings.usesSurfaceContents
        
        super.init()
        
        if templateImageSupport {
            self.setViewBlock({
                let view = DirectFrameImageView()
                view.isAccessibilityElement = false
                view.accessibilityElementsHidden = true
                return view
            })
        }
    }
    
    override func didExitHierarchy() {
        super.didExitHierarchy()
        
        // Off the screen the renderer keeps the buffer it shows and no more.
        self.surfacePool.releaseUnused()
    }
    
    /// The sticker paused or stopped: the buffers it does not show are given back, but one when it only paused: it comes
    /// back to the screen sooner than not, and the frame after the one shown needs a free buffer (three new IOSurfaces on
    /// every resume otherwise). A stopped one keeps the frame it shows only.
    func releaseIdleResources(keepingAFreeBuffer: Bool) {
        self.surfacePool.releaseUnused(keepingFree: keepingAFreeBuffer ? 1 : 0)
    }
    
    override func didLoad() {
        super.didLoad()
        
        if let imageView = self.view as? DirectFrameImageView {
            imageView.directContents = self.directContents
        }
    }
        
    func render(queue: Queue, width: Int, height: Int, bytesPerRow: Int, data: Data, type: AnimationRendererFrameType, mulAlpha: Bool, completion: @escaping () -> Void, averageColor: ((UIColor) -> Void)?, hopBatch: AnimationRenderHopBatch?) {
        assert(bytesPerRow > 0)
        let renderAsTemplateImage = self.renderAsTemplateImage
        // A tint, a template image and the average colour need a bitmap; so do frames that do not fit a surface.
        let wantsSurface = self.usesSurfaces && !renderAsTemplateImage && self.highlightedColor == nil && averageColor == nil && canPoolStickerFrame(type: type, width: width, height: height, bytesPerRow: bytesPerRow, count: data.count)
        let surfacePool = self.surfacePool
        // The image is made on `queue` and shown on the main thread; within a tick of the sticker clock, together with
        // the other stickers' frames (`hopBatch`).
        AnimationRenderHopBatch.dispatch(hopBatch, queue: queue) { [weak self] in
            switch type {
            case .argb:
                guard width > 0, width <= Int(Int32.max), height > 0, bytesPerRow > 0,
                      bytesPerRow == DeviceGraphicsContextSettings.shared.bytesPerRow(forWidth: width),
                      bytesPerRow <= data.count / height, bytesPerRow * height == data.count else {
                    return completion
                }
            case .yuva:
                break
            case .dct:
                break
            }
            
            var image: UIImage?
            var averageColorValue: UIColor?
            var surfaceSlot: SoftwareFrameSurfacePool.Slot?
            
            if wantsSurface {
                if let slot = surfacePool.acquire(width: width, height: height) {
                    let written: Bool
                    if type == .argb {
                        written = writeArgbStickerFrame(data: data, width: width, height: height, bytesPerRow: bytesPerRow, multiplyAlpha: mulAlpha, into: slot.buffer)
                    } else {
                        written = writeYuvaStickerFrame(data: data, width: width, height: height, into: slot.buffer)
                    }
                    if written {
                        surfaceSlot = slot
                    } else {
                        surfacePool.discard(slot)
                        SoftwareAnimationSurfaceDiagnostics.fallbackFrame(reason: "the frame did not fit the surface (\(width)x\(height), \(data.count) B)")
                    }
                } else {
                    SoftwareAnimationSurfaceDiagnostics.fallbackFrame(reason: "every buffer of the renderer is busy (\(width)x\(height))")
                }
            }
            
            if surfaceSlot == nil {
            autoreleasepool {
                image = generateImagePixel(CGSize(width: CGFloat(width), height: CGFloat(height)), scale: 1.0, pixelGenerator: { _, pixelData, contextBytesPerRow in
                    switch type {
                    case .yuva:
                        data.withUnsafeBytes { bytes -> Void in
                            guard let baseAddress = bytes.baseAddress else {
                                return
                            }
                            if bytesPerRow <= 0 || height <= 0 || width <= 0 || bytesPerRow * height > bytes.count {
                                assert(false)
                                return
                            }
                            decodeYUVAToRGBA(baseAddress.assumingMemoryBound(to: UInt8.self), pixelData, Int32(width), Int32(height), Int32(contextBytesPerRow))
                        }
                    case .argb:
                        // Read only: opening the frame for writing copied all of it (copy on write).
                        data.withUnsafeBytes { bytes -> Void in
                            guard let baseAddress = bytes.baseAddress else {
                                return
                            }
                            if mulAlpha {
                                // Same bytes as permute + premultiply ARGB + permute back, in one pass.
                                var srcData = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: baseAddress), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
                                var destData = vImage_Buffer(data: pixelData, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
                                // Alpha is the last byte in BGRA as in RGBA, so the RGBA variant applies.
                                vImagePremultiplyData_RGBA8888(&srcData, &destData, vImage_Flags(kvImageDoNotTile))
                            } else {
                                memcpy(pixelData, baseAddress.assumingMemoryBound(to: UInt8.self), bytes.count)
                            }
                        }
                    case .dct:
                        break
                    }
                })
                if renderAsTemplateImage {
                    image = image?.withRenderingMode(.alwaysTemplate)
                }
                
                if averageColor != nil {
                    let blurredWidth = 16
                    let blurredHeight = 16
                    let blurredBytesPerRow = blurredWidth * 4
                    guard let context = DrawingContext(size: CGSize(width: CGFloat(blurredWidth), height: CGFloat(blurredHeight)), scale: 1.0, opaque: true, bytesPerRow: blurredBytesPerRow) else {
                        return
                    }
                    
                    let size = CGSize(width: CGFloat(blurredWidth), height: CGFloat(blurredHeight))
                    
                    if let image, let cgImage = image.cgImage {
                        context.withFlippedContext { c in
                            c.setFillColor(UIColor.white.cgColor)
                            c.fill(CGRect(origin: CGPoint(), size: size))
                            c.draw(cgImage, in: CGRect(origin: CGPoint(x: -size.width / 2.0, y: -size.height / 2.0), size: CGSize(width: size.width * 1.8, height: size.height * 1.8)))
                        }
                    }
                        
                    var destinationBuffer = vImage_Buffer()
                    destinationBuffer.width = UInt(blurredWidth)
                    destinationBuffer.height = UInt(blurredHeight)
                    destinationBuffer.data = context.bytes
                    destinationBuffer.rowBytes = context.bytesPerRow
                    
                    vImageBoxConvolve_ARGB8888(&destinationBuffer,
                                               &destinationBuffer,
                                               nil,
                                               0, 0,
                                               UInt32(15),
                                               UInt32(15),
                                               nil,
                                               vImage_Flags(kvImageTruncateKernel))
                    
                    let divisor: Int32 = 0x1000

                    let rwgt: CGFloat = 0.3086
                    let gwgt: CGFloat = 0.6094
                    let bwgt: CGFloat = 0.0820

                    let adjustSaturation: CGFloat = 1.7

                    let a = (1.0 - adjustSaturation) * rwgt + adjustSaturation
                    let b = (1.0 - adjustSaturation) * rwgt
                    let c = (1.0 - adjustSaturation) * rwgt
                    let d = (1.0 - adjustSaturation) * gwgt
                    let e = (1.0 - adjustSaturation) * gwgt + adjustSaturation
                    let f = (1.0 - adjustSaturation) * gwgt
                    let g = (1.0 - adjustSaturation) * bwgt
                    let h = (1.0 - adjustSaturation) * bwgt
                    let i = (1.0 - adjustSaturation) * bwgt + adjustSaturation

                    let satMatrix: [CGFloat] = [
                        a, b, c, 0,
                        d, e, f, 0,
                        g, h, i, 0,
                        0, 0, 0, 1
                    ]

                    var matrix: [Int16] = satMatrix.map { value in
                        return Int16(value * CGFloat(divisor))
                    }

                    vImageMatrixMultiply_ARGB8888(&destinationBuffer, &destinationBuffer, &matrix, divisor, nil, nil, vImage_Flags(kvImageDoNotTile))
                    
                    context.withFlippedContext { c in
                        c.setFillColor(UIColor.white.withMultipliedAlpha(0.1).cgColor)
                        c.fill(CGRect(origin: CGPoint(), size: size))
                    }
                    
                    var sumR: UInt64 = 0
                    var sumG: UInt64 = 0
                    var sumB: UInt64 = 0
                    var sumA: UInt64 = 0
                    
                    for y in 0 ..< blurredHeight {
                        let row = context.bytes.assumingMemoryBound(to: UInt8.self).advanced(by: y * blurredBytesPerRow)
                        for x in 0 ..< blurredWidth {
                            let pixel = row.advanced(by: x * 4)
                            sumB += UInt64(pixel.advanced(by: 0).pointee)
                            sumG += UInt64(pixel.advanced(by: 1).pointee)
                            sumR += UInt64(pixel.advanced(by: 2).pointee)
                            sumA += UInt64(pixel.advanced(by: 3).pointee)
                        }
                    }
                    sumR /= UInt64(blurredWidth * blurredHeight)
                    sumG /= UInt64(blurredWidth * blurredHeight)
                    sumB /= UInt64(blurredWidth * blurredHeight)
                    sumA /= UInt64(blurredWidth * blurredHeight)
                    sumA = 255
                    
                    averageColorValue = UIColor(red: CGFloat(sumR) / 255.0, green: CGFloat(sumG) / 255.0, blue: CGFloat(sumB) / 255.0, alpha: CGFloat(sumA) / 255.0)
                }
            }
            }
            
            return {
                guard let strongSelf = self else {
                    if let surfaceSlot {
                        surfacePool.discard(surfaceSlot)
                    }
                    return
                }
                if let surfaceSlot {
                    if strongSelf.highlightedColor != nil || strongSelf.renderAsTemplateImage {
                        // A tint was set while the frame was made: this frame is drawn as a bitmap too.
                        image = makeImage(fromSurface: surfaceSlot.buffer)
                        if strongSelf.renderAsTemplateImage {
                            image = image?.withRenderingMode(.alwaysTemplate)
                        }
                        surfacePool.discard(surfaceSlot)
                    } else {
                        strongSelf.displaySurfaceFrame(surfaceSlot, direct: type == .argb)
                    }
                }
                if surfaceSlot == nil || image != nil {
                    strongSelf.shownSurfaceImage = nil
                    strongSelf.currentFrameImageStorage = image
                    strongSelf.displayFrame(image)
                }
                strongSelf.updateHighlightedContentNode()
                if strongSelf.highlightedContentNode?.frame != strongSelf.bounds {
                    strongSelf.highlightedContentNode?.frame = strongSelf.bounds
                }
                completion()
                
                if let averageColor, let averageColorValue {
                    averageColor(averageColorValue)
                }
            }
        }
    }
    
    // Without a tint or overlay the frame goes straight into the layer: UIImageView's image
    // handling cost ~0.4 s of main thread in a 7 min session, for the same picture.
    private func displaySurfaceFrame(_ slot: SoftwareFrameSurfacePool.Slot, direct: Bool) {
        self.currentFrameImageStorage = nil
        self.shownSurfaceImage = nil
        self.surfacePool.show(slot)
        self.shownSurfaceSlot = slot
        SoftwareAnimationSurfaceDiagnostics.surfaceFrameShown(direct: direct)
        if self.templateImageSupport, let imageView = self.view as? UIImageView {
            if imageView.image != nil {
                imageView.image = nil
            }
            imageView.layer.contents = slot.layerContents
            self.directContents = slot.layerContents
        } else {
            self.contents = slot.layerContents
        }
    }
    
    private func leaveSurface() {
        if self.shownSurfaceSlot != nil {
            // A bitmap already made of the frame stays the last frame's image (a tint's content node reads it).
            if self.currentFrameImageStorage == nil {
                self.currentFrameImageStorage = self.shownSurfaceImage
            }
            self.surfacePool.clearShown()
            self.shownSurfaceSlot = nil
            self.shownSurfaceImage = nil
        }
    }
    
    private func displayFrame(_ image: UIImage?) {
        self.leaveSurface()
        guard self.templateImageSupport, let imageView = self.view as? UIImageView else {
            self.contents = image?.cgImage
            return
        }
        if self.highlightedColor == nil, image?.renderingMode != .alwaysTemplate {
            if imageView.image != nil {
                imageView.image = nil
            }
            imageView.layer.contents = image?.cgImage
            self.directContents = image?.cgImage
        } else {
            self.directContents = nil
            imageView.image = image
        }
    }

    private func updateHighlightedContentNode() {
        guard let highlightedContentNode = self.highlightedContentNode, let highlightedColor = self.highlightedColor else {
            return
        }
        (highlightedContentNode.view as! UIImageView).image = self.currentFrameImage?.withRenderingMode(.alwaysTemplate)
        highlightedContentNode.tintColor = highlightedColor
        if self.highlightReplacesContent {
            if self.templateImageSupport, let imageView = self.view as? UIImageView {
                imageView.image = nil
                // The frame may have been put into the layer directly.
                self.leaveSurface()
                self.directContents = nil
                imageView.layer.contents = nil
            } else {
                self.contents = nil
            }
        }
    }
            
    func setOverlayColor(_ color: UIColor?, replace: Bool, animated: Bool) {
        self.highlightReplacesContent = replace
        var updated = false
        if let current = self.highlightedColor, let color = color {
            updated = !current.isEqual(color)
        } else if (self.highlightedColor != nil) != (color != nil) {
            updated = true
        }
        
        if !updated {
            return
        }
        
        self.highlightedColor = color
        
        if let _ = color {
            if let highlightedContentNode = self.highlightedContentNode {
                highlightedContentNode.alpha = 1.0
            } else {
                let highlightedContentNode = ASDisplayNode(viewBlock: {
                    return makeAnimationRendererImageView()
                }, didLoad: nil)
                highlightedContentNode.displaysAsynchronously = false
                
                self.highlightedContentNode = highlightedContentNode
                highlightedContentNode.frame = self.bounds
                self.addSubnode(highlightedContentNode)
            }
            self.updateHighlightedContentNode()
        } else if let highlightedContentNode = self.highlightedContentNode {
            highlightedContentNode.alpha = 0.0
            highlightedContentNode.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.3, completion: { [weak self] completed in
                guard let strongSelf = self, completed else {
                    return
                }
                strongSelf.highlightedContentNode?.removeFromSupernode()
                strongSelf.highlightedContentNode = nil
            })
        }
    }
}

/// The view an animation renders its frames into. It is never a VoiceOver element of its own: an animation that means
/// something is described by its owner, and an unlabelled image is noise.
func makeAnimationRendererImageView() -> UIImageView {
    let view = UIImageView()
    view.isAccessibilityElement = false
    view.accessibilityElementsHidden = true
    return view
}
