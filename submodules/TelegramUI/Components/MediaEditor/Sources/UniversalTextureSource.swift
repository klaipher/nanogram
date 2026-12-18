import Foundation
import AVFoundation
import Metal
import MetalKit
import ImageTransparency
import SwiftSignalKit

final class UniversalTextureSource: TextureSource {
    enum Input {
        case image(UIImage, CGRect?, CGFloat, CGPoint)
        case video(AVPlayerItem, CGRect?, CGFloat, CGPoint)
        case entity(MediaEditorComposerEntity)
        
        fileprivate func createContext(renderTarget: RenderTarget, ready: @escaping () -> Void) -> InputContext {
            switch self {
            case .image:
                return ImageInputContext(input: self, renderTarget: renderTarget)
            case .video:
                return VideoInputContext(input: self, ready: ready)
            case .entity:
                return EntityInputContext(input: self)
            }
        }
    }
    
    private weak var renderTarget: RenderTarget?
    private var displayLink: CADisplayLink?
    
    private var mainInputContext: InputContext?
    private var additionalInputContexts: [InputContext] = []
    
    var forceUpdates = false {
        didSet {
            self.updateDisplayLinkIsPaused()
        }
    }
    private var rate: Float = 1.0
    
    weak var output: MediaEditorRenderer?
    
    init(renderTarget: RenderTarget) {
        self.renderTarget = renderTarget
    }
    
    deinit {
        // The run loop retains the link, so without this it keeps firing after the source is gone.
        self.displayLink?.invalidate()
    }
    
    var mainImage: UIImage? {
        if let mainInput = self.mainInputContext?.input, case let .image(image, _, _, _) = mainInput {
            return image
        }
        return nil
    }
    
    func setMainInput(_ input: Input) {
        guard let renderTarget = self.renderTarget else {
            return
        }
        self.mainInputContext?.invalidate()
        self.mainInputContext = input.createContext(renderTarget: renderTarget, ready: { [weak self] in
            self?.update(forced: true)
        })
        self.update(forced: true)
    }
    
    func setAdditionalInputs(_ inputs: [Input]) {
        guard let renderTarget = self.renderTarget else {
            return
        }
        self.additionalInputContexts.forEach { $0.invalidate() }
        self.previousAdditionalOutput.removeAll()
        self.additionalInputContexts = inputs.map { input in
            input.createContext(renderTarget: renderTarget, ready: { [weak self] in
                self?.update(forced: true)
            })
        }
        self.update(forced: true)
    }
    

    func setRate(_ rate: Float) {
        self.rate = rate
        self.updateDisplayLinkIsPaused()
    }
    
    // A tick renders nothing unless `rate > 0.0 || forceUpdates` (see `update`), so pause the link otherwise.
    private func updateDisplayLinkIsPaused() {
        self.displayLink?.isPaused = !(self.rate > 0.0 || self.forceUpdates)
    }
    
    private var previousAdditionalOutput: [Int: MediaEditorRenderer.Input] = [:]
    private var readyForMoreData = Atomic<Bool>(value: true)
    private func update(forced: Bool) {
        let time = CACurrentMediaTime()
        
        var fps: Int = 60
        if self.mainInputContext?.useAsyncOutput == true {
            fps = 30
        }
        
        var additionalsNeedDisplayLink = false
        for context in self.additionalInputContexts {
            if context.needsDisplayLink {
                additionalsNeedDisplayLink = true
                break
            }
        }
        
        let needsDisplayLink = (self.mainInputContext?.needsDisplayLink ?? false) || additionalsNeedDisplayLink
        if needsDisplayLink {
            if self.displayLink == nil {
                let displayLink = CADisplayLink(target: DisplayLinkTarget({ [weak self] in
                    if let self {
                        self.update(forced: self.forceUpdates)
                    }
                }), selector: #selector(DisplayLinkTarget.handleDisplayLinkUpdate(sender:)))
                displayLink.preferredFramesPerSecond = fps
                displayLink.add(to: .main, forMode: .common)
                self.displayLink = displayLink
                self.updateDisplayLinkIsPaused()
            }
        } else {
            if let displayLink = self.displayLink {
                self.displayLink = nil
                displayLink.invalidate()
            }
        }
        
        guard self.rate > 0.0 || forced else {
            return
        }
                
        // Pull all inputs together. Consuming a paused main frame before a collage
        // track has its transform would leave that track out of the first render.
        guard self.mainInputContext?.isReady == true, self.additionalInputContexts.allSatisfy({ $0.isReady }) else {
            return
        }

        if let mainInputContext = self.mainInputContext, mainInputContext.useAsyncOutput {
            guard self.readyForMoreData.with({ $0 }) else {
                return
            }
            let _ = self.readyForMoreData.swap(false)
            mainInputContext.asyncOutput(time: time, completion: { [weak self] main in
                guard let self else {
                    return
                }
                if let main {
                    self.output?.consume(main: main, additionals: [], render: true)
                }
                let _ = self.readyForMoreData.swap(true)
            })
        } else {
            let main = self.mainInputContext?.output(time: time)
            var additionals: [(Int, InputContext.Output?)] = []
            var index = 0
            for context in self.additionalInputContexts {
                additionals.append((index, context.output(time: time)))
                index += 1
            }
            for (index, output) in additionals {
                if let output {
                    self.previousAdditionalOutput[index] = output
                }
            }
            for (index, output) in additionals {
                if output == nil {
                    additionals[index] = (index, self.previousAdditionalOutput[index])
                }
            }
            guard let main else {
                return
            }
            self.output?.consume(main: main, additionals: additionals.compactMap { $0.1 }, render: true)
        }
    }
    
    func connect(to consumer: MediaEditorRenderer) {
        self.output = consumer
        self.update(forced: true)
    }
    
    func invalidate() {
        self.mainInputContext?.invalidate()
        self.additionalInputContexts.forEach { $0.invalidate() }
    }
    
    private class DisplayLinkTarget {
        private let update: () -> Void
        init(_ update: @escaping () -> Void) {
            self.update = update
        }
        @objc func handleDisplayLinkUpdate(sender: CADisplayLink) {
            self.update()
        }
    }
}

protocol InputContext {
    typealias Input = UniversalTextureSource.Input
    typealias Output = MediaEditorRenderer.Input
    
    var input: Input { get }
    
    var rect: CGRect? { get }
    
    var isReady: Bool { get }
    var useAsyncOutput: Bool { get }
    func output(time: Double) -> Output?
    func asyncOutput(time: Double, completion: @escaping (Output?) -> Void)
    
    var needsDisplayLink: Bool { get }
    
    func invalidate()
}

extension InputContext {
    var isReady: Bool { true }

    var useAsyncOutput: Bool {
        return false
    }
    
    func asyncOutput(time: Double, completion: @escaping (Output?) -> Void) {
        completion(self.output(time: time))
    }
}

private class ImageInputContext: InputContext {
    fileprivate var input: Input
    private var texture: MTLTexture?
    private var hasTransparency = false
    fileprivate var rect: CGRect?
    fileprivate var scale: CGFloat
    fileprivate var offset: CGPoint
    
    init(input: Input, renderTarget: RenderTarget) {
        guard case let .image(image, rect, scale, offset) = input else {
            fatalError()
        }
        self.input = input
        self.rect = rect
        self.scale = scale
        self.offset = offset
        if let device = renderTarget.mtlDevice {
            self.texture = loadTexture(image: image, device: device)
        }
        self.hasTransparency = imageHasTransparency(image)
    }
    
    func output(time: Double) -> Output? {
        return self.texture.flatMap { .texture($0, .zero, self.hasTransparency, self.rect, self.scale, self.offset) }
    }
    
    func invalidate() {
        self.texture = nil
    }
    
    var needsDisplayLink: Bool {
        return false
    }
}

private final class VideoInputContext: InputContext {
    fileprivate var input: Input
    private var videoOutput: AVPlayerItemVideoOutput?
    private var rotationTask: Task<Void, Never>?
    private var textureRotation: TextureRotation?
    var isReady: Bool { self.textureRotation != nil }
    fileprivate var rect: CGRect?
    fileprivate var scale: CGFloat
    fileprivate var offset: CGPoint
    
    var playerItem: AVPlayerItem {
        guard case let .video(playerItem, _, _, _) = self.input else {
            fatalError()
        }
        return playerItem
    }
    
    init(input: Input, ready: @escaping () -> Void) {
        guard case let .video(_, rect, scale, offset) = input else {
            fatalError()
        }
        self.input = input
        self.rect = rect
        self.scale = scale
        self.offset = offset

        // Only the main actor consumes the one-shot callback, just like display link ticks.
        let callback = Atomic<((TextureRotation) -> Void)?>(value: { [weak self] rotation in
            guard let self else { return }
            self.textureRotation = rotation
            ready()
        })
        self.rotationTask = Task { @MainActor [weak item = self.playerItem] in
            guard let item else { return }
            let rotation = await mediaEditorPreviewRotation(item.asset)
            guard !Task.isCancelled else { return }
            callback.swap(nil)?(rotation)
        }
        
        let colorProperties: [String: String] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]
        
        let outputSettings: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            AVVideoColorPropertiesKey: colorProperties
        ]
        
        let videoOutput = AVPlayerItemVideoOutput(outputSettings: outputSettings)
        videoOutput.suppressesPlayerRendering = true
        self.playerItem.add(videoOutput)
        self.videoOutput = videoOutput
    }
    
    func output(time: Double) -> Output? {
        guard let videoOutput = self.videoOutput, let textureRotation = self.textureRotation else {
            return nil
        }
        let requestTime = videoOutput.itemTime(forHostTime: time)
        if requestTime < .zero {
            return nil
        }
        var presentationTime: CMTime = .zero
        var videoPixelBuffer: VideoPixelBuffer?
        if let pixelBuffer = videoOutput.copyPixelBuffer(forItemTime: requestTime, itemTimeForDisplay: &presentationTime) {
            videoPixelBuffer = VideoPixelBuffer(pixelBuffer: pixelBuffer, rotation: textureRotation, timestamp: presentationTime)
        }
        return videoPixelBuffer.flatMap { .videoBuffer($0, self.rect, self.scale, self.offset) }
    }
    
    deinit {
        self.invalidate()
    }

    func invalidate() {
        self.rotationTask?.cancel()
        self.rotationTask = nil
        if let videoOutput = self.videoOutput {
            self.videoOutput = nil
            self.playerItem.remove(videoOutput)
        }
    }
    
    var needsDisplayLink: Bool {
        return true
    }
}

final class EntityInputContext: InputContext {
    internal var input: Input
    private var textureRotation: TextureRotation = .rotate0Degrees
    
    var rect: CGRect?
    
    var entity: MediaEditorComposerEntity {
        guard case let .entity(entity) = self.input else {
            fatalError()
        }
        return entity
    }
    
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let startTime: Double
    
    init(input: Input) {
        guard case .entity = input else {
            fatalError()
        }
        self.input = input
        self.startTime = CACurrentMediaTime()
        
        self.textureRotation = .rotate0Degrees
    }
    
    func output(time: Double) -> Output? {
        return nil
    }
    
    func asyncOutput(time: Double, completion: @escaping (Output?) -> Void) {
        let deltaTime = max(0.0, time - self.startTime)
        let timestamp = CMTime(seconds: deltaTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        let colorSpace = self.colorSpace
        self.entity.frame(for: timestamp, frameRate: 30, completion: { frame in
            let image = frame.flatMap { mediaEditorEntityFrameCIImage($0, colorSpace: colorSpace) }
            Queue.mainQueue().async {
                completion(image.flatMap { .ciImage($0, timestamp) })
            }
        })
    }
    
    func invalidate() {

    }
    
    var needsDisplayLink: Bool {
        if let entity = self.entity as? MediaEditorComposerStickerEntity, entity.isAnimated {
            return true
        }
        return false
    }
    
    var useAsyncOutput: Bool {
        return true
    }
}

func mediaEditorEntityFrameCIImage(_ frame: MediaEditorComposerEntityFrame, colorSpace: CGColorSpace) -> CIImage? {
    var image: CIImage
    switch frame.content {
    case let .pixelBuffer(pixelBuffer):
        if CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA {
            let imageColorSpace = CVImageBufferGetColorSpace(pixelBuffer)?.takeUnretainedValue() ?? colorSpace
            image = CIImage(cvPixelBuffer: pixelBuffer, options: [.colorSpace: imageColorSpace])
        } else {
            image = CIImage(cvPixelBuffer: pixelBuffer)
        }
    case let .image(cgImage):
        image = CIImage(cgImage: cgImage)
    }
    if let alphaMask = frame.alphaMask, let filter = CIFilter(name: "CIBlendWithAlphaMask") {
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIImage(cgImage: alphaMask), forKey: kCIInputMaskImageKey)
        if let output = filter.outputImage {
            image = output
        }
    }
    return image
}
