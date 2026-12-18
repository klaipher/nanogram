import AVFoundation
import Foundation
import SwiftSignalKit

/// Keeps an extension-bearing copy alive for the editor and the subsequent upload.
public final class SuggestedAvatarClip: Sendable {
    public let url: URL
    public let duration: Double
    private let ownsCopy: Bool

    private init(url: URL, duration: Double, ownsCopy: Bool) {
        self.url = url
        self.duration = duration
        self.ownsCopy = ownsCopy
    }

    deinit {
        if self.ownsCopy {
            try? FileManager.default.removeItem(at: self.url)
        }
    }

    static func prepare(source: URL, directory: URL) async -> SuggestedAvatarClip? {
        guard !Task.isCancelled else { return nil }
        let ownsCopy = source.pathExtension.lowercased() != "mp4"
        let url: URL
        if ownsCopy {
            url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
            do {
                try FileManager.default.copyItem(at: source, to: url)
            } catch {
                return nil
            }
        } else {
            url = source
        }

        let asset = AVURLAsset(url: url)
        guard !Task.isCancelled, let (duration, tracks) = try? await asset.load(.duration, .tracks),
              !Task.isCancelled, duration.isNumeric, duration.seconds > 0,
              tracks.contains(where: { $0.mediaType == .video }) else {
            if ownsCopy {
                try? FileManager.default.removeItem(at: url)
            }
            return nil
        }
        return SuggestedAvatarClip(url: url, duration: duration.seconds, ownsCopy: ownsCopy)
    }

    public static func load(path: String) -> Signal<SuggestedAvatarClip?, NoError> {
        return Signal { subscriber in
            let pending = Atomic<Subscriber<SuggestedAvatarClip?, NoError>?>(value: subscriber)
            let task = Task.detached(priority: .userInitiated) {
                let clip = await self.prepare(source: URL(fileURLWithPath: path), directory: FileManager.default.temporaryDirectory)
                guard let target = pending.swap(nil) else { return }
                target.putNext(clip)
                target.putCompletion()
            }
            return ActionDisposable {
                let _ = pending.swap(nil)
                task.cancel()
            }
        }
    }
}
