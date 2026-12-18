public import AVFoundation
public import CoreMedia
public import CoreVideo
import CoreFoundation

public final class ImmediateVideoRenderer {
    private let enqueueFrame: (sending CMSampleBuffer) -> Bool
    private let flushFrames: () -> Void

    public convenience init(renderer: AVSampleBufferVideoRenderer) {
        self.init(renderer: renderer, useReceiver: true)
    }

    init(renderer: AVSampleBufferVideoRenderer, useReceiver: Bool) {
        if #available(iOS 27, macOS 27, *), useReceiver {
            let clock = AVSampleBufferRenderSynchronizer()
            let receiver = clock.sampleBufferReceiver(adding: renderer)
            clock.setRate(1, time: .zero)
            self.enqueueFrame = { (copy: sending CMSampleBuffer) in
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
            self.enqueueFrame = { (copy: sending CMSampleBuffer) in
                if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
                    renderer.flush()
                }
                renderer.enqueue(copy)
                return true
            }
            self.flushFrames = { renderer.flush() }
        }
    }

    static func immediateCopy(_ sample: sending CMSampleBuffer) -> sending CMSampleBuffer? {
        guard sample.isValid, sample.dataReadiness == .ready, sample.numSamples == 1,
              sample.imageBuffer != nil || sample.dataBuffer != nil,
              let copy = try? CMSampleBuffer(copying: sample), !copy.sampleAttachments.isEmpty else {
            return nil
        }
        copy.sampleAttachments[0][.displayImmediately] = true as CFBoolean
        return copy
    }

    @discardableResult
    public func enqueue(_ sample: sending CMSampleBuffer) -> Bool {
        guard let copy = Self.immediateCopy(sample) else { return false }
        return self.enqueueFrame(copy)
    }

    @discardableResult
    public func enqueue(_ pixelBuffer: sending CVPixelBuffer) -> Bool {
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: .zero, decodeTimeStamp: .zero)
        guard let format = try? CMVideoFormatDescription(imageBuffer: pixelBuffer),
              let sample = try? CMSampleBuffer(imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: timing),
              !sample.sampleAttachments.isEmpty else {
            return false
        }
        sample.sampleAttachments[0][.displayImmediately] = true as CFBoolean
        return self.enqueueFrame(sample)
    }

    public func flush() {
        self.flushFrames()
    }

    deinit {
        self.flush()
    }
}
