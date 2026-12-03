import Foundation
import Accelerate
import OpusBinding
import ChatInputDictationEngine

/// A message's audio as the models hear it (`MessageAudioDecoder.sampleRate`, mono floats), and its level for the log.
/// Blocking: off the main queue.
enum VoiceMessageAudio {
    /// A voice message's Ogg Opus decoded by libopus straight at 16 kHz (`OggOpusPCMDecoder`), into the array the
    /// transcriber gets: no 48 kHz pass, no AAC encoder, no temporary file, no resampler. On the host M4 a 58 s message
    /// took 30 ms of CPU and 3.9 MB at its peak this way, against 206 ms and 20.5 MB through `convertOpusToAAC` and
    /// `MessageAudioDecoder`; 291 s: 151 ms and 19 MB against 994 ms and 80 MB. tinyasr wrote the same words from both
    /// on six of the engine's clips. Nil when the file isn't one Ogg Opus stream (a bot's MP3 or M4A voice message, a
    /// chained file) or a packet doesn't decode: the caller converts it the general way.
    static func decodeOggOpus(path: String) -> [Float]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), let decoder = OggOpusPCMDecoder(data: data, sampleRate: Int32(MessageAudioDecoder.sampleRate)) else {
            return nil
        }
        let count = decoder.sampleCount
        guard count > 0 else {
            return nil
        }
        var written = -1
        let samples = [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            guard let base = buffer.baseAddress else {
                initialized = 0
                return
            }
            written = decoder.decode(into: base, capacity: count)
            initialized = max(0, min(written, count))
        }
        guard written > 0 else {
            return nil
        }
        return samples
    }

    /// The mean power in dBFS (-160 for silence), which tells a silent message from a decoding problem in the log.
    /// vDSP's mean square: a 20-minute message's closure sum took 10.6 ms on the host M4, on the main queue; this
    /// 1.1 ms, on the decoding queue.
    static func level(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else {
            return -160.0
        }
        var meanSquare: Float = 0.0
        vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(samples.count))
        return meanSquare > 0.0 ? 10.0 * log10(meanSquare) : -160.0
    }
}
