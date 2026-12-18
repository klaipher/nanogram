import Foundation
import UIKit
import Display
import BatchVideoRendering
import AccountContext
import TelegramCore
import AVFoundation
import ImmediateVideoRendering
import SwiftSignalKit
import PhotoResources

open class GifVideoLayer: AVSampleBufferDisplayLayer, BatchVideoRenderingContext.Target {
    private let context: AccountContext
    private let batchVideoContext: BatchVideoRenderingContext
    private let userLocation: MediaResourceUserLocation
    private let file: FileMediaReference?
    
    private var batchVideoTargetHandle: BatchVideoRenderingContext.TargetHandle?
    
    private var thumbnailDisposable: Disposable?
    private let thumbnailLoader = GifThumbnailLoader()
    
    private var isReadyToRender: Bool = false
    
    public var started: (() -> Void)?
    
    public var shouldBeAnimating: Bool = false {
        didSet {
            if self.shouldBeAnimating == oldValue {
                return
            }
            self.updateShouldBeRendering()
        }
    }
    
    public init(context: AccountContext, batchVideoContext: BatchVideoRenderingContext, userLocation: MediaResourceUserLocation, file: FileMediaReference?, synchronousLoad: Bool, synchronousLoadOnlyFromCache: Bool = false) {
        self.context = context
        self.batchVideoContext = batchVideoContext
        self.userLocation = userLocation
        self.file = file
        
        super.init()
        
        self.videoGravity = .resizeAspectFill
        
        if let file = self.file {
            if let dimensions = file.media.dimensions {
                let cacheKey = GifThumbnailCache.key(namespace: file.media.fileId.namespace, id: file.media.fileId.id, width: 93, height: 93)
                let cachedImage = synchronousLoad && synchronousLoadOnlyFromCache ? GifThumbnailCache.shared.image(forKey: cacheKey) : nil
                let plan = GifThumbnailCache.plan(isCached: cachedImage != nil, synchronousLoadRequested: synchronousLoad, synchronousOnlyFromCache: synchronousLoadOnlyFromCache)
                if plan == .applyCachedNow, let cachedImage {
                    // A picture decoded earlier: no read and no draw on the main thread. The load below
                    // still runs off main and replaces it if a better one arrives.
                    self.contents = cachedImage
                    self.setupVideo()
                }
                self.thumbnailDisposable = (mediaGridMessageVideo(postbox: context.account.postbox, userLocation: userLocation, videoReference: file, synchronousLoad: plan == .loadOnMain, nilForEmptyResult: true)
                |> deliverOnMainQueue).start(next: { [weak self] transform in
                    guard let strongSelf = self else {
                        return
                    }
                    let boundingSize = CGSize(width: 93.0, height: 93.0)
                    let imageSize = dimensions.cgSize.aspectFilled(boundingSize)
                    let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: imageSize, boundingSize: boundingSize, intrinsicInsets: UIEdgeInsets(), resizeMode: .fill(.clear))
                    
                    if plan == .loadOnMain {
                        if let image = transform(arguments)?.generateImage() {
                            Queue.mainQueue().async {
                                if let strongSelf = self {
                                    strongSelf.contents = image.cgImage
                                    strongSelf.setupVideo()
                                    strongSelf.started?()
                                }
                            }
                        } else {
                            strongSelf.setupVideo()
                        }
                    } else {
                        strongSelf.thumbnailLoader.load(
                            cache: .shared,
                            key: cacheKey,
                            on: { Queue.concurrentDefaultQueue().async($0) },
                            deliverOn: { Queue.mainQueue().async($0) },
                            draw: { transform(arguments)?.generateImage()?.cgImage },
                            apply: { [weak self] image in
                                guard let self else {
                                    return
                                }
                                if let image {
                                    self.contents = image
                                    self.setupVideo()
                                    self.started?()
                                } else {
                                    self.setupVideo()
                                }
                            }
                        )
                    }
                })
            } else {
                self.setupVideo()
            }
        }
    }
    
    override public init(layer: Any) {
        guard let layer = layer as? GifVideoLayer else {
            preconditionFailure()
        }
        
        self.context = layer.context
        self.batchVideoContext = layer.batchVideoContext
        self.userLocation = layer.userLocation
        self.file = layer.file
        
        super.init(layer: layer)
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        self.thumbnailDisposable?.dispose()
    }
    
    private func setupVideo() {
        self.isReadyToRender = true
        self.updateShouldBeRendering()
    }
    
    private func updateShouldBeRendering() {
        let shouldBeRendering = self.shouldBeAnimating && self.isReadyToRender
        
        if shouldBeRendering, let file = self.file {
            if self.batchVideoTargetHandle == nil {
                self.batchVideoTargetHandle = self.batchVideoContext.add(target: self, file: file, userLocation: self.userLocation)
            }
        } else {
            self.batchVideoTargetHandle = nil
        }
    }
    
    private lazy var frameRenderer = ImmediateVideoRenderer(renderer: self.sampleBufferRenderer)

    public func setSampleBuffer(sampleBuffer: CMSampleBuffer) {
        self.frameRenderer.enqueue(sampleBuffer)
    }
}
