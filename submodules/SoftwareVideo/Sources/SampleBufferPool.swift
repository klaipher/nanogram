import Foundation
import UIKit
import AVFoundation
import SwiftSignalKit

private final class SampleBufferLayerImplNullAction: NSObject, CAAction {
    @objc func run(forKey event: String, object anObject: Any, arguments dict: [AnyHashable : Any]?) {
    }
}

private final class SampleBufferLayerImpl: AVSampleBufferDisplayLayer {
    override func action(forKey event: String) -> CAAction? {
        return SampleBufferLayerImplNullAction()
    }
}

public final class SampleBufferLayer {
    public let layer: AVSampleBufferDisplayLayer
    private let enqueue: (AVSampleBufferDisplayLayer) -> Void
    
    public var isFreed: Bool = false
    fileprivate init(layer: AVSampleBufferDisplayLayer, enqueue: @escaping (AVSampleBufferDisplayLayer) -> Void) {
        self.layer = layer
        self.enqueue = enqueue
    }
    
    deinit {
        if !self.isFreed {
            self.enqueue(self.layer)
        }
    }
}

private final class PoolGeneration: Sendable {}

private struct SampleBufferPool {
    let generation = PoolGeneration()
    var available: [AVSampleBufferDisplayLayer] = []
}

private let pool = Atomic(value: SampleBufferPool())

public func clearSampleBufferLayerPoll() {
    let _ = pool.swap(SampleBufferPool())
}

public func takeSampleBufferLayer() -> SampleBufferLayer {
    var layer: AVSampleBufferDisplayLayer?
    let state = pool.modify { state in
        var state = state
        layer = state.available.popLast()
        return state
    }
    let generation = state.generation
    return SampleBufferLayer(layer: layer ?? SampleBufferLayerImpl(), enqueue: { layer in
        Queue.mainQueue().async {
            layer.setAffineTransform(.identity)
            #if targetEnvironment(simulator)
            layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            #else
            let pending = Atomic<AVSampleBufferDisplayLayer?>(value: layer)
            layer.sampleBufferRenderer.flush(removingDisplayedImage: true) {
                Queue.mainQueue().async {
                    guard let layer = pending.swap(nil) else { return }
                    let _ = pool.modify { state in
                        guard state.generation === generation else { return state }
                        var state = state
                        state.available.append(layer)
                        return state
                    }
                }
            }
            #endif
        }
    })
}
