import Foundation
import AVFoundation
import SwiftSignalKit

enum NotificationSoundImportError: Error, Equatable {
    case tooLarge
    case tooLong
    case invalid
    case upload
}

enum NotificationSoundImport {
    // A provider can omit the size or change the file after the metadata check.
    // Read at most one extra byte to distinguish an exact fit from truncation.
    static func boundedRead(limit: Int, cancelled: () -> Bool, read: (Int) throws -> Data?) throws -> Data {
        guard limit > 0 else { throw NotificationSoundImportError.tooLarge }
        var data = Data()
        while true {
            if cancelled() { throw CancellationError() }
            let remaining = limit - data.count
            guard let chunk = try read(remaining == 0 ? 1 : min(remaining, 64 * 1024)), !chunk.isEmpty else {
                break
            }
            guard chunk.count <= remaining else { throw NotificationSoundImportError.tooLarge }
            data.append(chunk)
        }
        guard !data.isEmpty else { throw NotificationSoundImportError.invalid }
        return data
    }

    static func coordinate(_ coordinator: NSFileCoordinator, url: URL, read: (URL) -> Void) throws {
        var error: NSError?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error, byAccessor: read)
        if let error { throw error }
    }

    static func read(url: URL, limit: Int, coordinator: NSFileCoordinator, cancelled: @escaping () -> Bool,
                     coordinateRead: (NSFileCoordinator, URL, (URL) -> Void) throws -> Void = coordinate,
                     begin: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
                     end: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }) throws -> Data {
        if cancelled() { throw CancellationError() }
        guard begin(url) else { throw NotificationSoundImportError.invalid }
        defer { end(url) }
        // A large cloud file may advertise its size without downloading its contents.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
            throw NotificationSoundImportError.tooLarge
        }
        if cancelled() { throw CancellationError() }
        var result: Result<Data, Error> = .failure(NotificationSoundImportError.invalid)
        try coordinateRead(coordinator, url) { readable in
            result = Result {
                if cancelled() { throw CancellationError() }
                let values = try readable.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if let size = values.fileSize, size > limit { throw NotificationSoundImportError.tooLarge }
                guard values.isRegularFile != false else { throw NotificationSoundImportError.invalid }
                let input = try FileHandle(forReadingFrom: readable)
                defer { try? input.close() }
                return try boundedRead(limit: limit, cancelled: cancelled, read: { try input.read(upToCount: $0) })
            }
        }
        return try result.get()
    }

    static func validate(duration: Double, limit: Int) throws {
        guard duration.isFinite, duration > 0 else { throw NotificationSoundImportError.invalid }
        guard duration <= Double(limit) else { throw NotificationSoundImportError.tooLong }
    }

    // Only the bounded snapshot is needed while AVFoundation inspects the audio track.
    static func inspect(_ data: Data, limit: Int, duration: (URL) async throws -> Double) async throws {
        try Task.checkCancellation()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp3")
        try data.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        try Task.checkCancellation()
        let seconds = try await duration(url)
        try Task.checkCancellation()
        try validate(duration: seconds, limit: limit)
    }

    static func prepare(url: URL, maxSize: Int, maxDuration: Int) -> Signal<Data, NotificationSoundImportError> {
        return Signal { subscriber in
            let cancelled = Atomic<Bool>(value: false)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            let validation = MetaDisposable()
            // Synchronous file coordination can wait for an iCloud presenter.
            Queue.concurrentDefaultQueue().async {
                do {
                    let data = try read(url: url, limit: maxSize, coordinator: coordinator, cancelled: { cancelled.with { $0 } })
                    guard !cancelled.with({ $0 }) else { return }
                    let task = Task.detached(priority: .userInitiated) {
                        do {
                            try await inspect(data, limit: maxDuration) { temporaryURL in
                                let asset = AVURLAsset(url: temporaryURL)
                                return try await withTaskCancellationHandler(operation: {
                                    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                                        throw NotificationSoundImportError.invalid
                                    }
                                    return try await track.load(.timeRange).duration.seconds
                                }, onCancel: {
                                    asset.cancelLoading()
                                })
                            }
                            guard !Task.isCancelled, !cancelled.with({ $0 }) else { return }
                            subscriber.putNext(data)
                            subscriber.putCompletion()
                        } catch {
                            if !cancelled.with({ $0 }) {
                                subscriber.putError(error as? NotificationSoundImportError ?? .invalid)
                            }
                        }
                    }
                    validation.set(ActionDisposable { task.cancel() })
                } catch {
                    if !cancelled.with({ $0 }) {
                        subscriber.putError(error as? NotificationSoundImportError ?? .invalid)
                    }
                }
            }
            return ActionDisposable {
                let _ = cancelled.swap(true)
                coordinator.cancel()
                validation.dispose()
            }
        }
    }
}
