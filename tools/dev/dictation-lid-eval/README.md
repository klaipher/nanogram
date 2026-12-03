# dictation-lid-eval: the dictation's language rules, replayed offline

The on-device dictation (`submodules/TelegramUI/Components/Chat/ChatInputDictationEngine`) picks its language with
tinylid. This harness replays a rule over whole dictations without tinyasr and without building the app: real tinylid
answers (its C API, a host dylib built by cargo from the pinned submodule), the engine's `SpeechTrim` ported to numpy,
and the coordinator's language logic ported to Python, so two rules can be compared on the same audio. It chose and
tuned the language track (`LanguageTrack`, 2026-12-03); the results and the reasoning are in the engine's `CLAUDE.md`,
"The language track: the offline replay". Pure Python on the host: nothing of the app is built or run.

## Setup

```
tools/dev/dictation-lid-eval/setup.sh
```

It fills `$DICTATION_LID_EVAL_DIR` (default `$TMPDIR/dictation-lid-eval`, ~1 GB): tinylid as a host dylib (cargo, the
`c-api` and `accelerate` features), its model, FLEURS dev for ru_ru, uk_ua and en_us (Hugging Face `google/fleurs`,
CC BY 4.0), three macOS voices for someone else's speech in the background, and a venv with numpy. Remove the folder
when done.

## Commands (run with the venv's python, from this folder)

- `final.py`: the rule at origin/main eea2f1745 (`sim.CurrentRule`: verdicts at 1/2/5/10 s and pauses on the latest
  30 s, the bars and the 0.80 switch bar, the late switch's walk, the undo, the stop's verdict) against the track
  (`sim.TrackRule`, its defaults are the shipped values), the track taking the turn at the run's start, and the track
  as 5b2a585cd (the words tinyasr committed kept, the turn at the run's start), on the engine's clips and on both
  halves of FLEURS. About a minute (tinylid's answers are cached in
  `cache/lid-cache.json`).
- `grid.py <split> '<json grid>'`: the track over a grid of its knobs on one half, one JSON line each;
  `grid_current.py <split>` the old rule's line; `cmp.py <split> '<json>'...` per-group tables. The tuning ran on the
  tuning-time model, `{"legacy": true}` (below).
- `calibrate.py`: temperature scaling of tinylid's restricted posteriors by piece length, and accuracy by language.
- `exp_pieces.py`: tinylid's accuracy on FLEURS pieces of 1-8 s, and summed pieces against one window.
- `export.py <out.json>` then `crosscheck/`: the Swift `LanguageTrack` against the Python one, decision for decision,
  with the languages the coordinator weighed, the route it preferred and whether the track chose it; every field of a
  decision is compared (language, run start, lead, lead over the route, whether the route may change, whether tinylid
  named the language). `swiftc -O -o crosscheck crosscheck/main.swift crosscheck/shim.swift
  <engine>/Sources/LanguageTrack.swift <engine>/Sources/SpeechVerdict.swift && ./crosscheck out.json`; the shim stands
  in for `SpeechRouting.amongFloor`. 2026-12-03, after the review of 5b2a585cd: 1076 decisions on 56 dictations, no
  difference (lead to 2e-15, lead over the route to 9e-16; 2 or 3 languages weighed, 4 decisions under the route's
  margin, 54 unnamed).

## What the port follows, and what it doesn't

`sim.TrackRule` follows `DictationCoordinator` (since the review of 5b2a585cd): the piece schedule (`scheduleVerdict`:
the open piece at 1 and 2 s, then closed at a 1 s pause once it holds 1 s or at 3 s), the languages weighed
(`handlePiece`: the candidates, the text's languages, the route's, the start's, the language before the horizon, any
tinylid gives 0.10 in a piece on the path, what `other` stood for, those a route writes), `LanguageTrack.decide` with
the route preferred on ties and its margin when the track chose it, `follow` (`rewriteStart`; the turn at a sentence
end within a piece before the run's start as `sentenceCut` takes it, `snap`, with the clips' ends as the sentence
ends; `head(before:)`; a confirmation cleared at a switch to another language; a sure `other` confirming its fallback
unreported), naming
(reported only when some piece of the run has the language on top), and the stop (`recognizerCompleted`: with a real
language confirmed the open piece of 1 s or more as a last piece and one pass from its run's start; else the stop's
verdict on the latest 30 s, `handleFinalVerdict`, shared with `sim.CurrentRule`).

What a switch keeps is modelled from tinyasr's commits (`sim.Base.head_before`, `commits`; `sim.py`'s docstring has
the model): origin/main and the track as first written kept only finalized words, which at a turn often end a sentence
or more before the cut; the track now keeps every word shown before the cut (`keeps_unsure`, the default for
`TrackRule`). The first replay (and the tuning) kept every word before a cut for both rules.

Not modelled: a remembered start; `routeAmong`'s margin for the current language when the likeliest one is on another
pack (one pack writes en, ru and uk); Apple's stand-in, packs that download or fail, languages no route writes; a
piece being heard holding off the next (tinylid takes milliseconds); a new recognizer's replay time (taken as caught up
at once); sentence ends inside a FLEURS clip (so rows keeping only finalized words err high).

`TrackRule(legacy=True)` is the tuning-time model: a fixed list of languages (the scenario's restricted list, or every
routable one), ties by list order, a pause closing the open piece even at a point, a report for any confirmation with
one piece of its run on top and no clearing at a switch, and the stop closing any open piece of 0.3 s as a live piece.
With every word before a cut kept (its default) it gives the tuning's numbers exactly.

## What is measured

Each scenario is audio with its truth (which language each clip is). A rule's outcome is which recognizer's words
cover each part of the capture at the end (a switch keeps the text before what it can keep and writes the new language
from there), when each switch was decided, what tinylid heard, and what was confirmed.

- `wrong%`: speech written by a recognizer of the wrong language at the end.
- `false` / `early`: switches to a language not spoken in the 2 s before the decision (in the first 5 s of speech).
- `missed`: language turns (including a wrong start) never followed.
- `ini50/ini90`: speech seconds to follow a wrong start; `lat50/lat90`: to follow a later turn.
- `wconf`: languages confirmed (remembered for the next dictation) that weren't being spoken.
- `lid/m`, `maxdec`: tinylid audio per minute of speech, the most for one decision (the stop's verdict included);
  `replay/m`: capture replayed by switches per minute of speech.

Limits: FLEURS is read speech, one speaker a clip, so a turn there is also a change of speaker; the text is judged by
which recognizer writes it, not by tinyasr's words (the engine's `DictationReplayTests` cover that on the real models);
nothing is measured on a phone.
