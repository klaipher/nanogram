"""Temperature scaling (Guo et al. 2017) of tinylid's restricted posteriors on pieces of speech, by piece length:
the exponent alpha that maximizes the likelihood of the true language under q^alpha / sum q^alpha, fitted on
FLEURS split 0 (en/ru/uk restricted to en,ru,uk; `other` and unlisted mass spread evenly)."""
import math, sys
import numpy as np
import lidlib, scenarios

lid = lidlib.TinyLID()
restrict = ["en", "ru", "uk"]
split = int(sys.argv[1]) if len(sys.argv) > 1 else 0
data = {}
for lang in ["en", "ru", "uk"]:
    files = [f for i, f in enumerate(scenarios.fleurs_files(lang)) if i % 2 == split][:120]
    for f in files:
        a = scenarios.normalized(lidlib.read_wav(f))
        tr = lidlib.Trim(); tr.append(a)
        s = lidlib.gather(a, tr.kept_ranges())
        for d in [1.0, 2.0, 3.0, 5.0]:
            n = int(d * 16000)
            for k in range(0, max(0, len(s) // n), 1):
                if k >= 3:
                    break
                sc = lid.scores(s[k * n:(k + 1) * n], restrict)
                q = np.array([sc[l] for l in restrict])
                q = q + max(0.0, 1 - q.sum()) / 3
                data.setdefault(d, []).append((np.log(np.maximum(q, 1e-3)), restrict.index(lang)))
lid.save()
for d, rows in sorted(data.items()):
    X = np.array([r[0] for r in rows]); y = np.array([r[1] for r in rows])
    def nll(a):
        z = a * X
        z = z - z.max(axis=1, keepdims=True)
        lp = z - np.log(np.exp(z).sum(axis=1, keepdims=True))
        return -lp[np.arange(len(y)), y].mean()
    grid = np.linspace(0.05, 1.5, 59)
    vals = [nll(a) for a in grid]
    best = grid[int(np.argmin(vals))]
    acc = (X.argmax(axis=1) == y).mean()
    # LLR of the top vs second at alpha=1 when wrong
    wrong = X.argmax(axis=1) != y
    llr = np.sort(X, axis=1)[:, -1] - np.sort(X, axis=1)[:, -2]
    print("piece %.0f s: n %d acc %.3f alpha* %.2f nll(1) %.3f nll(a*) %.3f  wrong-answer LLR median %.2f p90 %.2f; right-answer LLR median %.2f" % (
        d, len(y), acc, best, nll(1.0), min(vals), np.median(llr[wrong]) if wrong.any() else 0, np.quantile(llr[wrong], 0.9) if wrong.any() else 0, np.median(llr[~wrong])))
    for lang in range(3):
        m = y == lang
        print("    %s: acc %.3f n %d" % (restrict[lang], (X[m].argmax(axis=1) == lang).mean(), m.sum()))
