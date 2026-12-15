# ChatInputDictationEngine

The on-device speech engine: Swift over tinyasr (`third-party/tinyasr`) and tinylid (`third-party/tinylid`), and the
policy that runs them, for the composer's dictation and voice/video message transcription. Foundation only, so
everything here runs as a host test with the real models:
`./build-input/bazel-9.2.0-darwin-arm64 test //submodules/TelegramUI/Components/Chat/ChatInputDictationEngine:ChatInputDictationEngineTests --test_output=errors`.
The tests unzip the models once into `$TMPDIR/dictation-models/<gzip trailer>/`, which every run reuses (~300 MB; an
entry no run used for a week is swept), and keep their own files in `$TMPDIR/dictation-engine-tests/<run>/`, removed
when the test bundle finishes (`TestResources`, `TestRunFolder`, `TestResourcesTests`). Until 2026-12-03 each run left
~350 MB behind (`dictation-models-<uuid>`, `gunzip-<uuid>`), which filled the disk.

**Being aligned with the guide of 2026-11-24** (`docs/superpowers/specs/2026-11-24-speech-on-device-guide.md`, which
supersedes the one below): the differences, the user's decisions and the phases are in
`docs/superpowers/specs/2026-11-24-speech-guide-v2-alignment-design.md`; until a phase lands, this file describes what
the code does. **The authority was the integration guide**, `docs/superpowers/specs/2026-11-17-speech-on-device-guide.md` (Android's
numbers). `docs/superpowers/specs/2026-11-17-speech-guide-alignment-design.md` lists where this client follows it and
the calls it makes; its "Reversed" table names every earlier decision (2026-11-10 to 2026-11-16 specs) the alignment
overturned. The app side is `ChatInputDictation` (`ChatInputDictationSession`, `ChatInputDictationModels`), the bubbles'
`ChatMessageLocalTranscription`, and Settings ▸ Data and Storage ▸ Transcription (`SpeechToTextSettingsScreen`, below).

## The models (from the server)

- **The list:** TelegramCore asks `messages.getTranscriptionModels` with `tinyasr_version()` (the app passes it,
  `setTranscriptionModelsClient`, at launch) on the guide's schedule (`transcriptionModelsNextRequest`): daily, hourly
  while the list is empty, at once after an app update or a version change, an hour after a failed request, and on
  request (the speech settings opening, a failed model download, and tinylid about to run when the list is an hour
  old: `ChatInputDictationModels.languageIdentifierWillRun`, `SpeechModelListCheck`, the guide of 2026-11-24, §2.3),
  never within a minute of the last request.
  Production accounts only: a test-DC account gets an empty list. The app follows a production account's list and
  fetcher (`ChatInputDictationModels.bind`). `SpeechModelCatalog` reads the records: `["tinylid"]`, `["silero-vad"]`,
  and packs writing the languages they list (English only en-ru-uk's). For routing a pack writes those and the
  languages its file's name spells (`SpeechRouting.languages(of:)`: "en-es-it-pt" and "en-fa"
  have English; "fr-de", "ar", "id-ms" and "uz-v3" don't). Until 2026-11-24 every pack was given English (the old
  guide's "English is in all of them"), which version 6's packs without English broke: a French keyboard with English
  routed English to fr-de, whose model can't write it (the review of phase 1, finding 1;
  `SpeechRoutingTests.testAPackWithoutEnglishIsNeverRoutedEnglish`). The Uzbek model writes English but its record and
  its name don't say so: until it has loaded once English isn't routed to it; after, its file's own list wins (the
  guide's §3.1, below). A language a pack writes by its name or its loaded file has its codes' quality (2 for a bare
  code), not 0 (`testALanguageAPackWritesByNameOrFileHasItsCodesQuality`).
- **The files:** `SpeechModelLibrary` downloads through the app's fetcher; a gzip file (`1f 8b`) is unzipped (CRC-32
  and length checked), any other stored as it came; files are `<documentId>-<name>` in `manifest.json`. A file the
  libraries can't load counts as missing (`fileDidNotLoad`): removed, downloaded again at its next use, at most twice a
  launch (`maxBadCopies`). A newer document of a line already here downloads in the background only on Wi-Fi with
  Wi-Fi auto-download on (`allowsUpdates`, `downloadUpdates`), **except tinylid's, on any network** (§2.3: an old file
  doesn't know the newer languages); the old file serves meanwhile, and the store loads the new file at its next load
  (packs are keyed by file). Of every line only its newest record updates (tinylid's and the VAD's too: two listed
  records of one line replaced each other's file). A background update that failed twice isn't started again that
  launch (`maxFailedUpdates`: tinylid's looped on cellular through failure, list refresh, update). A skipped update shows
  as "Update available · 33 MB" in Dictation (`SpeechModelRowState.updateAvailable`); a tap on it downloads the update
  (phase 5), and newly checking the language fetches the newest. The screen
  redraws when the files change (`SpeechModelLibrary.filesChanged`, `ChatInputDictationModels.filesChanged`). Missing files download on use, on any network (starting a dictation, tapping
  Transcribe, enabling a language in the settings; the user, 2026-11-25: "auto-download regardless"); nothing is
  prefetched. A download with no progress for 2 minutes fails (`defaultStallTimeout`; was 20 s).
- **Downloaded models the list no longer names stay usable** (§3.3), after the listed ones, unless superseded: the
  library hands them to the catalog (`SpeechModelCatalog(records:unlisted:)`) and `prune` keeps them. They never
  displace a listed one: the listed packs are settled first, and an unlisted one is added only when no listed pack has
  its line and the listed ones don't supersede it (a withdrawn Uzbek v3 doesn't hide a listed v2; an unlisted en-ru-uk
  doesn't drop listed en, ru, uk packs). The gate counts the list's own models only. `prune` deletes a
  superseded pack's file (it was kept, never used, updated or deleted); one whose line no list has any more stays, as an
  unlisted model; a file serving a listed line is kept whatever every account's `lines` say (they can lag); an older
  file of a listed line serves until the newest is in. For routing, "downloaded" is "a file serves it", the newest or
  an older one (`library.localURL(for:)`; `isDownloaded` is the newest only).
- **The gate** (§2.1): the `speech_to_text` app config key (`SpeechToTextGate`: `enabled`, absent too; `premium`;
  `disabled` or any other value) and a list with tinylid, the VAD and at least one tinyasr model
  (`SpeechModelCatalog.offersSpeech`). Closed: no dictation (`canDictate`), no local transcription
  (`LocalMessageTranscriptionGate`), no speech settings row (`isOfferedOnDevice`). No "usable" level apart from
  "supported": models auto-download regardless (the user, 2026-11-25).
- **Empty list:** no on-device speech: no dictation, no local transcription, no speech settings row.

## Speech, verdicts, routes (`SpeechTrim`, `SpeechVerdict`, `SpeechRouting`)

- **Speech is found by energy** (`SpeechTrim`): 30 ms frames, kept above the 10th-percentile energy + 12 dB (at least
  −55 dB), 7 frames of margin each side, joined. Its length is "speech seconds", every rule's clock. Steady sound has
  no quiet frames to set the percentile by, so nothing is kept: synthetic test speech needs gaps.
- **Verdicts** (`SpeechVerdict.judge`): the top class is sure at 0.85 (1–2 s), 0.75 (2–5 s), 0.60 (5–10 s), 0.50
  (10 s+), never under 1 s, never `other`/`nospeech`; leaving a confirmed language needs 0.80. Since 2026-12-03 these
  bars judge only the stop's verdict (with nothing confirmed), message transcription, and whether `other` is sure
  enough to stand for the fallback; the live dictation follows the language track (Dictation, steps 2 and 3).
- **Dictation's `other`** (the user's words, 2026-11-18: "When the language detected is 'other', we should use the
  keyboard language (if available), then system language (if no keyboard language is available)"; superseding
  2026-11-17's "the first candidate tinylid has no class for", which never fired once the candidates were pack
  languages only):
  - **Only on top.** When `other` is tinylid's top class, the verdict is the fallback language's
    (`Configuration.otherFallback`, `SpeechVerdict.judge`'s `otherFallback`, `isOther`), at `other`'s probability,
    judged by the usual bars. A real language on top is judged as if there were no fallback. `other`'s share is never
    added to anything, the fallback's own class included, and `routeAmong` never counts it (a catch-all). (The first
    version summed `other` onto the fallback in every verdict, which turned a Spanish dictation with an English
    keyboard into an English file pass at the stop: the review of stand-in fix pass 2, fix pass 3.)
  - **At the stop, `routeAmong` first** (the review of fix pass 3, I1; the user: "routeAmong first is fine"): with
    `other` on top, `routeAmong` over tinylid's scores as given; the fallback's route (at 0.60) only when no real class
    reaches its 0.10 floor. `other` means tinylid can't name the language; a pack language at the floor means it can.
    pt.wav cut at 2.6 s of speech reads `other` 0.68, pt 0.15 at the stop: with a Russian keyboard's fallback the stop
    gave en-ru-uk and an empty text; now the Portuguese pass, "Hoje está frio em Lisboa e está chovendo.", as with no
    fallback (`DictationReplayTests.testAShortPortuguesePhraseGetsItsPassWithAFallback`, on the real model's classes).
  - **Not remembered.** A sure `other` confirms the fallback for this dictation (or switches to it on another pack; a
    stand-in may write it), but it isn't reported (`languageConfirmed`), so neither the session's `confirmedLanguage`
    nor the composer's `recordDictationLanguage` keeps it: the guide remembers "the last language tinylid was sure of
    in the user's own speech". A real verdict of the same language later is reported then. The menu's check
    (`session.language`) does show it: it is the language being written.
  - **The stop still runs its last verdict** when the dictation's only confirmation is `other`'s (item 0 of the flag
    pass, the coordinator's call), as when nothing was confirmed: a short phrase heard as `other` at 1–2 s and stopped
    before the next check gets the verdict on all its speech. It moves only to a real language: sure at 0.60
    (`routeFor`; reported only as the next bullet says), or from `routeAmong` (not reported); never back to the
    fallback. A pass that moves the
    route drops `other`'s confirmation, so `language` (and the session's `completedLanguage`) reads the pass's. A real
    confirmation, even one an `other` guess replaced since, skips it as before. After a stand-in, a pass whose pack
    isn't on the device writes nothing and Apple's text stays.
  - **No switch bar of its own** (fix pass 3's ruling; since 2026-12-03 only the stop's verdict judges by bars, the
    live dictation follows the language track, Dictation step 3): the stop's verdict runs only with no real language
    confirmed, so it judges an `other`-made confirmation at the usual bars, not 0.80, as it would with no fallback.
    Until 2026-12-03 the live verdicts also left an `other` confirmation that replaced a real one at that real one's
    bar (`lastRealConfirmed`, the review of fix pass 3, M1), and a language confirmed for real for the fallback at
    0.80; in the track `other` counts for nothing once a real language is confirmed (SO-87).
  - **A real language found at the stop is remembered once its route writes it**: sure at the stop's bar (0.60 over
    at least 1 s of speech), and the pass wrote or the route needed no pass. Until 2026-11-25 it also had to be sure
    at the live bar (`SpeechVerdict.bar(speechSeconds:)`: 0.75 for 2–5 s), so a short Russian dictation that flipped
    to Russian at the stop wasn't remembered and the next started in English again (the user: "My transcriptions
    flipped to Russian several times, yet the next one is still started in English"). The pass writing stays the
    condition (the review of "Force SpeechAnalyzer", ruling (c), remembered it even when the pass wrote nothing).
    Neither reported nor confirmed before the pass
    answers: a pass that writes nothing leaves `confirmedLanguage` and `language` as they were (the live text's). One
    from `routeAmong` never is.
  - **On the real models** (`DictationReplayTests`, fix pass 3): ru, en, en→ru, pt and en-phrase, each with a
    candidate's fallback and another pack's, confirm, route and write exactly what they do with no fallback. `other`
    tops only in pt's first two checks (0.42 at 1.1 s, 0.66 at 2.1 s: unsure, so nothing changes) and in ar.wav (0.91
    at 2.1 s: the fallback, confirmed unreported). A second of pink noise at -35 dBFS before ru.wav isn't in tinylid's
    first checks (ru 0.94 at 1.1 s), although the trim counts it as speech by the end (6.2 s against ru.wav's 5.1 s);
    after a second of digital silence it is, and tinylid hears it as uz (pink 0.67, white 0.52 at 1 s), not as
    `other`. No real-model run has `other` sure on top followed by a real language (ar.wav has nothing after it), so
    the noise lead-in that would pin a fallback (the review's scenario B) and the switch-bar ruling rest on the fakes.
  - **The fallback:** the session works it out at the dictation's start (`ChatInputDictationLanguages.otherFallback`,
    logged as `other → ru (first keyboard)`): the first a pack writes of the keyboard up's language (the focused
    composer's `primaryLanguage`, else the chat's stored input language), the first enabled keyboard's in Settings
    order (`UITextInputMode.activeInputModes`, past emoji, dictation and anything that isn't a language; that one only,
    the user's choice) and the system's (`Locale.preferredLanguages.first`). A keyboard language no pack writes moves
    on to the next source. None written: `other` counts for nothing. Never with Auto-Detect off (tinylid restricted to the checked
    languages, since 2026-11-24, has no fallback) or a picked language (no tinylid), never in message transcription. The engine still supports system routes (its tests use them).
- **Routes** (`SpeechRoute`: a pack with **one language**, or a system language). **One language per tinyasr session
  or file** (the user, 2026-11-24/25: "It is important that we pass only one language to tinyasr"; a session in
  `en,ru` decoded each and kept the surest, and sometimes lost one language's text, in tinyasr 3 and 6 alike;
  `SpeechRoutingTests.testEveryRouteHasOneLanguage`). The guide passes a pack's candidates together; we don't.
  - **The remembered start** (the user, 2026-11-25: "use that as the first language until tinylid is sure, if the
    keyboard is not up"): with the keyboard down the language tinylid was last sure of starts the dictation; with it
    up the keyboard's language leads (`ChatInputDictationLanguages.candidates(keyboardIsUp:)`). On a remembered start
    only a sure verdict moves the dictation: tinylid's `other` stands for the remembered language (not the keyboard's
    fallback) and the stop's unsure verdict keeps it (`DictationCoordinator.isOnRememberedStart`;
    `testARememberedStartStaysUntilTinylidIsSure`). The language is saved as soon as tinylid is sure of it (the
    session's `languageConfirmed`), not only when the text is sent or kept: an English device's first keyboard no
    longer starts every Russian dictation after a cancelled one.
  - The starting route (`startingRoute(remembered:)`, the guide of 2026-11-24, §7.1): the remembered language (the
    last tinylid was sure of in the person's speech; no candidate) through `route(for:)` when a pack writes it; else
    the first candidate a pack writes, alone, on the pack the guide's score picks (`1000 × quality + 10 × other
    candidates + 1 if downloaded`, as an order: the best model of the language, `qualities` from
    `SpeechModelCatalog.packQualities`; then most candidates; then downloaded); else (no candidate any pack writes, a
    German keyboard alone) the first downloaded pack, else the first listed, in its first language, where tinylid takes
    it from there (until 2026-11-25: no route, "unavailable"), only when tinylid runs (`fallsBack`: the coordinator has
    an identifier; with a picked language or one checked, unavailable as before). Messages take it too, with no tinylid
    verdict (the guide's §8.3's starting route). No pack: no route. A pack to download for a language
    (`route(for:)`'s step 3, `routeAmong`'s last) is the model of it too, not the server's first that writes it
    (`testAPackToDownloadIsTheBestModelOfTheLanguage`).
  - **A loaded file's own languages win** over its record's and its name's (the guide's §3.1, since 2026-11-25): the
    store reports a pack's codes at each load (`DictationModelStore.loaded`), the library keeps them while the file is
    on the device (`SpeechModelLibrary.noteLanguages`, `fileLanguages(for:)`, in its manifest), and routing reads them
    (`SpeechRouting.fileLanguages`). So English, which the Uzbek model writes and its record ("uz") doesn't say, stays
    on it once it has loaded (`testALoadedFilesOwnLanguagesWinOverItsRecords`); before its first load, the record and
    the name still decide.
  - `route(for:)`: the current pack, a downloaded one, one to download if a candidate or sure; else the system
    recognizer if it takes the language.
  - `routeAmong`: the most likely language at 0.10+ that a pack can take, on its pack (the current one, else a
    downloaded one, else the model of the language; `testRouteAmongTakesTheMostLikelyLanguage`: the pack holding most of the
    share let es 0.30 beat ru 0.42). **A pack that isn't downloaded counts only for a candidate** (the guide's §7.3;
    `testRouteAmongCountsAModelNotDownloadedOnlyForACandidate`): an unsure verdict neither downloads a model for a
    language the person doesn't use (a voice message) nor picks one the stop's pass can't run (it doesn't download).
    So the 2026-11-18 Portuguese phrase after a Russian fallback gets its pass when en-es-it-pt is on the device, as
    in the app it always needed. With `keepingCurrent` (the coordinator: the language was confirmed, at the stop
    only `other`'s can be) the current language stays when the most likely one is on its own pack and it is within
    `keepCurrentMargin` (0.10) of it (`testTheCurrentLanguageIsKeptOnlyAgainstItsOwnPack`), so an
    unsure stop doesn't replace the live text with a pass in a language barely more likely
    (`testAnUnsureVerdictKeepsTheCurrentLanguage`, `DictationCoordinatorTests
    .testAnUnsureStopKeepsTheLanguageAnOtherConfirmationSwitchedTo`); an unconfirmed starting language isn't kept
    (`testAnUnsureStopDoesntKeepAnUnconfirmedStartingLanguage`). A language `other`'s fallback switched to that
    tinylid scores under the floor at the stop (`other` 0.62, en 0.22, ru 0.09) gives way to English: a choice, made
    in the review of the one-language change (keeping it would undo the user's "routeAmong first is fine" for pt).
  - **A likelier language with no model on the device keeps the live text** (the review of b71bb46562): `routeAmong`
    gives nothing when a language it may not take is likelier than everything the chosen pack writes at the floor
    (es 0.34 beside uk 0.33 + ru 0.25 still goes to en-ru-uk), and the stop's `other` fallback then doesn't run
    either (`SpeechRouting.writesAtFloor`: it runs only when no real language reaches the floor). A ruling (the
    re-review of 21de266078): also with the fallback's own language at the floor, since a Portuguese phrase (`other`
    0.66, pt 0.20, ru 0.10) and Russian speech (`other` 0.62, es 0.25, ru 0.12) give the same shape
    (`testTheFallbackDoesntRunWhenALikelierLanguageHasNoModelHere…`).
  - With Auto-Detect off the checked languages start with the person's own (the remembered one, the keyboard up, the
    other keyboards; `ChatInputDictationLanguages.enabledInOrder`, the guide's §7.1), since the first is where a
    dictation starts.
  - A route is another one when its pack or its language differs, so **another language of the same pack switches**
    (ru heard on en-ru-uk [en]): the recognizer is replaced and the capture replayed in it from the cut, at the stop a
    file pass. Since 2026-12-03 (the language track, Dictation step 3) a switch keeps the words shown before the run of
    pieces it is decided on (from the last sentence end within a piece before it), unsure ones too, in the first 30 s
    as well, unless that run starts at the dictation's start (the start was a guess): the en→ru clip, its English
    written by the time the turn is decided (as live), keeps both English sentences, 14 words, the second still unsure
    (`DictationReplayTests.testEnglishThenRussianSwitches`); keeping only finalized words, as 5b2a585cd did, it kept the
    first sentence alone, and the Russian route replayed the second (before the track, the whole capture: it came out
    in Latin letters, the en-ru-uk model writing English).

## Dictation (`DictationCoordinator`, guide §7.1)

1. Recognition starts on the first audio, on the starting route; the whole capture is kept.
2. With Auto-Detect (an identifier), tinylid hears **each piece of the speech once** (the language track,
   `LanguageTrack`; the owner, 2026-12-03, on SO-91: "do it the best-practice way, so it works as well as possible"):
   at 1 and 2 s of speech the open piece as it is so far (the first decisions, as before; not kept), then each piece
   when a pause (1 s with no kept frame) closes it once it holds 1 s (`minimumPiece`), or at 3 s with no pause
   (`maximumPiece`), so a turn inside a long stretch is placed to within 3 s (SO-89). One identification at a time
   (`isIdentifying`; the stop waits for it). Cost: tinylid hears the speech about once (62 s of audio a minute of
   speech on the replay below, against 158 s with the latest-30 s verdicts), ~2 ms a second of speech with Accelerate
   on the host M4, never more than ~4 s of audio a live decision (the old late switch heard up to 60 s: its window and
   the walk); the stop's verdict with no language confirmed in the speech still hears up to the latest 30 s (step 4).
   The trim is scanned once a buffer for the open piece, the speech seconds and the pause (`SpeechTrim.kept()`; three
   scans a buffer in 5b2a585cd, the review's nit). Until 2026-12-03: windows of all the speech (the latest 30 s past
   30 s) at 1, 2, 5 and 10 s and after each
   pause (`testPiecesAtThePointsAtPausesAndEveryThreeSeconds`, `testEachPieceOfSpeechIsHeardOnce`,
   `testNoPieceHearsSpeechBeforeThePiecesHeard`, `testALanguageTurnedToAfterThirtySecondsIsFound`). Restricted (the user,
   2026-11-26; the guide's §7.2, our rule from 2026-11-25 until then, listed every language a listed model writes) to
   the keyboards' languages (both of a two-language keyboard: it is two input modes, tagged `ml=1`, and
   `activeInputModes` lists both, checked on the iOS 27.0 simulator), the system language and the languages the models
   on the device write, each only when a pack writes it (`SpeechRouting.identifiableLanguages(keyboardLanguages:
   systemLanguage:)`; spec `docs/superpowers/specs/2026-11-26-dictation-keyboard-languages-only-design.md`;
   `dictationLanguageList` puts it together). A language the track settles on is then always one of those, so a
   dictation downloads a model only for the person's languages (a language picked from the card's menu, and a voice
   message's transcription, still download theirs, and the latter's model then widens the list); a remembered language
   outside the list doesn't start a dictation; with no candidate the dictation starts in the list's first language.
   When the list would be empty (none of the person's languages has a model, none on the device) dictation isn't
   offered at all (the user, 2026-11-26: "simply hide the dictation UI"; `ChatInputDictationLanguages.isOffered`,
   Telegram's own language counting as a keyboard since 2026-11-26, `dictationKeyboards`;
   `SpeechModelLibrary.hasDownloadedPack`, cached for the composer's layouts); the session still fails as unavailable
   then rather than run tinylid with an empty list, which `tinylid_restrict` reads as no limit. Speech in another
   language lands on its closest listed one (Ukrainian with only Russian counts as Russian), else on `other`, whose
   fallback then applies. Less, since 2026-11-26 (the user; close languages only): a language with no keyboard that
   tinylid counts as close to a keyboard language on a model writing both is left out (`SpeechRouting.closeFolds`,
   `TinyLIDModel.closeLanguage`: the model file's own groups), so Ukrainian speech with a Russian keyboard and no
   Ukrainian one is written in Russian, and a remembered Ukrainian starts in Russian; Spanish with an English keyboard
   stays Spanish (not close). Spec `docs/superpowers/specs/2026-11-26-dictation-close-keyboard-languages-design.md`.
   With Auto-Detect off and several languages checked, tinylid runs too, restricted to them
   (`TinyLIDIdentifier(store:restrictedTo:)`, `tinylid_restrict`; `ChatInputDictationLanguages.identification`): one
   language per session means something must choose among them. One language checked, or a language picked from the
   card: no tinylid.
3. **The language track decides** (`LanguageTrack`; one rule for the start, a switch, where it turns, a false switch
   undone and how far back text may be rewritten; it replaced the bars, the 0.80 switch bar, the late switch's walk,
   `turnPieces` and the `Undo` record of 2026-12-02/03, SO-84 ... SO-91):
   - **The model:** every language a route could write is a state of a hidden Markov model; a piece is evidence for
     each (`LanguageTrack.evidence`: the log of tinylid's probability; `other`'s and unlisted classes' share spread
     evenly, since they name none of them; at least 0.02, so one piece counts for at most 3.9 nats); a change of
     language between two pieces costs 2.5 nats (`switchPenalty`); the starting language (the keyboard's, or the
     remembered one) starts 2 nats ahead (`startBonus`). The Viterbi path over the pieces of the latest 30 s of speech
     (`horizon`, tinylid's window) gives each piece's language. tinylid confuses close languages (the model file's
     groups: ru/uk, id/ms) on short speech, so a piece of `s` seconds gives 0.2/s of its probability to its close
     language too, at most half (`closeConfusion`; FLEURS dev: 2 s of Russian heard as Ukrainian 15% of the time, 1 s
     35%, 3 s 10%).
   - **Following it:** the route follows the latest piece's language (once it leads the route's own by 0.5 nats,
     `decisionMargin`, when the track chose the route: two languages about as likely don't take turns; the starting
     route has its bonus), and its text is written from where that language's run of pieces starts
     (`Decision.from`): where the text shown isn't in it yet (`rewriteStart`, `textParts`), the route that writes it
     hears the capture from there, the words shown before it staying, finalized or not (`head(before:)`,
     `keptHead(of:before:includingVolatile:)`, `joined`): the recognizer that wrote them is replaced at the cut, so they
     can't change any more, and tinyasr commits a sentence only at a pause it hears as the end or 1.5 s and two
     agreeing re-decodes after it, so at a turn the sentence before it is often unsure (the review of 5b2a585cd, which
     kept finalized words only: on the real models the en→ru clip's second English sentence was never committed, even
     waited for 60 s, and on the replay below 8.0% of the held-out speech came out in the wrong language against 1.8%
     keeping the words shown). **The turn is taken at a sentence end** shown within a piece (`maximumPiece`, 3 s) before
     the run's start, when there is one (`sentenceCut`: . ? ! … 。 ？ ！, halfway to the next word; never back across text
     another language wrote, nor before the pieces still on the path: the sentence end is a word of the text part the
     cut falls in, written by its route from the part's start; a log line "the turn at the sentence end before ... s";
     the review of 41b701edf: en, one short es piece the track kept, then ru, and the ru turn went back to the en "you."
     and wrote the es text again in Russian, which three weighed languages can do and two can't,
     `testATurnAtASentenceEndNeverReachesBackOverAnotherLanguagesText`): the track places a turn to a piece, so the old
     recognizer's words for the new language's first second or two can end before the run starts (on the real models
     "... fine with you. Sududy of masque", the English recognizer's "Сегодня в Москве"), and a language is likelier to
     turn at a sentence end than inside a sentence; on the replay 1.8% → 1.6% held out, 0.96% → 0.80% on the half that
     chose the window. That is the best case: every turn in the replay's data is at a sentence end (a FLEURS clip's
     end). A language turned to mid-sentence costs the old language's words after the last sentence end, up to a piece
     of them, written again in the new language (the fake "sududy" in
     `testASwitchTakesTheTurnAtTheLastSentenceEndBeforeItsRun` lies in the English audio and is written again in
     Russian). A word kept as shown can keep tinyasr's display-only "..." (its plain full stop in a pause it expects the
     speaker to go on after; rare: the old recognizer wrote nothing for the new language's speech), which also counts as
     a sentence end; kept as the user ruled for "..." (`head(before:)`; restoring the full stop is the owner's call).
     Only backwards: a turn inside the run's first piece (the late ru→en clip's last Russian word, "саду.", 40.88 ...
     41.12 s, in the piece the English run starts with) is written again in the new language; snapping forward to a
     sentence end there measured 1.1% on the replay, but a later decision would cut back again unless the forward turn
     were found the same way every time (an open item). From the dictation's start the route hears the whole capture
     (the start was a guess).
     Like a CUSUM test, a switch needs the new language's evidence summed over its pieces to beat the old one's by the
     penalty: **one piece switches only when it alone outweighs the penalty** (about 0.93 against the rest on a 3 s
     piece, 0.97 when the track chose the route; SO-87: any single late verdict at the bar did), and is undone when
     the language comes back; the run starts where that evidence began (the turn, to a piece, in the first 30 s too:
     the en→ru clip above). On a tie the change is taken as late as it can be: no text is rewritten on speech tinylid
     couldn't tell.
   - **The undo is the same rule** (SO-84): a switch later evidence doesn't hold up drops out of the path when the
     language before it comes back (two pieces heard as Russian amid English, 4.4 nats, cost two changes, 5), so the
     returning language's run reaches back over it and its text is written again. **A real second language stays**
     (SO-88, mitigated rather than fixed) once its pieces cover the two changes it costs, however long ago: six pieces
     of Russian between English are kept when English returns; a real insert whose pieces sum under 5 nats (two 3 s
     pieces at 0.92) is still written again in the returning language. Nothing older than the horizon is rewritten,
     confirmed or not (SO-86): pieces that leave it keep the language their text was written in
     (`LanguageTrack.before`); the one exception is a cut with no timed word before it (Apple's untimed text with no
     words kept earlier), where the whole capture is heard again, as before.
   - **Confirmed** once the latest language leads every other path by 4 nats (`confirmMargin`; the starting language
     at 0.9 against 0.1 on one piece, another language on two or three), and **reported** (remembered,
     `languageConfirmed`) only when tinylid put it on top of some piece of its run (`Decision.isNamed`, the review of
     5b2a585cd, as the sure verdicts before needed it on top): a run backed only by `other` standing for it, or by the
     share of classes that name none of the languages, confirms the route alone, as `other`'s guess does
     (`testALanguageNeverOnTopIsNotNamed`, `testALanguageNeverOnTopIsFollowedButNotReported`). On the replay below no
     wrong language was confirmed (the bars confirmed 1 of 118 dictations wrongly). A confirmation is of the speech its
     route wrote: after a switch to another language it is cleared until that one is confirmed. A confirmed language no
     route here writes (its pack couldn't be had) is reported once but isn't the dictation's language.
   - **`other`** stands for the fallback (as before: only on top, at its own probability, never summed; the remembered
     language on a remembered start) only when it is sure at the piece's bar (`SpeechVerdict.bar`: a Portuguese phrase
     heard as `other` 0.68 isn't Russian evidence) and **until a real language is confirmed**: after, it names none of
     the person's languages, so it counts for none (SO-87: 10 s of a television in another language no longer take a
     confirmed Russian dictation to the keyboard's English). A sure `other` that the route follows confirms the
     fallback for this dictation, unreported, as before.
   - **Tests:** `LanguageTrackTests` (the evidence, `other`, close languages, the start, one piece against two, the
     undo, a real second language, the horizon, confirmation and naming, provisional pieces, ties), and in
     `DictationCoordinatorTests` `testALateTurnKeepsTheTextBeforeIt`,
     `testASwitchKeepsTheWordsShownBeforeTheTurnFinalizedOrNot`, `testTheKeptHeadAtASwitchIsEveryWordShownBeforeTheCut`,
     `testATurnIsTakenAtTheLastSentenceEndBeforeItsRun`, `testASwitchTakesTheTurnAtTheLastSentenceEndBeforeItsRun`,
     `testALanguageNeverOnTopIsFollowedButNotReported`, `testOnePieceOfAnotherLanguageDoesntSwitch`,
     `testPiecesUnderThePenaltyChangeNothing`, `testAFalseSwitchIsUndoneWhenTheLanguageComesBack`,
     `testARealSecondLanguageBetweenTwoRunsStays`, `testOtherAfterARealConfirmationCountsForNothing`,
     `testAShortPieceHeardAsTheCloseLanguageDoesntSwitch`, `testATurnInsideAStretchIsPlacedToAPiece`,
     `testNothingOlderThanTheWindowIsRewritten`, `testATurnInsideTheFirstThirtySecondsKeepsTheTextBeforeIt`,
     `testCloseLanguagesHeardInTurnDontFlipFlop`, `testTheStopHearsTheOpenPieceAsTheLastOne`,
     `testAPieceBeingHeardHoldsOffTheNextAndTheStop`; on the real models `DictationReplayTests
     .testALateTurnToEnglishKeepsTheRussianBeforeIt` (the switch at 40.1 s of speech, 3 s into the English, 103 Russian
     words kept before 40.88 s; the latest-30 s verdicts switched at 61 s), `testAnEnglishSentenceInsideRussianIsKept`,
     `testAUkrainianTurnAfterRussianIsFound`, and `testEnglishThenRussianSwitches` (the English, both sentences,
     kept, the turn at "you."). These and the fallback comparisons feed the audio in step with tinyasr (`lockstep`:
     what a switch keeps depends on how far tinyasr has got, so a feed faster than it made the text differ from run to
     run). The evaluation that tuned it is below ("The language track: the offline replay").
   A switch to another route replaces the recognizer; the new one gets the capture from the cut in 320 ms pieces (its
   text grows and replaces what followed the kept words). A failed switch goes back to the working route with the
   words that route kept and their languages (`workingTextParts`); the track goes on naming the failed language, which
   isn't switched to again. The whole capture is still heard when no timed word ends before the cut and none were
   kept earlier (Apple's text without times; tinyasr's words have times, finalized or not), as before.
4. Stop: the recognizer finishes. With a language confirmed in the speech itself, the open piece (at least 1 s) is
   heard as the last piece, and a route the track then names is one pass over the capture from its run's start (SO-77
   in part: a turn right before the stop still moves the text; `testTheStopHearsTheOpenPieceAsTheLastOne`). With no
   language confirmed in the speech itself (none, or only `other`'s guess), one more verdict on the speech, its latest
   30 s (`testTheStopsVerdictHearsTheLatestSpeech`; a real language at 0.60 after at least 1 s → `route(for:)`, reported once its route
   writes it; on a remembered start nothing else moves it; else `routeAmong`; else `other` at 0.60 with no real language at the floor
   → the fallback's route, unless `other` confirmed it already); another route → one full-context pass
   (`DictationFilePass`) whose text is the result.
5. tinyasr is waited for however long its backlog takes; any other recognizer (Apple's stand-in) is given up on after
   2.5 s without progress.
6. **A stand-in while the pack downloads** (the user's decisions, 2026-11-18; the ledger
   `.superpowers/sdd/designer-port/progress.md`, "Apple stand-in during a pack download"). The maker says the route's
   recognizer waits for its pack (`downloading`: nothing on the device serves it, `library.localURL(for:) == nil`).
   - **When:** once the language is known: no identifier (Auto-Detect off, a picked language) and a route of one
     language, or a sure verdict (a switch to the downloading pack, or one confirming the starting route while its pack
     still downloads; then the confirmed language). Auto-Detect off with several enabled languages has tinylid among
     them since 2026-11-24 (below), so it waits for a sure verdict as Auto-Detect does. Before a sure verdict nothing
     changes.
   - **What:** the session's `makeStandIn` writes that language: the whole capture replayed, then live; its text is the
     dictation's. A confirmed language that changes on the same route, or a second switch, starts it over.
   - **Hand-over, unseen** (the user: the stand-in "should be transparent to the user"). A stand-in that has written
     (its own flag, `standInWrote`: a text with a word in it) writes on while the pack's recognizer hears the whole
     capture again; both get the live audio. The pack's text is held until it has caught up (`hasCaughtUp`) or is
     final. Caught up: at least as many words as the text shown (the live card's `chatInputDictationLiveHoldsText`
     rule), anywhere; or, with fewer, something written, in a pause, and less than `catchUpAllowance` (1 s) of the
     *live* capture left unheard. The pause: the trim's silence after speech (`SpeechTrim.silenceAfterSpeechSeconds`,
     counted from the end of its 210 ms margin) at least `catchUpPause` (0.4 s, so about 0.6 s after the last frame of
     speech), and heard into (unheard under the pause's length). Mid-speech tinyasr's text lags what it has consumed,
     so fewer words would shrink the text at the swap (the review of the fix pass, 2026-11-18). Unheard is measured by
     what tinyasr has consumed (`DictationRecognizerCallbacks.consumed`, which `TinyASRRecognizer` reports after every
     piece, text or not), not by its last word's end, which stays far behind the live end in a silence; it runs faster
     than real time, so its backlog shrinks and the rule is reached (a long silence still swaps). Then the stand-in goes
     and the pack's text replaces its in one piece: `transcriptUpdated`'s `replacesText`, which the card shows with
     `showLiveText(crossfade: true)` and the field with `crossfadeFieldText` and `resetText`: laid out at once at full
     strength, with only a snapshot of the old text, riding inside the text view (it follows the card's text moving up
     a line and the field's scrolling; the card's text view and the field's clipping container clip it), fading out
     over it in 0.22 s. Words the two share don't move or dim (the user's own text around it in the field neither); the
     ones that differ show both for that moment, the old fading. No word comes in again. A replacement that arrives
     while the card holds its text over a resumed recording (`heldText`) or the field holds a taken-in text
     (`heldWordCount`, or the stop button's drop) is carried, and the text let go comes in the same way, as it does
     when it parts from the held text before that text's last word (`chatInputDictationLiveReleaseReplacesText`: Record
     more after a pause whose text was Apple's); the first update after the card's hold timer let the hold go with
     nothing written yet is let go by that rule too (`chatInputDictationLiveUpdateReplacesText`, fix pass 3's M2; the
     field gets it as `heldWordCount` 0). A final text with no word in it leaves the stand-in's. A stand-in that
     wrote nothing hands over at once, as a switch. (Comparing with the capture's length *at the hand-over*, the
     brief's first rule, swapped while tinyasr was still behind on what was said during its replay, shortening the
     text: the coordinator's call, 2026-11-18.)
   - **Stop during the catch-up:** with at most `stopCatchUpAllowance` (1.5 s: the catch-up's allowance plus about
     one piece, as consumption is seen only per piece) of the capture unheard by the pack's recognizer, the stand-in
     goes (its text stays shown) and the pack's recognizer finishes; it always answers, so neither the no-answer
     timeout nor the stand-in's end can end the dictation meanwhile, and its final text replaces the stand-in's before
     `finished`. It failing keeps the stand-in's text (before the stop, the stand-in writes on to the end). Further
     behind, the stop comes first (the user's decision for a stop before the pack): the stand-in finishes and its text,
     the one shown, is final, so Edit, Enhance and the field's Send take what the card shows, as its own send does,
     without waiting for tinyasr's replay (4–12 s on a phone); the pack's recognizer is cancelled for this dictation
     (the pack stays downloaded) and nothing it still posts counts. A stand-in that ended before the stop has already
     left the pack's recognizer writing alone: that stop waits for it whatever its backlog (the stand-in's text stops
     where Apple's did).
   - **Stop first:** the stand-in's text is final, with no wait for the pack (its download goes on), under the
     no-answer timeout. But a pack that lands after the stop while the stand-in has written nothing is used (the text
     shown may be an earlier route's): it hears the whole capture and finishes. A stand-in that times out silent before
     the pack lands still ends the dictation empty (the stand-in's ruling, unchanged).
   - **Failures:** a pack that fails leaves it writing to the end. A stand-in refused (no permission, not on device),
     ending before the stop, or failing after it with nothing written is not asked for again in that language, and
     the pack is waited for, as without one.
   - **Its make limit** (`Configuration.standInMakeTimeout`, 3 s; its SpeechAnalyzer path, `AnalyzerRecognizer.make`,
     doesn't promise to answer): at the limit it is given up on (taken as refused) only when something waits on it
     (the review of the flag's fix pass, M-a): the stop, which then waits for the pack, or a pack whose download failed
     meanwhile (`deferredMakeFailure`, which waits for the stand-in's answer), which then ends the dictation as
     without a stand-in instead of never. With nothing waiting it stays asked for, and one that answers late writes,
     its language not refused; a stop or a failed pack after the limit gives up on it at once.
   - **Apple's recognizer** (`AnalyzerRecognizer`, iOS 26+): its audio is converted and handed to the analyzer on a
     serial queue of its own (`feedQueue`, `.userInitiated`: the person watches the live words), in order, its finish
     queued behind, so the replay of the whole capture is never converted on the main queue; word times from
     `audioTimeRange`. The no-answer rule (step 5) applies.
   - **Refusals across dictations:** what each of Apple's paths found it doesn't run on this phone is remembered per
     language for the app's launch (`ChatInputDictationStandInMemory`); the session rules out the languages neither
     path can write (`appleStandInsRuledOut`, through `Configuration.standInsRuledOut`, which the coordinator reads
     when it first considers a stand-in in a dictation, a pack downloading and the language known, and not otherwise):
     SpeechAnalyzer before iOS 26 or found not on device, and `SFSpeechRecognizer` without Speech Recognition granted
     (read then, once a dictation, never remembered) or found not on device; denied or restricted, all of them. Those
     are never asked for. Nothing that may pass is remembered (a recognizer not available now, Apple's model
     downloading, an analyzer that didn't start). The `SFSpeechRecognizer` path's locale (a recognizer made for each of
     the language's supported locales, on the main queue) is found once per language and given locale for the launch
     (`speechFrameworkLocale`), only once Speech Recognition is granted; the debug availability line reads the same.
   - **The line:** `standInState` (`asking`: the maker hasn't answered; `writing`). While a stand-in writes, no
     "Downloading… N%"; while one is asked for (Apple's model checked, quick, no prompt) the line stays as it was: up,
     it goes on showing the download and goes only if Apple then writes; not up, it doesn't come up, and comes only if
     Apple refuses. So it never blinks: not at a refusal, not at the first audio of a picked language whose pack
     downloads, not between two stand-ins at a switch (`ChatInputDictationDownloadText.shownProgress`, which the
     session applies to its `downloadProgressUpdated`, so the card and the field both). One still asked for past
     `standInMakeTimeout` is `none` (the line shows, as after a refusal); should it answer late, it is `writing` and the
     line goes (the coordinator's ruling in the review of the flag's fix pass, M-a: the one blink left, rather than no
     line for as long as Apple hangs). The ruling that hid it while
     asked for (for a permission prompt that dictation no longer shows) is overturned.

**Word times** (`DictationTranscript.segments`): each word of the text (UTF-16 range) with tinyasr's start and end, a
Khmer syllable joined into its word; the volatile tail's words too. Times count from the first sample the recognizer
got, which is the capture's first for every recognizer (a switch replays from it) and for the file pass; the session
adds where that sample was in the recording (`ChatInputDictationAudioSource.handedOverStart`, past the recording tap's
150 s window), so they are the voice draft's trim-handle seconds. Apple's stand-in counts from the same sample (it is
replayed the capture): SpeechAnalyzer's `audioTimeRange` runs (contiguous input from 0) and `SFTranscriptionSegment`s'
timestamps, made words by `DictationWordTimes` (none when untimed, as `SFSpeechRecognizer`'s partial results may be: the
card's trim then cuts no words, only the voice).

The app: candidates are the keyboards' languages only, the one up first (`ChatInputDictationLanguages
.dictationCandidates`, four at most; the guide of 2026-11-24, §7.1: the app's, the device's and the phone number's
country's languages were candidates until 2026-11-25, and aren't necessarily spoken), with the remembered language
beside them (`remembered`, the coordinator's `Configuration.remembered`); none a pack writes still dictates with
tinylid, on the first downloaded pack; with Auto-Detect off, the
enabled languages, the person's own first, and tinylid among them when there are several (one alone: no tinylid; the
"Routes" above); a language picked from the live card's menu, alone and with no tinylid
(`identifiesLanguage: false`). **Dictation is on-device only** (the user's decisions, 2026-11-17 and 2026-11-18): the
session keeps only candidates a pack writes and routes with no system languages (`routing()`'s `systemLanguages: []`);
`transcribedLanguages` is the packs' languages (the speech settings' old `systemFallback` key is no longer read or
written). Apple's recognizers (`ChatInputDictationAppleRecognizers.swift`) are never a route, only the stand-in while a
pack downloads (step 6 above), and never send audio off the phone:
- iOS 26+: SpeechAnalyzer's `DictationTranscriber`, only with Apple's model for the locale already installed (its
  download is never asked for). It needs no Speech Recognition permission: Apple's "Asking Permission to Use Speech
  Recognition" says that process "only applies to speech recognition using SFSpeechRecognizer"; SpeechAnalyzer's
  transcribers "don't send audio data of the user's voice to Apple's servers".
- Otherwise `SFSpeechRecognizer`, only with `supportsOnDeviceRecognition`, and `requiresOnDeviceRecognition` set, and
  **only if Speech Recognition is already granted** (`.authorized`; the user's decision of 2026-11-18, "Only if already
  granted"). Dictation never asks for it: there is no `requestAuthorization` call anywhere in dictation, and not
  determined yet means no `SFSpeechRecognizer` stand-in. The status is read at each stand-in, never remembered; the
  recognizer is made and `supportsOnDeviceRecognition`/`isAvailable` read only once it is authorized. The app's only
  other speech prompt is master's `LocalAudioTranscription` (behind the experimental `localTranscription` setting), so
  `NSSpeechRecognitionUsageDescription` stays, with master's wording.
- Denied or restricted: no stand-in on either path; neither possible: none (the pack is waited for, the line shows).
- **The locale** (item 7, the user, 2026-11-18): on each path the given locale first; when that path doesn't have it on
  the phone, any locale of the same language it does have (`DictationStandInLocale.choose`, host-tested: the
  candidate's region, then the device's, then the first by identifier). SpeechAnalyzer: the given one as
  `supportedLocale(equivalentTo:)` maps it with its model installed, else among `DictationTranscriber.installedLocales`
  (confirmed by `AssetInventory.status`). `SFSpeechRecognizer` (only once granted): the given one on device, else among
  its `supportedLocales()` of the language with `supportsOnDeviceRecognition`. Why it matters: a language found outside
  the candidates comes without a region ("pt"), which SpeechAnalyzer maps to pt_PT while the phone has pt_BR's model
  (seen on the Duo); likewise es_MX/es_US against es_ES, en_GB against en_US. The choice and its reason are logged, and
  the debug availability line reports the locale each path would use.

## Voice and video messages (`MessageTranscriber`, guide §7.2)

**The audio (Nanogram, 2026-12-02):** a voice message's Ogg Opus is decoded by libopus straight at 16 kHz
(`OggOpusPCMDecoder` in OpusBinding, `VoiceMessageAudio` in ChatMessageLocalTranscription); anything else sent as a
voice message (a bot's MP3 or M4A) and video messages go the old way (`convertOpusToAAC`, then `MessageAudioDecoder`).
On the host M4 a 58 s message: 30 ms of CPU and 3.9 MB at the peak, against 206 ms and 20.5 MB through AAC; tinyasr
wrote the same words from both on six clips. The level for the log is vDSP's, on the decoding queue.

The first 90 s cut to speech; tinylid on the first 30 s of it (waited for up to 30 s the first time); at least 0.5 s
of speech for a verdict. Sure at 0.60 → `route(for:)`; `other` on top at 0.60 → an unknown language; otherwise unsure
→ `routeAmong` (`other` under the bar too, since 2026-11-25); no verdict or `nospeech` → the starting route. Someone
else's speech, so **no candidates** (the guide of 2026-11-24, §8.3; `MessageTranscriber.routing`): the starting route
is the first downloaded model, else the first listed, and an unsure verdict takes only downloaded models (§7.3).
tinyasr's whole-file mode in the route's one language, with the beam. The settings' switch (On-Device Voice
Transcription) decides, one value with Premium (off by default) and one without (on;
`SpeechRecognitionSettings.transcribesLocally`); with it on, Transcribe shows without Premium and spends no trial,
and **the server is never used** (the user, 2026-11-24). **A secret chat's are always on the device**, whatever the
switch, and Transcribe shows there only where the device can (`LocalMessageTranscription.isEnabled(context:peerId:)`;
before 2026-11-25 never). A message the
device doesn't write (a language no pack writes, `other` included; a failed step or a missing model; no speech; over 20
minutes, `maximumDuration`: the peak memory measured on the Mac, about 7 MB a minute over 55 MB,
`MessageMemoryMeasurementTests`) ends `.failed` (`MessageTranscriptionScheduler`): its reason is stored on the message
(`LocalTranscriptionFailure`, derived data "tinyasr.failure", with the transcription's error) and the bubble says it
("German can't be transcribed on this phone yet.", "No speech detected", "too long", "Couldn't transcribe this on your
phone."). Transcribe again retries; a later success clears the reason. With the switch off, Transcribe is the server's,
as before. **How a transcription was made is kept** (the guide's §8.3, since 2026-11-25): the device's path marks the
message at its first store or failure (derived data "tinyasr.local", `LocalTranscriptionMark`; one made before counts by
its word times or reason), and a server request clears the mark, the reason and the word times
(`LocalMessageTranscription.forgetOnDevice`), so neither shows on the server's text. Opening a transcription made the
other way than the switch (or a secret chat) says now makes it anew that way (`LocalTranscriptionWay.remakes`: the
device's only for a message within the limit, where its path runs, and not again this launch after it failed; the
server's only when the switch itself was turned off, never because the device's path is merely unavailable, and only
where it is allowed, asked only then, since asking shows Premium's tooltip); a remake that fails leaves the other
way's finished text as it was (`failureReplaces`). Debug Settings ▸ "Delete Local Transcriptions" removes every transcription the device made
(`LocalMessageTranscription.deleteAllMadeOnDevice`; TelegramCore's `deleteLocallyMadeTranscriptions` scans each chat's
voice and video messages for the device's marks). The device's path has no Premium, trial or cooldown: the trial cooldown never locks its Transcribe
(`LocalMessageTranscriptionGate.isLockedByTrialCooldown`), and a secret chat's round videos transcribe too
(`isTranscribable`: they are never in the cloud namespace). An unsure verdict with no model of it on the device is an
unknown language ("other"), never one a listed model writes by name. A ruling: one open while the switch flips isn't closed then (the bubbles keep
their expanded state each, unwatched), only made anew when next opened.

**Nanogram (2026-12-02, `NanogramTranscription.swift`, tests `NanogramTranscriptionTests`).** After `decide`,
`MessageTranscriber.run` hands the message to `runNanogram` when `Configuration.nanogram` is set (voice and video
messages, `makeMessageTranscriber(nanogramEngines: true)`; story captions and tests keep upstream's route, since
captions need tinyasr's word times): the language is tinylid's top class (or, with no
verdict, the first chosen language; never the device's locale), and `TranscriptionEngineRouting.plan` lists the engines
for it: Automatic, tinyasr where a pack writes it then Apple's recognizer; Apple First, Apple (`SpeechTranscriber`
where it has the language, else `DictationTranscriber`) then tinyasr. A missing model or a failed step goes to the
next engine, silence doesn't, and with no verdict only the first engine is tried (a guessed language is never handed on
to a second, single-language engine). Apple's step gets the transcriber's `TranscriptionCancellation`, so `cancel()`
(a dictation, a memory warning) stops it at once. tinyasr keeps upstream's route when it writes the language (`writeWithTinyASR`). The
switch is on by default with Premium too, `speech_to_text` isn't read for messages (`NanogramOnDeviceGate`), and the
server is still never used by itself: Transcribe goes where `TranscribeButtonRoute` says (on the device; "isn't
available on this phone" when the switch is on but the device can't run it; the server only with the switch off), and
the bubble offers "Transcribe on Telegram Server" under the device's result (`TranscribeOnServerRule`), stronger when
`TranscriptionQualityGate` finds the text poor. tinyasr exposes no score, so
there is no ru/uk double pass.

## Rules

- **On by default** (the user, 2026-11-20): the composer's dictation shows unless Transcription ▸ "Transcribe While
  Recording" ("Live Text While Recording" until 2026-11-27) turns it off (`SpeechRecognitionSettings.liveText`, the
  user, 2026-11-24; it replaced Debug Settings ▸ "Chat: voice dictation", `ExperimentalUISettings.chatDictation`, now
  gone; `ChatTextInputPanelDictation.isEnabled`, `ChatInputDictationFlagTests`). The killswitch still wins. Message
  transcription has its own choice, Voice Message Transcription.
- **Transcription** (Settings ▸ Data and Storage ▸ Transcription, the design of 2026-11-27; "Dictation" from
  2026-11-25, "Speech to Text" before; the user's design of 2026-11-24 moved from Settings ▸ Language ▸ Speech
  Recognition; the designer's patch of 2026-11-25 laid over it, Figma "Speech to Text · iOS";
  `submodules/TelegramUI/Components/Settings/SpeechToTextSettingsScreen`, a ComponentFlow form;
  its row carries a NEW badge and shows where on-device message transcription can run (`isOfferedForMessages`: models,
  a device that runs tinyasr, no killswitch). `speech_to_text` false, 0 or "disabled" hides only the dictation sections
  (`isOfferedOnDevice`, `SpeechToTextGate`): messages ignore that gate, and this is their only setting since 2026-12-15):
  - The first block (`SpeechToTextFeaturesComponent`, the design of 2026-11-27): one icon line each for Dictation,
    Captions and 100% Private (the icons `Settings/Dictation/Feature*`, SVGs traced from the mockup), and Learn More,
    which opens `SpeechToTextInfoScreen` (the designer's sheet: speech bars run into the chat's recording blob,
    `ChatRecordingBlobView`, public for it, `VoiceBlobView` under its killswitch, break into dust round it and come out
    as text, `SpeechToTextAnimationComponent`; "Private by Design": Fully Private, Models by Telegram, Compact
    Languages; "Understood"). Then Transcribe While Recording; the languages ("Supported Languages"); Delete All
    Languages; and **Voice Message Transcription**, On Device or Cloud-based (the server's), in place of the On-Device
    Voice Transcription switch (`SpeechRecognitionSettings.choosingVoiceMessageTranscription`). Cloud-based needs
    Premium: without it the row has a lock and a tap shows privacy's "Premium Required" toast, whose Add opens Premium
    (`.voiceToText`). The rows show what transcription does (`transcribesLocally`, the gate's value), so a value stored
    off without Premium (the old switch could) shows Cloud-based checked, unlocked, until On Device is chosen. The
    footer under it is ours: the mockup's is hidden behind the toast.
  - **Languages, one checkmark list** (`SpeechRecognitionSettings.tappingLanguage`, `choosingAutoDetect`,
    `choosingVariant`; `SpeechRecognitionSettingsTests` in `ChatInputDictationTests`): Auto-Detect, or
    the checked languages. Under Auto-Detect a language's tap chooses it alone; further taps check or uncheck; the
    last unchecked goes back to Auto-Detect. A newly checked language downloads its model (on any network).
  - **Each row shows its model** (the designer's row; `SpeechModelRowState`, `SpeechModelRowTap`,
    `SpeechModelRowStateTests`): the name, with an up-down chevron where the language has variants; under it the
    designer's arrow and the size (not downloaded, paused with the bytes so far, or "Update available · 33 MB" for a
    skipped update), the pause sign and "10.6 MB / 31.9 MB" with a progress line along the row's foot while it
    downloads, the size alone once it is in. **A tap is by where it lands** (`SpeechModelRowTap.action(target:)`): the
    row checks or unchecks (the user's "the row tap selects", 2026-11-24); the name and chevron open the variants; the
    arrow or pause sign and the size download (an update too, on any network: the guide's Update), resume or pause, and
    do nothing where no download can start (the model downloads from another row, or the library gave up on it this
    launch); the state's button shows only where it acts (`SpeechModelRowTap.rowActions`). The row's title takes those
    touches (`ListActionItemComponent.titleIsInteractive`), only on its two buttons. VoiceOver reads a row as one
    element that checks it, with its download, update or pause and Choose Variant as the row's actions (its
    `contextOptions`; the review of phase 5). A download or a pause shows only on the row tapped (the user, 2026-11-24): the model's other languages
    (en-ru-uk's) show what their files say. The variant menu's check is at the trailing edge (`additionalLeftIcon`:
    this menu draws `icon` at the leading edge whatever `iconPosition` says). Checking a language downloads the line's
    newest file now, on any network, over an older one (`ensure(updatingOlder:)`, `downloadsAfterSelection`). A pause
    stops the fetch unless a dictation or a message waits for it (`SpeechModelRequest.pause`; it keeps its partial
    data). Downloads started here keep running when the screen closes (`release`). Delete All Languages stops every
    download, kept ones and updates included, and fails the requests waiting for them (`SpeechModelLibrary.deleteAll`).
    Updates take only each line's newest record (`downloadUpdates`; the review of 2026-11-24: Uzbek's version 2 and 3
    replaced each other, 33 MB a swap).
  - **Variants** (the guide of 2026-11-24, §3.2; the user: "Follow the guide"; `SpeechModelVariants`,
    `SpeechModelVariantsTests`): a language a pack writes in several codes (Uzbek: `uz-Latn`, `uz-Cyrl`,
    `uz-Latin-Russian`; Arabic: `ar` and eleven dialects) opens a menu on its tap: the model's default first, then the
    others by their names (the design of 2026-11-27: Arabic, then Algeria, Egypt, Gulf, Iraq, Levantine, Libya…;
    `SpeechModelVariants.menu`); no plain entry. Names: "Mixed" for Uzbek's Latin with
    Russian words (the user's), else the system's ("Uzbek (Cyrillic)", "Arabic (Egypt)"), else the subtags as written
    ("Arabic (Levantine)"). The row's name is the variant in use ("Uzbek (Latin)"). The pick is stored
    (`SpeechRecognitionSettings.variants`) and used in dictation and messages; under Auto-Detect a pick only stores it;
    with Auto-Detect off it also checks the language, and the variant in use picked again on a checked language
    unchecks it (`choosingVariant`'s `inUse`).
  - Delete All Languages ("Delete All Models" until 2026-11-27), when anything is downloaded or downloading (the
    mockup shows it always).
- **Labels and a pack's codes** (tinyasr 3, 2026-11-21): routes, candidates and tinylid speak labels ("uz"); a pack
  names its own codes, and the Uzbek pack has only its scripts (`uz-Latn`, `uz-Latin-Russian`, `uz-Cyrl`).
  `TinyASRStream` / `TinyASRFile` take labels and start tinyasr in the pack's codes (`TinyASRLanguageCodes.code`):
  where a label has several, the variant picked in Transcription (`SpeechRecognitionSettings.variants`, the
  dictation's and `MessageTranscriber.Configuration.preferredCodes`), else the model's default (`defaultCode`: the
  language's own code, "ar"; else its likely script by CLDR, "uz" → "uz-Latn", "sr" → "sr-Cyrl"; else the first). No
  keyboard counts (until 2026-11-24: Uzbek by keyboard, else Latin). Codes read back as labels (language events,
  `currentLanguage`, a file's `language`), and a server record listing codes reads as its labels
  (`SpeechModelRecord.labels`). Details: `third-party/tinyasr/CLAUDE.md`.
  - **The server lists the codes in lower case** ("uz-cyrl", "uz-latin-russian", "uz-latn"; seen 2026-11-24) where the
    pack names "uz-Cyrl": `TinyASRLanguageCodes.code` matches a preferred code whatever its case and returns the
    pack's spelling (`EngineValuesTests.testAPreferredCodeMatchesThePacksWhateverItsCase`).
  - **One record a line, the newest** (`SpeechModelCatalog.packs`): the server lists version 2's Uzbek record ("uz")
    beside version 3's, version 2 first, and `pack(for: "uz")` took version 2 until 2026-11-24 (dictation downloaded
    version 2 and Speech to Text saw no variants). An older downloaded file of the line still serves until the newest
    is in (`SpeechModelCatalogTests.testALineIsItsNewestRecord`).
  - **Superseded models are dropped** (the guide of 2026-11-24, §3.3; `SpeechModelCatalog.quality`, `isSuperseded`):
    quality for a language is 2 × the model's codes for it, + 1 if any has subtags; a model goes when every one of its
    languages is offered at least as well elsewhere and one better, or when one other model holds all its languages and
    more, each at least as well (the version 6 list has the old `id` beside `id-ms`, `id` first). A language's model is
    the best one left, the first among equals (`pack(for:)`). Tests: `testAModelAnotherHoldsWithMoreIsDropped`,
    `testAModelOfferedBetterElsewhereIsDropped`.
- **A last word cut off mid-thought ends "..."** (tinyasr 3), in partials during a pause and in the final text when
  the recording stops before its last sentence seems finished; kept as is in dictation and messages (the user,
  2026-11-21: "Keep tinyasr's '...'").
- **Beam:** 4 with `dotprod`, 2 without (`DictationDeviceCapability.beamWidth`); iOS has no device tiering.
- **The live stream's clock (Nanogram, 2026-12-02):** in Low Power Mode or at thermal state serious/critical a
  dictation's stream gets `TinyASRClock.paced` (the wall clock at twice its rate: tinyasr's gap rule then spaces its
  re-decodes of the open sentence twice as far apart, as on a phone half as fast), else the wall clock
  (`DictationDeviceCapability.streamClock`, read when the recognizer is made, logged on its ready line). The live
  stream is dictation's biggest cost: 256 ms of CPU per second of audio on the host M4 (one thread, en-ru-uk, 63 s of
  Russian in 100 ms pushes) against 17 ms in file mode; paced, 177-208 (load ~10 / 30-45), words final 0.02-0.09 s
  later, the same text on that clip (a measurement; `TinyASRClockTests` checks the clock exactly and that a paced
  stream writes the clip, since two streams on machine-timed clocks can't be compared in a test).
- **Loaded models and the background (Nanogram, 2026-12-02):** `ChatInputDictationModels` releases what is loaded when
  the app goes to the background, unless a dictation, the message queue or a story's captions hold it, and a use that
  ends in the background releases at once (the idle timer doesn't fire in a suspended app); nothing is loaded ahead
  there. On the host: tinylid 34 MB (its 4-bit file unpacked to floats), en-ru-uk with the VAD 55.5 MB; reloading
  takes 17-38 ms and 118-302 ms (a busy host).
- **Threads:** the store loads every pack with the performance cores' count (`DictationDeviceCapability.tinyASRThreads`,
  2 on an iPhone). tinyasr splits its bigger steps into about four tasks a thread, which run on GCD at the caller's
  QoS, **at most that many of a step's at once** (`TinyASRParallelism.capped`; the review of the threads change, I1,
  the user's call of 2026-11-21: uncapped, 2 threads ran up to 11 tasks at once on the host,
  `testAtMostThreadsTasksRunAtOnce`). Per step: two sessions of a pack stepping at once (a stand-in's catch-up beside
  the live stream, a file pass) each run theirs. GCD still picks the cores, so one of the two may be an efficiency
  core; its worker then takes fewer tasks (they are taken one at a time). The app's models count nothing; tests ask
  for the counters (`countsTasks`). A file is written with the same words as on one thread (to the bit before Accelerate; since, the f32 products
  round per row split: a stream's end-of-utterance probability differs in the third decimal, `third-party/tinyasr/
  CLAUDE.md` "Thread count is no longer bit-exact"); a live stream's partials
  depend on how long its re-decodes take on the wall clock, threads or not (`TinyASRClock`; tests use `.frozen`).
  Details and why GCD: `third-party/tinyasr/CLAUDE.md`. The recognizer's ready line and the message line log the
  count. On the host, capped at 6: file mode (the stop's pass, messages) about 1.45–1.5x, streaming (the live
  dictation) about 1.2x (`testTimings`, two runs). **On the iPhone Duo** (tinyasr `054bd19`, before version 3's busier streams; 2 performance cores, debug build, the
  benchmark below, 2 rounds, 2026-11-21): a 30 s file in 0.54 s on one thread, **0.34 s capped** (same CPU: 0.58 s
  against 0.54–0.73) and 0.31 s uncapped (CPU 0.92 s, 60% more); a 20 s live stream's 100 ms pushes: p50 about 1 ms
  and p95 about 21 ms in all three, max 170–192 ms on one thread, 136 ms capped, 121 ms and once 978 ms uncapped
  (pushes over 100 ms: 7, 5, 4–10). Capped is the default for that: nearly uncapped's speed at one thread's CPU, and
  no stall.
- **`dotprod` gate (provisional):** without it, tinyasr isn't offered at all (`supportsTinyASR`); the host's slow path
  was 2.5x the fast one (floats). Since tinyasr `054bd19` a phone without `dotprod` gets a plain-NEON integer kernel
  instead (`TINYASR_KERNEL=neon` on the host: about 1.4x `dotprod`, measured on a loaded Mac), so the gate may be too
  strict now. Re-measure on a pre-A13 phone.
- **Apple's recognizers write a pack language only as an on-device stand-in while that pack downloads** (never a
  route; voice and video message transcription doesn't use them). The user removed "Force SpeechAnalyzer" (Apple's
  SpeechAnalyzer as the route of the languages whose model was installed, in dictation and messages; Debug Settings
  and the server's `ios_dictation_speech_analyzer`) on 2026-11-25, with the unused `systemFallback` setting: Apple's
  recognizers are only the stand-in (the alignment spec of 2026-11-24, its first table).
- `@languageid` constraint (the old ECAPA path's): released builds read only the channel's newest 10 posts for
  `LID.zip` / `LID_Legacy.zip`. Never delete those while such builds are in use.
- Both libraries abort the app on a panic. `ios_killswitch_disable_dictation` turns dictation and local
  transcription off.
- **The threads benchmark** (debug builds; `TinyASRBenchmark`, the review of the threads change): launched with
  `-tinyasr-benchmark`, the app waits for a pack writing Russian and Silero VAD on the device (dictate in Russian once
  first), then times one thread, GCD capped at the performance cores and GCD uncapped, alternating, 3 rounds: a file
  pass over `Documents/tinyasr-benchmark.wav` and a 20 s stream paced in real time (100 ms pushes: p50, p95, max,
  pushes over 100 ms), wall and process CPU time, the thermal state. On a phone: `xcrun devicectl device copy to
  --device <udid> --domain-type appDataContainer --domain-identifier ph.telegra.Telegraph --source <16 kHz mono 16-bit
  WAV> --destination Documents/tinyasr-benchmark.wav`, then `xcrun devicectl device process launch --console
  --terminate-existing --device <udid> ph.telegra.Telegraph -- -tinyasr-benchmark` and read the `TinyASRBenchmark`
  lines, which it writes to stdout itself (no `TG_LOG_TO_CONSOLE`: the app log would load the timed run; `dictationLog`
  is `NSLog`). About 4 minutes; keep the phone unlocked. The arms differ in their width and what the width costs (the
  capped arm's per-step cursor and its lock a task): no arm counts anything, and the uncapped arm is the body before
  the review less its one uncontended lock a step.
- Debug builds: `TG_DICTATION_REPLAY_CLIP` (a 16 kHz WAV played as the microphone) and `TG_DICTATION_CANDIDATES`
  (`de-DE,ru-RU`; a candidate that isn't a keyboard language is no longer in tinylid's list, so it can start a
  dictation but tinylid never confirms it) through `SIMCTL_CHILD_` variables. The composer must not be the native editor (Debug Settings ▸
  "Input V3" off), where dictation is off by design. `TG_DEBUG_VOICE_MESSAGES_FORBIDDEN=1` makes every user's chat one
  that doesn't accept voice messages, for the greyed mic's long press (a pinned recording whose text goes into the field;
  spec `docs/superpowers/specs/2026-11-26-dictation-in-voice-forbidden-chats-design.md`); with the replay clip it runs
  in Saved Messages on a simulator (axe for the long press: the mic has no tappable element there).
- Any build, a dictation from a phone: Debug Settings ▸ "Record Dictation Audio (Last 3)" keeps the full audio of the
  last 3 dictations into the text field (`ChatInputDictationAudioArchive`, the user, 2026-11-26), as `Tests/Clips` are
  (16 kHz mono 16-bit WAV: what the recognizer was handed, exactly), each with a note: what the session was given
  (candidates, keyboards, remembered language, settings), every line of its log with the audio heard by then, and how it
  ended. "Send Dictation Audio" zips them to a chat. A clip replays through `TG_DICTATION_REPLAY_CLIP` or a
  `DictationReplayTests` case. The live card's sessions of one recording (a language change, a resume after a pause)
  keep one slot, each session's WAV and note in it: a later session hears what the tap still keeps (the last 150 s, cut
  by a trim), not always all an earlier one heard. Off, nothing more is kept and what was kept stays, to be sent.

## Hardware paths (measured on the host M4, 2026-12-02; the probes were scratch, not kept)

Where tinyasr's time goes (one thread, beam 4, 291 s file pass, `sample`): its int8 kernel (`smmla` on the M4) 50%, its
f32 GEMM 14%, element-wise layers (Swoosh, attention weights, convolutions, activation packing) about 16%, the beam
search the rest; greedy instead of beam 4 is 27% less CPU, beam 2 20% less (58 s: 1374, 1095, 1007 ms). Silero VAD
over a whole file runs first, on the caller's thread: 78 ms per 58 s.

One Zipformer-sized layer (k 384-1536, n 384-2048), per call:

| rows | tinyasr int4 on `smmla` | Accelerate `cblas_sgemm` (SME), f32 | GPU, MPS f16, one buffer / 24 chained |
|---|---|---|---|
| 8 (a live step) | 34-42 µs, 112-140 GMAC/s | 44-54 µs | 246-247 µs / 73-77 µs |
| 64-500 (a file pass) | 0.29-3.6 ms, 119-145 GMAC/s | 0.08-0.72 ms, 480-730 GMAC/s | 0.30-0.56 ms / 0.09-0.32 ms |

- **Live dictation:** nothing beats the CPU kernel at 8 rows; dispatch costs more than the layer. The lever is how
  often the stream re-decodes (the paced clock above; a re-decode policy is tinyasr's).
- **AMX/SME through Accelerate:** adopted where the libraries already compute in f32: since 2026-12-03 tinyasr's f32
  products (attention, f32 weights, Silero VAD) and all of tinylid run on `cblas_sgemm` through the forks' `accelerate`
  feature (`third-party/tinyasr/CLAUDE.md` "Accelerate"; file -17%, stream -8%, tinylid ~5x). What is NOT worth it is
  moving the int4 / int8 weights there: 3.7-6.1x per matrix product in file mode, but public BLAS is f32 (8x the int4
  bytes: a 55 MB pack would hold ~0.4 GB) or f16 (4x); matrix products are about two thirds of the pass, so at most
  about 2x overall. The M4's SME has int8 outer products (`SME_I8I32`) that could keep int4 weights, but that is a hand-written
  streaming-mode kernel inside tinyasr (Rust's SME support is unstable), only on chips with SME (the M4; which iPhones
  have it is unverified here).
- **GPU (Metal/MPSGraph):** 3-11x per layer (64-500 rows) when a whole pass is chained, but it means the whole encoder
  as Metal (every element-wise op, f16 weights or dequantizing kernels), the beam search stays on the CPU, and the GPU's
  power ramp on a phone is unmeasured here. Not worth it for the live stream.
- **Neural Engine (Core ML):** needs the Zipformer2 encoder converted to Core ML from its training checkpoint (the app
  has only TZF files) and served beside them per pack; int4/palettized weights keep memory near TZF's; a stream needs
  stateful models (iOS 18 `MLState`); the decoder, joiner, beam search and VAD stay on the CPU. Likely the biggest
  energy win for file passes, unmeasured: a project for tinyasr's author and the server, not app code.
- **Memory the libraries could save:** tinylid unpacks its 4-bit weights to f32 (4.4 MB file, 34 MB loaded); tinyasr
  copies the pack into the heap (55.5 MB dirty) and every file's samples (`tinyasr_file_new`: 3.84 MB a minute beside the
  app's own). Both are tinyasr/tinylid changes.

## The language track: the offline replay (2026-12-03)

How the track (Dictation, step 3) was chosen and tuned, and what it changed, on the same data before and after. The
harness is `tools/dev/dictation-lid-eval` (its README has the commands): pure Python over tinylid's C API (a host
dylib built by cargo from `third-party/tinylid`, `c-api` + `accelerate`), the engine's `SpeechTrim` ported to numpy,
and both rules replayed without tinyasr: which language's recognizer writes each part of the capture at the end, when
each switch is decided, what tinylid heard. The port follows the coordinator (since the review of 5b2a585cd): the
languages weighed as `handlePiece` gathers them, the piece schedule, `follow` with the route's margin, a confirmation
reported only when tinylid named the language, and the stop (with a real language confirmed the open piece as a last
piece, else the stop's verdict on the latest 30 s). The Swift `LanguageTrack` was checked against it decision for
decision: 1076 decisions on 56 dictations, every field the same (language, run start, lead to 2e-15, lead over the
route, whether the route may change, whether tinylid named it).

**What a switch keeps** is modelled from tinyasr's commits (the review of 5b2a585cd: the first replay kept every
word before a cut, which tinyasr's commit lag doesn't give): a clip's end is a sentence end, committed at the pause
after it (an end of utterance; about 0.5 s of silence) or, with no pause, 2 s after it when the recognizer writing it
and the next clip are in its language (tinyasr hearing another language after a sentence end didn't commit it on the
real models), at the longest pause after 20 s with none (tinyasr's CAP); everything at the stop. A switch that keeps
finalized words only (origin/main; the track as first written) keeps the words up to the last commit before its cut;
the track as it is now keeps every word shown before the cut (the recognizer is replaced there), which a live
recognizer has written by the time a run of pieces decides, and takes the turn at the last sentence end (a clip's
end here) within 3 s before the run's start, after the start of the text part the cut falls in. Not modelled:
sentence ends inside a FLEURS clip (so the finalized-only rows err high, and the sentence-end turn has the true ends,
where tinyasr's punctuation may be wrong), a turn mid-sentence (every language turn here is a clip's end, so a
sentence end: the sentence-end turn's gain below is its best case; mid-sentence it costs the old language's words after
the last sentence end, up to a piece of them, which the data can't show), a new
recognizer's replay time (taken as caught up at once), a remembered start, `routeAmong`'s margin for the current
language on another pack, stand-ins, routes that fail.

**The data:** the engine's clips as the replay suite joins them (10 dictations, unrestricted, as the replays run), and
FLEURS dev (Russian, Ukrainian, US English; levels set to a phone's, -22 dBFS at the 90th percentile; one speaker a
clip) joined into dictations of 1 to 10 clips with 0.2-1.2 s gaps: one language (from the language or another start),
an early turn, a late turn (after ~40 s), a late turn and back, and one clip of another language inside; for a person
with en, ru and uk keyboards (all three listed: the hard case) and one with en and ru (uk folded onto ru); plus macOS
voices speaking German, Polish and Spanish 6 dB under a Russian dictation (someone else's speech; no switch is right),
with and without an English fallback. Clips are split in two disjoint halves: split 0 to tune, split 1 held out (118
dictations each, 120 turns). Limits: FLEURS is read speech and a turn there is also a change of speaker; no field
recordings; the text is judged by which recognizer writes it, not by tinyasr's words (the en-ru-uk model writes
English in a Russian session well enough, so English replayed by the Russian route is less wrong than it counts).

**Held out (split 1):**

| measure | origin/main (bars, latest-30 s verdicts, walk, undo) | the track | the track as 5b2a585cd (finalized words, the turn at the run's start) |
|---|---|---|---|
| speech written by the wrong language's recognizer | 13.3% (894 s) | 1.6% (107 s) | 8.0% (542 s) |
| language turns never followed | 75 of 120 | 4 of 120 | 4 of 120 |
| false switches (to a language not being spoken) | 3 (3 in the first 5 s) | 4 (4 in the first 5 s) | 4 |
| first switch away from a wrong start, median / p90 (s of speech) | 2.1 / 5.9 | 2.1 / 6.5 | 2.1 / 6.5 |
| a later turn followed after, median / p90 (s of speech) | 23.3 / 33.0 (of the 45 followed) | 4.7 / 6.8 | 4.7 / 6.8 |
| wrong languages confirmed (remembered) | 1 | 0 | 0 |
| tinylid audio per minute of speech | 158 s | 62 s | 62 s |
| most tinylid audio for one decision | 60 s | 4.1 s live; 7.1 s the stop's verdict | the same |
| capture replayed by switches per minute of speech | 6.4 s | 6.5 s | 11.3 s |

Keeping the words shown but taking the turn at the run's start: 1.8% (121 s). The stop's verdict (no language
confirmed in the speech) still hears up to the latest 30 s; the longest here was a short dictation's whole 7.1 s.
Split 0 (tuning): 17.4% → 0.80% wrong (0.96% the turn at the run's start, 7.1% as 5b2a585cd), 79 → 0 of 120 turns
missed, false switches 6 → 6, later turns 22.5 → 3.9 s median. The engine's clips: 10.1% → 0.3% (0.9%, 9.0%), 3 → 0 of
12 turns missed, no false switch either way, first switches at 1.1 s either way, later turns 5.5 → 2.8 s; on them the
latest-30 s verdicts missed the English sentence inside Russian (written by the Russian recognizer) and the Ukrainian
after Russian. The background speech: no wrong text either way, 2 false switches either way (all early, before
Russian was confirmed). Per group (held out, en/ru/uk keyboards; en/ru alone in brackets): one language 0% wrong either
way; an early turn 28.1% → 0.8% (33.6% → 0.9%); late turns and back 21.4% → 2.4% (18.0% → 1.3%); a clip inside
another language 12.6% → 3.7% (15.2% → 4.1%). As 5b2a585cd the same groups were 3.0% (14.0%), 12.2% (9.7%) and 19.3%
(10.3%): worse than origin/main on an inserted clip, since every turn there replays the last unsure sentence before
it. The 4 turns still missed are two inserted clips tinylid doesn't hear as their language (an English speaker as
`other` 0.73-0.84, a Russian one as Ukrainian 0.67). Before the review the replay kept every word before a cut for
both rules and ended the track's dictations by a last piece: origin/main 13.0%, the track 1.8%, with 4.1 s the most
audio for a decision.

**What was tried** (split 0, on the tuning-time model, `sim.TrackRule(legacy=True)`, which keeps every word before a
cut and gives the track's numbers above; `grid.py` reruns the grids):
- Evidence: tinylid on each piece alone, summed as log-probabilities, against windows of all the speech. On FLEURS
  Russian among en/ru/uk, three 2 s pieces summed pick right 96.5% against one 6 s window's 98.3%; per piece 2 s
  is 84.6%, 3 s 89.6%, 5 s 92.4%, and 6 of 150 Russian clips are heard as another language over the whole clip (no
  rule fixes those). Pieces cost a third and let a turn be placed; their slight loss is made up by the path.
- Temperature scaling (Guo et al.) of the pieces' log-probabilities fitted above 1 at every length (the floor at 0.02
  already caps what one piece counts for), so no tempering; a weight by the piece's length cut early false switches
  but slowed every first switch (median up to 5 s); mixing the close language's share by length (0.2/s) gives that
  safety to ru/uk alone, at no cost to en/ru.
- Switch penalty 2.5-6 nats, start bonus 1-3, pieces of 2-4 s, pause 0.5 or 1 s, horizon 20 or 30 s, confirmation
  margin 2-4: the choice (2.5, 2, 3 s, 1 s, 30 s, 4) sits in a flat region (wrong 0.9-2.1% around it on split 0).
- `other` counted for the fallback at full strength switched confirmed Russian dictations to the keyboard's English on
  background speech (4 and 6 false switches on the two halves' 6 background runs, 5-8% of their speech written in
  English): now it counts only while nothing real is confirmed, and only when sure at the old bars (2 false switches,
  as before the track, all before Russian was confirmed).
- A decision margin (0.5 nats) for a route the track chose: without it two languages about as likely took turns (a
  replay of each); applied to the starting route as well it slowed the first switch by a second (median 2.1 → 3.0 s).
- Keeping finalized words only (the review of 5b2a585cd), with the commit model: pieces closed at a 0.5 or 0.7 s pause,
  or at 2 s, didn't recover what it loses (7.4-9.9% wrong on split 0): a turn's run usually starts inside the last
  sentence before it, which tinyasr hasn't committed. Keeping the words shown does (0.96%).
- The turn at a sentence end within 1.5, 3 or 4.5 s before the run's start: 0.88%, 0.80%, 0.88% on split 0 (3 s, a
  piece, chosen; held out 1.71%, 1.58%, 1.50%); forward as well, to a sentence end inside the run's first piece, 0.50%
  (held out 1.11%; 1.24% only to one followed by a pause), not taken (Dictation step 3).

**Not measured:** a phone (tinylid ~2 ms a second of speech on the host M4 with Accelerate; the phone's is SO-90's
check), field audio, a real same-speaker code switch, languages beyond en/ru/uk on FLEURS, and the text tinyasr writes
across a cut (the replay suite's real-model runs cover that on synthetic voices: `testEnglishThenRussianSwitches` keeps
both English sentences, `testALateTurnToEnglishKeepsTheRussianBeforeIt` 103 Russian words, losing "саду.").

**Sources:** language diarization and HMM/Viterbi smoothing with switch penalties over segment posteriors (Mishra and
Prasanna, "Implicit Self-supervised Language Representation for Spoken Language Diarization", arXiv:2308.10470;
"Mucho Gracias: Semi-supervised Code-switch Detection for Spanish-English", CALCS 2021, aclanthology 2021.calcs-1.9);
CUSUM change detection (Page 1954; delay ~ h / KL, false alarms ~ e^h: arXiv:2210.05181) and Bayesian online
changepoint detection (Adams and MacKay, arXiv:0710.3742); bounded-latency online Viterbi (Narasimhan, Viola and
Shilman, Microsoft Research 2004; Garg and Pichkhadze, NeurIPS 2019, arXiv:1810.07301); calibration by temperature
scaling (Guo et al., ICML 2017, arXiv:1706.04599); on-device LID for multilingual dictation with context priors and
incremental decisions (Apple, "Improving Language Identification for Multilingual Speakers", arXiv:2001.11019);
streaming LID on long-form speech, where plain averaging of segments suffers from noise (arXiv:2202.12163);
early-exit streaming LID (Amazon, arXiv:2006.00703); Ukrainian/Russian is hard even for annotators (VarDial 2026,
aclanthology 2026.vardial-1.23).

## Tunables

The guide's values, in `DictationCoordinator.Configuration`, `MessageTranscriber.Configuration`, `SpeechTrim`,
`SpeechVerdict` and `SpeechRouting`; the language track's (ours, 2026-12-03) in `LanguageTrack.Configuration`, tuned by
the replay above (change them only with that replay run again).

## History: measurements before the guide (2026-11-10 to 2026-11-16)

These measured the rules the guide replaced (Silero VAD speech time, the 2 s / 4 s pick, the 0.9 message floor); the
tests that produced them (`CandidateAccuracyMeasurement`, `MessageRouteMeasurement`) are gone. Kept for tinylid v12's
accuracy, which still holds.

### tinylid v12, the server's (2026-11-16, FLEURS dev, up to 300 clips per language)

The model the server serves since the server-models work (`docs/superpowers/specs/2026-11-16-tinyasr-server-models-design.md`):
15 languages and `other`, where v7 (the tables further down) had 125 and `nospeech`. Same measurements, same rules.

**Dictation** (`CandidateAccuracyMeasurement`, joined window, plain clips; 2 s pair accuracy, and at 2 s with share
≥ 0.75: coverage / errors):

| pair, language | 1 s | 2 s | 3 s | 2 s ≥ 0.75 | v7 2 s |
|---|---|---|---|---|---|
| en/ru, en | 99.3% | 100% | 100% | 100% / 0 | 99.7% |
| en/ru, ru | 98.3% | 99.7% | 100% | 99.3% / 1 | 99.7% |
| ru/uk, ru | 68.0% | **86.3%** | 93.7% | 91.3% / **23** | 95.0% |
| ru/uk, uk | 95.7% | 99.7% | 100% | 99.0% / 1 | 95.7% |
| en/es, en / es | 99.0% / 98.0% | 100% / 99.7% | 100% / 100% | 100% / 0, 99.3% / 0 | |
| ru/uz, ru / uz | 96.0% / 98.7% | 99.7% / 99.7% | 99.7% / 100% | 98.0% / 0, 99.3% / 0 | |
| en/fa, en / fa | 98.3% / 98.0% | 100% / 99.3% | 100% / 100% | 99.7% / 0, 98.7% / 1 | |
| en/km, en / km | 99.3% / 87.3% | 100% / 96.0% | 100% / 98.0% | 99.7% / 0, 94.7% / 9 | |

- **Russian among ru/uk is v12's weak spot:** 23 sure wrong first picks in 300 (v7: 8), heard as Ukrainian; the switch
  (≥ 0.9 on two checks) is what corrects them. Noise in the pauses makes it 36.
- **Pairs across two packs** (where a wrong pick costs a download) are 99%+ at 2 s, Khmer the exception (96.0%).
- **Unsupported stops at the 0.1 floor:** Russian 0.7% (en/ru and ru/uk), Ukrainian 0.3%, Uzbek 0.7%, English and
  Persian 0; under the 1% bar, so the floor stays. **Belarusian among en/ru now stops on only 22.3%** (v7: 95.7%):
  v12 has no Belarusian class and hears it as Ukrainian or Russian, which a dictation then writes.
- **Joined stays:** no spliced row is more than 2 points worse than continuous.

**Message route** (`MessageRouteMeasurement`; the share of clips routed local; pack languages: the lowest of the nine):

| rule | lowest pack language | be | ca | gl | de | tg | ps | ar | kk | ky | th | lo |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| floor 0.5 | 99.7% | 55.0% | 5.3% | 87.0% | 3.3% | 9.2% | 0 | 1.0% | 15.0% | 34.7% | 0.3% | 7.9% |
| floor 0.7 | 98.3% (ru) | 40.3% | 2.0% | 78.0% | 2.3% | 3.8% | 0 | 0 | 8.7% | 22.3% | 0 | 4.7% |
| floor 0.8 | 97.7% (ru) | 30.7% | 1.0% | 68.0% | 2.0% | 2.9% | 0 | 0 | 7.7% | 17.3% | 0 | 2.1% |
| **floor 0.9** | **90.0% (ru)**, km 96.7% | 16.7% | 0.7% | 52.3% | 0.3% | 1.2% | 0 | 0 | 3.7% | 9.7% | 0 | 1.0% |

Requiring the top class to be a pack language changes nothing from 0.5 up. Clips: 300 each, but tg 240, ps 217, ar 295,
lo 191 (their dev splits).

- **What the misses are written as** (at 0.5): Belarusian as uk 92 / ru 73, Galician as es 260, Kyrgyz as uz 104,
  Kazakh as uz 34 / ru 9, Tajik as fa 13, Lao as km 15, Catalan as es 14. v12 has a class for none of them.
- **No floor meets both bars**: Belarusian, Galician and Kyrgyz stay over 5% at any floor that keeps the pack languages
  at 90%. They are recorded misses (spec 2026-11-16, decision 12); the floor is chosen for the rest.
- **The floor is 0.9** (`MessageLanguageRule.default`, was 0.5): the least strict that holds Catalan, Tajik, Kazakh and
  Lao under 5% with every pack language at 90% or more. Russian is exactly at the bar (90.0%): one Russian message in
  ten goes to the server instead. 0.8 keeps Russian at 97.7% and lets Kazakh through on 7.7%.
- **Picked as another pack language** (at 0.5): 8 of 300 Russian clips, 1 of 300 Uzbek.

### tinylid on joined speech (2026-11-11, FLEURS dev, 300 clips per language)

`CandidateAccuracyMeasurement` (skipped unless `TINYLID_MEASURE_DIR` is set; its doc comment has the command). Speech
is found by Silero VAD with the dictation's rules (`DictationSpeechActivity`), and times are seconds of speech.

**The clips:** each is measured three ways:
- as it is (`plain`);
- with pauses of 1, 2, 3, 1… s spliced in after every 1.5 s, of zeros (`silence`);
- the same pauses, of pink noise at −35 dBFS (`noise`).

FLEURS is read speech with few pauses, so only the spliced clips tell the two windows apart:
- **joined:** the speech alone, end to end, which is what the dictation uses;
- **continuous:** the recording from the first speech to where that much speech has been heard.

**2 s pair accuracy (argmax among the pair), and at 2 s with share ≥ 0.75: coverage / errors:**

| clips | pair, language | joined | continuous | joined ≥ 0.75 | continuous ≥ 0.75 |
|---|---|---|---|---|---|
| plain | en/ru, en | 99.7% | 99.7% | 98.7% / 0 | 98.7% / 0 |
| plain | en/ru, ru | 99.7% | 99.7% | 99.3% / 1 | 99.3% / 1 |
| plain | ru/uk, ru | 95.0% | 95.0% | 93.3% / 8 | 93.3% / 8 |
| plain | ru/uk, uk | 95.7% | 95.3% | 92.0% / 6 | 92.0% / 5 |
| silence | en/ru, en | 99.7% | 99.7% | 99.3% / 0 | 99.3% / 0 |
| silence | en/ru, ru | 99.7% | 99.7% | 99.3% / 0 | 99.0% / 0 |
| silence | ru/uk, ru | 95.3% | 95.7% | 92.7% / 6 | 92.3% / 5 |
| silence | ru/uk, uk | 91.7% | 93.7% | 92.0% / 16 | 90.3% / 10 |
| noise | en/ru, en | 96.3% | 96.7% | 89.7% / 3 | 89.7% / 2 |
| noise | en/ru, ru | 99.7% | 100% | 99.3% / 1 | 99.0% / 0 |
| noise | ru/uk, ru | 96.7% | 98.0% | 94.0% / 3 | 97.0% / 2 |
| noise | ru/uk, uk | 85.7% | 82.0% | 84.7% / 28 | 80.7% / 31 |

At 1 s of speech, plain joined: en/ru 98.7% / 98.3%, ru/uk 82.7% / 83.7%. These matter for the pause pick.

**Unsupported-language stops at floor 0.1** (any check at 3, 5, 8 s of speech or all of it):

| clips, candidates | plain joined | plain continuous | silence joined | silence continuous | noise joined | noise continuous |
|---|---|---|---|---|---|---|
| ru, en/ru | 0 | 0 | 0 | 0.7% | 0 | 0.3% |
| ru, ru/uk | 0 | 0 | 0 | 0.7% | 0 | 0.3% |
| uk, ru/uk | 0 | 0 | 0 | 0 | 0.3% | 0 |
| en, en/ru | 0 | 0 | 0 | 0 | 0 | 0 |
| be, en/ru (a correct stop) | 95.7% | 94.3% | 94.3% | 89.3% | 89.3% | 88.0% |

**The decision (the spec's rule): joined stays.**
- **The rule:** joined goes only if a spliced row is more than 2 points worse at 2 s, or it stops more than 1% of
  Russian clips.
- **The worst row is exactly 2 points**, not more: silence, ru/uk, uk, 275 vs 281 of 300.
- **Joined never stopped a Russian clip** as unsupported; continuous did.
- **Joined is better on noise for Ukrainian** (+3.7 points).

**Against stage 1** (below, the −40 dBFS onset): 2 s of Russian among en/ru went from 95.7% to 99.7%, and 1 s from
87.3% to 98.3%. FLEURS recordings have background noise, which started the level onset early; ru/uk didn't move.

**Where noise costs accuracy:** in the noise-spliced clips, English among en/ru drops to about 96% in both windows. A
likely cause is that the VAD's hangover after speech runs into the noise and keeps some of it in the stretches.

### tinylid on the dictation's candidates (2026-11-10, FLEURS dev, 300 clips per language)

History: stage 1's measurement. Its onset detector (`DictationSpeechOnset`, −40 dBFS, 0.2 s lead-in) is gone, replaced
by Silero VAD (above). `exact = 0`.

Restricted to the pair (argmax), and at share ≥ 0.75 (the first-pick threshold): coverage, and errors among those:

| pair | clips | 1 s | 2 s | 3 s | 2 s at ≥ 0.75: coverage / errors |
|---|---|---|---|---|---|
| en/ru | en | 84.7% | 99.0% | 100% | 97.3% / 0 |
| en/ru | ru | 87.3% | 95.7% | 100% | 92.3% / 1 |
| ru/uk | ru | 81.0% | 95.0% | 97.0% | 91.3% / 8 |
| ru/uk | uk | 79.3% | 92.0% | 96.7% | 90.7% / 10 |

- en/ru is as good as the ECAPA model was from onset (2 s: 99.5% / 92.7% then).
- **ru/uk is the hard pair:** about 3% of 2 s first picks are wrong with confidence. That is what the mid-dictation
  switch is for (it needs share ≥ 0.9 on two checks in a row).

Russian, all 125 classes: the top class is `be` for 6.7% / 4.0% / 3.3% of clips at 1 / 2 / 3 s. Restricting to the
candidates fixes those for the pick.

**Unsupported-language stop** (served = tinyasr's six only, the worst case; a stop at any check at 3, 5, 8 s or the
whole clip):

| floor (candidates' combined probability below) | ru as en/ru | ru as ru/uk | uk as ru/uk | en as en/ru | be as en/ru |
|---|---|---|---|---|---|
| **0.1 (default)** | 0.3% | 0.3% | 0 | 0 | 94.3% (a correct stop) |
| 0.05 | 0.3% | 0.3% | 0 | 0 | 92.3% |
| 0.02 | 0.3% | 0 | 0 | 0 | 86.3% |
| 0.01 | 0 | 0 | 0 | 0 | 80.7% |

The default 0.1 stays: under 1% of Russian dictations would stop wrongly, while Belarusian speech stops.

### Message transcription: device or server (2026-11-11, FLEURS dev, 300 clips per language)

`MessageRouteMeasurement` (skipped unless `TINYLID_MEASURE_DIR` is set). A message is routed as `MessageTranscriber`
does: Silero VAD, then tinylid on the first 30 s of joined speech, then `MessageLanguageRule`. The table gives the share
of clips routed local.

The spec's bars (`docs/superpowers/specs/2026-11-11-tinyasr-message-transcription-design.md`, flow step 3):
- each of the six local on at least 90% of its clips;
- each neighbour or German local on at most 5%.

| rule | en | ru | uk | es | it | pt | be | ca | gl | de |
|---|---|---|---|---|---|---|---|---|---|---|
| floor 0.3 | 100% | 100% | 100% | 100% | 100% | 99.7% | 1.3% | 0 | 4.7% | 0.3% |
| floor 0.4 | 100% | 99.7% | 100% | 100% | 100% | 99.7% | 1.0% | 0 | 2.0% | 0 |
| **floor 0.5 (the default)** | 99.7% | 99.3% | 99.7% | 100% | 100% | 99.7% | 0.7% | 0 | 1.0% | 0 |
| floor 0.6 | 99.3% | 99.0% | 99.0% | 100% | 100% | 99.7% | 0.3% | 0 | 0.7% | 0 |
| floor 0.7 | 98.3% | 98.7% | 99.0% | 100% | 100% | 99.7% | 0.3% | 0 | 0.3% | 0 |

**The rule chosen:**
- **Requiring tinylid's overall top class to be one of the six** changes only floors 0.3 and 0.4; above that it adds
  nothing.
- **Every floor meets both bars, and the default stays at 0.5.** Galician is 1.0% there, with room under the 5% bar,
  while 0.3 sits at 4.7%. The spec's "when unsure, the server" decides it.

**Picked as another of the six:** among clips routed local at 0.5, **6 of 300 Russian clips** were taken for another
of the six (likely Ukrainian), 1 of 300 Ukrainian, none of the others. Such a message is written in the wrong
language, and nothing on the device corrects it. A margin between the top two of the six would be the lever; it isn't
in the spec's bars.

### In the app (iPhone 18 Pro simulator on an M5 Max, 2026-11-10)

English-then-Russian clip replayed as the microphone, candidates en/ru/ar:
- English picked at 2 s; en-ru-uk loaded in 69 ms; checks 26–171 ms (2–13 s windows).
- Switch to Russian at 12 s; the Russian recognizer got 12.1 s.
- Final text verbatim; tinyasr real-time factor 0.080.

In the frames, the English recognizer's gibberish for the Russian speech drops at the switch, the English opening stays
(the field never empties), and the Russian words type in with the dictation's text effect. A German clip went to
`SFSpeechRecognizer` (SpeechAnalyzer's de_DE model wasn't installed).

**With Silero VAD (2026-11-11, same simulator, live replays, candidates en/ru):**
- **4 s of pink noise at −30 dBFS, then `ru.wav`:** "speech from 4.13 s". Checked at 2.1 s of speech and picked ru;
  the recognizer was given 6.0 s, noise included. The final Russian text lacked one "и" that tinyasr dropped after the
  noise. Real-time factor 0.071.
- **`en-phrase.wav` ("Okay, on my way."), then 2.5 s of silence:** "pause after 1.4 s of speech" picked en. The words
  were in the field before Stop. Real-time factor 0.086.
- **Logs:** the live `log stream` once dropped a "speech from" line that `log show` had. Check with `log show` before
  suspecting the code.

**A language outside the candidates (decision 15; 2026-11-11, K3, live replays, candidates en/ru/ar):**
- **`pt.wav`:** English picked at 2.1 s, switched to Portuguese at 4.3 s (pt 0.88 overall, the candidates 0.01). The
  final text was verbatim; real-time factor 0.131.
- **`de.wav`:** switched to German at 3.2 s, the first check from 3 s, with the locale de-DE.
- **Apple's German failed on K3** that day, as a plain candidate too (de/ru): SpeechAnalyzer "no audio format", then
  `SFSpeechRecognizer` kLSRErrorDomain 300 ("Failed to create recognizer from …/com_apple_MobileAsset_UAF_Siri_Understanding/…/mini.json").
  That is the simulator's speech asset, not the dictation. After the switch, the English text the German recognizer
  never replaced stayed ("In Berlin cult."), the deferred minor below.

## Open items (branch `feature/tinyasr-dictation`; aligned with the guide 2026-11-17)

- **Merging is the user's call.**
- **Live captions in calls (guide §7.3):** a separate project, by the user's call.
- **Never run yet:** the real microphone path on a device; the stand-in's SpeechAnalyzer path (below).
- **The stand-in has never run on a device** (nor on K3; host tests with fakes only): SpeechAnalyzer without the
  permission, both paths' word times (whether `SFSpeechRecognizer`'s partial results carry any), the locale fallback
  (`installedLocales`, the on-device `supportedLocales()`), the hand-over's crossfade in the card and the field
  (build-verified only) and how long the catch-up takes on a long capture. Two swaps within the crossfade's 0.22 s:
  the first one's snapshot is removed before the second is taken (fix pass 3, M4), but whether a snapshot taken
  without a screen update still shows the removed one, half faded, is unseen. Whether `DictationTranscriber` at
  `.notDetermined` shows a prompt by itself is unverified (check on a device whose speech permission was never asked).
- **Deferred from the stand-in's reviews:** "as many words" counted against the most words shown rather than the text
  shown now (M1); `resetText` clears the unsure-word dimming, now on more releases (M3); the locale tie-break (M5); a
  same-route confirmation during the catch-up (M6); test gaps: a switch or `cancel` during the catch-up, the session's
  `replacesText` forwarding (M7).
- **Measured on a phone** (the iPhone Duo, 2026-11-21, a debug build, tinyasr `054bd19`: version 3 re-decodes a stream more often, unmeasured): tinyasr at beam 4 writes a 30 s file at a
  real-time factor of 0.018 on one thread, 0.011 on two capped (Rules, "Threads"). **Not yet:** tinylid's ms per
  piece (SO-90; ~2 ms a second of speech on the host M4, a piece at most ~4 s); the replay time of a switch the track
  undoes (the capture is re-read from that switch's cut, at most the latest 30 s);
  the benchmark's third
  round (the phone locked mid-run).
- **FLEURS numbers on iOS** for the dictation's language rule only (the energy trim and the track: "The language
  track: the offline replay"); none for the message route's bars, which are Android's (the guide's).
- **Deferred minors:** speech permission denied with mixed candidates; a switch target that fails before its first
  update; the no-answer timer has no total cap.
