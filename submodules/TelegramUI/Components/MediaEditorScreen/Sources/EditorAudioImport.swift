import Foundation
import AVFoundation
import SwiftSignalKit

/// A pending audio selection owns a unique copy until it wins on the editor queue.
final class EditorAudioImport {
    let url: URL
    let duration: Double
    let artist: String?
    let title: String?

    private init(url: URL, duration: Double, artist: String?, title: String?) {
        self.url = url
        self.duration = duration
        self.artist = artist
        self.title = title
    }

    deinit {
        try? FileManager.default.removeItem(at: self.url)
    }

    private static func displayText(_ text: String) -> String {
        let characters = CharacterSet(charactersIn: "àåèîóûþÿ")
        if text.lowercased().rangeOfCharacter(from: characters) != nil,
           let data = text.data(using: .windowsCP1252), let string = String(data: data, encoding: .windowsCP1251) {
            return string
        }
        return text
    }

    private static func inspect(_ url: URL) async throws -> EditorAudioImport {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let duration = try await track.load(.timeRange).duration.seconds
        guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        var artist: String?
        var title: String?
        for item in (try? await asset.load(.commonMetadata)) ?? [] {
            try Task.checkCancellation()
            if item.commonKey == .commonKeyArtist, let value = try? await item.load(.stringValue) {
                artist = displayText(value)
            } else if item.commonKey == .commonKeyTitle, let value = try? await item.load(.stringValue) {
                title = displayText(value)
            }
        }
        return EditorAudioImport(url: url, duration: duration, artist: artist, title: title)
    }

    static func prepare(source: URL, destination: URL, coordinate: Bool) -> Signal<EditorAudioImport?, NoError> {
        return Signal { subscriber in
            let work = MetaDisposable()
            let cancelled = Atomic<Bool>(value: false)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            Queue.concurrentDefaultQueue().async {
                guard !cancelled.with({ $0 }) else { return }
                let temporaryURL = destination.deletingLastPathComponent()
                    .appendingPathComponent(UUID().uuidString).appendingPathExtension(destination.pathExtension)
                do {
                    if coordinate {
                        let granted = source.startAccessingSecurityScopedResource()
                        defer { if granted { source.stopAccessingSecurityScopedResource() } }
                        var error: NSError?
                        var result: Result<Void, Error> = .failure(CocoaError(.fileReadUnknown))
                        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &error) { readable in
                            result = Result {
                                if cancelled.with({ $0 }) { throw CancellationError() }
                                try FileManager.default.copyItem(at: readable, to: temporaryURL)
                            }
                        }
                        if let error { throw error }
                        try result.get()
                    } else {
                        try FileManager.default.copyItem(at: source, to: temporaryURL)
                    }
                    if cancelled.with({ $0 }) { throw CancellationError() }
                    let task = Task.detached(priority: .userInitiated) {
                        let result = try? await inspect(temporaryURL)
                        if result == nil { try? FileManager.default.removeItem(at: temporaryURL) }
                        guard !Task.isCancelled, !cancelled.with({ $0 }) else { return }
                        subscriber.putNext(result)
                        subscriber.putCompletion()
                    }
                    work.set(ActionDisposable { task.cancel() })
                } catch {
                    try? FileManager.default.removeItem(at: temporaryURL)
                    if !cancelled.with({ $0 }) {
                        subscriber.putNext(nil)
                        subscriber.putCompletion()
                    }
                }
            }
            return ActionDisposable {
                let _ = cancelled.swap(true)
                coordinator.cancel()
                work.dispose()
            }
        }
    }
}
