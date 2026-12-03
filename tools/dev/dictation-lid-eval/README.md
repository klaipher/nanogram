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
  (`sim.TrackRule`, its defaults are the shipped values), on the engine's clips and on both halves of FLEURS. About a
  minute (tinylid's answers are cached in `cache/lid-cache.json`).
- `grid.py <split> '<json grid>'`: the track over a grid of its knobs on one half, one JSON line each;
  `grid_current.py <split>` the old rule's line; `cmp.py <split> '<json>'...` per-group tables.
- `calibrate.py`: temperature scaling of tinylid's restricted posteriors by piece length, and accuracy by language.
- `exp_pieces.py`: tinylid's accuracy on FLEURS pieces of 1-8 s, and summed pieces against one window.
- `export.py <out.json>` then `crosscheck/`: the Swift `LanguageTrack` against the Python one, decision for decision
  (`swiftc -O -o crosscheck crosscheck/main.swift crosscheck/shim.swift <engine>/Sources/LanguageTrack.swift
  <engine>/Sources/SpeechVerdict.swift && ./crosscheck out.json`; the shim stands in for `SpeechRouting.amongFloor`;
  2026-12-03: 1093 decisions on 56 dictations, no difference).

## What is measured

Each scenario is audio with its truth (which language each clip is). A rule's outcome is which recognizer's words
cover each part of the capture at the end (a switch keeps the text before its cut and writes the new language from
there), when each switch was decided, what tinylid heard, and what was confirmed.

- `wrong%`: speech written by a recognizer of the wrong language at the end.
- `false` / `early`: switches to a language not spoken in the 2 s before the decision (in the first 5 s of speech).
- `missed`: language turns (including a wrong start) never followed.
- `ini50/ini90`: speech seconds to follow a wrong start; `lat50/lat90`: to follow a later turn.
- `wconf`: languages confirmed (remembered for the next dictation) that weren't being spoken.
- `lid/m`, `maxdec`: tinylid audio per minute of speech, the most for one decision; `replay/m`: capture replayed by
  switches per minute of speech.

Limits: FLEURS is read speech, one speaker a clip, so a turn there is also a change of speaker; the text is judged by
which recognizer writes it, not by tinyasr's words (the engine's `DictationReplayTests` cover that on the real models);
nothing is measured on a phone.
