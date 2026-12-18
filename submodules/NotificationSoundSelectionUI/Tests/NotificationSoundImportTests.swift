import Foundation
import XCTest
import SwiftSignalKit
@testable import NotificationSoundSelectionUI

final class NotificationSoundImportTests: XCTestCase {
    private func source(_ bytes: Data) throws -> URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let directory = try XCTUnwrap(folder).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.mp3")
        try bytes.write(to: url)
        return url
    }

    func testExactLimitAndGrowthBeyondDeclaredLength() throws {
        var calls: [Int] = []
        var chunks: [Data] = [Data([1]), Data([2, 3])]
        let actual = try NotificationSoundImport.boundedRead(limit: 3, cancelled: { false }, read: { count in
            calls.append(count)
            return chunks.isEmpty ? nil : chunks.removeFirst()
        })
        XCTAssertEqual(actual, Data([1, 2, 3]))
        XCTAssertEqual(calls, [3, 2, 1])
        XCTAssertThrowsError(try NotificationSoundImport.boundedRead(limit: 3, cancelled: { false }, read: { count in
            return Data(count: count)
        })) { error in
            XCTAssertEqual(error as? NotificationSoundImportError, .tooLarge)
        }
    }

    func testCancelledReadStopsBeforeNextChunk() {
        var reads = 0
        XCTAssertThrowsError(try NotificationSoundImport.boundedRead(limit: 102400, cancelled: { reads != 0 }, read: { count in
            reads += 1
            return Data(count: count)
        })) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(reads, 1)
    }

    func testBalancesOriginalScopeOnSuccessOversizeAndMissingFile() throws {
        let url = try self.source(Data([1, 2, 3]))
        var closed: [URL] = []
        func load(limit: Int) throws -> Data {
            return try NotificationSoundImport.read(url: url, limit: limit, coordinator: NSFileCoordinator(filePresenter: nil), cancelled: { false }, coordinateRead: { _, file, read in read(file) }, begin: { $0 == url }, end: { closed.append($0) })
        }
        XCTAssertEqual(try load(limit: 3), Data([1, 2, 3]))
        XCTAssertThrowsError(try load(limit: 2)) { error in
            XCTAssertEqual(error as? NotificationSoundImportError, .tooLarge)
        }
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try load(limit: 3))
        XCTAssertEqual(closed, [url, url, url])
    }

    func testProviderRewritesURLAndFailureStillEndsOnlyTheOriginalScope() throws {
        let original = try self.source(Data([9]))
        let replacement = try self.source(Data([1, 2]))
        var ended: [URL] = []
        for fails in [false, true] {
            let result = Result {
                try NotificationSoundImport.read(url: original, limit: 2, coordinator: NSFileCoordinator(filePresenter: nil), cancelled: { false }, coordinateRead: { _, url, read in
                    XCTAssertEqual(url, original)
                    if fails { throw CocoaError(.fileReadUnknown) }
                    read(replacement)
                }, begin: { $0 == original }, end: { ended.append($0) })
            }
            if fails {
                XCTAssertThrowsError(try result.get())
            } else {
                XCTAssertEqual(try result.get(), Data([1, 2]))
            }
        }
        XCTAssertEqual(ended, [original, original])
    }

    func testDeniedAccessDoesNotReleaseAnUnownedScope() throws {
        let url = try self.source(Data([1]))
        XCTAssertThrowsError(try NotificationSoundImport.read(url: url, limit: 1, coordinator: NSFileCoordinator(filePresenter: nil), cancelled: { false }, begin: { _ in false }, end: { _ in
            XCTFail("No scope acquired")
        }))
    }

    func testFiniteDurationLimit() throws {
        try NotificationSoundImport.validate(duration: 5, limit: 5)
        for duration in [Double.nan, .infinity, 0, -1] {
            XCTAssertThrowsError(try NotificationSoundImport.validate(duration: duration, limit: 5)) { error in
                XCTAssertEqual(error as? NotificationSoundImportError, .invalid)
            }
        }
        XCTAssertThrowsError(try NotificationSoundImport.validate(duration: 5.1, limit: 5)) { error in
            XCTAssertEqual(error as? NotificationSoundImportError, .tooLong)
        }
    }

    func testTemporaryCopyIsReleasedAfterSuccessErrorAndCancellation() async throws {
        let bytes = Data([1, 2, 3])
        for outcome in 0 ..< 3 {
            let path = Atomic<URL?>(value: nil)
            let task = Task.detached {
                try await NotificationSoundImport.inspect(bytes, limit: 5) { url in
                    let _ = path.swap(url)
                    XCTAssertEqual(try Data(contentsOf: url), bytes)
                    if outcome == 1 { throw NotificationSoundImportError.invalid }
                    if outcome == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    return 5.0
                }
            }
            do {
                try await task.value
                XCTAssertEqual(outcome, 0)
            } catch is CancellationError {
                XCTAssertEqual(outcome, 2)
            } catch {
                XCTAssertEqual(outcome, 1)
            }
            let url = try XCTUnwrap(path.with { $0 })
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
