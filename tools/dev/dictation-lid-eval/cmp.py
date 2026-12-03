"""cmp.py <split> '<json>'...: per-group tables (final.table) for each rule given: {"rule": "current"} for the rule
at origin/main, else sim.TrackRule's keyword arguments."""
import sys, json
import lidlib, scenarios, sim, evaluate
from final import table
lid = lidlib.TinyLID()
split = int(sys.argv[1])
scs = scenarios.fleurs_scenarios(split) + scenarios.engine_scenarios() + scenarios.fleurs_scenarios(split, profile="enru") + scenarios.background_scenarios(split)
for arg in sys.argv[2:]:
    kw = json.loads(arg)
    if kw.get("rule") == "current":
        rows = evaluate.run(sim.CurrentRule, scs, lid)
    else:
        rows = evaluate.run(sim.TrackRule, scs, lid, **kw)
    table(rows, json.dumps(kw))
