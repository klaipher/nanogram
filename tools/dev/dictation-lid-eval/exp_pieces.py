"""Experiment 1: tinylid on FLEURS dev pieces. Per language: accuracy of the first k s of speech, and of 2 s pieces
cut from the same clip (same speaker), restricted to en/ru/uk; the confidence of wrong answers; how per-piece
log-probabilities summed compare with one window over the same speech."""
import glob, math, os, sys, random
import numpy as np
import lidlib

FL = os.path.join(lidlib.ROOT, "fleurs")
t = lidlib.TinyLID()
LANGS = {"ru": "ru_ru", "uk": "uk_ua", "en": "en_us"}
restrict = ["en", "ru", "uk"]
N = int(sys.argv[1]) if len(sys.argv) > 1 else 150
random.seed(1)

def clips(lang):
    files = sorted(glob.glob(os.path.join(FL, LANGS[lang], "dev", "*.wav")))
    random.Random(7).shuffle(files)
    return files[:N]

def speech(a):
    tr = lidlib.Trim(); tr.append(a)
    return lidlib.gather(a, tr.kept_ranges())

def top(sc):
    return max(((k, v) for k, v in sc.items() if k in restrict), key=lambda x: x[1])

res = {}
for lang in ["ru", "uk", "en"]:
    stats = {k: [0, 0, 0, 0] for k in ["1", "2", "3", "5", "8", "all"]}  # n, correct, wrong>=0.75, wrong>=0.8
    piece2 = [0, 0, 0]
    sums = {"sum3x2": [0, 0], "win6": [0, 0], "sum3x2_a05": [0, 0]}
    margins = []
    for f in clips(lang):
        s = speech(lidlib.read_wav(f))
        for k in ["1", "2", "3", "5", "8", "all"]:
            n = len(s) if k == "all" else int(float(k) * 16000)
            if len(s) < n or n == 0:
                continue
            sc = t.scores(s[:n], restrict)
            l, p = top(sc)
            st = stats[k]
            st[0] += 1
            st[1] += l == lang
            st[2] += (l != lang and p >= 0.75)
            st[3] += (l != lang and p >= 0.80)
        if len(s) >= 6 * 16000:
            logs = {L: 0.0 for L in restrict}
            for i in range(3):
                sc = t.scores(s[i * 32000:(i + 1) * 32000], restrict)
                l, p = top(sc)
                piece2[0] += 1; piece2[1] += l == lang; piece2[2] += (l != lang and p >= 0.8)
                for L in restrict:
                    logs[L] += math.log(max(sc[L], 1e-4))
            best = max(logs, key=logs.get)
            sums["sum3x2"][0] += 1; sums["sum3x2"][1] += best == lang
            w = t.scores(s[:96000], restrict)
            sums["win6"][0] += 1; sums["win6"][1] += top(w)[0] == lang
    print(lang, {k: v for k, v in stats.items()}, "2s pieces n/correct/wrong>=.8", piece2, sums, flush=True)
t.save()
