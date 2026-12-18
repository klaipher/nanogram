import Foundation
import AVKit
import AVFoundation
import ImmediateVideoRendering
import CoreMedia
import UIKit
import Display
import ComponentFlow
import SwiftSignalKit

final class PrivateCallPictureInPictureView: UIView {
    private final class SampleBufferView: UIView {
        override static var layerClass: AnyClass {
            return AVSampleBufferDisplayLayer.self
        }
    }
    
    private final class AnimationTrackingLayer: SimpleLayer {
        var onAnimation: ((CAAnimation) -> Void)?
        
        override func add(_ anim: CAAnimation, forKey key: String?) {
            super.add(anim, forKey: key)
            
            if key == "bounds" {
                self.onAnimation?(anim)
            }
        }
    }
    
    private final class AnimationTrackingView: UIView {
        override static var layerClass: AnyClass {
            return AnimationTrackingLayer.self
        }
        
        var onAnimation: ((CAAnimation) -> Void)? {
            didSet {
                (self.layer as? AnimationTrackingLayer)?.onAnimation = self.onAnimation
            }
        }
    }
    
    private let animationTrackingView: AnimationTrackingView
    
    private let videoContainerView: UIView
    private let sampleBufferView: SampleBufferView
    private var frameRenderer: ImmediateVideoRenderer?
    
    private var videoMetrics: VideoContainerView.VideoMetrics?
    private var videoDisposable: Disposable?
    
    var isRenderingEnabled: Bool = false {
        didSet {
            guard self.isRenderingEnabled != oldValue else { return }
            if self.isRenderingEnabled {
                self.updateContents()
            } else {
                self.frameRenderer?.flush()
            }
        }
    }
    var video: VideoSource? {
        didSet {
            if self.video !== oldValue {
                self.videoDisposable?.dispose()
                if let video = self.video {
                    self.videoDisposable = video.addOnUpdated({ [weak self] in
                        guard let self else {
                            return
                        }
                        if self.isRenderingEnabled {
                            self.updateContents()
                        }
                    })
                }
            }
        }
    }
    
    override var frame: CGRect {
        didSet {
            if !self.bounds.isEmpty {
                self.updateLayout(size: self.bounds.size)
            }
        }
    }
    
    override static var layerClass: AnyClass {
        return AVSampleBufferDisplayLayer.self
    }
    
    override init(frame: CGRect) {
        self.animationTrackingView = AnimationTrackingView()
        
        self.videoContainerView = UIView()
        self.sampleBufferView = SampleBufferView()
        
        super.init(frame: frame)
        
        self.addSubview(self.animationTrackingView)
        
        self.backgroundColor = .black
        
        self.videoContainerView.addSubview(self.sampleBufferView)
        self.addSubview(self.videoContainerView)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func updateContents() {
        guard let video = self.video, let currentOutput = video.currentOutput else {
            return
        }
        guard let pixelBuffer = currentOutput.dataBuffer.pixelBuffer else {
            return
        }
        let videoMetrics = VideoContainerView.VideoMetrics(resolution: currentOutput.resolution, rotationAngle: currentOutput.rotationAngle, followsDeviceOrientation: currentOutput.followsDeviceOrientation, sourceId: currentOutput.sourceId)
        if self.videoMetrics != videoMetrics {
            self.videoMetrics = videoMetrics
            self.setNeedsLayout()
        }
        
        if self.frameRenderer == nil, let layer = self.sampleBufferView.layer as? AVSampleBufferDisplayLayer {
            self.frameRenderer = ImmediateVideoRenderer(renderer: layer.sampleBufferRenderer)
        }
        self.frameRenderer?.enqueue(pixelBuffer)
    }
    
    func updateLayout(size: CGSize) {
        if size.width.isZero || size.height.isZero {
            return
        }
        
        // The system picture-in-picture window turns with the device, so its surface orientation is
        // the interface equivalent of the device orientation (landscapeLeft on one enum is
        // landscapeRight on the other, per UIOrientation.h), and the body orientation handed to the
        // resolver is that same position, so a remote frame is shown as sent.
        let interfaceOrientation = interfaceOrientationMatching(UIDevice.current.orientation)
        let deviceOrientation = deviceOrientationMatching(interfaceOrientation)
        
        if let videoMetrics = self.videoMetrics {
            let resolvedRotationAngle = resolveCallVideoRotationAngle(angle: videoMetrics.rotationAngle, followsDeviceOrientation: videoMetrics.followsDeviceOrientation, interfaceOrientation: interfaceOrientation, deviceOrientation: deviceOrientation)
            
            var rotatedResolution = videoMetrics.resolution
            var videoIsRotated = false
            if resolvedRotationAngle == Float.pi * 0.5 || resolvedRotationAngle == Float.pi * 3.0 / 2.0 {
                rotatedResolution = CGSize(width: rotatedResolution.height, height: rotatedResolution.width)
                videoIsRotated = true
            }
            
            var videoSize = rotatedResolution.aspectFitted(size)
            let boundingAspectRatio = size.width / size.height
            let videoAspectRatio = videoSize.width / videoSize.height
            let isFillingBounds = abs(boundingAspectRatio - videoAspectRatio) < 0.15
            if isFillingBounds {
                videoSize = rotatedResolution.aspectFilled(size)
            }
            
            let rotatedBoundingSize = videoIsRotated ? CGSize(width: size.height, height: size.width) : size
            let rotatedVideoSize = videoIsRotated ? CGSize(width: videoSize.height, height: videoSize.width) : videoSize
            
            let videoFrame = rotatedVideoSize.centered(around: CGPoint(x: rotatedBoundingSize.width * 0.5, y: rotatedBoundingSize.height * 0.5))
            
            let apply: () -> Void = {
                self.videoContainerView.center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                self.videoContainerView.bounds = CGRect(origin: CGPoint(), size: rotatedBoundingSize)
                self.videoContainerView.transform = CGAffineTransformMakeRotation(CGFloat(resolvedRotationAngle))
                
                self.sampleBufferView.center = videoFrame.center
                self.sampleBufferView.bounds = CGRect(origin: CGPoint(), size: videoFrame.size)
                
                if let sublayers = self.sampleBufferView.layer.sublayers {
                    if sublayers.count > 1, !sublayers[0].bounds.isEmpty {
                        sublayers[0].bounds = CGRect(origin: CGPoint(), size: videoFrame.size)
                        sublayers[0].position = CGPoint(x: videoFrame.width * 0.5, y: videoFrame.height * 0.5)
                    }
                }
            }
            
            apply()
        }
    }
}

@available(iOS 15.0, *)
final class PrivateCallPictureInPictureController: AVPictureInPictureVideoCallViewController {
    var pipView: PrivateCallPictureInPictureView?
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        if let pipView = self.pipView {
            pipView.updateLayout(size: self.view.bounds.size)
        }
    }
    
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        
        coordinator.animate(alongsideTransition: { context in
            self.pipView?.frame = CGRect(origin: CGPoint(), size: size)
        })
    }
}
