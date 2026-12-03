import Foundation
import XCTest
import ChatInputDictationEngine

/// What the tests leave on disk. Each run used to unzip the models (~320 MB) into a new `dictation-models-<uuid>` folder
/// and ~90 `gunzip-<uuid>` folders (one with a 38 MB model copy) into the temporary directory and remove none of them,
/// which filled the disk (2026-12-03).
final class TestResourcesTests: XCTestCase {
    /// The models unzip into one folder that every run reuses, keyed by the gzip trailer (the CRC-32 and length of what
    /// the file unzips to), so a changed model gets an entry of its own.
    func testTheModelsAreUnzippedIntoOneCacheEveryRunReuses() throws {
        let url = TestResources.voiceActivityModelURL
        let source = TestResources.url("third-party/tinyasr/tinyasr/models/silero_vad.onnx.gz")
        let key = try XCTUnwrap(TestResources.gzipTrailerKey(source))
        XCTAssertEqual(key.count, 16)
        let expected = TestResources.modelCacheFolder.appendingPathComponent(key).appendingPathComponent("silero_vad.onnx")
        XCTAssertEqual(url.standardizedFileURL.path, expected.standardizedFileURL.path)
        XCTAssertEqual(TestResources.modelCacheFolder.deletingLastPathComponent().standardizedFileURL.path, FileManager.default.temporaryDirectory.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: url), try Gunzip.decompress(Data(contentsOf: source)))
        XCTAssertEqual(TestResources.voiceActivityModelURL, url)
    }

    /// The cache's sweep: an entry no run has used for a week goes, and so does an unzip a crash left over an hour ago;
    /// a fresh entry and an unzip in progress stay.
    func testTheSweepRemovesWhatNoRunUses() throws {
        let root = GzipTestHelper.temporaryFolder()
        let fileManager = FileManager.default
        let old = root.appendingPathComponent("0000000000000001")
        let fresh = root.appendingPathComponent("0000000000000002")
        try fileManager.createDirectory(at: old, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: fresh, withIntermediateDirectories: true)
        try Data("model".utf8).write(to: old.appendingPathComponent("en.tzf"))
        try Data("model".utf8).write(to: fresh.appendingPathComponent("en.tzf"))
        let crashed = fresh.appendingPathComponent("en.tzf.unzipping-1.partial")
        let running = fresh.appendingPathComponent("en.tzf.unzipping-2.partial")
        try Data("half".utf8).write(to: crashed)
        try Data("half".utf8).write(to: running)
        let now = Date()
        try fileManager.setAttributes([.modificationDate: now.addingTimeInterval(-8.0 * 24.0 * 3600.0)], ofItemAtPath: old.path)
        try fileManager.setAttributes([.modificationDate: now.addingTimeInterval(-2.0 * 3600.0)], ofItemAtPath: crashed.path)
        TestResources.sweep(root, now: now)
        XCTAssertFalse(fileManager.fileExists(atPath: old.path))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: fresh.path).sorted(), ["en.tzf", "en.tzf.unzipping-2.partial"])
    }

    /// A test's temporary folder is inside this run's folder, which goes when the test bundle finishes.
    func testATestsTemporaryFolderIsInsideTheRunsFolder() {
        let folder = GzipTestHelper.temporaryFolder()
        XCTAssertEqual(folder.deletingLastPathComponent().standardizedFileURL.path, TestRunFolder.shared.url.standardizedFileURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    /// The folders of runs that crashed (no bundle end removed them) go after a day; a recent one may be a run going on
    /// beside this one, and stays.
    func testRunFoldersACrashLeftGoAfterADay() throws {
        let root = GzipTestHelper.temporaryFolder()
        let fileManager = FileManager.default
        let crashed = root.appendingPathComponent("crashed")
        let running = root.appendingPathComponent("running")
        try fileManager.createDirectory(at: crashed, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: running, withIntermediateDirectories: true)
        let now = Date()
        try fileManager.setAttributes([.modificationDate: now.addingTimeInterval(-25.0 * 3600.0)], ofItemAtPath: crashed.path)
        TestRunFolder.removeStaleRuns(in: root, now: now)
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: root.path), ["running"])
    }
}
