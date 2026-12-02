import Foundation
import XCTest
import TelegramCore
import ChatInputDictationEngine
@testable import ChatInputDictation

/// Nanogram's notes kept on a message (derived data): the server's transcription asked for with the button (and the
/// device's text, for "Show On-Device Text"), and what the quality gate found.
final class NanogramTranscriptionNotesTests: XCTestCase {
    func testTheServerChoiceKeepsTheDeviceTextAndItsSigns() throws {
        let choice = TranscriptionServerChoice(deviceText: "Ні, ні, я буду пізніше.", signs: [.unsureLanguage, .repetitive])
        let entry = try XCTUnwrap(EngineCodableEntry(choice))
        let decoded = try XCTUnwrap(entry.get(TranscriptionServerChoice.self))
        XCTAssertEqual(decoded, choice)
        XCTAssertEqual(decoded.qualitySigns, [.unsureLanguage, .repetitive])
    }

    func testAServerChoiceWithoutSignsStoresNone() throws {
        let choice = TranscriptionServerChoice(deviceText: "Hello")
        XCTAssertNil(choice.signs)
        let decoded = try XCTUnwrap(try XCTUnwrap(EngineCodableEntry(choice)).get(TranscriptionServerChoice.self))
        XCTAssertEqual(decoded.qualitySigns, [])
    }

    func testTheQualityNoteKeepsItsSigns() throws {
        let note = TranscriptionQualityNote(signs: [.tooFewWords])
        let decoded = try XCTUnwrap(try XCTUnwrap(EngineCodableEntry(note)).get(TranscriptionQualityNote.self))
        XCTAssertEqual(decoded.qualitySigns, [.tooFewWords])
    }

    /// The server's text kept beside the device's ("Show Server Text" without a request).
    func testTheKeptServerTextSurvivesStorage() throws {
        let kept = TranscriptionServerText(text: "Я буду пізніше, почекай мене біля входу.")
        let decoded = try XCTUnwrap(try XCTUnwrap(EngineCodableEntry(kept)).get(TranscriptionServerText.self))
        XCTAssertEqual(decoded, kept)
    }
}
