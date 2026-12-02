import Foundation

/// Runs image recognitions (Vision text and barcode requests) one at a time on a queue of their own (Nanogram).
///
/// The gallery asks for every photo it shows, and a recognition used to run synchronously on a global queue, where it
/// could not be cancelled: swiping through a gallery left one blocked thread per photo, each holding a photo-sized
/// image. The owner's MetricKit report had 40 such threads when the app was killed for not exiting (0x8BADF00D,
/// TestFlight 202611262118: the main thread waited for async display that found no thread to run on), and a text
/// recognition was what allocated when the app was killed for memory (TestFlight 202611121002).
///
/// Here a recognition starts only when the one before it ended, and one cancelled before it starts never runs (its
/// image is not even made); one cancelled while it runs is told so through `isCancelled`.
final class ImageRecognitionQueue {
    static let shared = ImageRecognitionQueue(queue: DispatchQueue(label: "org.telegram.ImageContentAnalysis.recognition", qos: .utility))

    private let queue: DispatchQueue

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// Runs `work` on the queue after the work enqueued before it, unless the returned cancel was called first.
    /// `work` gets `isCancelled`, which may be read from any thread.
    func enqueue(_ work: @escaping (_ isCancelled: @escaping () -> Bool) -> Void) -> () -> Void {
        let lock = NSLock()
        var cancelled = false
        let isCancelled: () -> Bool = {
            lock.lock()
            defer {
                lock.unlock()
            }
            return cancelled
        }
        self.queue.async {
            if isCancelled() {
                return
            }
            work(isCancelled)
        }
        return {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }
}
