import Foundation
import XCTest
import ChatInputDictationEngine

/// Whole dictations on the real models, as the integration guide runs them (§7.1): recognition starts at once on the
/// starting route, tinylid's verdicts confirm or switch it, the stop may run one full-context pass. The clips are fed
/// in 100 ms chunks, paced on the verdicts the way live audio would be.
final class DictationReplayTests: XCTestCase {
    private struct Outcome {
        var routes: [SpeechRoute] = []
        var confirmed: [String] = []
        var text: String?
        var transcript: DictationTranscript?
        var failure: DictationFailure?
        var logs: [String] = []
        /// The coordinator's route when it finished.
        var route: SpeechRoute?
        /// The end of the last finalized word shown (seconds of the capture).
        var lastFinalWordEnd: Double = 0.0
    }

    /// How far a recognizer the feed keeps in step with has got (`lockstep`): the audio it was given and the audio it
    /// got through (tinyasr reports it after every piece, on the coordinator's queue, after that piece's text).
    private final class LockstepProgress {
        private let lock = NSLock()
        private var given = 0
        private var consumed = 0
        private var cancelled = false

        func gave(_ count: Int) {
            self.lock.lock()
            self.given += count
            self.lock.unlock()
        }

        func got(_ count: Int) {
            self.lock.lock()
            self.consumed = count
            self.lock.unlock()
        }

        func cancel() {
            self.lock.lock()
            self.cancelled = true
            self.lock.unlock()
        }

        var isCaughtUp: Bool {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return self.cancelled || self.consumed >= self.given
        }
    }

    /// A tinyasr recognizer whose progress the feed watches (`lockstep`).
    private final class LockstepRecognizer: DictationRecognizing {
        private let inner: DictationRecognizing
        private let progress: LockstepProgress

        init(_ inner: DictationRecognizing, progress: LockstepProgress) {
            self.inner = inner
            self.progress = progress
        }

        var language: String {
            return self.inner.language
        }

        var answersFinish: Bool {
            return self.inner.answersFinish
        }

        func append(_ samples: [Float]) {
            self.progress.gave(samples.count)
            self.inner.append(samples)
        }

        func finish() {
            self.inner.finish()
        }

        func cancel() {
            self.progress.cancel()
            self.inner.cancel()
        }
    }

    /// tinylid's classes, read from the model the tests run.
    private static let tinylidClasses: Set<String> = {
        guard let data = try? Data(contentsOf: TestResources.tinylidModelURL), let model = TinyLIDModel(data: data) else {
            return []
        }
        return Set(model.languages)
    }()

    /// The model's classes are known: `dc720ee`'s 59 languages and `other` (v12 had 15 and no Polish or Arabic).
    func testTheModelsClasses() {
        XCTAssertTrue(DictationReplayTests.tinylidClasses.isSuperset(of: ["en", "ru", "uk", "es", "pt", "ar", "pl", "de", "fr", "id", "ms", "other"]), "\(DictationReplayTests.tinylidClasses.sorted())")
        XCTAssertFalse(DictationReplayTests.tinylidClasses.contains("sw"))
        print("REPLAY tinylid classes: \(DictationReplayTests.tinylidClasses.sorted())")
    }

    /// `system`: what a system recognizer would take (none runs in a test: such a route fails as unavailable).
    /// `otherFallback`: what tinylid's `other` counts for (the session's keyboard or system language).
    /// `caughtUpAt`: offsets into `samples` after which the feed waits until a finalized word shown ends at most 3 s
    /// before it (live audio comes no faster than tinyasr hears it; fed at once, a long recording is still unheard when
    /// a verdict comes). `lockstep`: after every chunk the feed waits until tinyasr has got through all it was given,
    /// and tinyasr runs on the frozen clock (re-decodes paced by the audio alone): live, its words cover the speech
    /// before a turn by the time the turn is decided, and a switch keeps the words shown (unsure ones too) before its
    /// cut, so what is kept depends on how far tinyasr has got: in step, the same every run.
    private func dictate(_ samples: [Float], candidates: [String], system: Set<String> = [], otherFallback: String? = nil, paced: Bool = true, noAnswerTimeout: Double? = nil, downloaded: Set<TinyASRPack> = [], restrictedTo: [String]? = nil, caughtUpAt: [Int] = [], lockstep: Bool = false) -> Outcome {
        let queue = DispatchQueue(label: "DictationReplayTests")
        let store = DictationModelStore(locations: DictationModelStoreTests.embeddedLocations())
        let routing = SpeechRouting(packs: TestResources.allPacks, downloaded: downloaded, candidates: candidates, systemLanguages: system, siblingRule: true)
        var configuration = DictationCoordinator.Configuration(candidates: candidates, routing: routing, otherFallback: otherFallback)
        if let noAnswerTimeout {
            configuration.noAnswerTimeout = noAnswerTimeout
        }
        let progressLock = NSLock()
        var progresses: [LockstepProgress] = []
        let coordinator = DictationCoordinator(configuration: configuration, identifier: TinyLIDIdentifier(store: store, restrictedTo: restrictedTo), makeRecognizer: { route, callbacks, _, completion in
            guard case let .pack(pack, languages) = route else {
                completion(.failure(.unavailable))
                return {}
            }
            guard lockstep else {
                TinyASRRecognizer.make(languages: languages, pack: pack, store: store, beam: 4, callbacks: callbacks, completion: completion)
                return {}
            }
            let progress = LockstepProgress()
            let watched = DictationRecognizerCallbacks(queue: callbacks.queue, update: callbacks.update, completed: callbacks.completed, failed: callbacks.failed, languageChanged: callbacks.languageChanged, consumed: { count in
                progress.got(count)
                callbacks.consumed?(count)
            })
            TinyASRRecognizer.make(languages: languages, pack: pack, store: store, beam: 4, clock: .frozen, callbacks: watched) { result in
                switch result {
                case let .success(recognizer):
                    progressLock.lock()
                    progresses.append(progress)
                    progressLock.unlock()
                    completion(.success(LockstepRecognizer(recognizer, progress: progress)))
                case let .failure(failure):
                    completion(.failure(failure))
                }
            }
            return {}
        }, transcribeFile: { route, samples, completion in
            guard case let .pack(pack, languages) = route else {
                completion(nil)
                return {}
            }
            DispatchQueue.global().async {
                completion(DictationFilePass.run(pack: pack, languages: languages, samples: samples, store: store, beam: 4, isCancelled: { false }))
            }
            return {}
        }, queue: queue)
        var outcome = Outcome()
        let done = self.expectation(description: "finished")
        coordinator.routeChanged = { route in
            outcome.routes.append(route)
        }
        coordinator.languageConfirmed = { language in
            outcome.confirmed.append(language)
        }
        coordinator.transcriptUpdated = { transcript, _ in
            let finalized = (transcript.finalized as NSString).length
            outcome.lastFinalWordEnd = transcript.segments.last(where: { NSMaxRange($0.range) <= finalized })?.end ?? 0.0
        }
        coordinator.finished = { transcript in
            outcome.text = transcript.text
            outcome.transcript = transcript
            done.fulfill()
        }
        coordinator.failed = { failure in
            outcome.failure = failure
            done.fulfill()
        }
        coordinator.log = { line in
            outcome.logs.append(line)
            print("DICTATION \(line)")
        }
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 1600, samples.count)
            let chunk = Array(samples[offset ..< end])
            queue.sync {
                coordinator.append(chunk)
            }
            while paced && queue.sync(execute: { coordinator.isIdentifying }) {
                usleep(1000)
            }
            if caughtUpAt.contains(where: { $0 > offset && $0 <= end }) {
                let deadline = CFAbsoluteTimeGetCurrent() + 60.0
                while queue.sync(execute: { outcome.lastFinalWordEnd }) < Double(end) / 16000.0 - 3.0 && CFAbsoluteTimeGetCurrent() < deadline {
                    usleep(10000)
                }
            }
            if lockstep {
                let deadline = CFAbsoluteTimeGetCurrent() + 60.0
                while CFAbsoluteTimeGetCurrent() < deadline {
                    progressLock.lock()
                    let latest = progresses.last
                    progressLock.unlock()
                    if latest?.isCaughtUp ?? true {
                        break
                    }
                    usleep(1000)
                }
                // Its text, posted before its progress, is in.
                queue.sync {
                }
            }
            offset = end
        }
        queue.sync {
            coordinator.finish()
        }
        self.wait(for: [done], timeout: 120.0)
        let route = queue.sync { coordinator.route }
        var result = queue.sync { outcome }
        result.route = route
        return result
    }

    private static func share(_ text: String, _ isScript: (Unicode.Scalar) -> Bool) -> Double {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else {
            return 0.0
        }
        return Double(letters.filter(isScript).count) / Double(letters.count)
    }

    private static func isCyrillic(_ scalar: Unicode.Scalar) -> Bool {
        return (0x0400 ... 0x04FF).contains(scalar.value)
    }

    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        return (0x0041 ... 0x024F).contains(scalar.value)
    }

    private static func silence(_ seconds: Double) -> [Float] {
        return [Float](repeating: 0.0, count: Int(seconds * 16000.0))
    }

    private static func firstIndex(_ logs: [String], _ prefix: String) -> Int? {
        return logs.firstIndex(where: { $0.hasPrefix(prefix) })
    }

    /// Russian among en/ru: the session starts in English alone (one language per tinyasr session since 2026-11-24;
    /// before, in both); tinylid's sure Russian switches it to en-ru-uk [ru], the same pack, which hears the capture
    /// again (before, Russian was only confirmed on the same route).
    func testRussianClip() {
        let outcome = self.dictate(TestResources.clip("ru.wav"), candidates: ["en", "ru"])
        XCTAssertNil(outcome.failure)
        XCTAssertEqual(outcome.confirmed, ["ru"], "\(outcome.logs)")
        XCTAssertEqual(outcome.routes, [.pack(TestResources.pack("en-ru-uk"), languages: ["ru"])])
        let text = outcome.text ?? ""
        print("TEXT ru: \(text)")
        XCTAssertGreaterThanOrEqual(text.split(separator: " ").count, 5, text)
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(text, DictationReplayTests.isCyrillic), 0.8, text)
    }

    /// Ukrainian speech, keyboards en and ru, Auto-Detect: Ukrainian is left out of tinylid's list (close to Russian, both
    /// on en-ru-uk), so it is written in Russian (the user, 2026-11-26).
    func testUkrainianWithARussianKeyboardIsWrittenInRussian() throws {
        let lid = try XCTUnwrap(TinyLIDModel(data: try Data(contentsOf: TestResources.tinylidModelURL)))
        // Every pack is on the device here, as the replays run them: en-ru-uk brings Ukrainian into the list.
        let routing = SpeechRouting(packs: TestResources.allPacks, downloaded: Set(TestResources.allPacks), candidates: ["en", "ru"], systemLanguages: [], siblingRule: true)
        let listed = routing.identifiableLanguages(keyboardLanguages: ["en", "ru"], systemLanguage: nil)
        XCTAssertTrue(listed.contains("uk"), "\(listed)")
        let folds = routing.closeFolds(among: listed, keyboardLanguages: ["en", "ru"], closeLanguage: lid.closeLanguage(of:among:))
        XCTAssertEqual(folds["uk"], "ru", "\(folds)")
        let outcome = self.dictate(TestResources.clip("uk.wav"), candidates: ["en", "ru"], restrictedTo: listed.filter { folds[$0] == nil })
        XCTAssertNil(outcome.failure)
        XCTAssertEqual(outcome.confirmed, ["ru"], "\(outcome.logs)")
        XCTAssertEqual(outcome.routes.last, .pack(TestResources.pack("en-ru-uk"), languages: ["ru"]), "\(outcome.routes)")
        print("TEXT uk as ru: \(outcome.text ?? "")")
    }

    /// Arabic, a candidate with a system route the engine still supports: Arabic's system route is taken. No system
    /// recognizer runs in a test, so the switch can't be made and the dictation goes back to the route that worked
    /// (review I5) rather than failing. tinylid `dc720ee` names Arabic (v12 heard it as `other`, which stood for the
    /// fallback and wasn't reported), so it is a real verdict and is reported. The route that worked is the starting
    /// route, English alone (one language per route since 2026-11-24).
    func testArabicAmongEnRuArIsArabic() {
        let outcome = self.dictate(TestResources.clip("ar.wav"), candidates: ["en", "ru", "ar"], system: ["ar"], otherFallback: "ar")
        XCTAssertEqual(outcome.routes.first, .system("ar"), outcome.logs.joined(separator: "\n"))
        XCTAssertEqual(outcome.routes.last, .pack(TestResources.pack("en-ru-uk"), languages: ["en"]))
        XCTAssertNil(outcome.failure)
        XCTAssertTrue(outcome.confirmed.contains("ar"), "\(outcome.confirmed)")
    }

    func testEnglishClip() {
        // Russian leads: the session starts in Russian alone (one language per session since 2026-11-24), and English
        // must win.
        let outcome = self.dictate(TestResources.clip("en.wav"), candidates: ["ru", "en"])
        XCTAssertNil(outcome.failure)
        XCTAssertEqual(outcome.confirmed, ["en"], "\(outcome.logs)")
        let text = outcome.text ?? ""
        print("TEXT en: \(text)")
        XCTAssertGreaterThanOrEqual(text.split(separator: " ").count, 5, text)
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(text, DictationReplayTests.isLatin), 0.8, text)
    }

    /// A long recording handed over at once and stopped at once (a locked recording turned into dictation, then Stop):
    /// tinyasr takes longer than the no-answer timeout to get through it, and every word must still be written.
    func testLongHandOverStoppedAtOnceKeepsEverything() {
        var audio: [Float] = []
        for _ in 0 ..< 7 {
            audio += TestResources.clip("ru-long.wav")
        }
        // A short no-answer timeout, so the test tells regardless of how fast the host gets through the audio.
        let outcome = self.dictate(audio, candidates: ["ru"], paced: false, noAnswerTimeout: 0.1)
        XCTAssertNil(outcome.failure)
        let text = outcome.text ?? ""
        let repeats = text.components(separatedBy: "Москв").count - 1
        XCTAssertGreaterThanOrEqual(repeats, 6, text)
        // The words' times run on through every commit of the long stream, from its first sample.
        let clip = TestResources.clip("ru-long.wav")
        let store = DictationModelStore(locations: DictationModelStoreTests.embeddedLocations())
        let reference = DictationFilePass.run(pack: TestResources.pack("en-ru-uk"), languages: ["ru"], samples: clip, store: store, beam: 4, isCancelled: { false })
        if let transcript = outcome.transcript, let reference {
            assertWordSegments(transcript, duration: Double(audio.count) / 16000.0)
            assertRepeatedClipTimes(transcript, reference: reference, clipSeconds: Double(clip.count) / 16000.0, count: 7)
            print("SEGMENTS long stream: \(transcript.segments.count) words, last \(String(describing: transcript.segments.last)) of \(Double(audio.count) / 16000.0) s")
        } else {
            XCTFail("no transcript")
        }
    }

    /// A recognizer cancelled while it works through a long handed-over recording (the wrong first pick, after a
    /// switch) stops, instead of computing the rest beside its replacement and keeping its pack loaded.
    func testCancelStopsWorkingThroughABacklog() throws {
        let store = DictationModelStore(locations: DictationModelStoreTests.embeddedLocations())
        let callbacks = DictationRecognizerCallbacks(queue: DispatchQueue(label: "DictationReplayTests.cancel"), update: { _ in }, completed: {}, failed: {})
        let made = self.expectation(description: "made")
        var recognizer: TinyASRRecognizer?
        TinyASRRecognizer.make(languages: ["ru"], pack: TestResources.pack("en-ru-uk"), store: store, beam: 4, callbacks: callbacks, completion: { result in
            if case let .success(value) = result {
                recognizer = value as? TinyASRRecognizer
            }
            made.fulfill()
        })
        self.wait(for: [made], timeout: 10.0)
        let tinyasr = try XCTUnwrap(recognizer)
        var audio: [Float] = []
        for _ in 0 ..< 7 {
            audio += TestResources.clip("ru-long.wav")
        }
        tinyasr.append(audio)
        usleep(200000)
        tinyasr.cancel()
        XCTAssertLessThan(tinyasr.processedSampleCount, audio.count)
    }

    /// English (two sentences, 4.35 s), 0.3 s of silence and Russian: English first, then en-ru-uk [ru] from the
    /// Russian's run of pieces (the language track: at 9 s of speech, the run from 6.09 s, 1.4 s into the Russian).
    /// Live, tinyasr has written the English by the time the turn is decided (the feed keeps it in step), its second
    /// sentence still unsure: tinyasr commits a sentence only at a pause it hears as the end or 1.5 s and two agreeing
    /// re-decodes after it, and the English model hearing Russian commits neither (fed at once and then waited for 60 s
    /// at 8.3 s, it never did). The switch keeps the words shown, unsure ones included, and takes the turn at the last
    /// sentence end within a piece before the run ("you.", 4.48 s), so the English recognizer's rendering of the
    /// Russian's first second ("Sududy of masque") is written again in Russian: 14 English words kept, then "Сегодня в
    /// Москве". The review of 5b2a585cd: with finalized words only it kept "Hello, how are you doing today?" and the
    /// Russian route replayed the rest (fed at once, nothing: the whole capture).
    func testEnglishThenRussianSwitches() {
        let audio = TestResources.clip("en-short.wav") + [Float](repeating: 0.0, count: 4800) + TestResources.clip("ru-long.wav")
        let outcome = self.dictate(audio, candidates: ["en", "ru"], lockstep: true)
        XCTAssertNil(outcome.failure)
        let text = outcome.text ?? ""
        print("TEXT en→ru: \(text) \(outcome.confirmed)")
        XCTAssertTrue(outcome.logs.contains(where: { $0.hasPrefix("switch ") && $0.contains("kept") }), "\(outcome.logs)")
        XCTAssertTrue(outcome.logs.contains(where: { $0.hasPrefix("the turn at the sentence end") }), "\(outcome.logs)")
        // The English before the first Cyrillic letter, as the English route wrote it and ending a sentence, then the
        // Russian, most of the audio.
        let englishText = String(String.UnicodeScalarView(text.unicodeScalars.prefix(while: { !DictationReplayTests.isCyrillic($0) }))).trimmingCharacters(in: .whitespaces)
        XCTAssertGreaterThanOrEqual(englishText.split(separator: " ").count, 12, text)
        XCTAssertTrue(englishText.hasSuffix(".") || englishText.hasSuffix("?") || englishText.hasSuffix("!"), text)
        XCTAssertTrue(text.unicodeScalars.first(where: { CharacterSet.letters.contains($0) }).map(DictationReplayTests.isLatin) ?? false, text)
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(text, DictationReplayTests.isCyrillic), 0.5, text)
        XCTAssertEqual(outcome.confirmed.last, "ru", "\(outcome.logs)")
    }

    /// The review of 33bd33e30 (finding 1), on the real models: Russian, confirmed in its first seconds, for about 37 s
    /// of speech, then about 28 s of English. The English pieces switch the dictation (the language track, 2026-12-03:
    /// at 40.1 s of speech, 3 s into the English; the latest-30 s verdicts switched at 61 s); the Russian text before the
    /// turn stays (103 words before 40.88 s), and the English route hears only the rest. The turn is placed to a piece:
    /// the last Russian word, "саду." (40.88 ... 41.12 s), is in the piece the English run starts with, and no sentence
    /// ends within a piece before it, so it is written again by the English route (fed in step with tinyasr, as live).
    /// Before 33bd33e30's review the English route heard the whole capture and its text replaced the Russian with an
    /// English rendering of it; cut at the window's start (the review of f33f47f3e, finding 2), the 4th clip came out as
    /// "Сегодня в Москве холодно идёт дождь, поэтому We are stand with the Maypachitao Knigo. ...".
    func testALateTurnToEnglishKeepsTheRussianBeforeIt() throws {
        let pause = DictationReplayTests.silence(1.5)
        let russianClip = TestResources.clip("ru-long.wav")
        var audio: [Float] = []
        for _ in 0 ..< 4 {
            audio += russianClip + pause
        }
        let lastRussianStart = audio.count - russianClip.count - pause.count
        let englishStart = audio.count
        for _ in 0 ..< 3 {
            audio += TestResources.clip("en.wav") + pause + TestResources.clip("en-short.wav") + pause
        }
        let outcome = self.dictate(audio, candidates: ["en", "ru"], caughtUpAt: [englishStart], lockstep: true)
        XCTAssertNil(outcome.failure)
        let transcript = try XCTUnwrap(outcome.transcript)
        print("TEXT ru→en late: \(transcript.text) \(outcome.confirmed)")
        XCTAssertEqual(outcome.confirmed.first, "ru", "\(outcome.logs)")
        XCTAssertEqual(outcome.confirmed.last, "en", "\(outcome.logs)")
        XCTAssertEqual(outcome.routes.last, .pack(TestResources.pack("en-ru-uk"), languages: ["en"]), "\(outcome.logs)")
        XCTAssertTrue(outcome.logs.contains(where: { $0.hasPrefix("switch ") && $0.contains("kept") }), "\(outcome.logs)")
        XCTAssertTrue(outcome.logs.contains(where: { $0.hasPrefix("track: en from ") }), "\(outcome.logs)")
        assertWordSegments(transcript, duration: Double(audio.count) / 16000.0)
        let text = transcript.text as NSString
        let switchSecond = Double(englishStart) / 16000.0
        let russian = transcript.segments.filter { $0.end <= switchSecond }.map { text.substring(with: $0.range) }.joined(separator: " ")
        // The 4th clip's words, the window's own Russian among them.
        let lastRussian = transcript.segments.filter { $0.start >= Double(lastRussianStart) / 16000.0 && $0.end <= switchSecond }.map { text.substring(with: $0.range) }
        let english = transcript.segments.filter { $0.start >= switchSecond + 1.0 }.map { text.substring(with: $0.range) }.joined(separator: " ")
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(russian, DictationReplayTests.isCyrillic), 0.9, russian)
        XCTAssertGreaterThanOrEqual(russian.components(separatedBy: "Москв").count - 1, 4, russian)
        XCTAssertGreaterThanOrEqual(lastRussian.count, 15, "\(lastRussian)")
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(lastRussian.joined(separator: " "), DictationReplayTests.isCyrillic), 0.9, "\(lastRussian)")
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(english, DictationReplayTests.isLatin), 0.9, english)
    }

    /// SO-88 and SO-84 on the real models: an English sentence inside Russian is kept (until 2026-12-03 neither verdict
    /// on the latest 30 s was sure of it, so it was written by the Russian recognizer), and Russian after it comes back
    /// from its own start. Four times ru-long, en.wav and en-short, then ru-long twice: the English pieces switch the
    /// dictation and stay on the track's path when Russian returns (they cover the two changes they cost).
    func testAnEnglishSentenceInsideRussianIsKept() throws {
        let pause = DictationReplayTests.silence(1.5)
        let russianClip = TestResources.clip("ru-long.wav")
        var audio: [Float] = []
        for _ in 0 ..< 4 {
            audio += russianClip + pause
        }
        let englishStart = audio.count
        audio += TestResources.clip("en.wav") + pause + TestResources.clip("en-short.wav") + pause
        let englishEnd = audio.count
        for _ in 0 ..< 2 {
            audio += russianClip + pause
        }
        let outcome = self.dictate(audio, candidates: ["en", "ru"], caughtUpAt: [englishStart, englishEnd], lockstep: true)
        XCTAssertNil(outcome.failure)
        let transcript = try XCTUnwrap(outcome.transcript)
        print("TEXT ru→en→ru: \(transcript.text) \(outcome.confirmed)")
        XCTAssertEqual(outcome.routes.map(\.firstLanguage), ["ru", "en", "ru"], "\(outcome.logs)")
        let text = transcript.text as NSString
        let start = Double(englishStart) / 16000.0
        let end = Double(englishEnd) / 16000.0
        let english = transcript.segments.filter { $0.start >= start + 1.0 && $0.end <= end - 1.5 }.map { text.substring(with: $0.range) }.joined(separator: " ")
        let russianAfter = transcript.segments.filter { $0.start >= end - 0.2 }.map { text.substring(with: $0.range) }.joined(separator: " ")
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(english, DictationReplayTests.isLatin), 0.9, english)
        XCTAssertGreaterThanOrEqual(english.split(separator: " ").count, 10, english)
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(russianAfter, DictationReplayTests.isCyrillic), 0.9, russianAfter)
        XCTAssertGreaterThanOrEqual(russianAfter.components(separatedBy: "Москв").count - 1, 2, russianAfter)
    }

    /// SO-89 on the real models: Ukrainian after Russian, for someone with both keyboards (both in tinylid's list): its
    /// pieces switch the dictation, and the Russian before them stays. Four times ru.wav, then uk.wav twice; before, no
    /// verdict on the whole speech (60% Russian) was sure of Ukrainian.
    func testAUkrainianTurnAfterRussianIsFound() throws {
        let pause = DictationReplayTests.silence(1.2)
        var audio: [Float] = []
        for _ in 0 ..< 4 {
            audio += TestResources.clip("ru.wav") + pause
        }
        let turn = audio.count
        for _ in 0 ..< 2 {
            audio += TestResources.clip("uk.wav") + pause
        }
        let outcome = self.dictate(audio, candidates: ["ru", "uk", "en"], restrictedTo: ["en", "ru", "uk"], caughtUpAt: [turn], lockstep: true)
        XCTAssertNil(outcome.failure)
        let transcript = try XCTUnwrap(outcome.transcript)
        print("TEXT ru→uk: \(transcript.text) \(outcome.confirmed)")
        XCTAssertEqual(outcome.routes.last, .pack(TestResources.pack("en-ru-uk"), languages: ["uk"]), "\(outcome.logs)")
        let text = transcript.text as NSString
        let second = Double(turn) / 16000.0
        let russian = transcript.segments.filter { $0.end <= second }.map { text.substring(with: $0.range) }.joined(separator: " ")
        let ukrainian = transcript.segments.filter { $0.start >= second + 7.0 }.map { text.substring(with: $0.range) }.joined(separator: " ")
        XCTAssertGreaterThanOrEqual(russian.components(separatedBy: "Москв").count - 1, 3, russian)
        XCTAssertTrue(ukrainian.contains("Києві") || ukrainian.contains("і"), ukrainian)
    }

    /// Portuguese for someone whose languages are English and Russian: tinylid is sure of it, so its pack is
    /// switched to and the capture replayed (the guide's routeFor).
    func testPortugueseOutsideTheCandidatesIsFound() {
        let outcome = self.dictate(TestResources.clip("pt.wav"), candidates: ["en", "ru"])
        XCTAssertNil(outcome.failure)
        XCTAssertEqual(outcome.routes.last, .pack(TestResources.pack("en-es-it-pt"), languages: ["pt"]), "\(outcome.logs)")
        let text = outcome.text ?? ""
        print("TEXT pt: \(text)")
        XCTAssertGreaterThanOrEqual(DictationReplayTests.share(text, DictationReplayTests.isLatin), 0.8, text)
        XCTAssertTrue(text.lowercased().contains("lisboa"), text)
    }

    /// A switch to another pack replays the capture from its first sample: the words' times stay the recording's.
    /// Portuguese after 2 s of silence, for someone whose languages are English and Russian: every word is where the
    /// Portuguese pack alone puts it in the clip, 2 s later.
    func testASwitchKeepsTheRecordingsTimeBase() throws {
        let lead = 2.0
        let clip = TestResources.clip("pt.wav")
        let audio = DictationReplayTests.silence(lead) + clip
        let outcome = self.dictate(audio, candidates: ["en", "ru"])
        XCTAssertNil(outcome.failure)
        XCTAssertEqual(outcome.routes.last, .pack(TestResources.pack("en-es-it-pt"), languages: ["pt"]), "\(outcome.logs)")
        let transcript = try XCTUnwrap(outcome.transcript)
        assertWordSegments(transcript, duration: Double(audio.count) / 16000.0)
        let store = DictationModelStore(locations: DictationModelStoreTests.embeddedLocations())
        let direct = try XCTUnwrap(DictationFilePass.run(pack: TestResources.pack("en-es-it-pt"), languages: ["pt"], samples: clip, store: store, beam: 4, isCancelled: { false }))
        print("SEGMENTS switch: \(transcript.segments.prefix(3)) / direct \(direct.segments.prefix(3))")
        let first = try XCTUnwrap(transcript.segments.first)
        let directFirst = try XCTUnwrap(direct.segments.first)
        XCTAssertEqual(first.start, directFirst.start + lead, accuracy: 0.4)
        let last = try XCTUnwrap(transcript.segments.last)
        let directLast = try XCTUnwrap(direct.segments.last)
        XCTAssertEqual(last.end, directLast.end + lead, accuracy: 0.6)
    }

    /// "Okay, on my way." and then nothing: a verdict comes at the pause, before Stop.
    func testAShortPhraseThenSilenceGetsAVerdictAtThePause() {
        let outcome = self.dictate(TestResources.clip("en-phrase.wav") + DictationReplayTests.silence(2.5), candidates: ["en", "ru"])
        XCTAssertNil(outcome.failure)
        let pause = DictationReplayTests.firstIndex(outcome.logs, "pause after")
        let ended = DictationReplayTests.firstIndex(outcome.logs, "audio ended")
        XCTAssertNotNil(pause, "\(outcome.logs)")
        if let pause, let ended {
            XCTAssertLessThan(pause, ended)
        }
        print("TEXT phrase: \(outcome.text ?? "")")
    }

    // MARK: - `other` counts for a fallback only on top (fix pass 3)

    private static func describe(_ route: SpeechRoute?) -> String {
        switch route {
        case let .pack(pack, languages)?:
            return "\(pack.name) [\(languages.joined(separator: ","))]"
        case let .system(language)?:
            return "system \(language)"
        case nil:
            return "-"
        }
    }

    /// The user's words (2026-11-18): "When the language detected is 'other', we should use the keyboard language (if
    /// available), then system language". On speech tinylid hears as a language, a fallback changes nothing: the clip
    /// is dictated with no fallback twice (the replay is deterministic, fed in step with tinyasr since a switch keeps
    /// the words shown before its cut, so a difference below is the fallback's), then
    /// with each of `fallbacks`; the languages confirmed, the final route and the text must be the same. The checks
    /// where `other` was tinylid's top class are printed (REPLAY lines), so a pass can be told from one where `other`
    /// never came up.
    private func assertAFallbackChangesNothing(_ samples: [Float], candidates: [String], fallbacks: [String], name: String, file: StaticString = #filePath, line: UInt = #line) {
        let baseline = self.dictate(samples, candidates: candidates, lockstep: true)
        let again = self.dictate(samples, candidates: candidates, lockstep: true)
        XCTAssertNil(baseline.failure, name, file: file, line: line)
        XCTAssertEqual(again.text, baseline.text, "\(name): two dictations with no fallback differ", file: file, line: line)
        XCTAssertEqual(again.confirmed, baseline.confirmed, "\(name): two dictations with no fallback differ", file: file, line: line)
        XCTAssertEqual(again.route, baseline.route, "\(name): two dictations with no fallback differ", file: file, line: line)
        let checks = baseline.logs.filter { $0.hasPrefix("check ") }
        let otherOnTop = checks.filter { $0.contains("): other ") }
        print("REPLAY \(name) no fallback: confirmed \(baseline.confirmed), route \(DictationReplayTests.describe(baseline.route)), other on top in \(otherOnTop.count) of \(checks.count) checks, text: \(baseline.text ?? "-")")
        for check in checks {
            print("REPLAY \(name)   \(check)")
        }
        for fallback in fallbacks {
            let outcome = self.dictate(samples, candidates: candidates, otherFallback: fallback, lockstep: true)
            print("REPLAY \(name) other → \(fallback): confirmed \(outcome.confirmed), route \(DictationReplayTests.describe(outcome.route)), text: \(outcome.text ?? "-")")
            for check in outcome.logs where check.hasPrefix("check ") || check.hasPrefix("confirmed ") || check.hasPrefix("switch ") {
                print("REPLAY \(name)   \(check)")
            }
            XCTAssertNil(outcome.failure, "\(name), other → \(fallback)", file: file, line: line)
            XCTAssertEqual(outcome.confirmed, baseline.confirmed, "\(name), other → \(fallback)", file: file, line: line)
            XCTAssertEqual(outcome.route, baseline.route, "\(name), other → \(fallback)", file: file, line: line)
            XCTAssertEqual(outcome.text, baseline.text, "\(name), other → \(fallback)", file: file, line: line)
        }
    }

    /// Russian among en/ru: a fallback of the other candidate, or of another pack's language.
    func testAFallbackChangesNothingForRussian() {
        self.assertAFallbackChangesNothing(TestResources.clip("ru.wav"), candidates: ["en", "ru"], fallbacks: ["en", "es"], name: "ru")
    }

    func testAFallbackChangesNothingForEnglish() {
        self.assertAFallbackChangesNothing(TestResources.clip("en.wav"), candidates: ["ru", "en"], fallbacks: ["ru", "es"], name: "en")
    }

    /// English, then Russian (`testEnglishThenRussianSwitches`'s audio).
    func testAFallbackChangesNothingForEnglishThenRussian() {
        let audio = TestResources.clip("en-short.wav") + [Float](repeating: 0.0, count: 4800) + TestResources.clip("ru-long.wav")
        self.assertAFallbackChangesNothing(audio, candidates: ["en", "ru"], fallbacks: ["en", "es"], name: "en→ru")
    }

    /// Portuguese outside the candidates: a candidate's fallback, its own pack's other language, another pack's.
    func testAFallbackChangesNothingForPortuguese() {
        self.assertAFallbackChangesNothing(TestResources.clip("pt.wav"), candidates: ["en", "ru"], fallbacks: ["ru", "es", "uz"], name: "pt")
    }

    /// The review of fix pass 3 (I1): a short Portuguese phrase, stopped before tinylid is sure of it (pt.wav cut where
    /// the trim has heard 2.5 s of speech, in the 100 ms chunks the replay feeds). Its stop sees `other` on top, with
    /// Portuguese at `routeAmong`'s floor. With a Russian keyboard's fallback it must get the same Portuguese pass as
    /// with none: `routeAmong` comes before the fallback.
    func testAShortPortuguesePhraseGetsItsPassWithAFallback() throws {
        let clip = TestResources.clip("pt.wav")
        var trim = SpeechTrim()
        var cut = 0
        while cut < clip.count && trim.speechSeconds < 2.5 {
            let end = min(cut + 1600, clip.count)
            trim.append(Array(clip[cut ..< end]))
            cut = end
        }
        let audio = Array(clip.prefix(cut))
        // The Portuguese pack is on the device: an unsure verdict counts a pack that isn't only for a candidate (the
        // guide's §7.3, since 2026-11-25), and the stop's pass runs only on a pack on the device.
        let downloaded: Set<TinyASRPack> = [TestResources.pack("en-es-it-pt")]
        let baseline = self.dictate(audio, candidates: ["en", "ru"], downloaded: downloaded)
        let outcome = self.dictate(audio, candidates: ["en", "ru"], otherFallback: "ru", downloaded: downloaded)
        for (name, run) in [("no fallback", baseline), ("other → ru", outcome)] {
            print("REPLAY pt cut at \(String(format: "%.2f", Double(cut) / 16000.0)) s, \(name): confirmed \(run.confirmed), route \(DictationReplayTests.describe(run.route)), text: \(run.text ?? "-")")
            for line in run.logs where line.hasPrefix("check ") || line.hasPrefix("confirmed ") || line.hasPrefix("switch ") || line.hasPrefix("the last check") || line.hasPrefix("audio ended") {
                print("REPLAY pt   \(line)")
            }
        }
        XCTAssertNil(baseline.failure)
        XCTAssertNil(outcome.failure)
        XCTAssertEqual(baseline.route?.firstLanguage, "pt", baseline.logs.joined(separator: "\n"))
        XCTAssertEqual(outcome.route, baseline.route, outcome.logs.joined(separator: "\n"))
        XCTAssertEqual(outcome.text, baseline.text)
    }

    /// "Okay, on my way." and silence: the verdict at the pause.
    func testAFallbackChangesNothingForAShortPhrase() {
        self.assertAFallbackChangesNothing(TestResources.clip("en-phrase.wav") + DictationReplayTests.silence(2.5), candidates: ["en", "ru"], fallbacks: ["ru", "es"], name: "en-phrase")
    }

    /// The review's scenario B: a second of pink noise at -35 dBFS before the Russian, with the fallback another pack's
    /// language (a Spanish keyboard). A noise lead-in must not pin the fallback, nor take the dictation through it.
    func testAFallbackChangesNothingAfterANoiseLeadIn() {
        let noise = TestResources.scaled(TestResources.pinkNoise(count: 16000), toDecibels: -35.0)
        self.assertAFallbackChangesNothing(noise + TestResources.clip("ru.wav"), candidates: ["en", "ru"], fallbacks: ["es"], name: "noise+ru")
    }

    /// That lead-in isn't in tinylid's first checks (ru 0.94 at 1.1 s, fix pass 3), although the trim counts it as speech
    /// by the end (6.2 s of speech against ru.wav's 5.1 s). After a second of digital silence it is in the first check:
    /// tinylid hears it (pink: uz 0.67 at 1 s; white: uz 0.52), still not as `other`, and the fallback changes nothing.
    func testAFallbackChangesNothingAfterANoiseLeadInTheTrimKeeps() {
        let pink = TestResources.scaled(TestResources.pinkNoise(count: 16000), toDecibels: -35.0)
        self.assertAFallbackChangesNothing(DictationReplayTests.silence(1.0) + pink + TestResources.clip("ru.wav"), candidates: ["en", "ru"], fallbacks: ["es"], name: "silence+pink+ru")
        let white = TestResources.scaled(TestResources.whiteNoise(count: 16000), toDecibels: -35.0)
        self.assertAFallbackChangesNothing(DictationReplayTests.silence(1.0) + white + TestResources.clip("ru.wav"), candidates: ["en", "ru"], fallbacks: ["es"], name: "silence+white+ru")
    }
}
