import AnimationCache
import SwiftSignalKit

public func fetchAnimationCacheResource<Source, Failure>(
    paths: Signal<String?, NoError>,
    fetch: Signal<Source, Failure>,
    writer: AnimationCacheItemWriter,
    convert: @escaping (String) -> Void
) -> Disposable {
    // The resource path and the network request are independent. A completed
    // download can still be waiting for its local path notification.
    let resolved = Atomic<Bool>(value: false)
    let dataDisposable = paths.start(next: { path in
        guard let path, !resolved.swap(true) else {
            return
        }
        if writer.isCancelled {
            writer.queue.async {
                writer.finish()
            }
            return
        }
        convert(path)
    })
    let fetchDisposable = fetch.start(error: { _ in
        guard !resolved.swap(true) else {
            return
        }
        dataDisposable.dispose()
        writer.queue.async {
            writer.finish()
        }
    })
    return ActionDisposable {
        let _ = resolved.swap(true)
        dataDisposable.dispose()
        fetchDisposable.dispose()
    }
}
