import AVFoundation

/// A failed segment leaves no gap. The next one starts after the last successful insertion.
func recordedVideoComposition(paths: [String]) async throws -> AVComposition {
    let composition = AVMutableComposition()
    var cursor = CMTime.zero
    for path in paths {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        do {
            let duration = try await asset.load(.duration)
            try Task.checkCancellation()
            guard duration.isNumeric, duration > .zero else { continue }
            try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: asset, at: cursor)
            cursor = CMTimeAdd(cursor, duration)
        } catch {
            try Task.checkCancellation()
        }
    }
    try Task.checkCancellation()
    return composition
}
