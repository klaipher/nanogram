import Foundation
import XCTest
import OpusBinding

/// `OggOpusPCMDecoder`: a voice message straight to mono floats at the rate speech recognition wants (16 kHz), checked
/// against opusfile (`OggOpusReader`, 48 kHz, what playback decodes) on files Telegram's own writer makes.
final class OggOpusPCMDecoderTests: XCTestCase {
    /// A voice message as `TGOggOpusWriter` writes one (48 kHz mono, 20 ms frames): `frames` of a tone whose loudness
    /// changes every 10 frames, so a misplaced sample shows.
    private static func voiceMessage(frames: Int) -> Data {
        let item = TGDataItem(data: Data())!
        let writer = TGOggOpusWriter()
        XCTAssertTrue(writer.begin(with: item))
        for index in 0 ..< frames {
            var samples = [Int16](repeating: 0, count: 960)
            let amplitude = 2000.0 + Double((index / 10) % 5) * 2500.0
            for i in 0 ..< 960 {
                let t = Double(index * 960 + i) / 48000.0
                samples[i] = Int16(sin(2.0 * Double.pi * 440.0 * t) * amplitude)
            }
            let count = samples.count * 2
            let written = samples.withUnsafeMutableBytes { buffer -> Bool in
                return writer.writeFrame(buffer.baseAddress!.assumingMemoryBound(to: UInt8.self), frameByteCount: UInt(count))
            }
            XCTAssertTrue(written)
        }
        XCTAssertTrue(writer.writeFrame(nil, frameByteCount: 0))
        return item.data()
    }

    /// opusfile's 16-bit samples of `data` (48 kHz).
    private static func opusfileSamples(_ data: Data) -> [Int16] {
        let path = NSTemporaryDirectory() + "opus_pcm_\(UUID().uuidString).ogg"
        try! data.write(to: URL(fileURLWithPath: path))
        defer {
            try? FileManager.default.removeItem(atPath: path)
        }
        guard let reader = OggOpusReader(path: path) else {
            return []
        }
        var result: [Int16] = []
        var buffer = [Int16](repeating: 0, count: 960 * 8)
        while true {
            let count = buffer.withUnsafeMutableBytes { reader.read($0.baseAddress!, bufSize: Int32(960 * 8)) }
            if count <= 0 {
                break
            }
            result.append(contentsOf: buffer[0 ..< Int(count)])
        }
        return result
    }

    private static func decode(_ data: Data, sampleRate: Int32) -> [Float]? {
        guard let decoder = OggOpusPCMDecoder(data: data, sampleRate: sampleRate) else {
            return nil
        }
        let count = decoder.sampleCount
        var written = -1
        let samples = [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            written = decoder.decode(into: buffer.baseAddress!, capacity: count)
            initialized = max(0, written)
        }
        XCTAssertEqual(written, count, "decode writes what sampleCount says")
        return written < 0 ? nil : samples
    }

    private static func decibels<C: Collection>(_ samples: C) -> Double where C.Element == Float {
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count))
        return 10.0 * log10(power + 1e-20)
    }

    /// At 48 kHz it is opusfile's audio: the same length (pre-skip and end trim) and the same samples, but for
    /// opusfile's noise-shaped dither when it makes them 16-bit (`op_read`; its float output, which `OggOpusReader`
    /// doesn't offer, is the same to the bit, checked on the host).
    func testAt48kHzItIsWhatOpusfileDecodes() {
        let data = OggOpusPCMDecoderTests.voiceMessage(frames: 150)
        let reference = OggOpusPCMDecoderTests.opusfileSamples(data)
        XCTAssertGreaterThan(reference.count, 140 * 960)
        guard let samples = OggOpusPCMDecoderTests.decode(data, sampleRate: 48000) else {
            XCTFail("not decoded")
            return
        }
        XCTAssertEqual(samples.count, reference.count)
        var largest: Double = 0.0
        var power: Double = 0.0
        for index in 0 ..< min(samples.count, reference.count) {
            let difference = Double(samples[index]) * 32768.0 - Double(reference[index])
            largest = max(largest, abs(difference))
            power += difference * difference
        }
        // In 16-bit steps: the dither's.
        XCTAssertLessThan(largest, 32.0)
        XCTAssertLessThan((power / Double(max(1, samples.count))).squareRoot(), 4.0)
    }

    /// At 16 kHz: a third of the 48 kHz length, the same loudness at the same times, straight from libopus.
    func testAt16kHzItIsAThirdOfTheLengthAtTheSameLoudness() {
        let data = OggOpusPCMDecoderTests.voiceMessage(frames: 150)
        let reference = OggOpusPCMDecoderTests.opusfileSamples(data).map { Float($0) / 32768.0 }
        guard let samples = OggOpusPCMDecoderTests.decode(data, sampleRate: 16000) else {
            XCTFail("not decoded")
            return
        }
        XCTAssertEqual(samples.count, reference.count / 3)
        // Each 100 ms (the tone's steps are 200 ms), past the codec's settling: within 0.5 dB.
        for block in 1 ..< samples.count / 1600 - 1 {
            let low = OggOpusPCMDecoderTests.decibels(samples[block * 1600 ..< (block + 1) * 1600])
            let high = OggOpusPCMDecoderTests.decibels(reference[block * 4800 ..< (block + 1) * 4800])
            XCTAssertEqual(low, high, accuracy: 0.5, "block \(block)")
        }
    }

    func testASmallerCapacityWritesOnlyThat() {
        let data = OggOpusPCMDecoderTests.voiceMessage(frames: 50)
        guard let decoder = OggOpusPCMDecoder(data: data, sampleRate: 16000) else {
            XCTFail("not read")
            return
        }
        XCTAssertGreaterThan(decoder.sampleCount, 1000)
        var buffer = [Float](repeating: 7.0, count: 1001)
        let written = buffer.withUnsafeMutableBufferPointer { decoder.decode(into: $0.baseAddress!, capacity: 1000) }
        XCTAssertEqual(written, 1000)
        XCTAssertEqual(buffer[1000], 7.0)
    }

    /// The first half of a message (a download cut short) decodes as far as it goes.
    func testAFileCutShortDecodesWhatItHas() {
        let data = OggOpusPCMDecoderTests.voiceMessage(frames: 150)
        let whole = OggOpusPCMDecoder(data: data, sampleRate: 16000)?.sampleCount ?? 0
        let half = data.subdata(in: 0 ..< data.count / 2)
        guard let samples = OggOpusPCMDecoderTests.decode(half, sampleRate: 16000) else {
            XCTFail("not decoded")
            return
        }
        XCTAssertGreaterThan(samples.count, whole / 4)
        XCTAssertLessThan(samples.count, whole)
    }

    /// Whatever isn't an Ogg Opus voice message goes to the caller's general decoder: nil here.
    func testWhatIsntAnOggOpusVoiceMessageIsRefused() {
        XCTAssertNil(OggOpusPCMDecoder(data: Data(), sampleRate: 16000))
        // An MP3's ID3 header, then noise (a bot's voice message in MP3).
        var mp3 = Data("ID3".utf8)
        var state: UInt32 = 7
        for _ in 0 ..< 4000 {
            state = state &* 1664525 &+ 1013904223
            mp3.append(UInt8(truncatingIfNeeded: state >> 24))
        }
        XCTAssertNil(OggOpusPCMDecoder(data: mp3, sampleRate: 16000))
        // The first page damaged (its checksum fails): no stream starts with its header.
        var damaged = OggOpusPCMDecoderTests.voiceMessage(frames: 20)
        damaged[30] ^= 0xff
        XCTAssertNil(OggOpusPCMDecoder(data: damaged, sampleRate: 16000))
        // Two voice messages one after the other in a file (a chained stream): another logical stream.
        let one = OggOpusPCMDecoderTests.voiceMessage(frames: 20)
        var two = OggOpusPCMDecoderTests.voiceMessage(frames: 20)
        // A second stream has its own serial number (bytes 14-17 of each page): the writer picks one at random, so
        // the second file's is changed, and each page's checksum (bytes 22-25, over the page with them zeroed) redone.
        var offset = 0
        while offset + 27 <= two.count {
            two[offset + 14] ^= 0x5a
            let segments = Int(two[offset + 26])
            var body = 0
            for i in 0 ..< segments {
                body += Int(two[offset + 27 + i])
            }
            let end = offset + 27 + segments + body
            two.replaceSubrange(offset + 22 ..< offset + 26, with: [0, 0, 0, 0])
            let crc = OggOpusPCMDecoderTests.oggChecksum(two[offset ..< end])
            two.replaceSubrange(offset + 22 ..< offset + 26, with: [UInt8(crc & 0xff), UInt8((crc >> 8) & 0xff), UInt8((crc >> 16) & 0xff), UInt8(crc >> 24)])
            offset = end
        }
        XCTAssertNotNil(OggOpusPCMDecoder(data: two, sampleRate: 16000), "the rewritten file reads on its own")
        XCTAssertNil(OggOpusPCMDecoder(data: one + two, sampleRate: 16000))
    }

    func testTheRateIsOneLibopusDecodesTo() {
        let data = OggOpusPCMDecoderTests.voiceMessage(frames: 10)
        XCTAssertNil(OggOpusPCMDecoder(data: data, sampleRate: 44100))
        for rate: Int32 in [8000, 12000, 16000, 24000, 48000] {
            XCTAssertNotNil(OggOpusPCMDecoder(data: data, sampleRate: rate), "\(rate)")
        }
    }

    /// Ogg's page checksum: CRC-32, polynomial 0x04c11db7, no reflection, initial 0 (RFC 3533).
    private static func oggChecksum(_ bytes: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in bytes {
            crc ^= UInt32(byte) << 24
            for _ in 0 ..< 8 {
                crc = (crc & 0x80000000) != 0 ? (crc << 1) ^ 0x04c11db7 : crc << 1
            }
        }
        return crc
    }
}
