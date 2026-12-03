import Foundation
import XCTest
import ChatInputDictationEngine

/// The dictation's language track (`LanguageTrack`): tinylid's pieces as evidence, a Viterbi path with a switch
/// penalty, the starting language's lead, the horizon (SO-87 ... SO-91).
final class LanguageTrackTests: XCTestCase {
    private typealias Piece = LanguageTrack.Piece

    /// A piece of `seconds` (3 s by default) starting `index` pieces of that length into the capture.
    private static func piece(_ index: Int, _ scores: [String: Double], seconds: Double = 3.0, otherStandsFor: String? = nil) -> Piece {
        let length = Int(seconds * 16000.0)
        return Piece(start: index * length, end: (index + 1) * length, seconds: seconds, scores: scores, otherStandsFor: otherStandsFor)
    }

    private static let english: [String: Double] = ["en": 0.9, "ru": 0.1]
    private static let russian: [String: Double] = ["ru": 0.9, "en": 0.1]

    /// Adds `pieces` in order, the text written in `textLanguage` everywhere.
    private static func track(start: String, _ pieces: [Piece], textLanguage: String? = nil) -> LanguageTrack {
        var track = LanguageTrack(start: start)
        for piece in pieces {
            track.add(piece, textLanguage: { _ in textLanguage ?? start })
        }
        return track
    }

    /// A piece's evidence is the log of its probability among the languages weighed; `other` and classes no route
    /// writes name none of them, so their share is spread evenly; nothing counts for less than the floor (0.02).
    func testAPiecesEvidenceIsItsProbabilityAmongTheLanguages() {
        let track = LanguageTrack(start: "en")
        let plain = LanguageTrackTests.piece(0, ["en": 0.9, "ru": 0.1])
        XCTAssertEqual(track.evidence(plain, for: "en", among: ["en", "ru"]), log(0.9), accuracy: 1e-9)
        XCTAssertEqual(track.evidence(plain, for: "ru", among: ["en", "ru"]), log(0.1), accuracy: 1e-9)
        let other = LanguageTrackTests.piece(0, ["other": 0.5, "de": 0.1, "en": 0.3, "ru": 0.1])
        XCTAssertEqual(track.evidence(other, for: "en", among: ["en", "ru"]), log(0.6), accuracy: 1e-9)
        XCTAssertEqual(track.evidence(other, for: "ru", among: ["en", "ru"]), log(0.4), accuracy: 1e-9)
        let sure = LanguageTrackTests.piece(0, ["en": 1.0])
        XCTAssertEqual(track.evidence(sure, for: "ru", among: ["en", "ru"]), log(0.02), accuracy: 1e-9)
    }

    /// `other` standing for the fallback (sure, before any real confirmation; the coordinator decides) gives it
    /// `other`'s probability, never `other`'s added to its own (the user's rule of 2026-11-18).
    func testOtherStandsForTheFallbackAtItsOwnProbability() {
        let track = LanguageTrack(start: "en")
        let piece = LanguageTrackTests.piece(0, ["other": 0.9, "ru": 0.05, "en": 0.05], otherStandsFor: "ru")
        // ru: max(0.05, 0.9); what is left (0.05) spread over the two.
        XCTAssertEqual(track.evidence(piece, for: "ru", among: ["en", "ru"]), log(0.925), accuracy: 1e-9)
        XCTAssertEqual(track.evidence(piece, for: "en", among: ["en", "ru"]), log(0.075), accuracy: 1e-9)
    }

    /// SO-89: tinylid confuses Russian and Ukrainian on short speech (FLEURS dev: 2 s of Russian heard as Ukrainian 15%
    /// of the time, 1 s 35%): a piece of `seconds` gives `0.2 / seconds` of its probability to its close language too,
    /// at most half. English, close to neither, keeps its own.
    func testCloseLanguagesShareAShortPiecesEvidence() {
        let track = LanguageTrack(start: "ru")
        let short = LanguageTrackTests.piece(0, ["uk": 0.96, "ru": 0.03, "en": 0.01], seconds: 1.0)
        XCTAssertEqual(track.evidence(short, for: "ru", among: ["en", "ru", "uk"]), log(0.8 * 0.03 + 0.2 * 0.96), accuracy: 1e-9)
        XCTAssertEqual(track.evidence(short, for: "uk", among: ["en", "ru", "uk"]), log(0.8 * 0.96 + 0.2 * 0.03), accuracy: 1e-9)
        XCTAssertEqual(track.evidence(short, for: "en", among: ["en", "ru", "uk"]), log(0.02), accuracy: 1e-9)
        let long = LanguageTrackTests.piece(0, ["uk": 0.96, "ru": 0.03, "en": 0.01], seconds: 4.0)
        XCTAssertEqual(track.evidence(long, for: "ru", among: ["en", "ru", "uk"]), log(0.95 * 0.03 + 0.05 * 0.96), accuracy: 1e-9)
        // Without Ukrainian among the languages there is nothing to share.
        XCTAssertEqual(track.evidence(short, for: "ru", among: ["en", "ru"]), log(0.03 + 0.96 / 2.0), accuracy: 1e-9)
    }

    /// The starting language (the keyboard's, or the remembered one) leads by 2 nats until the pieces outweigh it: a
    /// piece heard as Russian at 0.6 against 0.4 doesn't move an English start; one at 0.95 does, from the dictation's
    /// start (the whole capture is heard again: the start was a guess).
    func testTheStartLeadsUntilThePiecesOutweighIt() throws {
        let unsure = LanguageTrackTests.track(start: "en", [LanguageTrackTests.piece(0, ["ru": 0.6, "en": 0.4])])
        XCTAssertEqual(unsure.decide(languages: ["en", "ru"])?.language, "en")
        let sure = LanguageTrackTests.track(start: "en", [LanguageTrackTests.piece(0, ["ru": 0.6, "en": 0.4]), LanguageTrackTests.piece(1, ["ru": 0.95, "en": 0.05])])
        let decision = try XCTUnwrap(sure.decide(languages: ["en", "ru"]))
        XCTAssertEqual(decision.language, "ru")
        XCTAssertEqual(decision.from, 0)
    }

    /// SO-87 (no hysteresis before): one piece of another language doesn't switch a run however late it comes when its
    /// evidence (2.2 nats at 0.9 against 0.1) is under the switch penalty (2.5); one alone switches only above it (about
    /// 0.93 against the rest on a piece). Two do, and the run is placed where the first of them starts (the turn, to a
    /// piece).
    func testOnePieceDoesntSwitchTwoDo() throws {
        var pieces = (0 ..< 6).map { LanguageTrackTests.piece($0, LanguageTrackTests.english) }
        pieces.append(LanguageTrackTests.piece(6, LanguageTrackTests.russian))
        let one = LanguageTrackTests.track(start: "en", pieces)
        XCTAssertEqual(one.decide(languages: ["en", "ru"])?.language, "en")
        pieces.append(LanguageTrackTests.piece(7, LanguageTrackTests.russian))
        let two = LanguageTrackTests.track(start: "en", pieces)
        let decision = try XCTUnwrap(two.decide(languages: ["en", "ru"]))
        XCTAssertEqual(decision.language, "ru")
        XCTAssertEqual(decision.from, 6 * 48000)
    }

    /// A switch later evidence doesn't hold up drops out of the path (the undo, SO-84/SO-88): two pieces heard as
    /// Russian amid English (4.4 nats) cost two changes (5) once English comes back, so the path is English through
    /// them, from the dictation's start: the coordinator rewrites the Russian text from where it starts.
    func testAShortRunThatDoesntCoverTwoChangesIsUndone() throws {
        var pieces = (0 ..< 4).map { LanguageTrackTests.piece($0, LanguageTrackTests.english) }
        pieces += [LanguageTrackTests.piece(4, LanguageTrackTests.russian), LanguageTrackTests.piece(5, LanguageTrackTests.russian)]
        XCTAssertEqual(LanguageTrackTests.track(start: "en", pieces).decide(languages: ["en", "ru"])?.language, "ru")
        pieces += (6 ..< 9).map { LanguageTrackTests.piece($0, LanguageTrackTests.english) }
        let decision = try XCTUnwrap(LanguageTrackTests.track(start: "en", pieces).decide(languages: ["en", "ru"]))
        XCTAssertEqual(decision.language, "en")
        XCTAssertEqual(decision.from, 0)
    }

    /// SO-88: a real second language between two runs of the first stays, however far back, once its pieces cover the
    /// two changes it costs (four pieces: 8.8 nats): English comes back from its own first piece.
    func testARealSecondLanguageBetweenTwoRunsStays() throws {
        var pieces = (0 ..< 4).map { LanguageTrackTests.piece($0, LanguageTrackTests.english) }
        pieces += (4 ..< 8).map { LanguageTrackTests.piece($0, LanguageTrackTests.russian) }
        pieces += (8 ..< 10).map { LanguageTrackTests.piece($0, LanguageTrackTests.english) }
        let decision = try XCTUnwrap(LanguageTrackTests.track(start: "en", pieces).decide(languages: ["en", "ru"]))
        XCTAssertEqual(decision.language, "en")
        XCTAssertEqual(decision.from, 8 * 48000)
    }

    /// SO-86 and the horizon: pieces older than the latest 30 s of speech leave the path with the language their text was
    /// written in, so nothing older is ever rewritten. Twelve pieces of 3 s (36 s) heard as unsure English, written in
    /// English, then sure Russian: the run starts no earlier than the first piece still on the path.
    func testOnlyTheLatestThirtySecondsAreRevised() throws {
        let unsure: [String: Double] = ["en": 0.45, "ru": 0.4, "es": 0.15]
        var pieces = (0 ..< 12).map { LanguageTrackTests.piece($0, unsure) }
        pieces += (12 ..< 14).map { LanguageTrackTests.piece($0, ["ru": 0.99, "en": 0.01]) }
        let track = LanguageTrackTests.track(start: "en", pieces, textLanguage: "en")
        XCTAssertEqual(track.pieces.count, 10)
        XCTAssertEqual(track.before, "en")
        let decision = try XCTUnwrap(track.decide(languages: ["en", "ru"]))
        XCTAssertEqual(decision.language, "ru")
        XCTAssertGreaterThanOrEqual(decision.from, track.pieces[0].start)
        XCTAssertGreaterThan(decision.from, 0)
    }

    /// Confirmed (reported, remembered) once the latest language leads every other path by 4 nats: the start at 0.9
    /// against 0.1 is (2 + 2.2); another language needs a second piece (it starts 2 behind). A run that only `other`
    /// standing for its language backs isn't named.
    func testConfirmationTakesALeadOfFourNats() throws {
        let start = try XCTUnwrap(LanguageTrackTests.track(start: "en", [LanguageTrackTests.piece(0, LanguageTrackTests.english)]).decide(languages: ["en", "ru"]))
        XCTAssertTrue(start.isConfirmed)
        XCTAssertTrue(start.isNamed)
        let one = try XCTUnwrap(LanguageTrackTests.track(start: "en", [LanguageTrackTests.piece(0, ["ru": 0.98, "en": 0.02])]).decide(languages: ["en", "ru"]))
        XCTAssertEqual(one.language, "ru")
        XCTAssertFalse(one.isConfirmed)
        let two = try XCTUnwrap(LanguageTrackTests.track(start: "en", [LanguageTrackTests.piece(0, ["ru": 0.98, "en": 0.02]), LanguageTrackTests.piece(1, ["ru": 0.98, "en": 0.02])]).decide(languages: ["en", "ru"]))
        XCTAssertTrue(two.isConfirmed)
        let other = try XCTUnwrap(LanguageTrackTests.track(start: "en", [LanguageTrackTests.piece(0, ["other": 0.98, "en": 0.02], otherStandsFor: "ru"), LanguageTrackTests.piece(1, ["other": 0.98, "en": 0.02], otherStandsFor: "ru")]).decide(languages: ["en", "ru"]))
        XCTAssertEqual(other.language, "ru")
        XCTAssertFalse(other.isNamed)
    }

    /// A language is named only when some piece of its run has it as tinylid's top class (the review of 5b2a585cd: the
    /// sure verdicts before the track needed it on top, and the replay that tuned the track counts it so); however far
    /// the path leads, a run tinylid never put on top is confirmed for the route but not reported or remembered. Among
    /// five languages, pieces of an unsure `other` (0.5, standing for nothing) with English at 0.49 give English 1.75
    /// nats a piece (`other`'s share spread over the five): four lead a Russian start by 4.25; a piece with English on
    /// top names it.
    func testALanguageNeverOnTopIsNotNamed() throws {
        let languages = ["en", "es", "it", "pt", "ru"]
        let unsure: [String: Double] = ["other": 0.5, "en": 0.49, "es": 0.0025, "it": 0.0025, "pt": 0.0025, "ru": 0.0025]
        var pieces = (0 ..< 4).map { LanguageTrackTests.piece($0, unsure) }
        let unnamed = try XCTUnwrap(LanguageTrackTests.track(start: "ru", pieces).decide(languages: languages))
        XCTAssertEqual(unnamed.language, "en")
        XCTAssertEqual(unnamed.lead, 2.5 + log(0.59 / 0.1025), accuracy: 1e-9)
        XCTAssertTrue(unnamed.isConfirmed)
        XCTAssertFalse(unnamed.isNamed)
        pieces.append(LanguageTrackTests.piece(4, ["en": 0.6, "other": 0.39, "es": 0.0025, "it": 0.0025, "pt": 0.0025, "ru": 0.0025]))
        let named = try XCTUnwrap(LanguageTrackTests.track(start: "ru", pieces).decide(languages: languages))
        XCTAssertEqual(named.language, "en")
        XCTAssertTrue(named.isNamed)
    }

    /// The open piece heard so far (a verdict point) counts for that decision only: it isn't kept.
    func testAProvisionalPieceIsNotKept() throws {
        let track = LanguageTrack(start: "en")
        let decision = try XCTUnwrap(track.decide(languages: ["en", "ru"], provisional: LanguageTrackTests.piece(0, ["ru": 0.98, "en": 0.02], seconds: 2.0)))
        XCTAssertEqual(decision.language, "ru")
        XCTAssertTrue(track.pieces.isEmpty)
        XCTAssertNil(track.decide(languages: ["en", "ru"]))
    }

    /// Ties go to the language preferred (the route's), then by label; the languages weighed are the ones given, the
    /// start, the text's before the horizon, and any a piece gives 0.10 or more, that a route writes.
    func testTiesAndTheLanguagesWeighed() {
        let even = LanguageTrackTests.track(start: "xx", [LanguageTrackTests.piece(0, ["en": 0.5, "ru": 0.5])])
        XCTAssertEqual(even.decide(languages: ["en", "ru"], preferring: "ru")?.language, "ru")
        XCTAssertEqual(even.decide(languages: ["en", "ru"])?.language, "en")
        let mixed = LanguageTrackTests.track(start: "en", [LanguageTrackTests.piece(0, ["es": 0.5, "pt": 0.3, "de": 0.12, "it": 0.05, "other": 0.03])])
        XCTAssertEqual(mixed.languages(including: ["ru"], isRoutable: { $0 != "de" }), ["en", "es", "pt", "ru"])
    }
}
