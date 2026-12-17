import Foundation
import SwiftSignalKit
import UIKit
import AsyncDisplayKit

public enum AnimationRendererFrameType {
    case argb
    case yuva
    case dct
}

final class AnimationRendererPool {
    final class Holder {
        let pool: AnimationRendererPool
        let renderer: AnimationRenderer
        
        init(pool: AnimationRendererPool, renderer: AnimationRenderer) {
            self.pool = pool
            self.renderer = renderer
        }
        
        deinit {
            self.renderer.removeFromSupernode()
            self.pool.putBack(renderer: self.renderer)
        }
    }
    
    private let generate: () -> AnimationRenderer
    
    private var items: [AnimationRenderer] = []
    
    init(generate: @escaping () -> AnimationRenderer) {
        self.generate = generate
    }
    
    func take() -> Holder {
        if !self.items.isEmpty {
            let item = self.items.removeLast()
            return Holder(pool: self, renderer: item)
        } else {
            return Holder(pool: self, renderer: self.generate())
        }
    }
    
    private func putBack(renderer: AnimationRenderer) {
        /*#if DEBUG
        self.items.append(renderer)
        #endif*/
    }
}

protocol AnimationRenderer: ASDisplayNode {
    var currentFrameImage: UIImage? { get }
    /// What `contents` holds as something that stays what it is (a frame shown as a pooled surface is rewritten later): for
    /// copying the frame to another layer. `contents` itself stays cheap.
    var snapshotContents: Any? { get }
    /// Whether a frame was shown, answered without making a picture of it.
    var hasCurrentFrame: Bool { get }
    
    /// `hopBatch`: the sticker clock's tick in progress (`AnimatedStickerFrameDriver`); work the renderer does on `queue`
    /// goes there, so the frames of all stickers of the tick share one hop to the queue and one back. Nil: on its own.
    func render(queue: Queue, width: Int, height: Int, bytesPerRow: Int, data: Data, type: AnimationRendererFrameType, mulAlpha: Bool, completion: @escaping () -> Void, averageColor: ((UIColor) -> Void)?, hopBatch: AnimationRenderHopBatch?)
    
    func setOverlayColor(_ color: UIColor?, replace: Bool, animated: Bool)
    
    /// The sticker paused or stopped: pooled buffers it does not show can go. `keepingAFreeBuffer`: a paused sticker keeps
    /// one free buffer for its resume, a stopped one does not.
    func releaseIdleResources(keepingAFreeBuffer: Bool)
}

extension AnimationRenderer {
    func releaseIdleResources(keepingAFreeBuffer: Bool) {
    }
    
    var snapshotContents: Any? {
        return self.contents
    }
    
    var hasCurrentFrame: Bool {
        return self.currentFrameImage != nil
    }
    
    func render(queue: Queue, width: Int, height: Int, bytesPerRow: Int, data: Data, type: AnimationRendererFrameType, mulAlpha: Bool, completion: @escaping () -> Void, averageColor: ((UIColor) -> Void)?) {
        self.render(queue: queue, width: width, height: height, bytesPerRow: bytesPerRow, data: data, type: type, mulAlpha: mulAlpha, completion: completion, averageColor: averageColor, hopBatch: nil)
    }
}

extension AnimationRenderHopBatch {
    /// Runs `work` on `queue` and what it returns on the main thread: in `batch` when there is one, else on its own.
    static func dispatch(_ batch: AnimationRenderHopBatch?, queue: Queue, _ work: @escaping () -> () -> Void) {
        if let batch {
            batch.add(queue: queue, work)
        } else {
            queue.async {
                let completion = work()
                Queue.mainQueue().async {
                    completion()
                }
            }
        }
    }
}
