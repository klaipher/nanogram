"""Replays scenarios through a rule and scores the outcome against the truth."""
import sys, time, statistics, json
import numpy as np
import lidlib, scenarios, sim

RATE = 16000


def assigned_language(timeline, x):
    lang = None
    for s, l in timeline:
        if s <= x:
            lang = l
        else:
            break
    return lang


def score(sc, res):
    tr = lidlib.Trim(); tr.append(sc.audio)
    kept = tr.kept_ranges()
    total = 0
    wrong = 0
    # per kept range, sample in 10 ms steps
    for a, b in kept:
        for x in range(a, b, 160):
            t = sc.language_at(x)
            if t is None:
                continue
            total += 160
            if assigned_language(res.timeline, x) != t:
                wrong += 160
    # speech seconds up to a sample
    def speech_until(x):
        return sum(max(0, min(b, x) - a) for a, b in kept if a < x) / RATE
    def truth_recent(at):
        # majority language of the last 2 s of speech before `at`
        need = 2 * RATE
        votes = {}
        for a, b in reversed(kept):
            if a >= at:
                continue
            hi = min(b, at)
            for x in range(hi - 160, a - 1, -160):
                t = sc.language_at(x)
                if t is not None:
                    votes[t] = votes.get(t, 0) + 1
                need -= 160
                if need <= 0:
                    break
            if need <= 0:
                break
        return max(votes, key=votes.get) if votes else None
    false_switches = []
    for s in res.switches:
        if s["kind"] == "stop":
            continue
        t = truth_recent(s["at"])
        if t is not None and s["to"] != t:
            false_switches.append(s)
    # turns: language changes in the truth (and the start when the start route isn't the first language)
    turns = []
    prev = sc.candidates[0]
    segs = sc.truth
    # merge consecutive same-language segments
    merged = []
    for a, b, l in segs:
        if merged and merged[-1][2] == l:
            merged[-1] = (merged[-1][0], b, l)
        else:
            merged.append((a, b, l))
    for i, (a, b, l) in enumerate(merged):
        if l != prev:
            turns.append((a, b, l))
        prev = l
    latencies = []
    initial = []
    missed = 0
    first_speech = kept[0][0] if kept else 0
    for a, b, l in turns:
        hit = None
        for s in res.switches:
            if s["to"] == l and s["at"] >= a and s["kind"] != "stop":
                hit = s
                break
            if s["to"] == l and s["kind"] == "stop" and s["at"] >= a:
                hit = s
                break
        if hit is None or (hit["at"] > b + 3 * RATE and hit["kind"] != "stop"):
            missed += 1
            latencies.append(None)
        else:
            latencies.append(speech_until(hit["at"]) - speech_until(a))
            if a <= first_speech + 160:
                initial.append(latencies[-1])
    wrong_confirm = 0
    for c in getattr(res, "confirmed", []):
        if isinstance(c, tuple):
            t = truth_recent(c[1])
            if t is not None and c[0] != t:
                wrong_confirm += 1
    replay = 0.0
    for s in res.switches:
        replay += max(0, s["at"] - s["cut"]) / RATE
    early_false = len([s for s in false_switches if speech_until(s["at"]) <= 5.0])
    return dict(wrong_confirm=wrong_confirm, replay=replay, confirms=len(res.confirmed), initial=initial, early_false=early_false, total=total / RATE, wrong=wrong / RATE, false=len(false_switches), switches=len([s for s in res.switches if s["kind"] != "stop"]),
                turns=len(turns), missed=missed, latencies=latencies, lid_seconds=res.lid_seconds, lid_calls=res.lid_calls,
                speech=tr.speech_seconds(), max_decision=res.max_decision_lid_seconds, false_list=false_switches)


def run(rule_cls, scs, lid, verbose=False, **kw):
    rows = []
    for sc in scs:
        res = rule_cls(sc, lid, **kw).run() if kw else rule_cls(sc, lid).run()
        m = score(sc, res)
        m["name"] = sc.name
        m["group"] = sc.group
        m["res"] = res
        rows.append(m)
        if verbose:
            print("%-55s wrong %5.1f/%5.1f s false %d switches %d missed %d/%d lat %s lid %.0f s" % (sc.name, m["wrong"], m["total"], m["false"], m["switches"], m["missed"], m["turns"], ["%.1f" % x if x is not None else "-" for x in m["latencies"]], m["lid_seconds"]), flush=True)
    lid.save()
    return rows


def summary(rows, label):
    groups = {}
    for r in rows:
        groups.setdefault(r["group"], []).append(r)
    groups["ALL"] = rows
    out = {}
    for g, rs in groups.items():
        total = sum(r["total"] for r in rs)
        wrong = sum(r["wrong"] for r in rs)
        lats = [x for r in rs for x in r["latencies"] if x is not None]
        turns = sum(r["turns"] for r in rs)
        out[g] = dict(n=len(rs), wrong_pct=100 * wrong / max(total, 1e-9), wrong_s=wrong, false=sum(r["false"] for r in rs),
                      switches=sum(r["switches"] for r in rs), missed=sum(r["missed"] for r in rs), turns=turns,
                      lat_median=statistics.median(lats) if lats else None, lat_mean=statistics.mean(lats) if lats else None,
                      lat_p90=sorted(lats)[int(0.9 * (len(lats) - 1))] if lats else None,
                      lid_per_min=60 * sum(r["lid_seconds"] for r in rs) / max(1e-9, sum(r["speech"] for r in rs)),
                      max_decision=max(r["max_decision"] for r in rs))
    print("== %s" % label)
    print("%-22s %4s %8s %8s %6s %6s %8s %7s %7s %7s %9s %8s" % ("group", "n", "wrong%", "wrong s", "false", "sw", "missed", "lat50", "latavg", "lat90", "lid s/min", "maxdec"))
    for g in sorted(out):
        o = out[g]
        f = lambda x: "-" if x is None else "%.1f" % x
        print("%-22s %4d %8.2f %8.1f %6d %6d %4d/%-3d %7s %7s %7s %9.1f %8.1f" % (g, o["n"], o["wrong_pct"], o["wrong_s"], o["false"], o["switches"], o["missed"], o["turns"], f(o["lat_median"]), f(o["lat_mean"]), f(o["lat_p90"]), o["lid_per_min"], o["max_decision"]))
    return out
