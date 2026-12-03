"""Dictations to replay: the engine's own clips (the replay suite's scenarios) and FLEURS dev clips joined into
dictations with known language turns. A scenario: audio (float32, 16 kHz), truth (list of (start, end, language) over
the capture, clips only), the user's languages (tinylid's restricted list, or None for unrestricted as the replay
tests run), the candidates (the starting route's language first)."""
import glob, os, random
import numpy as np
import lidlib

CLIPS = os.path.join(lidlib.REPO, "submodules/TelegramUI/Components/Chat/ChatInputDictationEngine/Tests/Clips")
FL = os.path.join(lidlib.ROOT, "fleurs")
FLDIR = {"ru": "ru_ru", "uk": "uk_ua", "en": "en_us"}

class Scenario:
    def __init__(self, name, parts, candidates, restrict, group, fallback=None):
        self.name = name
        self.candidates = candidates
        self.restrict = restrict
        self.group = group
        self.fallback = fallback
        audio = []
        truth = []
        pos = 0
        for lang, a in parts:
            if lang is not None:
                truth.append((pos, pos + len(a), lang))
            audio.append(a)
            pos += len(a)
        self.audio = np.concatenate(audio).astype(np.float32)
        self.truth = truth

    def language_at(self, sample):
        for a, b, l in self.truth:
            if a <= sample < b:
                return l
        return None

def clip(name):
    return lidlib.read_wav(os.path.join(CLIPS, name))

def silence(seconds):
    return np.zeros(int(seconds * 16000), dtype=np.float32)

def engine_scenarios():
    """The replay suite's dictations (DictationReplayTests), candidates and lists as there (restrictedTo nil)."""
    out = []
    out.append(Scenario("engine ru (en,ru)", [("ru", clip("ru.wav"))], ["en", "ru"], None, "engine"))
    out.append(Scenario("engine en (ru,en)", [("en", clip("en.wav"))], ["ru", "en"], None, "engine"))
    out.append(Scenario("engine en-short+ru-long (en,ru)", [("en", clip("en-short.wav")), (None, silence(0.3)), ("ru", clip("ru-long.wav"))], ["en", "ru"], None, "engine"))
    out.append(Scenario("engine pt (en,ru)", [("pt", clip("pt.wav"))], ["en", "ru"], None, "engine"))
    out.append(Scenario("engine en-phrase (en,ru)", [("en", clip("en-phrase.wav")), (None, silence(2.5))], ["en", "ru"], None, "engine"))
    out.append(Scenario("engine uk as ru (en,ru folded)", [("ru", clip("uk.wav"))], ["en", "ru"], ["en", "ru", "es", "it", "pt", "uz", "fa", "km"], "engine"))
    parts = []
    for _ in range(4):
        parts += [("ru", clip("ru-long.wav")), (None, silence(1.5))]
    for _ in range(3):
        parts += [("en", clip("en.wav")), (None, silence(1.5)), ("en", clip("en-short.wav")), (None, silence(1.5))]
    out.append(Scenario("engine late ru->en (4 ru-long, 3 en+en-short)", parts, ["en", "ru"], None, "engine"))
    # Long same-language dictations (no turn) and the turn back, from the engine's clips.
    parts = []
    for _ in range(6):
        parts += [("ru", clip("ru-long.wav")), (None, silence(1.2))]
    out.append(Scenario("engine long ru (en,ru)", parts, ["en", "ru"], None, "engine"))
    parts = []
    for _ in range(4):
        parts += [("ru", clip("ru-long.wav")), (None, silence(1.5))]
    parts += [("en", clip("en.wav")), (None, silence(1.5)), ("en", clip("en-short.wav")), (None, silence(1.5))]
    for _ in range(2):
        parts += [("ru", clip("ru-long.wav")), (None, silence(1.5))]
    out.append(Scenario("engine ru->en->ru (en,ru)", parts, ["en", "ru"], None, "engine"))
    parts = []
    for _ in range(4):
        parts += [("ru", clip("ru.wav")), (None, silence(1.2))]
    parts += [("uk", clip("uk.wav")), (None, silence(1.2)), ("uk", clip("uk.wav")), (None, silence(1.2))]
    out.append(Scenario("engine ru->uk (ru,uk,en)", parts, ["ru", "uk", "en"], ["en", "ru", "uk"], "engine"))
    return out

def normalized(a, target=-22.0):
    """A clip at a phone microphone's level: its 90th-percentile 30 ms frame energy at `target` dBFS (FLEURS clips
    vary by 30 dB, and the quietest fall under the trim's -55 dB floor)."""
    n = len(a) // 480
    if n == 0:
        return a
    e = 10 * np.log10((a[: n * 480].astype(np.float64).reshape(n, 480) ** 2).mean(axis=1) + 1e-12)
    p90 = np.sort(e)[int(0.9 * (n - 1))]
    gain = 10 ** ((target - p90) / 20)
    return np.clip(a * gain, -1, 1).astype(np.float32)

def fleurs_files(lang):
    files = sorted(glob.glob(os.path.join(FL, FLDIR[lang], "dev", "*.wav")))
    random.Random(11).shuffle(files)
    return files

def fleurs_scenarios(split, count=40, profile="enruuk"):
    """Dictations of FLEURS dev clips (one speaker a clip), restricted to en/ru/uk (a person with en, ru and uk
    keyboards: the hard case, ru/uk both listed). split: 0 (tuning) or 1 (held out): disjoint clips."""
    pools = {l: [f for i, f in enumerate(fleurs_files(l)) if i % 2 == split] for l in FLDIR}
    cursor = {l: 0 for l in FLDIR}
    cache = {}
    def take(lang):
        files = pools[lang]
        f = files[cursor[lang] % len(files)]
        cursor[lang] += 1
        if f not in cache:
            cache[f] = normalized(lidlib.read_wav(f))
        return cache[f]
    rng = random.Random(100 + split)
    def gap():
        return silence(rng.choice([0.2, 0.4, 0.8, 1.2]))
    restrict = ["en", "ru", "uk"] if profile == "enruuk" else ["en", "ru"]
    langs = restrict
    out = []
    plans = []
    # (name, segments [(lang, clips)], start language)
    for l in langs:
        others = [x for x in langs if x != l] * 2
        plans.append(("mono short " + l, [(l, 1)], l))
        plans.append(("mono short " + l + " start " + others[0], [(l, 1)], others[0]))
        plans.append(("mono long " + l, [(l, 7)], l))
        plans.append(("mono long " + l + " start " + others[1], [(l, 7)], others[1]))
    pairs = [("ru", "en"), ("en", "ru"), ("ru", "uk"), ("uk", "ru"), ("uk", "en")] if profile == "enruuk" else [("ru", "en"), ("en", "ru")]
    for a, b in pairs:
        plans.append(("early %s->%s" % (a, b), [(a, 1), (b, 3)], a))
        plans.append(("late %s->%s" % (a, b), [(a, 5), (b, 3)], a))
        plans.append(("late %s->%s->%s" % (a, b, a), [(a, 5), (b, 2), (a, 3)], a))
        plans.append(("insert %s in %s" % (b, a), [(a, 4), (b, 1), (a, 3)], a))
    reps = max(1, count // len(plans) + 1)
    for r in range(reps):
        for name, segs, start in plans:
            parts = []
            for lang, n in segs:
                for _ in range(n):
                    parts.append((lang, take(lang)))
                    parts.append((None, gap()))
            cands = [start] + [x for x in restrict if x != start]
            tag = "" if profile == "enruuk" else " en/ru"
            out.append(Scenario("fleurs%s %s #%d" % (tag, name, r), parts, cands, restrict, "fleurs%s " % tag + name.split(" ")[0]))
    return out


def background_scenarios(split):
    """A person dictating in Russian (FLEURS) with someone else's speech in another language (macOS voices, 6 dB under
    the dictation) in the middle: no switch is right. With and without `other`'s fallback (an English keyboard)."""
    tts = os.path.join(lidlib.ROOT, "tts")
    pools = [f for i, f in enumerate(fleurs_files("ru")) if i % 2 == split]
    out = []
    k = 0
    for name in ["de1.wav", "pl1.wav", "es1.wav"]:
        bg = normalized(lidlib.read_wav(os.path.join(tts, name)), target=-28.0)
        for fallback in [None, "en"]:
            parts = []
            for _ in range(4):
                parts += [("ru", normalized(lidlib.read_wav(pools[k % len(pools)]))), (None, silence(0.4))]
                k += 1
            parts += [("ru", bg), (None, silence(0.4))]
            for _ in range(3):
                parts += [("ru", normalized(lidlib.read_wav(pools[k % len(pools)]))), (None, silence(0.4))]
                k += 1
            out.append(Scenario("background %s in ru, fallback %s" % (name[:2], fallback), parts, ["ru", "en", "uk"], ["en", "ru", "uk"], "background", fallback=fallback))
    return out
