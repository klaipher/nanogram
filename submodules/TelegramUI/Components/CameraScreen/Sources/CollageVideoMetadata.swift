import AVFoundation

struct CollageVideoMetadata {
    let previewSize: CGSize?
    let exportSize: CGSize?
    let duration: Double

    init(size: CGSize?, transform: CGAffineTransform, duration: Double) {
        self.duration = duration
        // Preview swaps axes only for a quarter turn. Export applies the full track transform.
        let portrait = transform.a == 0 && abs(transform.b) == 1 && abs(transform.c) == 1 && transform.d == 0
        self.previewSize = size.map { portrait ? CGSize(width: $0.height, height: $0.width) : $0 }
        self.exportSize = size.map { CGRect(origin: .zero, size: $0).applying(transform).size }
    }

    static func load(_ asset: AVAsset, recordedDuration: Double) async -> CollageVideoMetadata? {
        guard !Task.isCancelled else { return nil }
        var duration = recordedDuration
        if !(duration > 0) {
            duration = (try? await asset.load(.duration).seconds) ?? 0
        }
        guard !Task.isCancelled else { return nil }
        let track = try? await asset.loadTracks(withMediaType: .video).first
        guard !Task.isCancelled else { return nil }
        let properties = try? await track?.load(.naturalSize, .preferredTransform)
        guard !Task.isCancelled else { return nil }
        return CollageVideoMetadata(size: properties?.0, transform: properties?.1 ?? .identity, duration: duration.isFinite ? duration : 0)
    }
}
