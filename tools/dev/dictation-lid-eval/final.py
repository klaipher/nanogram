"""Before (the rule at origin/main) and after (the track) on the same scenarios, the track without taking a turn at a
sentence end before its run, and the track as first written (5b2a585cd: a switch kept only the words tinyasr had
committed, and took the turn at the run's start), to show what each part adds."""
import sys
import lidlib, scenarios, sim, evaluate
lid = lidlib.TinyLID()
RULES = [
    ("before (origin/main)", sim.CurrentRule, {}),
    ("after (the track)", sim.TrackRule, {}),
    ("the track, the turn at the run's start", sim.TrackRule, dict(snap=0.0)),
    ("the track keeping committed words only, the turn at the run's start (5b2a585cd)", sim.TrackRule, dict(keeps_unsure=False, snap=0.0)),
]

def table(rows, label):
    groups = {}
    for r in rows:
        groups.setdefault(r["group"], []).append(r)
    groups["ALL"] = rows
    print("== " + label)
    print("%-18s %3s %7s %7s %5s %5s %7s %6s %6s %6s %6s %6s %6s %7s %6s" % ("group", "n", "wrong%", "wrongs", "false", "early", "missed", "ini50", "ini90", "lat50", "lat90", "wconf", "lid/m", "replay/m", "maxdec"))
    for g in sorted(groups):
        rs = groups[g]
        tot = sum(r["total"] for r in rs); wr = sum(r["wrong"] for r in rs)
        ini = sorted(x for r in rs for x in r["initial"])
        later = sorted(x for r in rs for x in r["latencies"] if x is not None and x not in r["initial"])
        sp = sum(r["speech"] for r in rs)
        q = lambda v, f: "-" if not v else "%.1f" % v[int(f * (len(v) - 1))]
        print("%-18s %3d %7.2f %7.1f %5d %5d %3d/%-3d %6s %6s %6s %6s %6d %6.1f %7.1f %6.1f" % (g, len(rs), 100 * wr / max(tot, 1e-9), wr, sum(r["false"] for r in rs), sum(r["early_false"] for r in rs),
            sum(r["missed"] for r in rs), sum(r["turns"] for r in rs), q(ini, 0.5), q(ini, 0.9), q(later, 0.5), q(later, 0.9), sum(r["wrong_confirm"] for r in rs),
            60 * sum(r["lid_seconds"] for r in rs) / sp, 60 * sum(r["replay"] for r in rs) / sp, max(r["max_decision"] for r in rs)))

def main():
  sets = [("engine clips (DictationReplayTests' dictations)", scenarios.engine_scenarios()),
          ("FLEURS split 1 (held out)", scenarios.fleurs_scenarios(1) + scenarios.fleurs_scenarios(1, profile="enru") + scenarios.background_scenarios(1)),
          ("FLEURS split 0 (tuning)", scenarios.fleurs_scenarios(0) + scenarios.fleurs_scenarios(0, profile="enru") + scenarios.background_scenarios(0))]
  for label, scs in sets:
    for name, rule, kw in RULES:
        rows = evaluate.run(rule, scs, lid, verbose="v" in sys.argv[1:], **kw)
        table(rows, "%s: %s" % (label, name))

if __name__ == "__main__":
    main()
