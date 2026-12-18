import Foundation

/// The placeholder alone owns this one-shot transfer. Dropping it cancels either queued
/// step without retaining the thumbnail or the rendered bitmap until the queues drain.
final class EmojiPlaceholderRender<Bitmap> {
    private var draw: (() -> Bitmap?)?
    private var result: Bitmap?

    init(
        on worker: (@escaping () -> Void) -> Void,
        deliverOn main: @escaping (@escaping () -> Void) -> Void,
        draw: @escaping () -> Bitmap?,
        apply: @escaping (Bitmap) -> Void
    ) {
        self.draw = draw
        worker { [weak self] in
            guard let draw = self?.draw else {
                return
            }
            self?.draw = nil
            guard let bitmap = autoreleasepool(invoking: draw), self != nil else {
                return
            }
            // Only the worker writes the result before enqueueing its single reader.
            // Cancellation drops the owning reference without touching this storage.
            self?.result = bitmap
            main { [weak self] in
                guard let bitmap = self?.result else {
                    return
                }
                self?.result = nil
                apply(bitmap)
            }
        }
    }
}
