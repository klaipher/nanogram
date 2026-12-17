import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import YuvConversion
import Accelerate
import AnimationCompression
import Metal
import MetalKit
import MetalImageView

enum CompressedAnimationYuvaDrawing: Equatable {
    /// Uploaded as planes and converted by the YUVA shader.
    case planes
    /// Decoded on the CPU, as `SoftwareAnimationRenderer` does, and drawn as BGRA: odd sizes,
    /// whose chroma and alpha rows the shader's textures do not describe.
    case decodedBgra
    /// Too short for its size: not drawn.
    case none
}

/// How `CompressedAnimationRenderer` draws a YUVA frame from the CPU caches.
func compressedAnimationYuvaDrawing(width: Int, height: Int, dataCount: Int) -> CompressedAnimationYuvaDrawing {
    if YuvaFrameLayout(width: width, height: height, dataCount: dataCount) != nil {
        return .planes
    }
    if width > 0, height > 0, width <= 4096, height <= 4096, dataCount >= YuvaFrameLayout.length(width: width, height: height) {
        return .decodedBgra
    }
    return .none
}

@available(iOS 10.0, *)
final class CompressedAnimationRenderer: ASDisplayNode, AnimationRenderer {
    private final class View: UIView {
        static override var layerClass: AnyClass {
            return MetalImageLayer.self
        }

        init(device: MTLDevice) {
            super.init(frame: CGRect())
            
            if let layer = self.layer as? MetalImageLayer {
                layer.renderer.device = device
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
        }
    }
    
    private var highlightedContentNode: ASDisplayNode?
    private var highlightedColor: UIColor?
    private var highlightReplacesContent = false
    
    private let renderer: CompressedImageRenderer
    
    var currentFrameImage: UIImage? {
        return nil
    }
    
    /// The sticker paused or stopped: the surfaces of the layer's pool that are not shown are given back.
    func releaseIdleResources(keepingAFreeBuffer: Bool) {
        (self.layer as? MetalImageLayer)?.trimSurfaces()
    }
    
    override init() {
        self.renderer = CompressedImageRenderer(sharedContext: AnimationCompressor.SharedContext.shared)!
        
        super.init()
        
        self.setViewBlock({
            return View(device: AnimationCompressor.SharedContext.shared.device)
        })
    }
    
    override func didLoad() {
        super.didLoad()
        
        self.layer.isOpaque = false
        self.layer.backgroundColor = nil
    }
        
    /// Frames through the surface path (`MetalPathOptions.useSurfaceOutput`): the tick's frames are set up and
    /// encoded together on `queue`, off the main thread, in one command buffer (see `CompressedImageRenderer.renderBatched`);
    /// if the layer cannot use surfaces the frame goes the legacy way on the main thread, `legacy`.
    private func renderThroughSurface(layer: MetalImageLayer, queue: Queue, input: CompressedFrameInput, hopBatch: AnimationRenderHopBatch?, completion: @escaping () -> Void, legacy: @escaping () -> Void) {
        let renderer = self.renderer
        let frameCompletion: () -> Void = { [weak self] in
            self?.updateHighlightedContentNode()
            completion()
        }
        AnimationRenderHopBatch.dispatch(hopBatch, queue: queue) {
            let result = renderer.renderBatched(layer: layer, input: input, scheduleFlush: { flush in
                // Runs after the tick's other frames (this work is one block of the serial `queue`).
                queue.justDispatch(flush)
            }, completion: frameCompletion)
            return {
                if case .unavailable = result {
                    legacy()
                }
            }
        }
    }
    
    func render(queue: Queue, width: Int, height: Int, bytesPerRow: Int, data: Data, type: AnimationRendererFrameType, mulAlpha: Bool, completion: @escaping () -> Void, averageColor: ((UIColor) -> Void)?, hopBatch: AnimationRenderHopBatch?) {
        guard let layer = self.layer as? MetalImageLayer else {
            completion()
            return
        }
        let useSurface = self.renderer.usesSurfaceOutput
        switch type {
        case .dct:
            let legacy: () -> Void = { [weak self] in
                self?.renderer.renderIdct(layer: layer, compressedImage: AnimationCompressor.CompressedImageData(data: data), completion: { [weak self] in
                    self?.updateHighlightedContentNode()
                    completion()
                })
            }
            if useSurface {
                self.renderThroughSurface(layer: layer, queue: queue, input: .idct(data), hopBatch: hopBatch, completion: completion, legacy: legacy)
            } else {
                legacy()
            }
        case .argb:
            let legacy: () -> Void = { [weak self] in
                self?.renderer.renderRgb(layer: layer, width: width, height: height, bytesPerRow: bytesPerRow, data: data, multiplyAlpha: mulAlpha, completion: { [weak self] in
                    self?.updateHighlightedContentNode()
                    completion()
                })
            }
            if useSurface {
                self.renderThroughSurface(layer: layer, queue: queue, input: .rgb(width: width, height: height, bytesPerRow: bytesPerRow, data: data, multiplyAlpha: mulAlpha), hopBatch: hopBatch, completion: completion, legacy: legacy)
            } else {
                legacy()
            }
        case .yuva:
            switch compressedAnimationYuvaDrawing(width: width, height: height, dataCount: data.count) {
            case .planes:
                let legacy: () -> Void = { [weak self] in
                    self?.renderer.renderYuva(layer: layer, width: width, height: height, data: data, completion: { [weak self] in
                        self?.updateHighlightedContentNode()
                        completion()
                    })
                }
                if useSurface {
                    self.renderThroughSurface(layer: layer, queue: queue, input: .yuva(width: width, height: height, data: data), hopBatch: hopBatch, completion: completion, legacy: legacy)
                } else {
                    legacy()
                }
            case .decodedBgra:
                // Decoded as SoftwareAnimationRenderer does: premultiplied BGRA (with the tick's other frames, `hopBatch`).
                AnimationRenderHopBatch.dispatch(hopBatch, queue: queue) { [weak self] in
                    let bytesPerRow = width * 4
                    var bgra = Data(count: bytesPerRow * height)
                    bgra.withUnsafeMutableBytes { dest in
                        data.withUnsafeBytes { source in
                            guard let destAddress = dest.baseAddress, let sourceAddress = source.baseAddress else {
                                return
                            }
                            decodeYUVAToRGBA(sourceAddress.assumingMemoryBound(to: UInt8.self), destAddress.assumingMemoryBound(to: UInt8.self), Int32(clamping: width), Int32(clamping: height), Int32(clamping: bytesPerRow))
                        }
                    }
                    return {
                        guard let self, let layer = self.layer as? MetalImageLayer else {
                            completion()
                            return
                        }
                        self.renderer.renderRgb(layer: layer, width: width, height: height, bytesPerRow: bytesPerRow, data: bgra, multiplyAlpha: false, completion: { [weak self] in
                            self?.updateHighlightedContentNode()
                            completion()
                        })
                    }
                }
            case .none:
                completion()
            }
        }
    }
    
    /// The tinted copy of the frame: the highlight node shows the tint colour through a mask layer that holds the layer's
    /// own contents (the surface or the image: its alpha is the shape). A copy of every frame into a bitmap for a template
    /// image cost a whole-frame memcpy and a CGImage per frame.
    private func updateHighlightedContentNode() {
        guard let highlightedContentNode = self.highlightedContentNode, let highlightedColor = self.highlightedColor else {
            return
        }
        let view = highlightedContentNode.view
        let maskLayer: CALayer
        if let current = view.layer.mask {
            maskLayer = current
        } else {
            maskLayer = CALayer()
            maskLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            view.layer.mask = maskLayer
        }
        let size = view.bounds.size
        if maskLayer.bounds.size != size || maskLayer.position != CGPoint(x: size.width / 2.0, y: size.height / 2.0) {
            maskLayer.bounds = CGRect(origin: CGPoint(), size: size)
            maskLayer.position = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
        }
        if let contents = self.layer.contents {
            maskLayer.contents = contents
        }
        view.backgroundColor = highlightedColor
        if self.highlightReplacesContent {
            self.contents = nil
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
                    let view = UIView()
                    view.isAccessibilityElement = false
                    view.accessibilityElementsHidden = true
                    return view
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
