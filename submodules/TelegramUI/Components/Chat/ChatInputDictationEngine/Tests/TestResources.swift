import Foundation
import XCTest
import ChatInputDictationEngine

/// The test's data files: the models and the clips, from the test's runfiles.
enum TestResources {
    /// A workspace-relative path, in the runfiles: Bazel starts a test in `$TEST_SRCDIR/$TEST_WORKSPACE`.
    static func url(_ path: String) -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let root = environment["TEST_SRCDIR"], let workspace = environment["TEST_WORKSPACE"] {
            return URL(fileURLWithPath: root).appendingPathComponent(workspace).appendingPathComponent(path)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(path)
    }

    /// tinylid's model, gzipped in its submodule as the server serves it (since `dc720ee`), unzipped into the cache that
    /// runs share (`modelCacheFolder`).
    static var tinylidModelURL: URL {
        return TestResources.unzipped("tinylid.bin", from: "third-party/tinylid/tinylid/tinylid.bin.gz")
    }

    /// The server's packs (the same files as tinyasr's `models`) and the languages each record lists: a line's own
    /// languages only (English only `en-ru-uk`'s).
    static let packLanguages: [String: [String]] = [
        "en-ru-uk": ["en", "ru", "uk"],
        "en-es-it-pt": ["es", "it", "pt"],
        "uz": ["uz"],
        "en-fa": ["fa"],
        "en-km": ["km"]
    ]
    static let packNames = ["en-ru-uk", "en-es-it-pt", "uz", "en-fa", "en-km"]

    static func pack(_ name: String) -> TinyASRPack {
        return TinyASRPack(name: name, languages: TestResources.packLanguages[name] ?? [])
    }

    static var allPacks: [TinyASRPack] {
        return TestResources.packNames.map { TestResources.pack($0) }
    }

    /// The pack whose record lists `language`, as the catalog picks it.
    static func pack(for language: String) -> TinyASRPack? {
        return TestResources.allPacks.first(where: { $0.languages.contains(language) })
    }

    /// The models unzipped, in one folder of the temporary directory that every run reuses (each run used to unzip ~320 MB
    /// into a new `dictation-models-<uuid>` folder and remove none of it, which filled the disk on 2026-12-03). An entry
    /// is a folder named by the file's gzip trailer (`gzipTrailerKey`: the CRC-32 and length of what it unzips to), so a
    /// changed model gets an entry of its own and is never served stale. A file is unzipped under a name of its own and
    /// moved into place, so runs side by side never read each other's half-written files. The first unzip of a run
    /// sweeps the folder (`sweep`).
    static let modelCacheFolder = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-models")
    /// In an unzip's name until it is moved into place.
    static let unzippingMarker = ".unzipping-"

    /// What this process has unzipped (by workspace path), and whether it has swept the cache.
    private final class Unzipped: @unchecked Sendable {
        let lock = NSLock()
        var urls: [String: URL] = [:]
        var didSweep = false
    }
    private static let unzippedFiles = Unzipped()

    /// One of tinyasr's models ("en-ru-uk.tzf", "silero_vad.onnx"), gzipped in the submodule as the server serves it,
    /// unzipped with the app's own `Gunzip` into the cache that runs share.
    static func modelURL(_ fileName: String) -> URL {
        return TestResources.unzipped(fileName, from: "third-party/tinyasr/tinyasr/models/\(fileName).gz")
    }

    /// `path` (workspace-relative, gzipped) unzipped as `fileName` in its cache entry, once.
    private static func unzipped(_ fileName: String, from path: String) -> URL {
        let state = TestResources.unzippedFiles
        state.lock.lock()
        defer {
            state.lock.unlock()
        }
        if let url = state.urls[path] {
            return url
        }
        let fileManager = FileManager.default
        if !state.didSweep {
            state.didSweep = true
            TestResources.sweep(TestResources.modelCacheFolder, now: Date())
        }
        let source = TestResources.url(path)
        guard let key = TestResources.gzipTrailerKey(source) else {
            XCTFail("can't read the gzip trailer of \(source.path)")
            return source
        }
        let folder = TestResources.modelCacheFolder.appendingPathComponent(key)
        let destination = folder.appendingPathComponent(fileName)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: destination.path) {
                let unzipping = folder.appendingPathComponent(fileName + TestResources.unzippingMarker + UUID().uuidString)
                try Gunzip.decompress(source, to: unzipping)
                do {
                    try fileManager.moveItem(at: unzipping, to: destination)
                } catch {
                    // Another run moved its copy in first: the same bytes.
                    try? fileManager.removeItem(at: unzipping)
                    if !fileManager.fileExists(atPath: destination.path) {
                        throw error
                    }
                }
            }
            // Used now: the sweep keeps the entry for another week.
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        } catch {
            XCTFail("can't unzip \(source.path): \(error)")
        }
        state.urls[path] = destination
        return destination
    }

    /// The last 8 bytes of a gzip file in hex: the CRC-32 and the length (mod 2^32) of what it unzips to. Nil when it
    /// can't be read or is shorter than a gzip header and trailer.
    static func gzipTrailerKey(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer {
            try? handle.close()
        }
        do {
            let length = try handle.seekToEnd()
            guard length >= 18 else {
                return nil
            }
            try handle.seek(toOffset: length - 8)
            guard let trailer = try handle.read(upToCount: 8), trailer.count == 8 else {
                return nil
            }
            return trailer.map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }

    /// Removes from the model cache `folder` the entries no run has used for a week, and in the others the unzips a crash
    /// left (not touched for an hour; one in progress is written to all the time).
    static func sweep(_ folder: URL, now: Date) {
        let fileManager = FileManager.default
        func age(_ url: URL) -> TimeInterval {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return modified.map { now.timeIntervalSince($0) } ?? 0.0
        }
        let entries = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for entry in entries {
            if age(entry) > 7.0 * 24.0 * 3600.0 {
                try? fileManager.removeItem(at: entry)
                continue
            }
            let files = (try? fileManager.contentsOfDirectory(at: entry, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.lastPathComponent.contains(TestResources.unzippingMarker) && age(file) > 3600.0 {
                try? fileManager.removeItem(at: file)
            }
        }
    }

    static var voiceActivityModelURL: URL {
        return TestResources.modelURL("silero_vad.onnx")
    }

    /// A 16 kHz mono 16-bit WAV from `Tests/Clips`, as floats in -1...1.
    static func clip(_ name: String) -> [Float] {
        let url = TestResources.url("submodules/TelegramUI/Components/Chat/ChatInputDictationEngine/Tests/Clips/\(name)")
        guard let data = try? Data(contentsOf: url) else {
            XCTFail("no clip at \(url.path)")
            return []
        }
        return TestResources.samples(wav: data)
    }

    /// The `data` chunk of a 16 kHz mono PCM16 WAV.
    static func samples(wav data: Data) -> [Float] {
        let bytes = [UInt8](data)
        func u32(_ offset: Int) -> Int {
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
        }
        func u16(_ offset: Int) -> Int {
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }
        guard bytes.count > 12, String(bytes: bytes[0 ..< 4], encoding: .ascii) == "RIFF", String(bytes: bytes[8 ..< 12], encoding: .ascii) == "WAVE" else {
            XCTFail("not a WAV")
            return []
        }
        var offset = 12
        // PCM16 (format 1) or Float32 (format 3, as FLEURS ships), 16 kHz mono.
        var bitsPerSample = 0
        while offset + 8 <= bytes.count {
            let id = String(bytes: bytes[offset ..< offset + 4], encoding: .ascii) ?? ""
            let size = u32(offset + 4)
            let body = offset + 8
            if id == "fmt " {
                let format = u16(body)
                let isMono16k = u16(body + 2) == 1 && u32(body + 4) == 16000
                if isMono16k && format == 1 && u16(body + 14) == 16 {
                    bitsPerSample = 16
                } else if isMono16k && format == 3 && u16(body + 14) == 32 {
                    bitsPerSample = 32
                }
            } else if id == "data" {
                let length = min(size, bytes.count - body)
                if bitsPerSample == 16 {
                    let count = length / 2
                    var samples = [Float](repeating: 0.0, count: count)
                    for i in 0 ..< count {
                        let value = Int16(bitPattern: UInt16(bytes[body + 2 * i]) | UInt16(bytes[body + 2 * i + 1]) << 8)
                        samples[i] = Float(value) / 32768.0
                    }
                    return samples
                } else if bitsPerSample == 32 {
                    let count = length / 4
                    var samples = [Float](repeating: 0.0, count: count)
                    for i in 0 ..< count {
                        samples[i] = Float(bitPattern: UInt32(u32(body + 4 * i)))
                    }
                    return samples
                }
                XCTFail("not 16 kHz mono PCM16 or Float32")
                return []
            }
            offset = body + size + (size & 1)
        }
        XCTFail("no data chunk")
        return []
    }

    // MARK: - Generated audio

    /// Uniform white noise in -1...1, the same for the same seed.
    static func whiteNoise(count: Int, seed: UInt32 = 7) -> [Float] {
        var state = seed
        return (0 ..< count).map { _ in
            state = state &* 1664525 &+ 1013904223
            return Float(state >> 8) / 16777216.0 * 2.0 - 1.0
        }
    }

    /// Pink noise: Paul Kellet's refined filter over `whiteNoise`.
    static func pinkNoise(count: Int, seed: UInt32 = 11) -> [Float] {
        var b0: Float = 0.0, b1: Float = 0.0, b2: Float = 0.0, b3: Float = 0.0, b4: Float = 0.0, b5: Float = 0.0, b6: Float = 0.0
        return TestResources.whiteNoise(count: count, seed: seed).map { w in
            b0 = 0.99886 * b0 + w * 0.0555179
            b1 = 0.99332 * b1 + w * 0.0750759
            b2 = 0.96900 * b2 + w * 0.1538520
            b3 = 0.86650 * b3 + w * 0.3104856
            b4 = 0.55000 * b4 + w * 0.5329522
            b5 = -0.7616 * b5 - w * 0.0168980
            let value = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
            b6 = w * 0.115926
            return value
        }
    }

    /// Mains hum: 50 Hz and its harmonics 2-5, each at 1/k.
    static func hum(count: Int) -> [Float] {
        return (0 ..< count).map { index in
            let time = Float(index) / 16000.0
            var value: Float = 0.0
            for k in 1 ... 5 {
                value += sin(2.0 * Float.pi * 50.0 * Float(k) * time) / Float(k)
            }
            return value
        }
    }

    /// RMS level in dBFS.
    static func rmsDecibels(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else {
            return -160.0
        }
        let power = samples.reduce(Float(0.0)) { $0 + $1 * $1 } / Float(samples.count)
        return power > 0.0 ? 10.0 * log10(power) : -160.0
    }

    /// `samples` scaled to an RMS level of `decibels` dBFS.
    static func scaled(_ samples: [Float], toDecibels decibels: Float) -> [Float] {
        let gain = pow(10.0, (decibels - TestResources.rmsDecibels(samples)) / 20.0)
        return samples.map { $0 * gain }
    }
}

/// This run's folder for the tests' own files (`GzipTestHelper.temporaryFolder`), in the temporary directory, removed
/// when the test bundle finishes. A run that crashed leaves its folder, which a later run removes after a day.
final class TestRunFolder: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = TestRunFolder()
    static let parent = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-engine-tests")

    let url: URL

    private override init() {
        TestRunFolder.removeStaleRuns(in: TestRunFolder.parent, now: Date())
        self.url = TestRunFolder.parent.appendingPathComponent(UUID().uuidString)
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        try? FileManager.default.removeItem(at: self.url)
    }

    /// Removes the run folders in `parent` not touched for a day (a run adds folders to its own as it goes).
    static func removeStaleRuns(in parent: URL, now: Date) {
        let fileManager = FileManager.default
        let runs = (try? fileManager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for run in runs {
            let modified = (try? run.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) > 24.0 * 3600.0 {
                try? fileManager.removeItem(at: run)
            }
        }
    }
}
