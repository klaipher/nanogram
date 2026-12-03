"""grid_current.py <split>: the rule at origin/main (sim.CurrentRule) as one JSON line, comparable to grid.py's."""
import sys, json
import lidlib, scenarios, sim, evaluate
lid = lidlib.TinyLID()
split = int(sys.argv[1])
scs = scenarios.fleurs_scenarios(split) + scenarios.engine_scenarios() + scenarios.fleurs_scenarios(split, profile="enru") + scenarios.background_scenarios(split)
rows = evaluate.run(sim.CurrentRule, scs, lid)
tot = sum(r["total"] for r in rows); wr = sum(r["wrong"] for r in rows)
lats = sorted(x for r in rows for x in r["latencies"] if x is not None)
ini = sorted(x for r in rows for x in r["initial"])
later = sorted(x for r in rows for x in r["latencies"] if x is not None and x not in r["initial"])
print(json.dumps(dict(rule="current", wrong_pct=100 * wr / tot, false=sum(r["false"] for r in rows), early_false=sum(r["early_false"] for r in rows), missed=sum(r["missed"] for r in rows), turns=sum(r["turns"] for r in rows),
  ini50=ini[len(ini)//2], ini90=ini[int(0.9*(len(ini)-1))], later50=later[len(later)//2] if later else None, later90=later[int(0.9*(len(later)-1))] if later else None,
  lid_per_min=60*sum(r["lid_seconds"] for r in rows)/sum(r["speech"] for r in rows), maxdec=max(r["max_decision"] for r in rows))))
