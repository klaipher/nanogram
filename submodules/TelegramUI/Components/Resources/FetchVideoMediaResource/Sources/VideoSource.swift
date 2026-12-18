import AVFoundation

struct VideoSource {
    let asset: AVAsset
    let duration: Double

    static func load(_ asset: AVAsset) async throws -> VideoSource {
        try Task.checkCancellation()
        let duration = try await asset.load(.duration)
        try Task.checkCancellation()
        guard duration.isNumeric, duration > .zero else { throw CocoaError(.fileReadCorruptFile) }
        return VideoSource(asset: asset, duration: duration.seconds)
    }

    static func local(paths: [String]) async throws -> VideoSource {
        try Task.checkCancellation()
        guard let first = paths.first else { throw CocoaError(.fileNoSuchFile) }
        if paths.count == 1 {
            return try await self.load(AVURLAsset(url: URL(fileURLWithPath: first)))
        }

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
                // Keep later clips contiguous when an individual segment cannot be inserted.
                try Task.checkCancellation()
            }
        }
        return try await self.load(composition)
    }
}
