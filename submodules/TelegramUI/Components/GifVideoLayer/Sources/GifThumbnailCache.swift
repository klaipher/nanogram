import Foundation
import CoreGraphics

/// Decoded GIF thumbnails of the panel's tiles, kept so that a tile created while the panel is switching
/// tabs can show its picture at once without decoding anything on the main thread.
///
/// Opening the GIF tab created ~20 `GifVideoLayer`s with `synchronousLoad: true`; each one read the
/// thumbnail resource and drew it on the main thread (92 ms in `GifVideoLayer.init` plus 64 ms of
/// `drawImage` in one trace, 113 and 132 ms hangs). With this cache a tile whose picture was decoded before
/// (an earlier visit of the tab, or the same tile scrolled away and back) is filled synchronously from
/// memory; every other tile loads off the main thread.
public final class GifThumbnailCache {
    public enum LoadPlan: Equatable {
        /// Show the cached picture right away, on the main thread, without decoding.
        case applyCachedNow
        /// Read and draw the picture off the main thread; the tile shows its placeholder until then.
        case loadOffMain
        /// Read and draw on the main thread (the caller asked for it and does not restrict it to the cache).
        case loadOnMain
    }

    /// The decision for one tile. Pure, so it can be tested.
    public static func plan(isCached: Bool, synchronousLoadRequested: Bool, synchronousOnlyFromCache: Bool) -> LoadPlan {
        if !synchronousLoadRequested {
            return .loadOffMain
        }
        if !synchronousOnlyFromCache {
            return .loadOnMain
        }
        return isCached ? .applyCachedNow : .loadOffMain
    }

    public static let shared = GifThumbnailCache()

    private final class Box {
        let image: CGImage

        init(image: CGImage) {
            self.image = image
        }
    }

    private let cache = NSCache<NSString, Box>()

    public init(totalCostLimit: Int = 24 * 1024 * 1024) {
        self.cache.totalCostLimit = totalCostLimit
    }

    public static func key(namespace: Int32, id: Int64, width: Int, height: Int) -> String {
        return "\(namespace)_\(id)_\(width)x\(height)"
    }

    public func image(forKey key: String) -> CGImage? {
        return self.cache.object(forKey: key as NSString)?.image
    }

    public func store(_ image: CGImage, forKey key: String) {
        self.cache.setObject(Box(image: image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
    }

    public func removeAll() {
        self.cache.removeAllObjects()
    }
}

/// One loader per tile. Submit and publish on main so the cache and the layer always
/// accept the same generation, even when the worker finishes two decodes out of order.
final class GifThumbnailLoader {
    // Only the tile owns queued work. The worker consumes the input before handing
    // the result to main, so neither queue retains thumbnail data for a removed tile.
    private final class Request {
        var draw: (() -> CGImage?)?
        var image: CGImage?

        init(draw: @escaping () -> CGImage?) {
            self.draw = draw
        }
    }

    private var pending: [Int: Request] = [:]
    private var nextGeneration = 0
    private var appliedGeneration = 0

    func load(
        cache: GifThumbnailCache,
        key: String,
        on worker: (@escaping () -> Void) -> Void,
        deliverOn main: @escaping (@escaping () -> Void) -> Void,
        draw: @escaping () -> CGImage?,
        apply: @escaping (CGImage?) -> Void
    ) {
        self.nextGeneration += 1
        let generation = self.nextGeneration
        let request = Request(draw: draw)
        self.pending[generation] = request
        worker { [weak self, weak request] in
            guard let request, let draw = request.draw else {
                return
            }
            request.draw = nil
            request.image = autoreleasepool(invoking: draw)
            main { [weak self] in
                guard let self, let completed = self.pending.removeValue(forKey: generation), generation > self.appliedGeneration else {
                    return
                }
                let image = completed.image
                // An empty result can start video, but must not suppress a pending preview.
                if let image {
                    self.appliedGeneration = generation
                    cache.store(image, forKey: key)
                }
                apply(image)
            }
        }
    }
}
