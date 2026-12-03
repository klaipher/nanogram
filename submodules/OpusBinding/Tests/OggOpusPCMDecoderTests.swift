import Foundation
import XCTest
import OpusBinding

/// `OggOpusPCMDecoder`: a voice message straight to mono floats at the rate speech recognition wants (16 kHz), checked
/// against opusfile (`OggOpusReader`, 48 kHz, what playback decodes) on files Telegram's own writer makes.
final class OggOpusPCMDecoderTests: XCTestCase {
    /// A voice message as `TGOggOpusWriter` writes one (48 kHz mono, 20 ms frames): `frames` of a tone whose loudness
    /// changes every 10 frames, so a misplaced sample shows.
    private static func voiceMessage(frames: Int) throws -> Data {
        let item = try XCTUnwrap(TGDataItem(data: Data()))
        let writer = TGOggOpusWriter()
        XCTAssertTrue(writer.begin(with: item))
        for index in 0 ..< frames {
            var samples = [Int16](repeating: 0, count: 960)
            let amplitude = 2000.0 + Double((index / 10) % 5) * 2500.0
            for i in 0 ..< 960 {
                let t = Double(index * 960 + i) / 48000.0
                // At most 12000, truncated as before; clamped all the same, so the conversion cannot trap.
                let value = (sin(2.0 * Double.pi * 440.0 * t) * amplitude).rounded(.towardZero)
                samples[i] = Int16(exactly: min(32767.0, max(-32768.0, value))) ?? 0
            }
            let count = samples.count * 2
            let written = samples.withUnsafeMutableBytes { buffer -> Bool in
                guard let base = buffer.baseAddress else {
                    return false
                }
                return writer.writeFrame(base.assumingMemoryBound(to: UInt8.self), frameByteCount: UInt(clamping: count))
            }
            XCTAssertTrue(written)
        }
        XCTAssertTrue(writer.writeFrame(nil, frameByteCount: 0))
        return try XCTUnwrap(item.data())
    }

    /// opusfile's 16-bit samples of `data` (48 kHz).
    private static func opusfileSamples(_ data: Data) throws -> [Int16] {
        let path = NSTemporaryDirectory() + "opus_pcm_\(UUID().uuidString).ogg"
        try data.write(to: URL(fileURLWithPath: path))
        defer {
            try? FileManager.default.removeItem(atPath: path)
        }
        guard let reader = OggOpusReader(path: path) else {
            return []
        }
        var result: [Int16] = []
        var buffer = [Int16](repeating: 0, count: 960 * 8)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes -> Int32 in
                guard let base = bytes.baseAddress else {
                    return 0
                }
                return reader.read(base, bufSize: 960 * 8)
            }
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
            // No storage only for nothing to write (`count` 0).
            guard let base = buffer.baseAddress else {
                written = 0
                initialized = 0
                return
            }
            written = decoder.decode(into: base, capacity: count)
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
    func testAt48kHzItIsWhatOpusfileDecodes() throws {
        let data = try OggOpusPCMDecoderTests.voiceMessage(frames: 150)
        let reference = try OggOpusPCMDecoderTests.opusfileSamples(data)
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
    func testAt16kHzItIsAThirdOfTheLengthAtTheSameLoudness() throws {
        let data = try OggOpusPCMDecoderTests.voiceMessage(frames: 150)
        let reference = try OggOpusPCMDecoderTests.opusfileSamples(data).map { Float($0) / 32768.0 }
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

    func testASmallerCapacityWritesOnlyThat() throws {
        let data = try OggOpusPCMDecoderTests.voiceMessage(frames: 50)
        guard let decoder = OggOpusPCMDecoder(data: data, sampleRate: 16000) else {
            XCTFail("not read")
            return
        }
        XCTAssertGreaterThan(decoder.sampleCount, 1000)
        var buffer = [Float](repeating: 7.0, count: 1001)
        let written = buffer.withUnsafeMutableBufferPointer { pointer -> Int in
            guard let base = pointer.baseAddress else {
                return -1
            }
            return decoder.decode(into: base, capacity: 1000)
        }
        XCTAssertEqual(written, 1000)
        XCTAssertEqual(buffer[1000], 7.0)
    }

    /// The first half of a message (a download cut short) decodes as far as it goes.
    func testAFileCutShortDecodesWhatItHas() throws {
        let data = try OggOpusPCMDecoderTests.voiceMessage(frames: 150)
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
    func testWhatIsntAnOggOpusVoiceMessageIsRefused() throws {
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
        var damaged = try OggOpusPCMDecoderTests.voiceMessage(frames: 20)
        damaged[30] ^= 0xff
        XCTAssertNil(OggOpusPCMDecoder(data: damaged, sampleRate: 16000))
        // Two voice messages one after the other in a file (a chained stream): another logical stream.
        let one = try OggOpusPCMDecoderTests.voiceMessage(frames: 20)
        var two = try OggOpusPCMDecoderTests.voiceMessage(frames: 20)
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
            two.replaceSubrange(offset + 22 ..< offset + 26, with: (0 ..< 4).map { UInt8(truncatingIfNeeded: crc >> (8 * $0)) })
            offset = end
        }
        XCTAssertNotNil(OggOpusPCMDecoder(data: two, sampleRate: 16000), "the rewritten file reads on its own")
        XCTAssertNil(OggOpusPCMDecoder(data: one + two, sampleRate: 16000))
    }

    func testTheRateIsOneLibopusDecodesTo() throws {
        let data = try OggOpusPCMDecoderTests.voiceMessage(frames: 10)
        XCTAssertNil(OggOpusPCMDecoder(data: data, sampleRate: 44100))
        for rate: Int32 in [8000, 12000, 16000, 24000, 48000] {
            XCTAssertNotNil(OggOpusPCMDecoder(data: data, sampleRate: rate), "\(rate)")
        }
    }

    /// `data` with the granule position of its last page (bytes 6-13, little-endian) set to `granule` and that page's
    /// checksum redone: a crafted file.
    private static func withLastGranule(_ data: Data, _ granule: Int64) -> Data {
        var file = data
        var offset = 0
        var last: (start: Int, end: Int)?
        while offset + 27 <= file.count {
            let segments = Int(file[offset + 26])
            var body = 0
            for i in 0 ..< segments {
                body += Int(file[offset + 27 + i])
            }
            let end = offset + 27 + segments + body
            last = (offset, end)
            offset = end
        }
        guard let (start, end) = last else {
            XCTFail("no page")
            return data
        }
        let bits = UInt64(bitPattern: granule)
        for i in 0 ..< 8 {
            file[start + 6 + i] = UInt8(truncatingIfNeeded: bits >> (8 * i))
        }
        file.replaceSubrange(start + 22 ..< start + 26, with: [0, 0, 0, 0])
        let crc = OggOpusPCMDecoderTests.oggChecksum(file[start ..< end])
        let crcBytes = (0 ..< 4).map { UInt8(truncatingIfNeeded: crc >> (8 * $0)) }
        file.replaceSubrange(start + 22 ..< start + 26, with: crcBytes)
        return file
    }

    /// A crafted last granule position far past the audio, up to `Int64.max`, trims nothing: the count is what the
    /// packets decode to, as for any granule past the end. Converting it to the decoding rate (times 8000-48000) used to
    /// overflow signed 64-bit arithmetic (the review of the pipeline round): undefined behaviour, in practice a negative
    /// count and nothing decoded. The host build traps on signed overflow in the decoder.
    func testAGranuleFarPastTheEndTrimsNothing() throws {
        let data = try OggOpusPCMDecoderTests.voiceMessage(frames: 50)
        for rate: Int32 in [8000, 16000, 48000] {
            let real = OggOpusPCMDecoder(data: data, sampleRate: rate)?.sampleCount ?? -1
            // Past the end but far from overflowing: the untrimmed length.
            guard let untrimmed = OggOpusPCMDecoder(data: OggOpusPCMDecoderTests.withLastGranule(data, 1 << 40), sampleRate: rate)?.sampleCount else {
                XCTFail("\(rate): not read")
                continue
            }
            XCTAssertGreaterThanOrEqual(untrimmed, real, "\(rate)")
            XCTAssertLessThan(untrimmed - real, Int(rate) / 50, "\(rate): at most the last packet's padding")
            for granule: Int64 in [Int64.max, Int64.max - 1, Int64.max / 8000 + 1, Int64.max / 48000 + 1, 1 << 62, (1 << 62) + 312, 1 << 48] {
                let crafted = OggOpusPCMDecoderTests.withLastGranule(data, granule)
                guard let decoder = OggOpusPCMDecoder(data: crafted, sampleRate: rate) else {
                    XCTFail("\(rate), \(granule): not read")
                    continue
                }
                XCTAssertEqual(decoder.sampleCount, untrimmed, "\(rate), \(granule)")
                if rate == 16000, granule == Int64.max {
                    XCTAssertEqual(OggOpusPCMDecoderTests.decode(crafted, sampleRate: rate)?.count, untrimmed)
                }
            }
        }
    }

    /// The end trim at the edges: a last granule at the pre-skip or just past it keeps nothing or a sample's worth; one
    /// under the pre-skip (no audio by the granule) is not a trim.
    func testTheEndTrimAtThePreSkip() throws {
        let data = try OggOpusPCMDecoderTests.voiceMessage(frames: 20)
        let untrimmed = OggOpusPCMDecoder(data: OggOpusPCMDecoderTests.withLastGranule(data, 1 << 40), sampleRate: 16000)?.sampleCount ?? -1
        XCTAssertGreaterThan(untrimmed, 0)
        // The header's pre-skip (48 kHz samples): OpusHead is the first page's packet, the pre-skip its bytes 10-11.
        let head = 27 + Int(data[26])
        XCTAssertEqual(data.subdata(in: head ..< head + 8), Data("OpusHead".utf8))
        let preSkip = Int64(data[head + 10]) | (Int64(data[head + 11]) << 8)
        XCTAssertGreaterThan(preSkip, 0)
        XCTAssertEqual(OggOpusPCMDecoder(data: OggOpusPCMDecoderTests.withLastGranule(data, preSkip), sampleRate: 16000)?.sampleCount, 0)
        XCTAssertEqual(OggOpusPCMDecoder(data: OggOpusPCMDecoderTests.withLastGranule(data, preSkip + 3), sampleRate: 16000)?.sampleCount, 1)
        XCTAssertEqual(OggOpusPCMDecoder(data: OggOpusPCMDecoderTests.withLastGranule(data, preSkip - 1), sampleRate: 16000)?.sampleCount, untrimmed)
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
