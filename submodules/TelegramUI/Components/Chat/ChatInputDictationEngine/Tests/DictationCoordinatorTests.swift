import Foundation
import XCTest
import ChatInputDictationEngine

/// Scores scripted by call index and the window's speech seconds; records every call.
private final class FakeIdentifier: DictationLanguageIdentifying {
    private let lock = NSLock()
    private let scores: (Int, Double, Set<Int>) -> [String: Double]
    private var _windows: [Double] = []
    private var _levels: [Set<Int>] = []
    private var _holds: ((Int, Double) -> Bool)?
    private var held: [() -> Void] = []

    init(_ scores: @escaping (_ call: Int, _ seconds: Double) -> [String: Double]) {
        self.scores = { call, seconds, _ in scores(call, seconds) }
    }

    /// Answers by what the window holds: its tones' levels (`FakeIdentifier.levels`).
    init(byLevels scores: @escaping (_ levels: Set<Int>) -> [String: Double]) {
        self.scores = { _, _, levels in scores(levels) }
    }

    /// Answers by the call's index, the window's speech seconds and its tones' levels.
    init(byWindow scores: @escaping (_ call: Int, _ seconds: Double, _ levels: Set<Int>) -> [String: Double]) {
        self.scores = scores
    }

    var windows: [Double] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self._windows
    }

    /// Each window's tones (`FakeIdentifier.levels`), in the order heard.
    var levels: [Set<Int>] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self._levels
    }

    /// While set, the answer to a call it returns true for (by the call's index and the window's speech seconds) waits
    /// for `release()`.
    var holds: ((_ call: Int, _ seconds: Double) -> Bool)? {
        get {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self._holds
        }
        set {
            self.lock.lock()
            self._holds = newValue
            self.lock.unlock()
        }
    }

    /// The answers waiting for `release()`.
    var heldCount: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.held.count
    }

    /// Gives the held answers.
    func release() {
        self.lock.lock()
        let held = self.held
        self.held = []
        self.lock.unlock()
        for answer in held {
            DispatchQueue.global().async {
                answer()
            }
        }
    }

    /// The tones in `samples`, as their amplitudes in hundredths: the peak of each burst of sound (bursts are apart by
    /// at least 10 ms of near silence) that lasts 10 ms or more, so a burst cut short at the window's edge doesn't count.
    static func levels(_ samples: [Float]) -> Set<Int> {
        var levels = Set<Int>()
        var peak: Float = 0.0
        var loud = 0
        var quiet = 0
        for sample in samples {
            let magnitude = abs(sample)
            if magnitude < 0.001 {
                quiet += 1
                if quiet >= 160 {
                    if loud >= 160 {
                        levels.insert(Int((peak * 100.0).rounded()))
                    }
                    peak = 0.0
                    loud = 0
                }
                continue
            }
            quiet = 0
            loud += 1
            peak = max(peak, magnitude)
        }
        if loud >= 160 {
            levels.insert(Int((peak * 100.0).rounded()))
        }
        return levels
    }

    func identify(_ samples: [Float], exact: Bool, completion: @escaping ([String: Double]?) -> Void) {
        let seconds = Double(samples.count) / 16000.0
        let levels = FakeIdentifier.levels(samples)
        self.lock.lock()
        let call = self._windows.count
        self._windows.append(seconds)
        self._levels.append(levels)
        let holds = self._holds
        self.lock.unlock()
        let result = self.scores(call, seconds, levels)
        if let holds, holds(call, seconds) {
            self.lock.lock()
            self.held.append {
                completion(result)
            }
            self.lock.unlock()
            return
        }
        DispatchQueue.global().async {
            completion(result)
        }
    }
}

/// "`first` `second`", the first word over the first half of `seconds`, the second over the rest.
private func fakeTranscript(_ first: String, _ second: String, seconds: Double) -> DictationTranscript {
    return DictationTranscript(finalized: "\(first) \(second)", volatile: "", segments: [
        DictationTranscript.Segment(range: NSRange(location: 0, length: (first as NSString).length), start: 0.0, end: seconds * 0.5),
        DictationTranscript.Segment(range: NSRange(location: (first as NSString).length + 1, length: (second as NSString).length), start: seconds * 0.5, end: seconds)
    ])
}

/// Records what it is given; the test makes it answer. Called on the coordinator's queue.
private final class FakeRecognizer: DictationRecognizing {
    let route: SpeechRoute
    let callbacks: DictationRecognizerCallbacks
    var appends: [Int] = []
    var finishCalls = 0
    var cancelCalls = 0
    var completesOnFinish = true
    var answersFinish = true
    /// The first word of what it writes ("apple" for a stand-in).
    var word = "live"

    init(route: SpeechRoute, callbacks: DictationRecognizerCallbacks) {
        self.route = route
        self.callbacks = callbacks
    }

    var language: String {
        return self.route.firstLanguage
    }

    var totalAppended: Int {
        return self.appends.reduce(0, +)
    }

    func append(_ samples: [Float]) {
        self.appends.append(samples.count)
    }

    func finish() {
        self.finishCalls += 1
        if self.completesOnFinish {
            self.callbacks.queue.async {
                // Two words, timed over everything it was given (from its first sample).
                self.callbacks.update(fakeTranscript(self.word, self.route.firstLanguage, seconds: Double(self.totalAppended) / 16000.0))
                self.callbacks.completed()
            }
        }
    }

    func cancel() {
        self.cancelCalls += 1
    }
}

final class DictationCoordinatorTests: XCTestCase {
    private let queue = DispatchQueue(label: "DictationCoordinatorTests")
    private let enru = TinyASRPack(name: "en-ru-uk", languages: ["en", "ru", "uk"])
    private let esitpt = TinyASRPack(name: "en-es-it-pt", languages: ["es", "it", "pt"])

    private var made: [FakeRecognizer] = []
    private var makeRoutes: [SpeechRoute] = []
    /// Identifier calls when each make was asked.
    private var callsAtMake: [Int] = []
    private var makeEvents: [String] = []
    private var holdMakes = false
    /// Routes (by their first language) whose make fails.
    private var failingRoutes: Set<String> = []
    /// The stop's file pass answers only when the test releases it (`heldFilePasses`); its cancels are counted.
    private var holdFilePasses = false
    private var heldFilePasses: [() -> Void] = []
    private var fileCancels = 0
    private var heldMakes: [() -> Void] = []
    private var answersFinish = true
    private var completesOnFinish = true
    private var fileRoutes: [(SpeechRoute, Int)] = []
    /// The stop's file pass writes nothing (its pack isn't on the device: the app's pass gives nil then).
    private var fileWritesNothing = false
    private var routes: [SpeechRoute] = []
    private var confirmed: [String] = []
    private var finished: [String] = []
    private var finishedTranscripts: [DictationTranscript] = []
    private var failures: [DictationFailure] = []
    private var logs: [String] = []
    private var identifier: FakeIdentifier?
    /// Packs (by name) that download: their maker says so and holds the make (`heldMakes`) until the test releases it.
    private var downloading: Set<String> = []
    /// Stand-ins asked for (by language), those made, and the coordinator's `standInChanged`.
    private var standInLanguages: [String] = []
    private var standIns: [FakeRecognizer] = []
    private var standInEvents: [DictationCoordinator.StandInState] = []
    /// How often the coordinator read the languages ruled out for a stand-in (`Configuration.standInsRuledOut`).
    private var ruledOutReads = 0
    /// The stand-in maker refuses (no permission, no on-device model).
    private var refusesStandIn = false
    private var holdStandIns = false
    private var heldStandIns: [() -> Void] = []
    private var standInsComplete = true
    private var transcripts: [String] = []
    /// The same, whole (with the words' times).
    private var published: [DictationTranscript] = []
    /// The texts published as one replacement (`replacesText`: the stand-in's giving way to the pack's).
    private var replacements: [String] = []

    private func makeCoordinator(candidates: [String], identifier: FakeIdentifier?, system: Set<String> = ["de", "ar"], otherFallback: String? = nil, noAnswerTimeout: Double = 0.2, standIn: Bool = false, standInsRuledOut: Set<String> = [], standInMakeTimeout: Double = 3.0, downloaded: Set<TinyASRPack> = [], remembered: String? = nil) -> DictationCoordinator {
        self.identifier = identifier
        let routing = SpeechRouting(packs: [self.enru, self.esitpt], downloaded: downloaded, candidates: candidates, systemLanguages: system, siblingRule: true)
        var configuration = DictationCoordinator.Configuration(candidates: candidates, routing: routing, otherFallback: otherFallback)
        configuration.remembered = remembered
        configuration.noAnswerTimeout = noAnswerTimeout
        configuration.standInMakeTimeout = standInMakeTimeout
        configuration.standInsRuledOut = { [unowned self] in
            self.ruledOutReads += 1
            return standInsRuledOut
        }
        let makeStandIn: DictationStandInMaker? = standIn ? { [unowned self] language, callbacks, completion in
            self.standInLanguages.append(language)
            let refuses = self.refusesStandIn
            let make = { [unowned self] in
                if refuses {
                    completion(nil)
                    return
                }
                // Apple's: given up on after the no-answer timeout.
                let recognizer = FakeRecognizer(route: .system(language), callbacks: callbacks)
                recognizer.word = "apple"
                recognizer.answersFinish = false
                recognizer.completesOnFinish = self.standInsComplete
                self.standIns.append(recognizer)
                completion(recognizer)
            }
            if self.holdStandIns {
                self.heldStandIns.append(make)
            } else {
                self.queue.async(execute: make)
            }
        } : nil
        let coordinator = DictationCoordinator(configuration: configuration, identifier: identifier, makeRecognizer: { [unowned self] route, callbacks, downloading, completion in
            self.makeRoutes.append(route)
            self.callsAtMake.append(self.identifier?.windows.count ?? 0)
            let name = route.languages.joined(separator: ",")
            self.makeEvents.append("make \(name)")
            let failing = self.failingRoutes.contains(route.firstLanguage)
            let isHeld = self.holdMakes
            var isDownloading = false
            if case let .pack(pack, _) = route {
                isDownloading = self.downloading.contains(pack.name)
            }
            let make = { [unowned self] in
                if failing {
                    completion(.failure(.unavailable))
                    return
                }
                let recognizer = FakeRecognizer(route: route, callbacks: callbacks)
                recognizer.answersFinish = self.answersFinish
                recognizer.completesOnFinish = self.completesOnFinish
                self.made.append(recognizer)
                completion(.success(recognizer))
            }
            if isDownloading {
                downloading()
            }
            if isHeld || isDownloading {
                self.heldMakes.append(make)
            } else {
                self.queue.async(execute: make)
            }
            return { [unowned self] in
                self.makeEvents.append("cancel \(name)")
            }
        }, transcribeFile: { [unowned self] route, samples, completion in
            self.fileRoutes.append((route, samples.count))
            let writesNothing = self.fileWritesNothing
            let pass = {
                completion(writesNothing ? nil : fakeTranscript("file", route.firstLanguage, seconds: Double(samples.count) / 16000.0))
            }
            if self.holdFilePasses {
                self.heldFilePasses.append(pass)
            } else {
                DispatchQueue.global().async(execute: pass)
            }
            return { [unowned self] in
                self.fileCancels += 1
            }
        }, makeStandIn: makeStandIn, queue: self.queue)
        coordinator.standInChanged = { [unowned self] value in
            self.standInEvents.append(value)
        }
        coordinator.transcriptUpdated = { [unowned self] transcript, replacesText in
            self.transcripts.append(transcript.text)
            self.published.append(transcript)
            if replacesText {
                self.replacements.append(transcript.text)
            }
        }
        coordinator.routeChanged = { [unowned self] route in
            self.routes.append(route)
        }
        coordinator.languageConfirmed = { [unowned self] language in
            self.confirmed.append(language)
        }
        coordinator.finished = { [unowned self] transcript in
            self.finished.append(transcript.text)
            self.finishedTranscripts.append(transcript)
        }
        coordinator.failed = { [unowned self] failure in
            self.failures.append(failure)
        }
        coordinator.log = { [unowned self] line in
            self.logs.append(line)
        }
        return coordinator
    }

    /// Speech as the trim sees it: 270 ms of a -17 dBFS sine, 90 ms of silence (merged by the margins). `amplitude`
    /// tells one stretch from another (`FakeIdentifier.levels`).
    private static func speech(_ seconds: Double, amplitude: Double = 0.2) -> [Float] {
        let count = Int(seconds * 16000.0)
        return (0 ..< count).map { index in
            index % 5760 < 4320 ? Float(amplitude * sin(Double(index) * 2.0 * Double.pi * 440.0 / 16000.0)) : 0.0
        }
    }

    /// A steady sine with no gaps (a hum at a low `amplitude`).
    private static func tone(_ seconds: Double, amplitude: Double) -> [Float] {
        let count = Int(seconds * 16000.0)
        return (0 ..< count).map { index in
            Float(amplitude * sin(Double(index) * 2.0 * Double.pi * 440.0 / 16000.0))
        }
    }

    private static func silence(_ seconds: Double) -> [Float] {
        return [Float](repeating: 0.0, count: Int(seconds * 16000.0))
    }

    /// Feeds `samples` in 100 ms chunks, letting each verdict in flight answer.
    private func feed(_ coordinator: DictationCoordinator, _ samples: [Float]) {
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 1600, samples.count)
            let chunk = Array(samples[offset ..< end])
            self.queue.sync {
                coordinator.append(chunk)
            }
            self.settle(coordinator)
            offset = end
        }
    }

    /// As `feed`, but without waiting for a verdict in flight after each chunk.
    private func appendWithoutSettling(_ coordinator: DictationCoordinator, _ samples: [Float]) {
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 1600, samples.count)
            let chunk = Array(samples[offset ..< end])
            self.queue.sync {
                coordinator.append(chunk)
            }
            offset = end
        }
    }

    private func settle(_ coordinator: DictationCoordinator) {
        let deadline = CFAbsoluteTimeGetCurrent() + 5.0
        while self.queue.sync(execute: { coordinator.isIdentifying }) && CFAbsoluteTimeGetCurrent() < deadline {
            usleep(1000)
        }
        self.queue.sync {
        }
    }

    private func waitUntil(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = CFAbsoluteTimeGetCurrent() + 5.0
        while !self.queue.sync(execute: condition) && CFAbsoluteTimeGetCurrent() < deadline {
            usleep(1000)
        }
        XCTAssertTrue(self.queue.sync(execute: condition), "condition not met in 5 s", file: file, line: line)
    }

    private func assertWindows(_ actual: [Double], _ expected: [Double], file: StaticString = #filePath, line: UInt = #line) {
        guard actual.count == expected.count, zip(actual, expected).allSatisfy({ abs($0 - $1) <= 0.35 }) else {
            XCTFail("windows \(actual), expected \(expected)", file: file, line: line)
            return
        }
    }

    private static let unsure: [String: Double] = ["en": 0.4, "ru": 0.35, "es": 0.25]

    func testRecognizerStartsBeforeAnyVerdict() {
        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(0.1))
        self.waitUntil { !self.made.isEmpty }
        // The first candidate alone (one language per route since 2026-11-24).
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"])])
        XCTAssertEqual(identifier.windows, [])
        XCTAssertEqual(self.queue.sync { coordinator.route }, .pack(self.enru, languages: ["en"]))
    }

    // MARK: - The remembered start (the user, 2026-11-25)

    /// "Let's use that as the first language until tinylid is sure, if the keyboard is not up": a dictation started in
    /// the remembered language stays in it on unsure verdicts, the stop's included (it ran `routeAmong`, and a pass in
    /// English rewrote Russian speech as English).
    func testARememberedStartStaysUntilTinylidIsSure() {
        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, remembered: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["ru"])])
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertTrue(self.fileRoutes.isEmpty, "\(self.fileRoutes.map(\.0))")
        XCTAssertEqual(self.routes, [])
    }

    /// A sure verdict moves it as any other start.
    func testARememberedStartSwitchesOnASureVerdict() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, remembered: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["ru"]), .pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.confirmed, ["es"])
    }

    /// tinylid's `other` names no language: on a remembered start it stands for the remembered language, not the
    /// keyboard's (`otherFallback`), so the dictation stays in it.
    func testOtherKeepsARememberedStart() {
        let identifier = FakeIdentifier { _, _ in ["other": 0.9, "en": 0.05, "ru": 0.05] }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "en", remembered: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.routes, [])
    }

    func testVerdictsAtThePointsAndAfterPauses() {
        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0) + DictationCoordinatorTests.silence(1.5) + DictationCoordinatorTests.speech(9.0))
        // 1, 2, the pause after 3 s of speech (its margin included), 5, 10.
        self.assertWindows(identifier.windows, [1.0, 2.0, 3.2, 5.0, 10.0])
        XCTAssertEqual(self.makeRoutes.count, 1)
    }

    /// The owner, 2026-12-03: past 30 s of speech a pause verdict hears the LATEST `languageWindow` (30 s) of it, not the
    /// first, so a language the person turns to after 30 s is found. Seven times 5 s of English (level 20) with a pause,
    /// then 5 s of Russian (level 30) and a pause: that pause's verdict hears 30 s ending with the Russian and the
    /// dictation switches. On the first 30 s (upstream, and the full-window rule before) the Russian was never heard.
    func testAPauseVerdictPastTheWindowHearsTheLatestSpeech() {
        let identifier = FakeIdentifier(byLevels: { levels in
            levels.contains(30) ? ["ru": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        var audio: [Float] = []
        for _ in 0 ..< 7 {
            audio += DictationCoordinatorTests.speech(5.0) + DictationCoordinatorTests.silence(1.5)
        }
        audio += DictationCoordinatorTests.speech(5.0, amplitude: 0.3) + DictationCoordinatorTests.silence(1.5)
        self.feed(coordinator, audio)
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.confirmed, ["ru"])
        XCTAssertEqual(identifier.windows.last ?? 0.0, 30.0, accuracy: 0.01)
        XCTAssertEqual(identifier.levels.last, [20, 30])
        // No window before it held any Russian.
        XCTAssertEqual(identifier.levels.dropLast().filter { $0.contains(30) }, [])
    }

    /// Past 30 s every pause that follows new speech hears the latest 30 s, each what the last one didn't (with
    /// Accelerate tinylid costs ~9 ms per 5 s of speech, ~100 ms for 30 s, on the host M4). Eight times 5 s of speech,
    /// each at its own level (11 ... 18), and a pause: the pauses after 32, 38 and 43 s of speech hear 30 s that end with
    /// the newest speech and have let go of the oldest.
    func testEachPausePastTheWindowHearsTheLatestThirtySeconds() {
        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        var audio: [Float] = []
        for index in 0 ..< 8 {
            audio += DictationCoordinatorTests.speech(5.0, amplitude: 0.11 + 0.01 * Double(index)) + DictationCoordinatorTests.silence(1.5)
        }
        self.feed(coordinator, audio)
        let whole = zip(identifier.windows, identifier.levels).filter { $0.0 >= 29.99 }.map { $0.1 }
        XCTAssertEqual(whole, [Set(11 ... 16), Set(12 ... 17), Set(13 ... 18)], "\(identifier.windows) \(identifier.levels)")
        XCTAssertEqual(self.makeRoutes.count, 1)
    }

    /// No verdict hears what the last one heard (the owner, 2026-12-03: no repeated work when nothing new was heard).
    /// The trim's threshold follows the quietest tenth of the recording, so a long pause can make earlier quiet sound
    /// count as speech: the speech seconds grow in a pause with nothing new at its end. A hum (-40 dBFS) for 4 s, under
    /// the threshold while it is the quietest tenth, then 31 s of speech and a pause: the verdict in the pause hears the
    /// latest 30 s; as the pause goes on, its digital silence becomes the quietest tenth, the hum counts, the speech
    /// grows by about 4 s, and the latest 30 s are still the same audio: no second verdict on them.
    func testNoVerdictHearsWhatTheLastOneHeard() {
        let speechEnd = Int(35.0 * 16000.0)
        let audio = DictationCoordinatorTests.tone(4.0, amplitude: 0.0141) + DictationCoordinatorTests.tone(31.0, amplitude: 0.2) + DictationCoordinatorTests.silence(6.0)
        // The premise, on the trim itself: the hum is cut 1.5 s into the pause and counts by its end.
        var trim = SpeechTrim()
        trim.append(Array(audio[0 ..< speechEnd + 24000]))
        let atPause = trim.speechSeconds
        let endAtPause = trim.keptRanges().last?.upperBound
        XCTAssertGreaterThanOrEqual(trim.silenceAfterSpeechSeconds ?? 0.0, 1.0)
        trim.append(Array(audio[(speechEnd + 24000)...]))
        XCTAssertGreaterThan(trim.speechSeconds - atPause, 3.5)
        // Nothing new at the end: the same last frame of speech.
        XCTAssertEqual(trim.keptRanges().last?.upperBound, endAtPause)

        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, audio)
        // 1, 2, 5 and 10 s, then the pause's 30 s, once.
        self.assertWindows(identifier.windows, [1.0, 2.0, 5.0, 10.0, 30.0])
    }

    /// The stop's verdict (no language confirmed) hears the latest 30 s as well: 34 s of English with no pause, 4 s of
    /// Russian, and the stop at once; the Russian decides the stop's file pass. Past the window with nothing confirmed
    /// the pass rewrites the whole recording, so it takes the switch bar (SO-86): Russian at 0.85.
    func testTheStopsVerdictHearsTheLatestSpeech() {
        let identifier = FakeIdentifier(byLevels: { levels in
            levels.contains(30) ? ["ru": 0.85, "en": 0.15] : DictationCoordinatorTests.unsure
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(34.0) + DictationCoordinatorTests.speech(4.0, amplitude: 0.3))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.last ?? 0.0, 30.0, accuracy: 0.01)
        XCTAssertEqual(identifier.levels.last, [20, 30])
        XCTAssertEqual(self.fileRoutes.map(\.0), [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.finished, ["file ru"])
    }

    // MARK: - A switch past the window

    /// Seven times 5 s of English (level 20), each followed by a 1.5 s pause: 45.5 s.
    private static func lateEnglish() -> [Float] {
        var audio: [Float] = []
        for _ in 0 ..< 7 {
            audio += DictationCoordinatorTests.speech(5.0) + DictationCoordinatorTests.silence(1.5)
        }
        return audio
    }

    /// 5 s of another language (level 30) and a 1.5 s pause, after `lateEnglish`.
    private static func lateTurn() -> [Float] {
        return DictationCoordinatorTests.speech(5.0, amplitude: 0.3) + DictationCoordinatorTests.silence(1.5)
    }

    /// What a recognizer wrote of `lateEnglish`: e0 ... e6, one word over each 5 s of it.
    private static let lateEnglishWords: DictationTranscript = {
        var text = ""
        var segments: [DictationTranscript.Segment] = []
        for index in 0 ..< 7 {
            if !text.isEmpty {
                text += " "
            }
            segments.append(DictationTranscript.Segment(range: NSRange(location: (text as NSString).length, length: 2), start: 6.5 * Double(index), end: 6.5 * Double(index) + 5.0))
            text += "e\(index)"
        }
        return DictationTranscript(finalized: text, volatile: "", segments: segments)
    }()

    /// e0 and e1 of `lateEnglishWords`: what a switch on the latest 30 s after `lateEnglish` and `lateTurn` keeps.
    private static let lateKeptWords = DictationTranscript(finalized: "e0 e1", volatile: "", segments: Array(DictationCoordinatorTests.lateEnglishWords.segments.prefix(2)))

    /// Where the route that follows hears from: halfway from e1's end (11.5 s) to e2's start (13 s).
    private static let lateCut = Int(12.25 * 16000.0)

    /// What the Russian route of a switch cut at `lateCut` wrote: r2 ... r6 over e2 ... e6 and r7 over the turn, its
    /// times counted from the cut.
    private static let lateRussianWords: DictationTranscript = {
        var text = ""
        var segments: [DictationTranscript.Segment] = []
        for index in 2 ..< 8 {
            if !text.isEmpty {
                text += " "
            }
            let start = 6.5 * Double(index) - 12.25
            segments.append(DictationTranscript.Segment(range: NSRange(location: (text as NSString).length, length: 2), start: start, end: start + 5.0))
            text += "r\(index)"
        }
        return DictationTranscript(finalized: text, volatile: "", segments: segments)
    }()

    /// 5 s of English again (level 40) and a 1.5 s pause, after `lateTurn`.
    private static func lateReturn() -> [Float] {
        return DictationCoordinatorTests.speech(5.0, amplitude: 0.4) + DictationCoordinatorTests.silence(1.5)
    }

    private static let sureEnglish: [String: Double] = ["en": 0.9, "ru": 0.1]
    private static let sureRussian: [String: Double] = ["ru": 0.9, "en": 0.1]

    /// The late-switch tests' tinylid. The first two calls (the points at 1 and 2 s of speech): sure of English, which
    /// is confirmed. A window of 30 s (a verdict past the window): English when it holds level 40 (`lateReturn`), else
    /// `turn` when it holds level 30 (`lateTurn`), else English. Anything else (a pause's window under 30 s, and the
    /// pieces a late switch hears alone): `piece` by the levels it holds, unsure unless given.
    private static func lateIdentifier(turn: [String: Double] = DictationCoordinatorTests.sureRussian, piece: @escaping (Set<Int>) -> [String: Double] = { _ in DictationCoordinatorTests.unsure }) -> FakeIdentifier {
        return FakeIdentifier(byWindow: { call, seconds, levels in
            if call < 2 {
                return DictationCoordinatorTests.sureEnglish
            }
            if seconds >= 29.99 {
                if levels.contains(40) {
                    return DictationCoordinatorTests.sureEnglish
                }
                return levels.contains(30) ? turn : DictationCoordinatorTests.sureEnglish
            }
            return piece(levels)
        })
    }

    /// The premise of the late-switch tests: the verdict in the pause after `lateTurn` (1 s into it) hears 30 s that
    /// start inside e2, after `lateCut`.
    private func assertTheLateWindowStartsInsideE2(file: StaticString = #filePath, line: UInt = #line) {
        var trim = SpeechTrim()
        trim.append(DictationCoordinatorTests.lateEnglish() + Array(DictationCoordinatorTests.lateTurn().prefix(Int(6.0 * 16000.0))))
        let start = trim.latestKeptRanges(limitSamples: Int(30.0 * 16000.0)).first?.lowerBound ?? 0
        XCTAssertGreaterThan(start, DictationCoordinatorTests.lateCut, file: file, line: line)
        XCTAssertLessThan(start, Int(18.0 * 16000.0), file: file, line: line)
    }

    /// The review of 33bd33e30 (finding 1): a switch decided past the window (its verdict heard only the latest 30 s of
    /// the speech) after a confirmed language keeps the text of the speech before that window, which earlier verdicts
    /// judged: the new route hears the capture from between the last word kept and the next, and its text follows the
    /// kept one, in the capture's times. Before, it heard the whole capture and its text replaced everything: three
    /// minutes of Russian came back as an English rendering of Russian speech. English confirmed at 1 s, seven times
    /// 5 s of English written e0 ... e6, then 5 s of Russian: the switch keeps e0 e1 (the window starts inside e2).
    /// tinylid is sure of no piece of the window heard alone (`testALateSwitchFindsTheTurnInsideItsWindow`), so the cut
    /// is the window's start.
    func testALateSwitchKeepsTheTextBeforeItsWindow() {
        self.assertTheLateWindowStartsInsideE2()
        let identifier = DictationCoordinatorTests.lateIdentifier()
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        self.feed(coordinator, english)
        XCTAssertEqual(self.confirmed, ["en"])
        XCTAssertEqual(self.made.count, 1)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.confirmed, ["en", "ru"])
        let russianRecognizer = self.made[1]
        XCTAssertTrue(russianRecognizer.appends.allSatisfy { $0 <= 5120 }, "\(russianRecognizer.appends)")
        XCTAssertEqual(self.queue.sync { russianRecognizer.totalAppended }, english.count + turn.count - DictationCoordinatorTests.lateCut)
        // Until it writes, the English text stays; its first text follows the words kept, in the capture's times.
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "e0 e1 e2 e3 e4 e5 e6")
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.word("привет", 1.0, 1.5))
        }
        var expected = DictationCoordinatorTests.lateKeptWords
        expected.finalized += " привет"
        expected.segments.append(DictationTranscript.Segment(range: NSRange(location: 6, length: 6), start: 13.25, end: 13.75))
        XCTAssertEqual(self.queue.sync { self.published.last }, expected)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 live ru"])
        // The fake's two words over all it heard (39.75 s from the cut at 12.25 s).
        XCTAssertEqual(self.finishedTranscripts.first?.segments.map(\.start), [0.0, 6.5, 12.25, 32.125])
        XCTAssertEqual(self.finishedTranscripts.first?.segments.map(\.end), [5.0, 11.5, 32.125, 52.0])
        XCTAssertTrue(self.logs.contains(where: { $0.contains("the text before 12.25 s kept") }), "\(self.logs)")
    }

    /// A late switch with no language confirmed before it: no verdict judged the earlier speech sure (the starting route
    /// was a guess), so the new route hears the whole capture and its text replaces the guess, as inside the window.
    /// Russian at 0.9, over the switch bar such a switch needs (`testALateSwitchWithNothingConfirmedNeedsTheSwitchBar`).
    func testALateSwitchWithNothingConfirmedReplaysTheWholeCapture() {
        let identifier = FakeIdentifier(byLevels: { levels in
            levels.contains(30) ? ["ru": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        self.feed(coordinator, english)
        XCTAssertEqual(self.confirmed, [])
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"])])
        let russianRecognizer = self.made[1]
        XCTAssertEqual(self.queue.sync { russianRecognizer.totalAppended }, english.count + turn.count)
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.word("привет", 1.0, 1.5))
        }
        XCTAssertEqual(self.queue.sync { self.published.last }, DictationCoordinatorTests.word("привет", 1.0, 1.5))
    }

    /// SO-86 (recommended by the review, pending the owner): a late switch with nothing confirmed takes `SpeechVerdict.switchBar` (0.80) too,
    /// as one leaving a confirmed language does. It replays and rewrites the whole recording on a verdict that heard
    /// only the latest 30 s, so that window's own bar (0.50) is not enough. Russian at 0.79 on the latest 30 s with
    /// nothing confirmed before (over 0.50, under 0.80): no switch, no confirmation, the English text as it was.
    func testALateSwitchWithNothingConfirmedNeedsTheSwitchBar() {
        let identifier = FakeIdentifier(byLevels: { levels in
            levels.contains(30) ? ["ru": 0.79, "en": 0.21] : DictationCoordinatorTests.unsure
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.lateEnglish())
        XCTAssertEqual(self.confirmed, [])
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, DictationCoordinatorTests.lateTurn())
        XCTAssertEqual(identifier.levels.last, [20, 30])
        XCTAssertEqual(self.routes, [])
        XCTAssertEqual(self.queue.sync { self.made.count }, 1)
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.queue.sync { self.published.last }, DictationCoordinatorTests.lateEnglishWords)
        XCTAssertFalse(self.queue.sync { self.logs.contains(where: { $0.hasPrefix("switch ") }) }, "\(self.logs)")
        XCTAssertTrue(self.queue.sync { self.logs.contains(where: { $0.contains("under the switch bar") }) }, "\(self.logs)")
    }

    /// SO-86 at the stop: the stop's verdict hears the same latest 30 s, and its pass would rewrite the whole recording
    /// (nothing confirmed, so nothing kept). Russian at 0.79 there (over the stop's bar, 0.60, under the switch bar) runs
    /// no pass, and neither `routeAmong` nor `other`'s fallback stands in for it: the English text is the result.
    func testAStopAfterALateVerdictUnderTheSwitchBarRewritesNothing() {
        let identifier = FakeIdentifier(byLevels: { levels in
            levels.contains(30) ? ["ru": 0.79, "en": 0.21] : DictationCoordinatorTests.unsure
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.lateEnglish())
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, DictationCoordinatorTests.lateTurn())
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        // The stop's verdict ran, on the latest 30 s (its log line below).
        XCTAssertEqual(identifier.levels.last, [20, 30])
        XCTAssertTrue(self.fileRoutes.isEmpty, "\(self.fileRoutes.map(\.0))")
        XCTAssertEqual(self.routes, [])
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.finished, ["live en"])
        XCTAssertTrue(self.queue.sync { self.logs.contains(where: { $0.contains("the stop rewrites nothing") }) }, "\(self.logs)")
    }

    /// A late switch takes the evidence any switch takes: leaving a confirmed language needs `SpeechVerdict.switchBar`
    /// (0.80) over the window, as inside it. Russian at 0.79 on the latest 30 s after English was confirmed (over the
    /// 30 s bar of 0.50, under the switch bar): no switch, nothing kept or replayed, the English text as it was.
    func testALateVerdictUnderTheSwitchBarChangesNothing() {
        let identifier = FakeIdentifier(byLevels: { levels in
            levels.contains(30) ? ["ru": 0.79, "en": 0.21] : ["en": 0.9, "ru": 0.1]
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.lateEnglish())
        XCTAssertEqual(self.confirmed, ["en"])
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, DictationCoordinatorTests.lateTurn())
        XCTAssertEqual(identifier.levels.last, [20, 30])
        XCTAssertEqual(self.routes, [])
        XCTAssertEqual(self.queue.sync { self.made.count }, 1)
        XCTAssertEqual(self.confirmed, ["en"])
        XCTAssertEqual(self.queue.sync { self.published.last }, DictationCoordinatorTests.lateEnglishWords)
        XCTAssertFalse(self.queue.sync { self.logs.contains(where: { $0.hasPrefix("switch ") }) }, "\(self.logs)")
    }

    /// A switch whose verdict heard all the speech (inside the window) replays the whole capture even after a
    /// confirmation: the language it heard is the speech's from its start.
    func testASwitchInsideTheWindowReplaysTheWholeCaptureAfterAConfirmation() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 0:
                return ["en": 0.9, "ru": 0.1]
            case 2:
                return ["ru": 0.9, "en": 0.1]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        XCTAssertEqual(self.confirmed, ["en"])
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.word("hello", 0.2, 0.8))
        }
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.confirmed, ["en", "ru"])
        let russianRecognizer = self.made[1]
        XCTAssertEqual(self.queue.sync { russianRecognizer.totalAppended }, 96000)
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.word("привет", 0.2, 0.8))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "привет")
    }

    /// A late switch whose recognizer can't be made goes back to the route that worked with the whole capture, as any
    /// failed switch (`testAFailedSwitchGoesBackToTheWorkingRoute`): that route kept nothing, and nothing stays kept.
    func testAFailedLateSwitchGoesBackWithTheWholeCapture() {
        self.failingRoutes = ["ru"]
        let identifier = FakeIdentifier(byLevels: { levels in
            levels.contains(30) ? ["ru": 0.9, "en": 0.1] : ["en": 0.9, "ru": 0.1]
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.enru, languages: ["ru"]), .pack(self.enru, languages: ["en"])])
        let again = self.made[1]
        XCTAssertEqual(self.queue.sync { again.totalAppended }, english.count + turn.count)
        self.queue.sync {
            again.callbacks.update(DictationCoordinatorTests.word("again", 0.2, 0.8))
        }
        XCTAssertEqual(self.queue.sync { self.published.last }, DictationCoordinatorTests.word("again", 0.2, 0.8))
    }

    /// A late switch to a pack that downloads: Apple's stand-in hears from the cut too and its text follows the words
    /// kept (with none of the times, since it gave none for its own); at the hand-over the pack's recognizer hears from
    /// the cut, and its text, caught up, replaces the stand-in's after the same words.
    func testALateSwitchsStandInAndItsPackHearFromTheCut() {
        self.downloading = [self.esitpt.name]
        let identifier = DictationCoordinatorTests.lateIdentifier(turn: ["es": 0.9, "en": 0.1])
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.routes, [.pack(self.esitpt, languages: ["es"])])
        let standIn = self.standIns[0]
        let heard = english.count + turn.count - DictationCoordinatorTests.lateCut
        XCTAssertEqual(self.queue.sync { standIn.totalAppended }, heard)
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "hola", volatile: ""))
        }
        XCTAssertEqual(self.queue.sync { self.published.last }, DictationTranscript(finalized: "e0 e1 hola", volatile: ""))
        let held = self.heldMakes
        XCTAssertEqual(held.count, 1)
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { self.made.count == 2 }
        let tinyASR = self.made[1]
        XCTAssertEqual(self.queue.sync { tinyASR.totalAppended }, heard)
        XCTAssertEqual(self.replacements, [])
        self.queue.sync {
            tinyASR.callbacks.update(DictationCoordinatorTests.word("uno", 0.5, 1.0))
        }
        XCTAssertEqual(self.replacements, ["e0 e1 uno"])
        var expected = DictationCoordinatorTests.lateKeptWords
        expected.finalized += " uno"
        expected.segments.append(DictationTranscript.Segment(range: NSRange(location: 6, length: 3), start: 12.75, end: 13.25))
        XCTAssertEqual(self.queue.sync { self.published.last }, expected)
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 1)
    }

    /// The review of f33f47f3e (finding 2): a late switch looks for where its language starts inside its window. Cut at
    /// the window's start, the first language spoken inside the window (up to 30 s of it) was rewritten in the new one.
    /// tinylid hears the window's pieces alone (`turnPieces`: its pause-separated stretches, joined up to 2 s), the
    /// latest first; the first it is sure (at the switch bar) is another language ends the walk, and the cut is where
    /// the piece after it starts. English confirmed, e0 ... e6, then 5 s of Russian: the turn's piece is Russian and
    /// e6's English, so e0 ... e6 all stay, and the Russian route hears from e6's end (44 s).
    func testALateSwitchFindsTheTurnInsideItsWindow() {
        let identifier = DictationCoordinatorTests.lateIdentifier(piece: { levels in
            levels == [30] ? DictationCoordinatorTests.sureRussian : DictationCoordinatorTests.sureEnglish
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        self.feed(coordinator, english)
        XCTAssertEqual(self.confirmed, ["en"])
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        let callsBefore = identifier.levels.count
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.confirmed, ["en", "ru"])
        // The window; then alone the turn's piece (Russian: on) and e6's (English: the turn is after it).
        XCTAssertEqual(Array(identifier.levels.dropFirst(callsBefore)), [[20, 30], [30], [20]])
        let russianRecognizer = self.made[1]
        XCTAssertEqual(self.queue.sync { russianRecognizer.totalAppended }, english.count + turn.count - Int(44.0 * 16000.0))
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.word("привет", 1.5, 2.0))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "e0 e1 e2 e3 e4 e5 e6 привет")
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 e2 e3 e4 e5 e6 live ru"])
        XCTAssertTrue(self.logs.contains(where: { $0.contains("the text before 44.00 s kept (7 words)") }), "\(self.logs)")
    }

    /// A piece tinylid is sure of only under the switch bar doesn't end the walk: leaving the switch's language takes
    /// 0.80, as leaving a confirmed one does. e6 heard alone as English at 0.79: the walk goes on to the window's start.
    func testAPieceUnderTheSwitchBarDoesntEndTheWalk() {
        let identifier = DictationCoordinatorTests.lateIdentifier(piece: { levels in
            levels == [30] ? DictationCoordinatorTests.sureRussian : ["en": 0.79, "ru": 0.21]
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        let russianRecognizer = self.made[1]
        XCTAssertEqual(self.queue.sync { russianRecognizer.totalAppended }, english.count + turn.count - DictationCoordinatorTests.lateCut)
    }

    /// The review of f33f47f3e (finding 1): a false late switch is undone by the switch back. Before that fix a switch
    /// back replayed the whole capture and so repaired it; with the text before the window kept, the false route's
    /// words in the switch back's window were rewritten, the ones before it (up to 30 s of them) kept for good. A
    /// switch back to the language the last switch left, whose walk finds no piece of the language being left (nor of
    /// any other) in its window, while no verdict that heard none of that switch's window has confirmed its language,
    /// undoes that switch: the words it kept are kept again, and the returning route hears from its cut. English
    /// confirmed, e0 ... e6; the turn (level 30) makes the 30 s window Russian, though no piece of it is: the Russian
    /// route rewrites from 12.25 s (r2 ... r7); 5 s of English again: the switch back hears from 12.25 s as well.
    func testASwitchBackUndoesAFalseLateSwitch() {
        let identifier = DictationCoordinatorTests.lateIdentifier()
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        let back = DictationCoordinatorTests.lateReturn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        let russianRecognizer = self.made[1]
        XCTAssertEqual(self.queue.sync { russianRecognizer.totalAppended }, english.count + turn.count - DictationCoordinatorTests.lateCut)
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.lateRussianWords)
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "e0 e1 r2 r3 r4 r5 r6 r7")
        self.feed(coordinator, back)
        self.waitUntil { self.made.count == 3 }
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"]), .pack(self.enru, languages: ["en"])])
        XCTAssertEqual(self.confirmed, ["en", "ru", "en"])
        let again = self.made[2]
        XCTAssertEqual(self.queue.sync { again.totalAppended }, english.count + turn.count + back.count - DictationCoordinatorTests.lateCut)
        // Until it writes, the false route's text stays.
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "e0 e1 r2 r3 r4 r5 r6 r7")
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 live en"])
        XCTAssertTrue(self.logs.contains(where: { $0.contains("undone") && $0.contains("the text before 12.25 s kept (2 words)") }), "\(self.logs)")
    }

    /// A switch back after a real turn keeps it: its walk finds the language being left in its window, and nothing is
    /// undone. English confirmed, e0 ... e6, 5 s of Russian whose piece is Russian (the switch keeps e0 ... e6 and the
    /// Russian route writes r7), then 5 s of English again: the walk hears that piece (English), then the turn's
    /// (Russian), and stops: r7 stays, and the English route hears from its end.
    func testASwitchBackAfterARealTurnKeepsIt() {
        let identifier = DictationCoordinatorTests.lateIdentifier(piece: { levels in
            levels == [30] ? DictationCoordinatorTests.sureRussian : DictationCoordinatorTests.sureEnglish
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        let back = DictationCoordinatorTests.lateReturn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        let russianRecognizer = self.made[1]
        self.queue.sync {
            // Heard from 44 s: r7 over the turn (45.5 ... 50.5 s).
            russianRecognizer.callbacks.update(DictationCoordinatorTests.word("r7", 1.5, 6.5))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "e0 e1 e2 e3 e4 e5 e6 r7")
        self.feed(coordinator, back)
        self.waitUntil { self.made.count == 3 }
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"]), .pack(self.enru, languages: ["en"])])
        let again = self.made[2]
        XCTAssertEqual(self.queue.sync { again.totalAppended }, english.count + turn.count + back.count - Int(50.5 * 16000.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 e2 e3 e4 e5 e6 r7 live en"])
        XCTAssertFalse(self.logs.contains(where: { $0.contains("undone") }), "\(self.logs)")
    }

    /// The undo holds only until a verdict that heard none of the switch's window confirms its language: that one
    /// judged the speech after the switch on its own, so the switch's text was judged as any text before a window. After
    /// the false switch, six more times 5 s of the turn's level with pauses: the pause verdict after the sixth hears none
    /// of the switch's window and is sure of Russian. Then English again: its walk is sure of nothing, and the cut is the
    /// window's start, as for any late switch.
    func testAConfirmationOnItsOwnEndsTheUndo() {
        let identifier = DictationCoordinatorTests.lateIdentifier()
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        var more: [Float] = []
        for _ in 0 ..< 6 {
            more += DictationCoordinatorTests.lateTurn()
        }
        let back = DictationCoordinatorTests.lateReturn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        let russianRecognizer = self.made[1]
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.lateRussianWords)
        }
        self.feed(coordinator, more)
        // The premise: a 30 s window that holds the turn's level alone (none of the switch's window).
        XCTAssertFalse(zip(identifier.windows, identifier.levels).filter { $0.0 >= 29.99 && $0.1 == [30] }.isEmpty, "\(identifier.levels)")
        self.feed(coordinator, back)
        self.waitUntil { self.made.count == 3 }
        let again = self.made[2]
        // From r7's end (50.5 s): the words before the switch back's window stay.
        XCTAssertEqual(self.queue.sync { again.totalAppended }, english.count + turn.count + more.count + back.count - Int(50.5 * 16000.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 r2 r3 r4 r5 r6 r7 live en"])
        XCTAssertFalse(self.logs.contains(where: { $0.contains("undone") }), "\(self.logs)")
    }

    /// A switch whose recognizer can't be made leaves the undo as it was: a false switch, a failed one to a third
    /// language (back to the false route, with the words it kept), then the switch back still undoes the false one.
    func testAFailedSwitchKeepsTheUndo() {
        self.failingRoutes = ["es"]
        let identifier = FakeIdentifier(byWindow: { call, seconds, levels in
            if call < 2 {
                return DictationCoordinatorTests.sureEnglish
            }
            if seconds >= 29.99 {
                if levels.contains(40) {
                    return DictationCoordinatorTests.sureEnglish
                }
                if levels.contains(50) {
                    return ["es": 0.9, "ru": 0.1]
                }
                return levels.contains(30) ? DictationCoordinatorTests.sureRussian : DictationCoordinatorTests.sureEnglish
            }
            return DictationCoordinatorTests.unsure
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        // Spanish (level 50) on its pause's window.
        let spanish = DictationCoordinatorTests.speech(2.5, amplitude: 0.5) + DictationCoordinatorTests.silence(1.5)
        let back = DictationCoordinatorTests.lateReturn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        let russianRecognizer = self.made[1]
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.lateRussianWords)
        }
        self.feed(coordinator, spanish)
        self.waitUntil { self.made.count == 3 }
        XCTAssertEqual(self.makeRoutes.map(\.firstLanguage), ["en", "ru", "es", "ru"])
        let russianAgain = self.made[2]
        XCTAssertEqual(self.queue.sync { russianAgain.totalAppended }, english.count + turn.count + spanish.count - DictationCoordinatorTests.lateCut)
        self.queue.sync {
            russianAgain.callbacks.update(DictationCoordinatorTests.lateRussianWords)
        }
        self.feed(coordinator, back)
        self.waitUntil { self.made.count == 4 }
        let again = self.made[3]
        XCTAssertEqual(self.queue.sync { again.totalAppended }, english.count + turn.count + spanish.count + back.count - DictationCoordinatorTests.lateCut)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 live en"])
    }

    /// SO-91 (the review of 506cde634, finding 1): the undo rewrites from the last switch's cut, so the switch back's
    /// walk hears all of that, not only its own window. English confirmed, e0 ... e6, a real turn (its piece Russian:
    /// the switch keeps e0 ... e6 and the Russian route writes r7 from 44 s), then 37.8 s of English (level 40) whose
    /// 0.4 s gaps sit inside the trim's margins, so no pause verdict runs until the end: the switch back's 30 s window
    /// starts after r7, and none of its pieces is Russian. Before, the undo ran on that alone and the English route heard
    /// from 44 s again: r7, which tinylid was sure of on its own, was gone ("e0 ... e6 live en"). The walk now hears
    /// r7's piece too and stops on it: r7 stays.
    func testASwitchBackWhoseWindowStartsAfterTheCutHearsBackToIt() {
        let identifier = DictationCoordinatorTests.lateIdentifier(piece: { levels in
            levels == [30] ? DictationCoordinatorTests.sureRussian : DictationCoordinatorTests.sureEnglish
        })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        var back: [Float] = []
        for _ in 0 ..< 7 {
            back += DictationCoordinatorTests.speech(5.0, amplitude: 0.4) + DictationCoordinatorTests.silence(0.4)
        }
        back += DictationCoordinatorTests.silence(1.5)
        self.feed(coordinator, DictationCoordinatorTests.lateEnglish())
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, DictationCoordinatorTests.lateTurn())
        self.waitUntil { self.made.count == 2 }
        let russianRecognizer = self.made[1]
        self.queue.sync {
            // Heard from 44 s: r7 over the turn (45.5 ... 50.5 s).
            russianRecognizer.callbacks.update(DictationCoordinatorTests.word("r7", 1.5, 6.5))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "e0 e1 e2 e3 e4 e5 e6 r7")
        let callsBefore = identifier.levels.count
        self.feed(coordinator, back)
        self.waitUntil { self.made.count == 3 }
        // The premise: one verdict, at the end, on 30 s of level 40 alone (its window starts after the turn).
        XCTAssertEqual(identifier.levels.dropFirst(callsBefore).first, [40])
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"]), .pack(self.enru, languages: ["en"])])
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 e2 e3 e4 e5 e6 r7 live en"])
        XCTAssertFalse(self.logs.contains(where: { $0.contains("undone") }), "\(self.logs)")
    }

    /// SO-91 (the review of 506cde634, finding 3): a confirmation whose window overlaps the false switch's keeps the
    /// undo: it heard that switch's speech, so the switch's text was not judged on its own. After the false switch, 5 s
    /// more at the turn's level: its pause verdict hears 30 s that start inside e3 (before the switch's window ended)
    /// and is sure of Russian. Then English again: the switch back still undoes the false switch. With the undo dropped
    /// there, the switch back would keep e0 e1 r2 r3.
    func testAConfirmationOnAnOverlappingWindowKeepsTheUndo() {
        let identifier = DictationCoordinatorTests.lateIdentifier()
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        let english = DictationCoordinatorTests.lateEnglish()
        let turn = DictationCoordinatorTests.lateTurn()
        let more = DictationCoordinatorTests.lateTurn()
        let back = DictationCoordinatorTests.lateReturn()
        self.feed(coordinator, english)
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        self.feed(coordinator, turn)
        self.waitUntil { self.made.count == 2 }
        let russianRecognizer = self.made[1]
        self.queue.sync {
            russianRecognizer.callbacks.update(DictationCoordinatorTests.lateRussianWords)
        }
        let callsBefore = identifier.levels.count
        self.feed(coordinator, more)
        // The premise: one verdict, on a 30 s window that holds e3 ... e6 and the turn (Russian), and no switch.
        XCTAssertEqual(Array(identifier.levels.dropFirst(callsBefore)), [[20, 30]])
        XCTAssertEqual(identifier.windows.last ?? 0.0, 30.0, accuracy: 0.01)
        XCTAssertEqual(self.made.count, 2)
        self.feed(coordinator, back)
        self.waitUntil { self.made.count == 3 }
        let again = self.made[2]
        XCTAssertEqual(self.queue.sync { again.totalAppended }, english.count + turn.count + more.count + back.count - DictationCoordinatorTests.lateCut)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["e0 e1 live en"])
        XCTAssertTrue(self.logs.contains(where: { $0.contains("undone") }), "\(self.logs)")
    }

    /// SO-91 (the review of 506cde634, finding 2): a walk that stops on its first piece found the latest speech to be
    /// the confirmed language, the one being left. A switch there would give the new route none of the speech its
    /// verdict judged to be its language, and the live speech the walk just found to be the old one: no switch, and
    /// nothing confirmed or reported. English confirmed, e0 ... e6, then 5 s at the turn's level: the 30 s window is
    /// Russian, the turn's piece alone English.
    func testAWalkThatStopsOnItsFirstPieceDoesntSwitch() {
        let identifier = DictationCoordinatorTests.lateIdentifier(piece: { _ in DictationCoordinatorTests.sureEnglish })
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.lateEnglish())
        XCTAssertEqual(self.confirmed, ["en"])
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        let callsBefore = identifier.levels.count
        self.feed(coordinator, DictationCoordinatorTests.lateTurn())
        // The window (Russian), then the turn's piece alone (English): the walk stops on it.
        XCTAssertEqual(Array(identifier.levels.dropFirst(callsBefore)), [[20, 30], [30]])
        usleep(100_000)
        XCTAssertEqual(self.queue.sync { self.made.count }, 1)
        XCTAssertEqual(self.queue.sync { self.routes }, [])
        XCTAssertEqual(self.queue.sync { self.confirmed }, ["en"])
        XCTAssertTrue(self.queue.sync { self.logs.contains(where: { $0.contains("the latest piece alone is en") }) }, "\(self.logs)")
    }

    /// SO-91 (the review of 506cde634, finding 4): a late switch's walk holds off the next verdict and the stop, as a
    /// verdict does (`isIdentifying`). The walk's pieces answer only when released: meanwhile 5 s more with a pause and
    /// the stop come in, and no verdict runs and nothing finishes until the walk is done.
    func testAWalkHoldsOffVerdictsAndTheStop() {
        let identifier = DictationCoordinatorTests.lateIdentifier()
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.lateEnglish())
        let englishRecognizer = self.made[0]
        self.queue.sync {
            englishRecognizer.callbacks.update(DictationCoordinatorTests.lateEnglishWords)
        }
        // The walk's pieces (under 30 s) wait for `release()`; the window's verdict (30 s) answers.
        identifier.holds = { call, seconds in call >= 2 && seconds < 29.99 }
        self.appendWithoutSettling(coordinator, DictationCoordinatorTests.lateTurn())
        self.waitUntil { identifier.heldCount == 1 }
        let calls = identifier.windows.count
        // A pause verdict would run here, and the stop's verdict and finish, if the walk didn't hold them off.
        self.appendWithoutSettling(coordinator, DictationCoordinatorTests.lateTurn())
        self.queue.sync {
            coordinator.finish()
        }
        usleep(100_000)
        XCTAssertEqual(identifier.windows.count, calls)
        XCTAssertEqual(self.queue.sync { englishRecognizer.finishCalls }, 0)
        XCTAssertTrue(self.queue.sync { self.finished.isEmpty })
        identifier.holds = nil
        identifier.release()
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertGreaterThan(identifier.windows.count, calls)
    }

    private typealias Segment = DictationTranscript.Segment

    /// What a late switch keeps (`DictationCoordinator.keptHead`): the finalized words that end by the window's first
    /// sample, each with what follows it up to the next word; the route that follows hears from halfway between the
    /// last of them and the next word, but not after the window's start. Nothing when no timed word ends by then.
    func testTheKeptHeadIsTheFinalizedWordsBeforeTheWindow() {
        let transcript = DictationTranscript(finalized: "one, two three", volatile: " four", segments: [
            Segment(range: NSRange(location: 0, length: 4), start: 0.0, end: 1.0),
            Segment(range: NSRange(location: 5, length: 3), start: 1.4, end: 2.0),
            Segment(range: NSRange(location: 9, length: 5), start: 2.2, end: 3.0),
            Segment(range: NSRange(location: 15, length: 4), start: 3.2, end: 3.6)
        ])
        let twoWords = DictationCoordinator.keptHead(of: transcript, before: 40000)
        XCTAssertEqual(twoWords?.transcript, DictationTranscript(finalized: "one, two", volatile: "", segments: Array(transcript.segments.prefix(2))))
        XCTAssertEqual(twoWords?.from, 33600)
        // The window starts before halfway to the next word: from its start.
        let oneWord = DictationCoordinator.keptHead(of: transcript, before: 17600)
        XCTAssertEqual(oneWord?.transcript, DictationTranscript(finalized: "one,", volatile: "", segments: Array(transcript.segments.prefix(1))))
        XCTAssertEqual(oneWord?.from, 17600)
        // "four" ends by then too, but the recognizer may still revise it.
        let finalized = DictationCoordinator.keptHead(of: transcript, before: 64000)
        XCTAssertEqual(finalized?.transcript, DictationTranscript(finalized: "one, two three", volatile: "", segments: Array(transcript.segments.prefix(3))))
        XCTAssertEqual(finalized?.from, 49600)
        XCTAssertNil(DictationCoordinator.keptHead(of: transcript, before: 8000))
        XCTAssertNil(DictationCoordinator.keptHead(of: DictationTranscript(finalized: "untimed words", volatile: ""), before: 64000))
    }

    /// The pieces a late switch hears alone (`DictationCoordinator.turnPieces`): the window's kept ranges from the latest
    /// back, each joined with the ones before it until it holds at least the minimum; an earliest one with less joins
    /// the piece after it. The latest piece first.
    func testTurnPiecesJoinStretchesFromTheLatestBack() {
        let ranges = [0 ..< 10, 20 ..< 25, 30 ..< 33, 40 ..< 52, 60 ..< 64, 70 ..< 75]
        XCTAssertEqual(DictationCoordinator.turnPieces(ranges, minimum: 8), [[60 ..< 64, 70 ..< 75], [40 ..< 52], [20 ..< 25, 30 ..< 33], [0 ..< 10]])
        XCTAssertEqual(DictationCoordinator.turnPieces([0 ..< 3, 10 ..< 20], minimum: 8), [[0 ..< 3, 10 ..< 20]])
        XCTAssertEqual(DictationCoordinator.turnPieces([0 ..< 3], minimum: 8), [[0 ..< 3]])
        XCTAssertEqual(DictationCoordinator.turnPieces([], minimum: 8), [])
    }

    /// A late switch's text (`DictationCoordinator.joined`): the words kept, a space, and what the route that follows
    /// wrote, its times moved to the capture's and its unsure tail still the end. A tail with words but no times leaves
    /// the whole untimed (`DictationWordTimes`: then nothing is cut by time rather than the wrong words).
    func testAJoinedTranscriptPutsTheTailInTheCapturesTimes() {
        let head = DictationTranscript(finalized: "one, two", volatile: "", segments: [
            Segment(range: NSRange(location: 0, length: 4), start: 0.0, end: 1.0),
            Segment(range: NSRange(location: 5, length: 3), start: 1.4, end: 2.0)
        ])
        let tail = DictationTranscript(finalized: "drei", volatile: " vier", segments: [
            Segment(range: NSRange(location: 0, length: 4), start: 0.5, end: 1.0),
            Segment(range: NSRange(location: 5, length: 4), start: 1.25, end: 1.5)
        ])
        XCTAssertEqual(DictationCoordinator.joined(head: head, tail: tail, tailFrom: 32000), DictationTranscript(finalized: "one, two drei", volatile: " vier", segments: head.segments + [
            Segment(range: NSRange(location: 9, length: 4), start: 2.5, end: 3.0),
            Segment(range: NSRange(location: 14, length: 4), start: 3.25, end: 3.5)
        ]))
        let unsureOnly = DictationTranscript(finalized: "", volatile: "drei", segments: [Segment(range: NSRange(location: 0, length: 4), start: 0.5, end: 1.0)])
        XCTAssertEqual(DictationCoordinator.joined(head: head, tail: unsureOnly, tailFrom: 32000), DictationTranscript(finalized: "one, two", volatile: " drei", segments: head.segments + [
            Segment(range: NSRange(location: 9, length: 4), start: 2.5, end: 3.0)
        ]))
        XCTAssertEqual(DictationCoordinator.joined(head: head, tail: DictationTranscript(finalized: "", volatile: ""), tailFrom: 32000), head)
        XCTAssertEqual(DictationCoordinator.joined(head: head, tail: DictationTranscript(finalized: "drei", volatile: ""), tailFrom: 32000), DictationTranscript(finalized: "one, two drei", volatile: ""))
    }

    func testSureLanguageOnAnotherRouteReplaysTheCapture() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.routes, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.confirmed, ["es"])
        let replacement = self.made[1]
        XCTAssertTrue(replacement.appends.allSatisfy { $0 <= 5120 }, "\(replacement.appends)")
        XCTAssertEqual(self.queue.sync { replacement.totalAppended }, 48000)
        XCTAssertEqual(self.made[0].cancelCalls, 1)
    }

    /// A sure verdict for the route's own language (en on en-ru-uk [en]) only confirms it: no new recognizer. One language
    /// per route since 2026-11-24: Russian there would be another route (en-ru-uk [ru]), a switch
    /// (`testSwitchingBackNeedsEightyPercent`).
    func testSureLanguageOnTheSameRouteOnlyConfirms() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["en": 0.9, "ru": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        XCTAssertEqual(self.makeRoutes.count, 1)
        XCTAssertEqual(self.confirmed, ["en"])
        XCTAssertEqual(self.routes, [])
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "en")
    }

    /// The guide's no-flip-flop: after a sure Ukrainian, Russian needs 0.80.
    func testSwitchingBackNeedsEightyPercent() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["uk": 0.78, "ru": 0.22]
            case 2:
                return ["ru": 0.70, "uk": 0.30]
            case 3:
                return ["ru": 0.79, "uk": 0.21]
            case 4:
                return ["ru": 0.82, "uk": 0.18]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(6.0) + DictationCoordinatorTests.silence(1.5) + DictationCoordinatorTests.speech(5.0))
        XCTAssertEqual(identifier.windows.count, 5, "\(identifier.windows)")
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.enru, languages: ["uk"]), .pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.callsAtMake, [0, 2, 5])
        XCTAssertEqual(self.confirmed, ["uk", "ru"])
    }

    /// Review Focus 2: the first pack is still downloading when tinylid is sure of another route.
    func testSwitchDuringDownloadReplaysTheWholeCapture() {
        self.holdMakes = true
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.makeEvents, ["make en", "make es", "cancel en"])
        let held = self.heldMakes
        self.queue.sync {
            held[1]()
            held[0]()
        }
        self.waitUntil { self.made.count == 2 }
        // The cancelled make's recognizer is dropped; the new one has everything.
        let replacement = self.made.first(where: { $0.route == .pack(self.esitpt, languages: ["es"]) })
        XCTAssertEqual(self.queue.sync { replacement?.totalAppended }, 40000)
        XCTAssertEqual(self.made.first(where: { $0.route == .pack(self.enru, languages: ["en"]) })?.cancelCalls, 1)
    }

    /// Review I5: offline, tinylid is sure of `es` but its pack can't be had; the dictation goes back to the route that
    /// worked, with the whole capture, instead of failing.
    func testAFailedSwitchGoesBackToTheWorkingRoute() {
        self.failingRoutes = ["es"]
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.esitpt, languages: ["es"]), .pack(self.enru, languages: ["en"])])
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.queue.sync { self.made[1].totalAppended }, 48000)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.failures, [])
    }

    func testStopWithoutConfirmationRunsTheFilePass() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["es": 0.65, "en": 0.35] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        XCTAssertEqual(identifier.windows.count, 2)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.count, 1)
        XCTAssertEqual(self.fileRoutes.first?.0, .pack(self.esitpt, languages: ["es"]))
        XCTAssertEqual(self.fileRoutes.first?.1, 48000)
        XCTAssertEqual(self.finished, ["file es"])
        XCTAssertEqual(self.made.first?.finishCalls, 1)
    }

    /// The stop's verdict names the route's own language (en 0.7 on en-ru-uk [en]): no file pass, the live text stays.
    /// One language per route since 2026-11-24: Russian there would be another route, and its pass would run.
    func testStopOnTheSameRouteSkipsTheFilePass() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["en": 0.7, "ru": 0.3] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.fileRoutes.count, 0)
        XCTAssertEqual(self.finished, ["live en"])
    }

    /// One language per route since 2026-11-24: the stop's verdict naming the other language of the same pack (ru 0.7
    /// on en-ru-uk [en]) is another route, and its file pass writes the text (the review of the one-language change,
    /// finding 7: the same-route test above had been moved to English, leaving this untested).
    func testStopInAnotherLanguageOfThePackRunsItsFilePass() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["ru": 0.7, "en": 0.3] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.map(\.0), [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.finished, ["file ru"])
    }

    /// An unsure stop verdict doesn't keep a starting language tinylid never confirmed (`routeAmong`'s `keepingCurrent`
    /// only after a confirmation; the review of the one-language change, finding 2): ru 0.45 over en 0.40 on a dictation
    /// that started in English runs the Russian pass.
    func testAnUnsureStopDoesntKeepAnUnconfirmedStartingLanguage() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["ru": 0.45, "en": 0.40, "uk": 0.15] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.map(\.0), [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.finished, ["file ru"])
    }

    /// A stop whose likelier real language has no model on the device (pt 0.15 beside `other` 0.68, en-es-it-pt not
    /// downloaded) keeps the live text: `routeAmong` gives nothing, and the fallback (ru) doesn't run, since a real
    /// language reached the floor (the user's "routeAmong first", 2026-11-18). The review of b71bb46562, finding 2: the
    /// fallback's Russian pass ran over the Portuguese.
    func testAStopWhoseLikelierLanguageHasNoModelHereKeepsTheLiveText() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["other": 0.68, "pt": 0.15, "en": 0.05] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.count, 0)
        XCTAssertEqual(self.finished, ["live en"])
    }

    /// A ruling (the re-review of 21de266078): when a likelier language has no model here, the stop keeps the live text
    /// even with the fallback's language at the floor. A Portuguese phrase heard as `other` 0.66, pt 0.20 (no model), ru
    /// 0.10 with a Russian keyboard is the same shape as Russian heard as `other` 0.62, es 0.25 (no model), ru 0.12; the
    /// fallback's pass would write Russian over the Portuguese one, so neither gets it (the second's cost: its English
    /// live text stays).
    func testTheFallbackDoesntRunWhenALikelierLanguageHasNoModelHere() {
        self.assertTheStopKeepsTheLiveText(["other": 0.66, "pt": 0.20, "ru": 0.10])
    }

    func testTheFallbackDoesntRunWhenALikelierLanguageHasNoModelHereEvenForRussianSpeech() {
        self.assertTheStopKeepsTheLiveText(["other": 0.62, "es": 0.25, "ru": 0.12])
    }

    private func assertTheStopKeepsTheLiveText(_ scores: [String: Double], file: StaticString = #filePath, line: UInt = #line) {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? scores : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.count, 0, "\(scores)", file: file, line: line)
        XCTAssertEqual(self.finished, ["live en"], "\(scores)", file: file, line: line)
    }

    /// The words' times (`DictationTranscript.segments`) reach the finished transcript: the live recognizer's, the stop
    /// naming the route's own language (en; one language per route since 2026-11-24, so ru would run a pass).
    func testTheFinishedTranscriptKeepsTheWordTimes() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["en": 0.7, "ru": 0.3] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finishedTranscripts.first, fakeTranscript("live", "en", seconds: 3.0))
    }

    /// A recognizer that replaces another is given the capture from its first sample: its words' times are the
    /// recording's, not counted from the switch.
    func testAReplayedSwitchKeepsTheCapturesTimeBase() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.waitUntil { self.made.count == 2 }
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.routes, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.finishedTranscripts.first, fakeTranscript("live", "es", seconds: 4.0))
    }

    /// The stop's file pass over the capture: its words' times are the result's.
    func testTheFilePassKeepsItsWordTimes() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["es": 0.65, "en": 0.35] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finishedTranscripts.first, fakeTranscript("file", "es", seconds: 3.0))
    }

    /// No identifier (Auto-Detect off): no verdicts, no pass; the route is the first enabled language alone (one language
    /// per route since 2026-11-24).
    func testAutoDetectOffNeverIdentifies() {
        let coordinator = self.makeCoordinator(candidates: ["ru", "en"], identifier: nil)
        self.feed(coordinator, DictationCoordinatorTests.speech(6.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.fileRoutes.count, 0)
        XCTAssertEqual(self.finished, ["live ru"])
    }

    // MARK: - `other` (the user's words, 2026-11-18): only on top, it counts for the session's fallback language

    // "When the language detected is 'other', we should use the keyboard language (if available), then system language":
    // `other` as tinylid's top class stands for the fallback, at its own probability and the usual bars; never summed
    // into anything, and a confirmation it makes isn't reported for the next dictation (fix pass 3, after the review of
    // stand-in fix pass 2).

    /// A sure `other` confirms the fallback for this dictation (on the route already: no switch), but isn't reported:
    /// the next dictation remembers only a language tinylid was sure of in the user's speech. The stop still runs its
    /// last verdict (item 0 of the flag pass: an `other` confirmation is a guess); here it finds nothing new. The
    /// fallback is the route's own language, English: one language per route since 2026-11-24, so a Russian fallback
    /// would be another route (en-ru-uk [ru]), a switch.
    func testASureOtherConfirmsTheFallbackWithoutReportingIt() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "en")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(identifier.windows.count, 2)
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "en")
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"])])
        XCTAssertTrue(self.logs.contains(where: { $0.contains("other 0.90, en 0.10 → en, sure") }), "\(self.logs)")
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.fileRoutes.count, 0)
        XCTAssertEqual(self.finished, ["live en"])
        XCTAssertEqual(self.confirmed, [])
    }

    /// The same with a Russian fallback (one language per route since 2026-11-24): `other` switches to en-ru-uk [ru],
    /// unreported, and the stop's unsure verdict (en 0.40, ru 0.35) keeps Russian (`routeAmong`'s
    /// `keepCurrentMargin`): no English pass overwrites the Russian text (it did when `routeAmong` took the most likely
    /// language alone).
    func testAnUnsureStopKeepsTheLanguageAnOtherConfirmationSwitchedTo() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "ru")
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.enru, languages: ["ru"])])
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.count, 0)
        XCTAssertEqual(self.finished, ["live ru"])
        XCTAssertEqual(self.confirmed, [])
    }

    /// A sure `other` whose fallback another pack writes switches to it, unreported.
    func testASureOtherSwitchesToAFallbackOnAnotherRoute() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "es")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "es")
        XCTAssertEqual(self.routes, [.pack(self.esitpt, languages: ["es"])])
    }

    /// A real language on top with `other` second: as with no fallback (ru at 0.70 is under the 2–5 s bar, sure only if
    /// other's 0.25 were added).
    func testARealLanguageOnTopIgnoresOther() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["ru": 0.7, "other": 0.25, "en": 0.05] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(identifier.windows.count, 2)
        XCTAssertEqual(self.confirmed, [])
        XCTAssertNil(self.queue.sync { coordinator.confirmedLanguage })
        XCTAssertTrue(self.logs.contains(where: { $0.contains("ru 0.70, other 0.25, en 0.05,") }), "\(self.logs)")
    }

    /// `other` on top with the fallback a class too: the fallback at other's probability, not the sum (0.5, unsure;
    /// 0.9 together).
    func testOtherIsNeverSummedWithTheFallbacksOwnClass() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.5, "ru": 0.4, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.confirmed, [])
        XCTAssertNil(self.queue.sync { coordinator.confirmedLanguage })
    }

    /// A confirmation from `other` sets no switch bar: a real language then switches at the usual bar (es at 0.78 after
    /// 5 s, under 0.80). The `other` confirmation of Russian is a switch to en-ru-uk [ru] first (one language per route
    /// since 2026-11-24).
    func testARealLanguageLeavesAnOtherConfirmationAtTheUsualBar() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["other": 0.9, "en": 0.1]
            case 2:
                return ["es": 0.78, "en": 0.22]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(5.5))
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.confirmed, ["es"])
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"]), .pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "es")
    }

    /// The fallback confirmed by `other`, then tinylid sure of that language itself: now it is reported. The `other`
    /// confirmation switched to the fallback's route (en-ru-uk [ru]; one language per route since 2026-11-24); the real
    /// verdict is on that route already: no further recognizer.
    func testARealVerdictOfTheFallbackIsReportedAfterAnOtherConfirmation() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["other": 0.9, "en": 0.1]
            case 2:
                return ["ru": 0.8, "en": 0.2]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.confirmed, [])
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.confirmed, ["ru"])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.enru, languages: ["ru"])])
    }

    /// A language confirmed for real stays so when `other` then stands for it: leaving it still takes the switch bar
    /// (uk at 0.78 after 5 s, sure at either of its bars, stays under 0.80). Russian's confirmation is a switch to
    /// en-ru-uk [ru] (one language per route since 2026-11-24); nothing switches after it.
    func testOtherOnTheConfirmedLanguageKeepsTheSwitchBar() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["ru": 0.9, "en": 0.1]
            case 2:
                return ["other": 0.9, "en": 0.1]
            case 3:
                return ["uk": 0.78, "ru": 0.22]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0) + DictationCoordinatorTests.silence(1.5) + DictationCoordinatorTests.speech(2.0))
        XCTAssertEqual(identifier.windows.count, 4, "\(identifier.windows)")
        XCTAssertEqual(self.confirmed, ["ru"])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "ru")
    }

    /// A switch that can't be made goes back to the confirmation before it: one `other` made is restored unreported.
    /// That confirmation switched to Russian's route (en-ru-uk [ru]; one language per route since 2026-11-24), which is
    /// the route that worked, gone back to.
    func testAFailedSwitchRestoresAnOtherConfirmationUnreported() {
        self.failingRoutes = ["es"]
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["other": 0.9, "en": 0.1]
            case 2:
                return ["es": 0.9, "en": 0.1]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(5.5))
        self.waitUntil { self.made.count == 3 }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.enru, languages: ["ru"]), .pack(self.esitpt, languages: ["es"]), .pack(self.enru, languages: ["ru"])])
        XCTAssertEqual(self.confirmed, ["es"])
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "ru")
    }

    /// No fallback (no keyboard or system language a pack writes): `other` counts for nothing, as before.
    func testOtherWithoutAFallbackCountsForNothing() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.routes, [])
        XCTAssertTrue(self.logs.contains(where: { $0.contains("other 0.90") }), "\(self.logs)")
    }

    /// The stop's verdict reads `other` the same way when nothing else is heard: on top and sure at the stop's bar, with
    /// no real class at `routeAmong`'s floor, the fallback, here on another pack, gets the full-context pass.
    func testTheStopsVerdictCountsOtherOnTopForTheFallback() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.9, "en": 0.05, "ru": 0.05] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "es")
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 2)
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.finished, ["file es"])
        XCTAssertEqual(self.confirmed, [])
    }

    /// The stop's verdict with a real language on top ignores `other` (the review's scenario A: Spanish 0.45, other 0.35,
    /// English 0.20, an English keyboard): Spanish's pack, Spanish alone (one language per route since 2026-11-24), as
    /// with no fallback; summed, English would have led and the pass would have written the Spanish as English.
    /// (The Spanish-Portuguese pack is downloaded here: an unsure verdict counts a pack that isn't only for a
    /// candidate, the guide's §7.3, since 2026-11-25; and the stop's pass runs only on a pack on the device.)
    func testTheStopsVerdictWithARealLanguageOnTopIgnoresOther() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.45, "other": 0.35, "en": 0.2] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "en", downloaded: [self.esitpt])
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 2)
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.finished, ["file es"])
    }

    /// `other` on top but under the stop's bar: `routeAmong` takes the real languages only (`other` is a catch-all and
    /// counts for no language there), as with no fallback: the pack's most likely, Spanish, alone (one language per route
    /// since 2026-11-24).
    /// (The Spanish-Portuguese pack is downloaded here: an unsure verdict counts a pack that isn't only for a
    /// candidate, the guide's §7.3, since 2026-11-25; and the stop's pass runs only on a pack on the device.)
    func testTheStopsRouteAmongNeverCountsOther() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.5, "es": 0.3, "en": 0.2] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru", downloaded: [self.esitpt])
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 2)
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.finished, ["file es"])
    }

    // MARK: - The stop after `other` (item 0 of the flag pass, and the review of fix pass 3)

    /// The review's I1: `other` on top at the stop, sure at 0.60, but a real class at `routeAmong`'s floor. `other` means
    /// tinylid can't name the language, and `routeAmong` naming a pack language means it can: that route, not the
    /// fallback's (pt.wav cut at 2.1 s reads other 0.66, pt 0.12).
    /// (The Spanish-Portuguese pack is downloaded here: an unsure verdict counts a pack that isn't only for a
    /// candidate, the guide's §7.3, since 2026-11-25; and the stop's pass runs only on a pack on the device.)
    func testTheStopsVerdictTriesRouteAmongBeforeTheFallback() {
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["other": 0.7, "pt": 0.2, "en": 0.05, "ru": 0.05] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru", downloaded: [self.esitpt])
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 2)
        // `routeAmong` gives the pack's most likely language alone (one language per route since 2026-11-24; before, the
        // current route's English came along).
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["pt"])])
        XCTAssertEqual(self.finished, ["file pt"])
        // From `routeAmong`: not reported.
        XCTAssertEqual(self.confirmed, [])
    }

    /// Item 0 (the coordinator's call): a dictation whose only confirmation came from `other` (a short Portuguese phrase
    /// heard as `other` at 2 s, with a Russian keyboard) still gets the stop's verdict on all its speech, which finds
    /// Portuguese: the full-context pass writes it. Portuguese at 0.70 after 2.5 s is sure at the stop's 0.60, and the
    /// pass wrote: remembered (the user, 2026-11-25; under the live bar, 0.75, it wasn't until then); the dictation's
    /// language is the pass's.
    func testAStopAfterOnlyAnOtherConfirmationStillRunsTheLastVerdict() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["other": 0.9, "pt": 0.05, "en": 0.05]
            case 2:
                return ["pt": 0.7, "other": 0.2, "en": 0.1]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "ru")
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["pt"])])
        XCTAssertEqual(self.finished, ["file pt"])
        XCTAssertEqual(self.confirmed, ["pt"])
        XCTAssertEqual(self.queue.sync { coordinator.language }, "pt")
    }

    /// The review's (b) and (c): after an `other` confirmation, `routeAmong` at the stop names another pack; its pass
    /// moves the route, and the language with it (not the fallback any more), unreported (it was never sure). The pass
    /// is in Spanish alone (one language per route since 2026-11-24).
    /// (The Spanish-Portuguese pack is downloaded here: an unsure verdict counts a pack that isn't only for a
    /// candidate, the guide's §7.3, since 2026-11-25; and the stop's pass runs only on a pack on the device.)
    func testAPassFromRouteAmongAfterAnOtherConfirmationMovesTheLanguageUnreported() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["other": 0.9, "en": 0.1]
            case 2:
                return ["other": 0.6, "es": 0.3, "en": 0.1]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru", downloaded: [self.esitpt])
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.finished, ["file es"])
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.queue.sync { coordinator.language }, "es")
    }

    /// After an `other` confirmation the stop moves only to a real language: `other` on top again with nothing at the
    /// floor leaves the dictation where it is (the fallback's route), with no pass and nothing reported.
    func testAStopAfterAnOtherConfirmationStaysWhenOnlyOtherIsHeard() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["other": 0.9, "en": 0.1]
            case 2:
                return ["other": 0.9, "uz": 0.05, "en": 0.05]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "es")
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        XCTAssertEqual(self.routes, [.pack(self.esitpt, languages: ["es"])])
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.fileRoutes.count, 0)
        XCTAssertEqual(self.finished, ["live es"])
        XCTAssertEqual(self.confirmed, [])
        XCTAssertEqual(self.queue.sync { coordinator.language }, "es")
    }

    /// The review's (a), and a stand-in started from an `other` confirmation: Apple writes the fallback while its pack
    /// downloads; at the stop its text is final, then the last verdict names Spanish, whose pass can't run (its pack isn't
    /// on the device: nil). The live text, Apple's, stays.
    func testAPassAfterAStandInThatWritesNothingKeepsTheStandInsText() {
        self.downloading = [self.enru.name]
        self.fileWritesNothing = true
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["other": 0.9, "en": 0.1]
            case 2:
                return ["es": 0.7, "en": 0.3]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "ru", standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.standInLanguages, ["ru"])
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.finished, ["apple ru"])
    }

    /// The review's M1: a real confirmation (ru) replaced by an `other` one (es, another pack: a switch at 0.80,
    /// unreported) keeps ru's switch bar: uk at 0.78 after 5 s, sure at the usual 0.60, stays under 0.80. Russian's
    /// confirmation is itself a switch, to en-ru-uk [ru] (one language per route since 2026-11-24).
    func testAnOtherConfirmationAfterARealOneKeepsItsSwitchBar() {
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 0:
                return ["ru": 0.9, "en": 0.1]
            case 1:
                return ["other": 0.9, "en": 0.1]
            case 2:
                return ["uk": 0.78, "ru": 0.22]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, otherFallback: "es")
        self.feed(coordinator, DictationCoordinatorTests.speech(5.5))
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.routes, [.pack(self.enru, languages: ["ru"]), .pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.confirmed, ["ru"])
        XCTAssertEqual(self.queue.sync { coordinator.confirmedLanguage }, "es")
    }

    /// No candidate any pack writes (a German keyboard alone): the first pack's first language starts it (the guide's
    /// §7.1; until 2026-11-25 the dictation failed as unavailable), and tinylid takes it from there.
    func testWithNoKnownCandidateTheFirstPackStarts() {
        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["de"], identifier: identifier, system: [])
        self.feed(coordinator, DictationCoordinatorTests.speech(0.2))
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"])])
    }

    /// The review of phase 3, finding 2: with no tinylid (a language picked from the card, or one checked with Auto-Detect
    /// off) nothing would correct the first pack's language, so a language no pack writes is unavailable, as before.
    func testWithoutTinylidNoKnownCandidateIsUnavailable() {
        let coordinator = self.makeCoordinator(candidates: ["de"], identifier: nil, system: [])
        self.feed(coordinator, DictationCoordinatorTests.speech(0.2))
        XCTAssertEqual(self.failures, [.unavailable])
        XCTAssertEqual(self.makeRoutes, [])
    }

    /// A system recognizer may never answer after silence: it is given up on after the no-answer timeout.
    func testASystemRecognizerThatDoesNotAnswerIsGivenUpOn() {
        self.answersFinish = false
        self.completesOnFinish = false
        let coordinator = self.makeCoordinator(candidates: ["de"], identifier: nil, system: ["de"], noAnswerTimeout: 0.2)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.makeRoutes, [.system("de")])
        XCTAssertEqual(self.made.first?.cancelCalls, 1)
    }

    /// tinyasr always answers: it is waited for however long its backlog takes.
    func testFinishWaitsForARecognizerThatAlwaysAnswers() {
        self.completesOnFinish = false
        let coordinator = self.makeCoordinator(candidates: ["en"], identifier: nil, noAnswerTimeout: 0.05)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        usleep(300000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        let recognizer = self.made[0]
        self.queue.sync {
            recognizer.callbacks.update(DictationTranscript(finalized: "late", volatile: ""))
            recognizer.callbacks.completed()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["late"])
    }

    func testCancelStopsEverything() {
        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.queue.sync {
            coordinator.cancel()
        }
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        XCTAssertEqual(self.made.first?.cancelCalls, 1)
        XCTAssertEqual(self.finished, [])
        XCTAssertEqual(identifier.windows.count, 1)
    }

    // MARK: - Apple's stand-in while a pack downloads (the user's decisions, 2026-11-18)

    /// Before tinylid is sure, a pack that downloads is waited for, as before.
    func testNoStandInBeforeASureVerdict() {
        self.downloading = [self.enru.name]
        let identifier = FakeIdentifier { _, _ in DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        XCTAssertEqual(identifier.windows.count, 2)
        XCTAssertEqual(self.standInLanguages, [])
        XCTAssertEqual(self.standInEvents, [])
        XCTAssertFalse(self.queue.sync { coordinator.isStandingIn })
    }

    /// A sure verdict that confirms the starting route while its pack downloads: Apple writes the confirmed language,
    /// from the capture's first sample, then live. The verdict is the route's own language (en on en-ru-uk [en]): one
    /// language per route since 2026-11-24, so Russian there would be a switch to en-ru-uk [ru]
    /// (`testARefusedStandInKeepsTheWaitAndIsNotAskedAgain`).
    func testASureVerdictOnTheDownloadingRouteStandsIn() {
        self.downloading = [self.enru.name]
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["en": 0.9, "ru": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.standInLanguages, ["en"])
        XCTAssertEqual(self.standInEvents, [.asking, .writing])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"])])
        let standIn = self.standIns[0]
        XCTAssertTrue(standIn.appends.allSatisfy { $0 <= 5120 }, "\(standIn.appends)")
        self.feed(coordinator, DictationCoordinatorTests.speech(0.5))
        XCTAssertEqual(self.queue.sync { standIn.totalAppended }, 48000)
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple words", volatile: ""))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words")
        XCTAssertTrue(self.queue.sync { coordinator.isStandingIn })
    }

    /// No identifier (Auto-Detect off, or a picked language): the language is known from the start.
    func testAFixedLanguageStandsInAtOnce() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(0.3))
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.standInLanguages, ["es"])
        XCTAssertEqual(self.makeRoutes, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.queue.sync { self.standIns[0].totalAppended }, 4800)
    }

    /// The stand-in has written "apple words three" over 2 s of capture, and the pack arrives (its make released).
    private func handOver(_ coordinator: DictationCoordinator) -> (standIn: FakeRecognizer, tinyASR: FakeRecognizer) {
        self.feed(coordinator, DictationCoordinatorTests.speech(2.0))
        self.waitUntil { self.standIns.count == 1 }
        let standIn = self.standIns[0]
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple words three", volatile: ""))
        }
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { self.made.count == 1 }
        return (standIn, self.made[0])
    }

    /// One word timed `start`...`end` (seconds from the capture's first sample).
    private static func word(_ text: String, _ start: Double, _ end: Double) -> DictationTranscript {
        return DictationTranscript(finalized: text, volatile: "", segments: [DictationTranscript.Segment(range: NSRange(location: 0, length: (text as NSString).length), start: start, end: end)])
    }

    /// The pack arrives after the stand-in has written: tinyasr hears the whole capture, as a switch does, while the
    /// stand-in goes on writing (the user's call: the hand-over must not show). Both hear the live audio meanwhile, and
    /// tinyasr's text, still behind the stand-in's, isn't shown.
    func testTheHandOverReplaysTheWholeCaptureWhileTheStandInWritesOn() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 0)
        XCTAssertEqual(self.standInEvents, [.asking, .writing])
        XCTAssertTrue(self.queue.sync { coordinator.isStandingIn })
        XCTAssertTrue(tinyASR.appends.allSatisfy { $0 <= 5120 }, "\(tinyASR.appends)")
        XCTAssertEqual(self.queue.sync { tinyASR.totalAppended }, 32000)
        self.queue.sync {
            // Two words to the stand-in's three, the last ending at 1.5 s of the 2 s it was given: behind.
            tinyASR.callbacks.update(fakeTranscript("ours", "too", seconds: 1.5))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words three")
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        XCTAssertEqual(self.queue.sync { standIn.totalAppended }, 48000)
        XCTAssertEqual(self.queue.sync { tinyASR.totalAppended }, 48000)
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple words three four", volatile: ""))
            tinyASR.callbacks.update(DictationTranscript(finalized: "uno dos tres", volatile: ""))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words three four")
        XCTAssertFalse(self.queue.sync { self.transcripts.contains("ours too") || self.transcripts.contains("uno dos tres") })
        XCTAssertEqual(self.replacements, [])
        XCTAssertEqual(self.finished, [])
    }

    /// tinyasr has as many words as the stand-in shows: its text replaces the stand-in's in one piece, the stand-in
    /// goes, and from then on tinyasr writes alone (Apple's late updates no longer count).
    func testTheSwapComesInOnePieceWhenTinyASRHasAsManyWords() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        self.queue.sync {
            tinyASR.callbacks.update(fakeTranscript("uno", "dos", seconds: 1.0))
        }
        XCTAssertEqual(self.replacements, [])
        self.queue.sync {
            tinyASR.callbacks.update(DictationTranscript(finalized: "uno dos tres", volatile: ""))
        }
        XCTAssertEqual(self.replacements, ["uno dos tres"])
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "uno dos tres")
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 1)
        XCTAssertEqual(self.standInEvents, [.asking, .writing, .none])
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        XCTAssertEqual(self.queue.sync { standIn.totalAppended }, 32000)
        XCTAssertEqual(self.queue.sync { tinyASR.totalAppended }, 48000)
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple late", volatile: ""))
            tinyASR.callbacks.update(DictationTranscript(finalized: "uno dos tres cuatro", volatile: ""))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "uno dos tres cuatro")
        XCTAssertFalse(self.queue.sync { self.transcripts.contains("apple late") })
        XCTAssertEqual(self.replacements, ["uno dos tres"])
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["live es"])
        XCTAssertEqual(standIn.finishCalls, 0)
        XCTAssertEqual(tinyASR.finishCalls, 1)
    }

    /// tinyasr has heard the capture up to the hand-over (its last word ends there, all of it consumed), but the person
    /// went on speaking meanwhile and it hasn't heard that yet: no swap, which would shorten the text shown.
    func testNoSwapWhileTinyASRIsAtTheHandOverButBehindTheLiveAudio() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        // 2 s more of speech during the replay: 64000 samples now, the hand-over at 32000.
        self.feed(coordinator, DictationCoordinatorTests.speech(2.0))
        self.queue.sync {
            tinyASR.callbacks.update(DictationCoordinatorTests.word("ours", 1.2, 2.0))
            tinyASR.callbacks.consumed?(32000)
        }
        XCTAssertEqual(self.replacements, [])
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words three")
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 0)
        XCTAssertEqual(self.standInEvents, [.asking, .writing])
        // Still over a second behind the live audio.
        self.queue.sync {
            tinyASR.callbacks.consumed?(64000 - 16000)
        }
        XCTAssertEqual(self.replacements, [])
    }

    /// Mid-speech, fewer words than the stand-in shows never swap, however little of the live audio tinyasr has left to
    /// hear: its text lags what it has heard, and the swap would shrink the text shown. As many words still swap.
    func testNoBacklogSwapMidSpeech() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        // 64000 samples, speaking to the end.
        self.feed(coordinator, DictationCoordinatorTests.speech(2.0))
        self.queue.sync {
            tinyASR.callbacks.update(fakeTranscript("uno", "dos", seconds: 3.4))
            tinyASR.callbacks.consumed?(64000 - 4000)
        }
        XCTAssertEqual(self.replacements, [])
        self.queue.sync {
            tinyASR.callbacks.consumed?(64000)
        }
        XCTAssertEqual(self.replacements, [])
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 0)
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words three")
        self.queue.sync {
            tinyASR.callbacks.update(DictationTranscript(finalized: "uno dos tres", volatile: ""))
        }
        XCTAssertEqual(self.replacements, ["uno dos tres"])
    }

    /// Fewer words than the stand-in shows swap in a pause (the trim's silence after speech at least `catchUpPause`,
    /// 0.4 s) that tinyasr has heard into, with less than the allowance (1 s) of the live audio left to hear.
    func testTheBacklogSwapComesInAPauseTinyASRHasHeard() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        // Speech to 64000, then 0.3 s of silence: about 0.06 s past the trim's margin, no pause yet.
        self.feed(coordinator, DictationCoordinatorTests.speech(2.0))
        self.feed(coordinator, DictationCoordinatorTests.silence(0.3))
        self.queue.sync {
            tinyASR.callbacks.update(fakeTranscript("uno", "dos", seconds: 3.4))
            tinyASR.callbacks.consumed?(68800 - 1000)
        }
        XCTAssertEqual(self.replacements, [])
        // 0.5 s more (76800): a pause of about 0.57 s, but tinyasr has heard only to 0.75 s before the live end, not
        // into it.
        self.feed(coordinator, DictationCoordinatorTests.silence(0.5))
        self.queue.sync {
            tinyASR.callbacks.consumed?(76800 - 12000)
        }
        XCTAssertEqual(self.replacements, [])
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 0)
        self.queue.sync {
            tinyASR.callbacks.consumed?(76800 - 4000)
        }
        XCTAssertEqual(self.replacements, ["uno dos"])
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 1)
        XCTAssertEqual(self.standInEvents, [.asking, .writing, .none])
    }

    /// A long silence after the hand-over: tinyasr's text doesn't change (no update, its last word stays far behind the
    /// live end), but it gets through the audio, and that alone swaps.
    func testALongSilenceAfterTheHandOverStillSwaps() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        self.queue.sync {
            tinyASR.callbacks.update(fakeTranscript("uno", "dos", seconds: 1.8))
        }
        self.feed(coordinator, DictationCoordinatorTests.silence(5.0))
        self.queue.sync {
            tinyASR.callbacks.consumed?(32000)
        }
        XCTAssertEqual(self.replacements, [])
        self.queue.sync {
            tinyASR.callbacks.consumed?(112000)
        }
        XCTAssertEqual(self.replacements, ["uno dos"])
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "uno dos")
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 1)
    }

    /// Heard to within the allowance in a pause but nothing written: not caught up (it may still be decoding); the
    /// stand-in's text stays until tinyasr writes, has as many words, or ends.
    func testABacklogUnderTheAllowanceWithNothingWrittenWaits() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        // A pause of about 0.78 s, all of it heard.
        self.feed(coordinator, DictationCoordinatorTests.silence(1.0))
        self.queue.sync {
            tinyASR.callbacks.consumed?(48000)
        }
        XCTAssertEqual(self.replacements, [])
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 0)
        self.queue.sync {
            tinyASR.callbacks.update(DictationTranscript(finalized: "uno", volatile: ""))
        }
        XCTAssertEqual(self.replacements, ["uno"])
    }

    /// A stop during the catch-up with tinyasr's backlog at most `stopCatchUpAllowance` (1.5 s; here exactly) waits for
    /// tinyasr (it always answers its finish): not for the stand-in's no-answer timeout, nor for the stand-in's end. Its
    /// final text then replaces the stand-in's in one piece, before the end.
    func testAStopDuringTheCatchUpWaitsForTinyASRAndShowsItsText() {
        self.downloading = [self.esitpt.name]
        self.completesOnFinish = false
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, noAnswerTimeout: 0.2, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        self.queue.sync {
            tinyASR.callbacks.update(DictationCoordinatorTests.word("uno", 0.0, 0.5))
            tinyASR.callbacks.consumed?(32000 - 24000)
            coordinator.finish()
        }
        XCTAssertEqual(self.queue.sync { tinyASR.finishCalls }, 1)
        XCTAssertEqual(self.queue.sync { standIn.finishCalls }, 0)
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 1)
        self.queue.sync {
            standIn.callbacks.completed()
        }
        usleep(500000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words three")
        self.queue.sync {
            tinyASR.callbacks.update(fakeTranscript("uno", "dos", seconds: 1.0))
            tinyASR.callbacks.completed()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.replacements, ["uno dos"])
        XCTAssertEqual(self.finished, ["uno dos"])
        XCTAssertEqual(self.failures, [])
    }

    /// A stop during the catch-up with tinyasr further behind than `stopCatchUpAllowance` (by one sample): the stop
    /// comes first, as before the pack (the user's decision): the stand-in finishes and its text is final; the pack's
    /// recognizer is cancelled for this dictation, and nothing it still posts counts. Edit, Enhance or Send then don't
    /// wait for tinyasr's replay, nor take a text that was never shown.
    func testAStopDuringTheCatchUpFarBehindEndsOnTheStandInsText() {
        self.downloading = [self.esitpt.name]
        self.completesOnFinish = false
        self.standInsComplete = false
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, noAnswerTimeout: 2.0, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        self.queue.sync {
            tinyASR.callbacks.update(DictationCoordinatorTests.word("uno", 0.0, 0.5))
            tinyASR.callbacks.consumed?(32000 - 24001)
            coordinator.finish()
        }
        XCTAssertEqual(self.queue.sync { tinyASR.finishCalls }, 0)
        XCTAssertEqual(self.queue.sync { tinyASR.cancelCalls }, 1)
        XCTAssertEqual(self.queue.sync { standIn.finishCalls }, 1)
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 0)
        // Late words from the cancelled pack's recognizer change nothing, nor does its end.
        self.queue.sync {
            tinyASR.callbacks.update(fakeTranscript("uno", "dos", seconds: 1.0))
            tinyASR.callbacks.consumed?(32000)
            tinyASR.callbacks.completed()
        }
        usleep(200000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words three")
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple words three four", volatile: ""))
            standIn.callbacks.completed()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["apple words three four"])
        XCTAssertEqual(self.replacements, [])
        XCTAssertFalse(self.transcripts.contains("uno dos"))
        XCTAssertEqual(self.failures, [])
    }

    /// The stand-in ended during the catch-up before the stop (the pack's recognizer already writes alone, its text
    /// held): the stop waits for tinyasr whatever its backlog, since the stand-in's text stops where Apple did.
    func testAStopAfterTheStandInEndedDuringTheCatchUpWaitsForTinyASR() {
        self.downloading = [self.esitpt.name]
        self.completesOnFinish = false
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        self.queue.sync {
            standIn.callbacks.completed()
        }
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        XCTAssertEqual(self.queue.sync { tinyASR.finishCalls }, 1)
        XCTAssertEqual(self.queue.sync { tinyASR.cancelCalls }, 0)
        XCTAssertEqual(self.queue.sync { tinyASR.totalAppended }, 48000)
        self.queue.sync {
            tinyASR.callbacks.update(DictationTranscript(finalized: "uno dos tres cuatro", volatile: ""))
            tinyASR.callbacks.completed()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["uno dos tres cuatro"])
        XCTAssertEqual(self.replacements, ["uno dos tres cuatro"])
    }

    /// tinyasr fails during the catch-up, before the stop: its text was never shown, and the stand-in writes on to the
    /// end, as when the pack can't be had.
    func testTinyASRFailingDuringTheCatchUpLeavesTheStandInWriting() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (standIn, tinyASR) = self.handOver(coordinator)
        self.queue.sync {
            tinyASR.callbacks.update(DictationCoordinatorTests.word("uno", 0.0, 0.5))
            tinyASR.callbacks.failed()
        }
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.finished, [])
        self.feed(coordinator, DictationCoordinatorTests.speech(0.5))
        XCTAssertEqual(self.queue.sync { standIn.totalAppended }, 40000)
        XCTAssertEqual(self.queue.sync { tinyASR.totalAppended }, 32000)
        XCTAssertEqual(self.queue.sync { tinyASR.cancelCalls }, 1)
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple words three four", volatile: ""))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "apple words three four")
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["apple es"])
        XCTAssertEqual(standIn.finishCalls, 1)
        XCTAssertEqual(self.replacements, [])
        XCTAssertFalse(self.transcripts.contains("uno"))
    }

    /// tinyasr fails after a stop during the catch-up: the stand-in's text is the result.
    func testTinyASRFailingAfterAStopDuringTheCatchUpKeepsTheStandInsText() {
        self.downloading = [self.esitpt.name]
        self.completesOnFinish = false
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        let (_, tinyASR) = self.handOver(coordinator)
        self.queue.sync {
            tinyASR.callbacks.consumed?(32000 - 16000)
            coordinator.finish()
        }
        XCTAssertEqual(self.queue.sync { tinyASR.finishCalls }, 1)
        self.queue.sync {
            tinyASR.callbacks.failed()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["apple words three"])
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.replacements, [])
    }

    /// The pack arrives before the stand-in has written anything: nothing to keep up with, tinyasr takes over at once.
    func testTheHandOverBeforeTheStandInWroteIsImmediate() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.0))
        self.waitUntil { self.standIns.count == 1 }
        let standIn = self.standIns[0]
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { self.made.count == 1 }
        let tinyASR = self.made[0]
        XCTAssertEqual(self.queue.sync { standIn.cancelCalls }, 1)
        XCTAssertEqual(self.standInEvents, [.asking, .writing, .none])
        self.queue.sync {
            tinyASR.callbacks.update(DictationTranscript(finalized: "uno", volatile: ""))
        }
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "uno")
        XCTAssertEqual(self.replacements, [])
    }

    /// The caught-up rule alone: as many words as shown (anywhere); or something written, in a pause of at least
    /// `minimumPause` that tinyasr has heard into, with less than the allowance of the live audio left unheard (a word's
    /// end doesn't count).
    func testCaughtUpRule() {
        let second = 16000
        let pause = 6400
        func caughtUp(_ transcript: DictationTranscript?, _ shownText: String, unheard: Int, pauseSamples: Int) -> Bool {
            return DictationCoordinator.hasCaughtUp(transcript, shownText: shownText, unheardSamples: unheard, pauseSamples: pauseSamples, allowance: second, minimumPause: pause)
        }
        let two = DictationTranscript(finalized: "a b", volatile: "")
        // As many words: mid-speech too, whatever the backlog.
        XCTAssertTrue(caughtUp(DictationTranscript(finalized: "a b", volatile: " c"), "x y z", unheard: 10 * second, pauseSamples: 0))
        XCTAssertTrue(caughtUp(DictationTranscript(finalized: "", volatile: ""), "  ", unheard: 10 * second, pauseSamples: 0))
        XCTAssertTrue(caughtUp(nil, "", unheard: 10 * second, pauseSamples: 0))
        // Fewer words mid-speech, or in a pause shorter than the minimum: never, all of it heard or not.
        XCTAssertFalse(caughtUp(two, "x y z", unheard: 0, pauseSamples: 0))
        XCTAssertFalse(caughtUp(two, " x  y\nz ", unheard: 0, pauseSamples: pause - 1))
        // In a pause heard into, under the allowance.
        XCTAssertTrue(caughtUp(two, "x y z", unheard: 1000, pauseSamples: pause))
        XCTAssertTrue(caughtUp(two, "x y z", unheard: second - 1, pauseSamples: 10 * second))
        XCTAssertFalse(caughtUp(two, "x y z", unheard: second, pauseSamples: 10 * second))
        // A pause tinyasr hasn't heard into: the last words said may not be in its text yet.
        XCTAssertFalse(caughtUp(two, "x y z", unheard: pause + 100, pauseSamples: pause + 100))
        // Nothing written: never by the backlog.
        XCTAssertFalse(caughtUp(nil, "x", unheard: 0, pauseSamples: 10 * second))
        XCTAssertFalse(caughtUp(DictationTranscript(finalized: " ", volatile: ""), "x", unheard: 0, pauseSamples: 10 * second))
        XCTAssertFalse(caughtUp(DictationCoordinatorTests.word("a", 4.0, 5.0), "x y z", unheard: 2 * second, pauseSamples: 10 * second))
    }

    /// A stop before the pack: Apple's text is final, with no wait for the download (which goes on: its make isn't
    /// cancelled). The no-answer timeout applies; a pack arriving meanwhile doesn't take over.
    func testAStopBeforeThePackEndsOnTheStandInsText() {
        self.downloading = [self.esitpt.name]
        self.standInsComplete = false
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, noAnswerTimeout: 0.4, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.waitUntil { self.standIns.count == 1 }
        let standIn = self.standIns[0]
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple words", volatile: ""))
            coordinator.finish()
        }
        XCTAssertEqual(self.queue.sync { standIn.finishCalls }, 1)
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["apple words"])
        XCTAssertFalse(self.makeEvents.contains("cancel es"), "\(self.makeEvents)")
        XCTAssertEqual(self.made.count, 1)
        XCTAssertEqual(self.made.first?.cancelCalls, 1)
        XCTAssertEqual(self.made.first?.totalAppended, 0)
        XCTAssertEqual(self.failures, [])
    }

    /// The pack can't be had: the stand-in goes on to the end and its text is final; no way back to the route that
    /// worked.
    func testAFailedDownloadLeavesTheStandInWritingToTheEnd() {
        self.downloading = [self.esitpt.name]
        self.failingRoutes = ["es"]
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.standInLanguages, ["es"])
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.routes, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.standInEvents, [.asking, .writing])
        XCTAssertEqual(self.queue.sync { self.standIns[0].totalAppended }, 64000)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["apple es"])
        XCTAssertEqual(self.failures, [])
    }

    /// No stand-in maker: a stop waits for the pack, as before.
    func testWithoutAStandInMakerTheStopWaitsForThePack() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        usleep(300000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["live es"])
        XCTAssertEqual(self.made.first?.totalAppended, 16000)
        XCTAssertEqual(self.standInEvents, [])
    }

    /// The maker refuses (permission denied, no on-device model): the pack is waited for, as before, and the stand-in
    /// isn't asked for again for that language. Russian on en-ru-uk [en] is a switch to en-ru-uk [ru] (one language per
    /// route since 2026-11-24), whose make waits for the same download; the starting route's is cancelled, so the pack
    /// that lands is Russian's.
    func testARefusedStandInKeepsTheWaitAndIsNotAskedAgain() {
        self.downloading = [self.enru.name]
        self.refusesStandIn = true
        let identifier = FakeIdentifier { call, _ in call >= 1 ? ["ru": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(5.5))
        XCTAssertEqual(identifier.windows.count, 3)
        XCTAssertEqual(self.makeEvents, ["make en", "make ru", "cancel en"])
        XCTAssertEqual(self.standInLanguages, ["ru"])
        XCTAssertEqual(self.standInEvents, [.asking, .none])
        XCTAssertFalse(self.queue.sync { coordinator.isStandingIn })
        self.queue.sync {
            coordinator.finish()
        }
        usleep(300000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        let held = self.heldMakes
        XCTAssertEqual(held.count, 2)
        self.queue.sync {
            held[1]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["live ru"])
        XCTAssertEqual(self.made.first?.route, .pack(self.enru, languages: ["ru"]))
        XCTAssertEqual(self.made.first?.totalAppended, 88000)
    }

    /// A second switch while a stand-in writes: the stand-in and the make it stood in for are cancelled; the new
    /// route's pack downloads too, so a stand-in in the new language hears the whole capture again. The line stays
    /// hidden throughout.
    func testASecondSwitchWhileAStandInWritesStandsInAnew() {
        self.downloading = [self.enru.name, self.esitpt.name]
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["es": 0.9, "en": 0.1]
            case 2:
                return ["ru": 0.9, "es": 0.1]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.waitUntil { self.standIns.count == 1 }
        let first = self.standIns[0]
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standIns.count == 2 }
        XCTAssertEqual(self.standInLanguages, ["es", "ru"])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.esitpt, languages: ["es"]), .pack(self.enru, languages: ["ru"])])
        XCTAssertTrue(self.makeEvents.contains("cancel es"), "\(self.makeEvents)")
        XCTAssertEqual(self.queue.sync { first.cancelCalls }, 1)
        let second = self.standIns[1]
        XCTAssertEqual(self.queue.sync { second.totalAppended }, 88000)
        XCTAssertLessThan(self.queue.sync { first.totalAppended }, 88000)
        XCTAssertEqual(self.standInEvents, [.asking, .writing, .asking, .writing])
        self.queue.sync {
            first.callbacks.update(DictationTranscript(finalized: "apple old", volatile: ""))
        }
        XCTAssertFalse(self.queue.sync { self.transcripts.contains("apple old") })
        // The Russian pack arrives: the hand-over.
        let held = self.heldMakes
        XCTAssertEqual(held.count, 3)
        self.queue.sync {
            held[2]()
        }
        self.waitUntil { self.made.count == 1 }
        XCTAssertEqual(self.made[0].route, .pack(self.enru, languages: ["ru"]))
        XCTAssertEqual(self.queue.sync { self.made[0].totalAppended }, 88000)
        XCTAssertEqual(self.queue.sync { second.cancelCalls }, 1)
        XCTAssertEqual(self.standInEvents, [.asking, .writing, .asking, .writing, .none])
    }

    /// Apple's recognizer fails before the stop: it is dropped (not asked for again), the text stays, and the pack is
    /// waited for, as before.
    func testAStandInThatFailsLeavesTheDictationToThePack() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.waitUntil { self.standIns.count == 1 }
        let standIn = self.standIns[0]
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple words", volatile: ""))
            standIn.callbacks.failed()
        }
        self.feed(coordinator, DictationCoordinatorTests.speech(0.5))
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.finished, [])
        XCTAssertEqual(self.standInEvents, [.asking, .writing, .none])
        XCTAssertEqual(self.standInLanguages, ["es"])
        XCTAssertEqual(self.queue.sync { standIn.totalAppended }, 16000)
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { self.made.count == 1 }
        XCTAssertEqual(self.queue.sync { self.made[0].totalAppended }, 24000)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["live es"])
    }

    /// After the stop, Apple's recognizer fails having written nothing while the pack is still coming: the pack writes,
    /// as without a stand-in (the no-answer timer armed for Apple's doesn't end it meanwhile).
    func testAStandInThatFailsEmptyAfterTheStopLeavesItToThePack() {
        self.downloading = [self.esitpt.name]
        self.standInsComplete = false
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, noAnswerTimeout: 0.3, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.waitUntil { self.standIns.count == 1 }
        let standIn = self.standIns[0]
        self.queue.sync {
            coordinator.finish()
        }
        XCTAssertEqual(self.queue.sync { standIn.finishCalls }, 1)
        self.queue.sync {
            standIn.callbacks.failed()
        }
        usleep(500000)
        XCTAssertEqual(self.queue.sync { self.failures }, [])
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        XCTAssertEqual(self.standInEvents, [.asking, .writing, .none])
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["live es"])
        XCTAssertEqual(self.made.first?.totalAppended, 16000)
        XCTAssertEqual(self.failures, [])
    }

    /// A stop while the stand-in is still being made (Apple's model being checked): whichever comes first writes.
    /// Here Apple's: it hears the whole capture and finishes at once.
    func testAStopWhileTheStandInIsBeingMadeWaitsForIt() {
        self.downloading = [self.esitpt.name]
        self.holdStandIns = true
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        usleep(200000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        XCTAssertEqual(self.standInEvents, [.asking])
        let heldStandIns = self.heldStandIns
        XCTAssertEqual(heldStandIns.count, 1)
        self.queue.sync {
            heldStandIns[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["apple es"])
        XCTAssertEqual(self.standIns.first?.totalAppended, 16000)
        XCTAssertEqual(self.standIns.first?.finishCalls, 1)
    }

    // MARK: - Stand-in fix pass (the review of 2026-11-18)

    /// Auto-Detect off with several enabled languages and no identifier: the route is the first of them alone (one
    /// language per route since 2026-11-24; the app gives the coordinator an identifier restricted to them then, so this
    /// is the case without one), so its language is known and Apple stands in for it while the pack downloads, as for a
    /// fixed language. Before, the route wrote each of them (en-ru-uk [en, ru]) and Apple's would write only one: no
    /// stand-in (this test was `testAutoDetectOffWithSeveralLanguagesHasNoStandIn`).
    func testAutoDetectOffWithSeveralLanguagesStandsInForTheFirst() {
        self.downloading = [self.enru.name]
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: nil, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"])])
        XCTAssertEqual(self.standInLanguages, ["en"])
        XCTAssertEqual(self.standInEvents, [.asking, .writing])
        XCTAssertTrue(self.queue.sync { coordinator.isStandingIn })
        XCTAssertEqual(self.queue.sync { self.standIns[0].totalAppended }, 16000)
    }

    /// After the stop, the pack lands before the stand-in has written anything (and it never does): the pack writes,
    /// hearing the whole capture, rather than nothing. Apple's late text doesn't count.
    func testAPackAfterTheStopWritesWhenTheStandInWroteNothing() {
        self.downloading = [self.esitpt.name]
        self.standInsComplete = false
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, noAnswerTimeout: 0.5, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.waitUntil { self.standIns.count == 1 }
        let standIn = self.standIns[0]
        self.queue.sync {
            coordinator.finish()
        }
        XCTAssertEqual(self.queue.sync { standIn.finishCalls }, 1)
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        self.queue.sync {
            standIn.callbacks.update(DictationTranscript(finalized: "apple late", volatile: ""))
        }
        usleep(700000)
        XCTAssertEqual(self.queue.sync { self.finished }, ["live es"])
        XCTAssertEqual(self.made.first?.totalAppended, 16000)
        XCTAssertEqual(standIn.cancelCalls, 1)
        XCTAssertFalse(self.transcripts.contains("apple late"))
        XCTAssertEqual(self.failures, [])
    }

    /// The same when the text shown is an earlier route's (tinyasr's English before a switch to the downloading
    /// Spanish pack), not the stand-in's: the stand-in wrote nothing, so the pack writes.
    func testAPackAfterTheStopWritesWhenOnlyAnEarlierRouteWrote() {
        self.downloading = [self.esitpt.name]
        self.standInsComplete = false
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, noAnswerTimeout: 0.5, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.waitUntil { self.made.count == 1 }
        let english = self.made[0]
        self.queue.sync {
            english.callbacks.update(DictationTranscript(finalized: "hello there", volatile: ""))
        }
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.standInLanguages, ["es"])
        XCTAssertEqual(self.queue.sync { self.transcripts.last }, "hello there")
        self.queue.sync {
            coordinator.finish()
        }
        let held = self.heldMakes
        XCTAssertEqual(held.count, 1)
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["live es"])
        XCTAssertEqual(self.made.count, 2)
        XCTAssertEqual(self.made.last?.totalAppended, 48000)
    }

    /// A language whose stand-in Apple doesn't run on this phone (remembered for the launch): not asked for, and the
    /// line is never hidden for it; the pack is waited for.
    func testARuledOutLanguageIsNotAskedForAndHidesNoLine() {
        self.downloading = [self.esitpt.name]
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true, standInsRuledOut: ["es"])
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        usleep(300000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        XCTAssertEqual(self.standInLanguages, [])
        XCTAssertEqual(self.standInEvents, [])
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["live es"])
    }

    // MARK: - Stand-in fix pass 2 (the review of the fix pass, 2026-11-18)

    /// Nothing downloads: the languages ruled out for a stand-in (the session reads Speech Recognition's status for them
    /// on the main queue) are never read.
    func testTheRuledOutLanguagesAreNotReadWithoutADownload() {
        let coordinator = self.makeCoordinator(candidates: ["es"], identifier: nil, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.ruledOutReads, 0)
        XCTAssertEqual(self.standInLanguages, [])
    }

    /// A pack that downloads: they are read when a stand-in is first considered (a pack downloads and the language is
    /// known), once in the dictation, a second stand-in included.
    func testTheRuledOutLanguagesAreReadOnceWhenAStandInIsFirstConsidered() {
        self.downloading = [self.enru.name, self.esitpt.name]
        let identifier = FakeIdentifier { call, _ in
            switch call {
            case 1:
                return ["es": 0.9, "en": 0.1]
            case 2:
                return ["ru": 0.9, "es": 0.1]
            default:
                return DictationCoordinatorTests.unsure
            }
        }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        // The starting pack downloads, but no language is known yet.
        XCTAssertEqual(self.makeRoutes.count, 1)
        XCTAssertEqual(self.ruledOutReads, 0)
        self.feed(coordinator, DictationCoordinatorTests.speech(1.5))
        self.waitUntil { self.standIns.count == 1 }
        XCTAssertEqual(self.ruledOutReads, 1)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standIns.count == 2 }
        XCTAssertEqual(self.ruledOutReads, 1)
    }

    // MARK: - The stop's verdict reported, a cancel during its pass, the stand-in's make limit (the review of Force SpeechAnalyzer)

    /// The user, 2026-11-25 ("My transcriptions flipped to Russian several times, yet the next one is still started in
    /// English"): a real language the stop is sure of at its own bar (es 0.65 after 3 s, over 0.60) is remembered once
    /// its pass writes, as one sure during the recording is; under the live bar (0.75) it wasn't (overturned ruling (c)).
    func testTheStopsVerdictAtItsBarIsReportedWhenThePassWrites() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["es": 0.65, "en": 0.35] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["file es"])
        XCTAssertEqual(self.confirmed, ["es"])
        XCTAssertEqual(self.queue.sync { coordinator.language }, "es")
    }

    /// Sure at the live bar (es 0.8 after 3 s) and the pass wrote: reported.
    func testTheStopsVerdictAtTheLiveBarIsReportedWhenThePassWrites() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["es": 0.8, "en": 0.2] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["file es"])
        XCTAssertEqual(self.confirmed, ["es"])
    }

    /// Sure at the stop, but the pass wrote nothing (its pack isn't on the device): not reported, and `language` doesn't
    /// claim it (the live text, English's, stays). Under the live bar too (es 0.65).
    func testTheStopsVerdictIsNotReportedWhenThePassWritesNothing() {
        self.fileWritesNothing = true
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["es": 0.65, "en": 0.35] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["es"])])
        XCTAssertEqual(self.finished, ["live en"])
        XCTAssertEqual(self.confirmed, [])
        XCTAssertNil(self.queue.sync { coordinator.confirmedLanguage })
        XCTAssertEqual(self.queue.sync { coordinator.language }, "en")
    }

    /// Sure at the live bar on the route already (en on en-ru-uk [en]): no pass, reported. One language per route since
    /// 2026-11-24: Russian there would be another route, and its pass would run.
    func testTheStopsVerdictOnTheSameRouteIsReported() {
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["en": 0.8, "ru": 0.2] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.fileRoutes.count, 0)
        XCTAssertEqual(self.confirmed, ["en"])
    }

    /// The review's M5: a cancel during the stop's pass cancels the pass, and nothing finishes.
    func testACancelDuringTheStopsPassCancelsIt() {
        self.holdFilePasses = true
        let identifier = FakeIdentifier { call, _ in call >= 2 ? ["es": 0.8, "en": 0.2] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier)
        self.feed(coordinator, DictationCoordinatorTests.speech(3.0))
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { self.fileRoutes.count == 1 }
        XCTAssertEqual(self.fileRoutes.map { $0.0 }, [.pack(self.esitpt, languages: ["es"])])
        self.queue.sync {
            coordinator.cancel()
        }
        XCTAssertEqual(self.fileCancels, 1)
        self.queue.sync {
            for pass in self.heldFilePasses {
                pass()
            }
        }
        usleep(100000)
        XCTAssertEqual(self.queue.sync { self.finished }, [])
        XCTAssertEqual(self.confirmed, [])
    }

    /// The review's I3, the stand-in: Apple's stand-in whose making never answers is taken as refused at
    /// `standInMakeTimeout`. A pack whose download failed meanwhile then doesn't leave the stop waiting forever: the
    /// dictation goes back to the route that worked, as without a stand-in. Its late answer is let go.
    func testAStandInMakeThatNeverAnswersIsTakenAsRefused() {
        self.downloading = [self.esitpt.name]
        self.failingRoutes = ["es"]
        self.holdStandIns = true
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true, standInMakeTimeout: 0.3)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standInLanguages == ["es"] }
        let held = self.heldMakes
        self.queue.sync {
            // The pack's download fails while the stand-in is being made; then the stop.
            held[0]()
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty || !self.failures.isEmpty }
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.finished, ["live en"])
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.esitpt, languages: ["es"]), .pack(self.enru, languages: ["en"])])
        XCTAssertTrue(self.logs.contains(where: { $0.contains("not made in 0.3 s") }), "\(self.logs)")
        self.queue.sync {
            for make in self.heldStandIns {
                make()
            }
        }
        self.waitUntil { self.standIns.count == 1 && self.standIns[0].cancelCalls == 1 }
    }

    // MARK: - The stand-in's late answer (the review of the flag's fix pass)

    // M-a (overturning the stand-in's limit): `standInMakeTimeout` gives up on the stand-in only when something waits on
    // it (a pack whose make failed meanwhile, or the stop); otherwise one that answers late is still used.

    /// Past the limit with nothing waiting (the pack still downloads, no stop), the late stand-in writes, and its
    /// language isn't refused.
    func testALateStandInIsUsedWhenNothingWaitsOnIt() {
        self.downloading = [self.esitpt.name]
        self.holdStandIns = true
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true, standInMakeTimeout: 0.2)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standInLanguages == ["es"] }
        self.waitUntil { self.logs.contains(where: { $0.contains("not made in 0.2 s") }) }
        self.queue.sync {
            for make in self.heldStandIns {
                make()
            }
        }
        self.waitUntil { self.standIns.count == 1 }
        self.queue.sync {
        }
        XCTAssertTrue(self.queue.sync { coordinator.isStandingIn })
        XCTAssertEqual(self.standIns.first?.cancelCalls, 0)
        XCTAssertEqual(self.standIns.first?.totalAppended, 40000)
        // The line (the review of fix pass 2, M4): asked for, shown at the limit as after a refusal, hidden once it
        // writes.
        XCTAssertEqual(self.standInEvents, [.asking, .none, .writing])
        XCTAssertFalse(self.logs.contains(where: { $0.contains("taken as refused") }), "\(self.logs)")
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.finished, ["apple es"])
    }

    /// Past the limit with nothing waiting, then the stop: it gives up on the stand-in at once (it never answers) and
    /// waits for the pack, which writes.
    func testAStopAfterTheLimitGivesUpOnAStandInThatNeverAnswers() {
        self.downloading = [self.esitpt.name]
        self.holdStandIns = true
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true, standInMakeTimeout: 0.2)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standInLanguages == ["es"] }
        self.waitUntil { self.logs.contains(where: { $0.contains("not made in 0.2 s") }) }
        self.queue.sync {
            coordinator.finish()
        }
        // The stop gives up on it before the pack lands (the review of fix pass 2, M2: the line is `none` from the
        // limit already, so only the log tells it; without that, the pack landing would end the wait anyway).
        self.waitUntil { self.logs.contains(where: { $0.contains("the stop waits on it: given up on") }) }
        XCTAssertEqual(self.queue.sync { coordinator.standInState }, DictationCoordinator.StandInState.none)
        let held = self.heldMakes
        XCTAssertEqual(held.count, 1)
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { !self.finished.isEmpty }
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.finished, ["live es"])
        self.queue.sync {
            for make in self.heldStandIns {
                make()
            }
        }
        self.waitUntil { self.standIns.count == 1 && self.standIns[0].cancelCalls == 1 }
    }

    /// Past the limit with nothing waiting, then the pack's download fails: it gives up on the stand-in at once and goes
    /// back to the route that worked, as without a stand-in.
    func testAPackFailingAfterTheLimitGivesUpOnTheStandIn() {
        self.downloading = [self.esitpt.name]
        self.failingRoutes = ["es"]
        self.holdStandIns = true
        let identifier = FakeIdentifier { call, _ in call == 1 ? ["es": 0.9, "en": 0.1] : DictationCoordinatorTests.unsure }
        let coordinator = self.makeCoordinator(candidates: ["en", "ru"], identifier: identifier, standIn: true, standInMakeTimeout: 0.2)
        self.feed(coordinator, DictationCoordinatorTests.speech(2.5))
        self.waitUntil { self.standInLanguages == ["es"] }
        self.waitUntil { self.logs.contains(where: { $0.contains("not made in 0.2 s") }) }
        let held = self.heldMakes
        self.queue.sync {
            held[0]()
        }
        self.waitUntil { self.made.count == 2 }
        XCTAssertEqual(self.makeRoutes, [.pack(self.enru, languages: ["en"]), .pack(self.esitpt, languages: ["es"]), .pack(self.enru, languages: ["en"])])
        XCTAssertEqual(self.queue.sync { coordinator.standInState }, DictationCoordinator.StandInState.none)
        self.queue.sync {
            coordinator.finish()
        }
        self.waitUntil { !self.finished.isEmpty || !self.failures.isEmpty }
        XCTAssertEqual(self.failures, [])
        XCTAssertEqual(self.finished, ["live en"])
    }
}
