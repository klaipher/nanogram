import Foundation
import XCTest
import ChatInputDictationEngine

/// Nanogram's voice transcription policy (the owner's design of 2026-12-02): engine routing per language and engine
/// choice, the quality gate, the server button's rules, the gate that ignores `speech_to_text`. Values only.
final class NanogramTranscriptionTests: XCTestCase {
    private let packs: Set<String> = ["en", "ru", "uk", "es", "it", "pt"]
    /// A phone where SpeechTranscriber has English and Spanish, and dictation has those plus Russian and German.
    private let apple = AppleSpeechLanguages(speechTranscriber: ["en", "es"], dictationTranscriber: ["en", "es", "ru", "de"])
    private let chosen = ["en", "ru", "uk"]

    // MARK: - The language

    func testTheLanguageIsTinylidsWhenItIsSure() {
        let result = TranscriptionEngineRouting.language(scores: ["uk": 0.9, "ru": 0.08], sureBar: 0.6, chosenLanguages: ["en"])
        XCTAssertEqual(result.language, "uk")
        XCTAssertFalse(result.isUnsure)
    }

    func testUnderTheBarTheTopLanguageIsKeptButUnsure() {
        let result = TranscriptionEngineRouting.language(scores: ["ru": 0.5, "uk": 0.45], sureBar: 0.6, chosenLanguages: ["en"])
        XCTAssertEqual(result.language, "ru")
        XCTAssertTrue(result.isUnsure)
    }

    /// Never the device's locale: without tinylid (not downloaded yet, or too little speech) the first chosen language.
    func testWithoutAVerdictTheFirstChosenLanguageIsTaken() {
        XCTAssertEqual(TranscriptionEngineRouting.language(scores: nil, sureBar: 0.6, chosenLanguages: ["uk", "en"]).language, "uk")
        XCTAssertTrue(TranscriptionEngineRouting.language(scores: nil, sureBar: 0.6, chosenLanguages: ["uk", "en"]).isUnsure)
        XCTAssertEqual(TranscriptionEngineRouting.language(scores: [:], sureBar: 0.6, chosenLanguages: ["ru"]).language, "ru")
        XCTAssertEqual(TranscriptionEngineRouting.language(scores: ["nospeech": 0.7, "en": 0.2], sureBar: 0.6, chosenLanguages: ["ru"]).language, "ru")
        XCTAssertNil(TranscriptionEngineRouting.language(scores: nil, sureBar: 0.6, chosenLanguages: []).language)
        XCTAssertFalse(TranscriptionEngineRouting.language(scores: nil, sureBar: 0.6, chosenLanguages: ["en"]).hasVerdict)
        XCTAssertFalse(TranscriptionEngineRouting.language(scores: ["nospeech": 0.7, "en": 0.2], sureBar: 0.6, chosenLanguages: ["ru"]).hasVerdict)
        XCTAssertTrue(TranscriptionEngineRouting.language(scores: ["ru": 0.5, "uk": 0.45], sureBar: 0.6, chosenLanguages: ["en"]).hasVerdict)
    }

    /// The review of 2026-12-02: without a verdict the language is a guess, so only its first engine is tried; Automatic
    /// never hands a guessed language to Apple when tinyasr's pack can't be had (Ukrainian audio written by Apple's
    /// English model was the original bug).
    func testWithoutAVerdictOnlyTheFirstEngineIsTried() {
        let automatic = TranscriptionEngineRouting.plan(scores: nil, sureBar: 0.6, choice: .automatic, chosenLanguages: ["en", "ru", "uk"], packLanguages: self.packs, apple: self.apple)
        XCTAssertEqual(automatic.language, "en")
        XCTAssertEqual(automatic.engines, [.tinyasr])
        XCTAssertFalse(automatic.hasVerdict)
        XCTAssertTrue(automatic.isUnsure)
        let appleFirst = TranscriptionEngineRouting.plan(scores: ["nospeech": 0.8], sureBar: 0.6, choice: .appleFirst, chosenLanguages: ["en"], packLanguages: self.packs, apple: self.apple)
        XCTAssertEqual(appleFirst.engines, [.apple(.speechTranscriber)])
        // With a verdict, the language is tinylid's: the next engine is still a fallback.
        let sure = TranscriptionEngineRouting.plan(scores: ["en": 0.9], sureBar: 0.6, choice: .automatic, chosenLanguages: ["en"], packLanguages: self.packs, apple: self.apple)
        XCTAssertEqual(sure.engines, [.tinyasr, .apple(.speechTranscriber)])
        XCTAssertTrue(sure.hasVerdict)
    }

    func testOtherOnTopSureIsNoLanguageAndUnsureIsTheLikeliestNamedOne() {
        XCTAssertNil(TranscriptionEngineRouting.language(scores: ["other": 0.8, "en": 0.1], sureBar: 0.6, chosenLanguages: ["en"]).language)
        let unsure = TranscriptionEngineRouting.language(scores: ["other": 0.4, "uk": 0.35, "ru": 0.2], sureBar: 0.6, chosenLanguages: ["en"])
        XCTAssertEqual(unsure.language, "uk")
        XCTAssertTrue(unsure.isUnsure)
    }

    func testTiesGoByLabel() {
        XCTAssertEqual(TranscriptionEngineRouting.language(scores: ["uk": 0.5, "ru": 0.5], sureBar: 0.6, chosenLanguages: []).language, "ru")
    }

    // MARK: - The engine

    func testAutomaticTakesTinyasrWhereAPackHasTheLanguageThenApple() {
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "en", choice: .automatic, packLanguages: self.packs, apple: self.apple), [.tinyasr, .apple(.speechTranscriber)])
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "uk", choice: .automatic, packLanguages: self.packs, apple: self.apple), [.tinyasr])
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "de", choice: .automatic, packLanguages: self.packs, apple: self.apple), [.apple(.dictationTranscriber)])
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "ja", choice: .automatic, packLanguages: self.packs, apple: self.apple), [])
    }

    /// Apple First: SpeechTranscriber where it has the language, else DictationTranscriber, else tinyasr (Ukrainian).
    func testAppleFirstTakesApplesRecognizerWhereItHasTheLanguage() {
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "en", choice: .appleFirst, packLanguages: self.packs, apple: self.apple), [.apple(.speechTranscriber), .tinyasr])
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "ru", choice: .appleFirst, packLanguages: self.packs, apple: self.apple), [.apple(.dictationTranscriber), .tinyasr])
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "uk", choice: .appleFirst, packLanguages: self.packs, apple: self.apple), [.tinyasr])
        XCTAssertEqual(TranscriptionEngineRouting.engines(for: "de", choice: .appleFirst, packLanguages: self.packs, apple: self.apple), [.apple(.dictationTranscriber)])
    }

    /// The case behind the change: a Ukrainian message on an English phone goes to Ukrainian, whatever the engine.
    func testAUkrainianMessageIsNeverWrittenByAnEnglishModel() {
        for choice in TranscriptionEngineChoice.allCases {
            let plan = TranscriptionEngineRouting.plan(scores: ["uk": 0.92, "ru": 0.05], sureBar: 0.6, choice: choice, chosenLanguages: ["en"], packLanguages: self.packs, apple: self.apple)
            XCTAssertEqual(plan.language, "uk")
            XCTAssertEqual(plan.engines, [.tinyasr])
            XCTAssertFalse(plan.isUnsure)
        }
    }

    func testALanguageNothingWritesIsSaidOnlyWhenSure() {
        let sure = TranscriptionEngineRouting.plan(scores: ["ja": 0.9], sureBar: 0.6, choice: .automatic, chosenLanguages: self.chosen, packLanguages: self.packs, apple: self.apple)
        XCTAssertEqual(sure.engines, [])
        XCTAssertEqual(sure.unwritten, .otherLanguage("ja"))
        let unsure = TranscriptionEngineRouting.plan(scores: ["ja": 0.4, "ko": 0.3], sureBar: 0.6, choice: .automatic, chosenLanguages: self.chosen, packLanguages: self.packs, apple: self.apple)
        XCTAssertEqual(unsure.unwritten, .otherLanguage("other"))
        let other = TranscriptionEngineRouting.plan(scores: ["other": 0.9], sureBar: 0.6, choice: .appleFirst, chosenLanguages: self.chosen, packLanguages: self.packs, apple: self.apple)
        XCTAssertNil(other.language)
        XCTAssertEqual(other.unwritten, .otherLanguage("other"))
    }

    func testOnlyAMissingModelOrAFailedStepGoesToTheNextEngine() {
        XCTAssertTrue(TranscriptionEngineRouting.triesNext(after: .noModel))
        XCTAssertTrue(TranscriptionEngineRouting.triesNext(after: .failed))
        XCTAssertFalse(TranscriptionEngineRouting.triesNext(after: .noSpeech))
        XCTAssertFalse(TranscriptionEngineRouting.triesNext(after: .tooLong))
        XCTAssertFalse(TranscriptionEngineRouting.triesNext(after: .otherLanguage("ja")))
    }

    func testPreparationFollowsEachLanguagesFirstEngine() {
        let automatic = TranscriptionEngineRouting.preparation(chosenLanguages: ["en", "ru", "uk", "de", "ja"], choice: .automatic, packLanguages: self.packs, apple: self.apple)
        XCTAssertEqual(automatic.tinyasr, ["en", "ru", "uk"])
        XCTAssertEqual(automatic.apple.map(\.language), ["de"])
        let appleFirst = TranscriptionEngineRouting.preparation(chosenLanguages: ["en", "ru", "uk", "de", "ja"], choice: .appleFirst, packLanguages: self.packs, apple: self.apple)
        XCTAssertEqual(appleFirst.tinyasr, ["uk"])
        XCTAssertEqual(appleFirst.apple.map(\.language), ["en", "ru", "de"])
        XCTAssertEqual(appleFirst.apple.map(\.module), [.speechTranscriber, .dictationTranscriber, .dictationTranscriber])
    }

    // MARK: - The quality gate

    func testTheRepeatedNoIsPoor() {
        let signs = TranscriptionQualityGate.assess(text: "No, no, no, no, no, no, no, no.", audioSeconds: 6.0, isUnsureLanguage: false)
        XCTAssertTrue(signs.contains(.repetitive))
    }

    func testOrdinarySpeechPasses() {
        let text = "Привіт, я буду трохи пізніше, бо застряг у заторі на мосту. Почекай мене біля входу, добре?"
        XCTAssertEqual(TranscriptionQualityGate.assess(text: text, audioSeconds: 7.0, isUnsureLanguage: false), [])
    }

    func testTheRepetitionGateNeedsSixWordsAndUnderThirtyPercentDifferent() {
        // Five words, all the same: too short to judge.
        XCTAssertFalse(TranscriptionQualityGate.assess(text: "yes yes yes yes yes", audioSeconds: 2.0, isUnsureLanguage: false).contains(.repetitive))
        // Ten words, three different: 30%, not under it.
        XCTAssertFalse(TranscriptionQualityGate.assess(text: "a b c a b c a b c a", audioSeconds: 3.0, isUnsureLanguage: false).contains(.repetitive))
        // Ten words, two different: 20%.
        XCTAssertTrue(TranscriptionQualityGate.assess(text: "a b a b a b a b a b", audioSeconds: 3.0, isUnsureLanguage: false).contains(.repetitive))
    }

    func testFarTooFewWordsForTheLengthIsPoor() {
        // 60 s with 5 words: under one word in 4 s.
        XCTAssertTrue(TranscriptionQualityGate.assess(text: "Okay, see you there then.", audioSeconds: 60.0, isUnsureLanguage: false).contains(.tooFewWords))
        // Short messages aren't judged by rate.
        XCTAssertFalse(TranscriptionQualityGate.assess(text: "Okay.", audioSeconds: 7.0, isUnsureLanguage: false).contains(.tooFewWords))
        // 20 s with 5 words: one word in 4 s, allowed.
        XCTAssertFalse(TranscriptionQualityGate.assess(text: "one two three four five", audioSeconds: 20.0, isUnsureLanguage: false).contains(.tooFewWords))
    }

    func testAnUnsureLanguageOrNothingWrittenIsPoor() {
        XCTAssertEqual(TranscriptionQualityGate.assess(text: "All good here, thanks.", audioSeconds: 3.0, isUnsureLanguage: true), [.unsureLanguage])
        XCTAssertTrue(TranscriptionQualityGate.assess(text: "", audioSeconds: 3.0, isUnsureLanguage: false).contains(.failed))
        XCTAssertTrue(TranscriptionQualityGate.assess(text: nil, audioSeconds: 3.0, isUnsureLanguage: false).contains(.failed))
        XCTAssertTrue(TranscriptionQualityGate.assess(text: " ... ", audioSeconds: 3.0, isUnsureLanguage: false).contains(.failed))
    }

    func testTokensIgnorePunctuationAndCase() {
        XCTAssertEqual(TranscriptionQualityGate.tokens("No, NO... no!"), ["no", "no", "no"])
        XCTAssertEqual(TranscriptionQualityGate.tokens("Ще не вмерла"), ["ще", "не", "вмерла"])
    }

    // MARK: - The server button

    private func input(_ change: (inout TranscribeOnServerRule.Input) -> Void = { _ in }) -> TranscribeOnServerRule.Input {
        var input = TranscribeOnServerRule.Input(showsButton: true, isSecretChat: false, isCloudMessage: true, isIncoming: true, hasOnDeviceResult: true, isPremium: false, isBoosted: false, trialWeeklyCount: 2, trialRemaining: 2, trialRemainingIsKnown: true, trialCooldownUntil: nil, now: 1_000_000, durationSeconds: 30.0, trialMaxDuration: 300)
        change(&input)
        return input
    }

    func testPremiumAndBoostsHaveNoLimit() {
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.isPremium = true; $0.trialWeeklyCount = 0 }), .unlimited)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.isBoosted = true; $0.trialRemaining = 0 }), .unlimited)
    }

    func testTheTrialShowsWhatIsLeft() {
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input()), .trial(remaining: 2))
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialRemaining = 1 }), .trial(remaining: 1))
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialRemaining = 5 }), .trial(remaining: 2))
    }

    /// TelegramCore's count is 1 until a server answer gives it (and `max(1, …)` after a config refresh): not shown then.
    func testAnUnknownCountIsNotShown() {
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialRemaining = 1; $0.trialRemainingIsKnown = false }), .trial(remaining: nil))
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialRemaining = 0; $0.trialRemainingIsKnown = false }), .hidden)
    }

    /// TelegramCore keeps 0 while a cooldown is stored, also after it has passed (until an app-config refresh clears it):
    /// the trial is back then, upstream's `serverTranscriptionAllowed` allows it, and the count isn't known.
    func testACooldownThatHasPassedBringsTheTrialBack() {
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialRemaining = 0; $0.trialCooldownUntil = 999_000 }), .trial(remaining: nil))
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialRemaining = 0; $0.trialCooldownUntil = 1_000_100 }), .hidden)
    }

    /// Upstream offers the trial under incoming messages only; Premium and boosts have no such limit.
    func testTheTrialIsOfferedOnlyUnderIncomingMessages() {
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.isIncoming = false }), .hidden)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.isIncoming = false; $0.isPremium = true }), .unlimited)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.isIncoming = false; $0.isBoosted = true }), .unlimited)
    }

    func testNoTrialLeftNoButton() {
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialRemaining = 0 }), .hidden)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialWeeklyCount = 0 }), .hidden)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialCooldownUntil = 1_000_100 }), .hidden)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.trialCooldownUntil = 999_000 }), .trial(remaining: nil))
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.durationSeconds = 300.0 }), .hidden)
    }

    func testNeverInASecretChatNorWithoutAnOnDeviceResultNorWhenTurnedOff() {
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.isSecretChat = true; $0.isPremium = true }), .hidden)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.isCloudMessage = false; $0.isPremium = true }), .hidden)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.hasOnDeviceResult = false; $0.isPremium = true }), .hidden)
        XCTAssertEqual(TranscribeOnServerRule.offer(self.input { $0.showsButton = false; $0.isPremium = true }), .hidden)
    }

    func testTheDeviceTextCanComeBackWhenItWasKept() {
        XCTAssertTrue(TranscribeOnServerRule.offersDeviceText(savedDeviceText: "Привіт", madeOnDevice: false))
        XCTAssertFalse(TranscribeOnServerRule.offersDeviceText(savedDeviceText: "Привіт", madeOnDevice: true))
        XCTAssertFalse(TranscribeOnServerRule.offersDeviceText(savedDeviceText: "", madeOnDevice: false))
        XCTAssertFalse(TranscribeOnServerRule.offersDeviceText(savedDeviceText: nil, madeOnDevice: false))
        XCTAssertTrue(TranscribeOnServerRule.offersServerText(savedServerText: "Привіт", madeOnDevice: true))
        XCTAssertFalse(TranscribeOnServerRule.offersServerText(savedServerText: "Привіт", madeOnDevice: false))
        XCTAssertFalse(TranscribeOnServerRule.offersServerText(savedServerText: "", madeOnDevice: true))
        XCTAssertFalse(TranscribeOnServerRule.offersServerText(savedServerText: nil, madeOnDevice: true))
        XCTAssertTrue(TranscribeOnServerRule.blocksRemakeOnDevice(serverChosen: true))
        XCTAssertFalse(TranscribeOnServerRule.blocksRemakeOnDevice(serverChosen: false))
    }

    // MARK: - Transcribe's route

    /// The server is never used by itself: with On-Device Transcription on but unable to run here, Transcribe says so
    /// and offers the server line instead of sending the message.
    func testTranscribeNeverFallsToTheServerByItself() {
        XCTAssertEqual(TranscribeButtonRoute.route(switchOn: true, isSecretChat: false, deviceRuns: true, serverChosen: false), .device)
        XCTAssertEqual(TranscribeButtonRoute.route(switchOn: true, isSecretChat: false, deviceRuns: false, serverChosen: false), .deviceUnavailable)
        XCTAssertEqual(TranscribeButtonRoute.route(switchOn: false, isSecretChat: false, deviceRuns: false, serverChosen: false), .server)
        XCTAssertEqual(TranscribeButtonRoute.route(switchOn: true, isSecretChat: false, deviceRuns: true, serverChosen: true), .server)
        XCTAssertEqual(TranscribeButtonRoute.route(switchOn: false, isSecretChat: true, deviceRuns: false, serverChosen: false), .deviceUnavailable)
        XCTAssertEqual(TranscribeButtonRoute.route(switchOn: false, isSecretChat: true, deviceRuns: true, serverChosen: true), .device)
    }

    // MARK: - The gate

    /// `speech_to_text` (premium / disabled) isn't read for messages; the killswitch, the models and the device are.
    func testOnDeviceIgnoresSpeechToTextButNotTheKillswitch() {
        XCTAssertTrue(NanogramOnDeviceGate.isEnabled(setting: true, isSecretChat: false, killswitchValue: nil, modelsAvailable: true, deviceSupported: true))
        XCTAssertFalse(NanogramOnDeviceGate.isEnabled(setting: true, isSecretChat: false, killswitchValue: true, modelsAvailable: true, deviceSupported: true))
        XCTAssertFalse(NanogramOnDeviceGate.isEnabled(setting: true, isSecretChat: false, killswitchValue: nil, modelsAvailable: false, deviceSupported: true))
        XCTAssertFalse(NanogramOnDeviceGate.isEnabled(setting: true, isSecretChat: false, killswitchValue: nil, modelsAvailable: true, deviceSupported: false))
        XCTAssertFalse(NanogramOnDeviceGate.isEnabled(setting: false, isSecretChat: false, killswitchValue: nil, modelsAvailable: true, deviceSupported: true))
        XCTAssertTrue(NanogramOnDeviceGate.isEnabled(setting: false, isSecretChat: true, killswitchValue: nil, modelsAvailable: true, deviceSupported: true))
        // Upstream's gate with `speech_to_text` = disabled, for contrast.
        XCTAssertFalse(LocalMessageTranscriptionGate.isEnabled(setting: true, killswitchValue: nil, speechToTextAllows: SpeechToTextGate(appConfigValue: "disabled").allows(isPremium: false), modelsAvailable: true, deviceSupported: true))
    }

    // MARK: - The language list

    func testTheListHasPacksAndAppleChosenFirst() {
        let names = ["en": "English", "ru": "Russian", "uk": "Ukrainian", "es": "Spanish", "it": "Italian", "pt": "Portuguese", "de": "German"]
        let list = TranscriptionLanguageList.languages(chosen: ["uk", "en", "zz"], packLanguages: self.packs, apple: self.apple, name: { names[$0] ?? $0 })
        // Chosen ones are listed even when nothing on the phone writes them (here "zz"), so they can be seen and changed.
        XCTAssertEqual(list, ["uk", "en", "zz", "de", "it", "pt", "ru", "es"])
        let beforeTheList = TranscriptionLanguageList.languages(chosen: ["en", "ru", "uk"], packLanguages: [], apple: .none, name: { names[$0] ?? $0 })
        XCTAssertEqual(beforeTheList, ["en", "ru", "uk"])
        XCTAssertEqual(TranscriptionLanguageList.toggling("ru", in: ["en", "uk"]), ["en", "uk", "ru"])
        XCTAssertEqual(TranscriptionLanguageList.toggling("en", in: ["en", "uk"]), ["uk"])
        XCTAssertEqual(TranscriptionLanguageList.defaultChosen, ["en", "ru", "uk"])
    }

    func testRowStates() {
        XCTAssertEqual(TranscriptionLanguageState.state(engine: nil, tinyasrReady: true, appleInstalled: true, languageIdentifierReady: true, progress: nil, limitReached: false), .unavailable)
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .tinyasr, tinyasrReady: true, appleInstalled: false, languageIdentifierReady: true, progress: nil, limitReached: false), .downloaded)
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .tinyasr, tinyasrReady: false, appleInstalled: false, languageIdentifierReady: true, progress: nil, limitReached: false), .notDownloaded)
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .tinyasr, tinyasrReady: false, appleInstalled: false, languageIdentifierReady: true, progress: 0.42, limitReached: false), .downloading(0.42))
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .apple(.dictationTranscriber), tinyasrReady: false, appleInstalled: true, languageIdentifierReady: false, progress: nil, limitReached: false), .notDownloaded)
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .apple(.dictationTranscriber), tinyasrReady: false, appleInstalled: true, languageIdentifierReady: true, progress: nil, limitReached: true), .downloaded)
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .apple(.speechTranscriber), tinyasrReady: false, appleInstalled: false, languageIdentifierReady: true, progress: nil, limitReached: true), .limitReached)
        // A failed download says so; a phone that can't run it now says that instead of offering downloads.
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .tinyasr, tinyasrReady: false, appleInstalled: false, languageIdentifierReady: false, progress: nil, limitReached: false, failed: true), .failed)
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .tinyasr, available: false, tinyasrReady: false, appleInstalled: false, languageIdentifierReady: false, progress: nil, limitReached: false), .unavailable)
        // An Apple row whose model is in waits for tinylid: its download's progress shows there.
        XCTAssertEqual(TranscriptionLanguageState.state(engine: .apple(.dictationTranscriber), tinyasrReady: false, appleInstalled: true, languageIdentifierReady: false, progress: nil, identifierProgress: 0.5, limitReached: false), .downloading(0.5))
    }

    // MARK: - A tap on Transcribe

    /// The owner's recording of 2026-12-02: Transcribe on a round video whose device transcription found no words. The
    /// tap starts the transcription again, and starting it lays the message out at once (`requestMessageUpdate` is
    /// synchronous); that layout found the old "No words recognized" and opened it. The tap then read the bubble as open
    /// and closed it: the text flashed for a frame, and every tap toggled the button with nothing shown.
    func testATapOnAClosedTranscriptionNeverClosesIt() {
        // The layout the tap's own work ran already opened it: keep it open.
        XCTAssertEqual(TranscribeTapExpansion.decide(atTap: .collapsed, now: .expanded), .keep)
        // The transcription it started is running: its progress shows until the text comes.
        XCTAssertEqual(TranscribeTapExpansion.decide(atTap: .collapsed, now: .inProgress), .keep)
        // Nothing started (the text is there): the bubble shows progress until its layout opens it.
        XCTAssertEqual(TranscribeTapExpansion.decide(atTap: .collapsed, now: .collapsed), .showProgress)
    }

    func testATapOnAnOpenTranscriptionClosesIt() {
        XCTAssertEqual(TranscribeTapExpansion.decide(atTap: .expanded, now: .expanded), .collapse)
    }

    func testATapWhileItRunsOrIsLockedChangesNothing() {
        XCTAssertEqual(TranscribeTapExpansion.decide(atTap: .inProgress, now: .inProgress), .keep)
        XCTAssertEqual(TranscribeTapExpansion.decide(atTap: .inProgress, now: .expanded), .keep)
        XCTAssertEqual(TranscribeTapExpansion.decide(atTap: .locked, now: .locked), .keep)
    }
}
