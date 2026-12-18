import AVFoundation

final class GifFrameRenderer {
    private let enqueueFrame: (CMSampleBuffer) -> Bool
    private let flushFrames: () -> Void

    init(renderer: AVSampleBufferVideoRenderer, useReceiver: Bool = true) {
        if #available(iOS 27, macOS 27, *), useReceiver {
            let clock = AVSampleBufferRenderSynchronizer()
            let receiver = clock.sampleBufferReceiver(adding: renderer)
            clock.setRate(1, time: .zero)
            self.enqueueFrame = { sample in
                guard let copy = Self.immediateCopy(sample) else {
                    return false
                }
                // Only the new, ready copy is handed off. The decoder retains its own sample.
                let ready = CMReadySampleBuffer(unsafeBuffer: copy)
                switch receiver.enqueueImmediately(ready) {
                case .enqueued, .enqueuedWithDecodeFailures:
                    return true
                case .cancelledDueToFlushRequiredToResume, .cancelledDueToError:
                    receiver.flush()
                    if case .enqueued = receiver.enqueueImmediately(ready) {
                        return true
                    }
                    return false
                default:
                    return false
                }
            }
            self.flushFrames = {
                withExtendedLifetime(clock) { receiver.flush() }
            }
        } else {
            self.enqueueFrame = { sample in
                guard let copy = Self.immediateCopy(sample) else {
                    return false
                }
                if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
                    renderer.flush()
                }
                renderer.enqueue(copy)
                return true
            }
            self.flushFrames = { renderer.flush() }
        }
    }

    static func immediateCopy(_ sample: CMSampleBuffer) -> sending CMSampleBuffer? {
        guard sample.isValid, sample.dataReadiness == .ready, sample.numSamples == 1,
              sample.imageBuffer != nil || sample.dataBuffer != nil,
              let copy = try? CMSampleBuffer(copying: sample), !copy.sampleAttachments.isEmpty else {
            return nil
        }
        copy.sampleAttachments[0][.displayImmediately] = true as CFBoolean
        return copy
    }

    @discardableResult
    func enqueue(_ sample: CMSampleBuffer) -> Bool {
        return self.enqueueFrame(sample)
    }

    func flush() {
        self.flushFrames()
    }

    deinit {
        self.flush()
    }
}
