"""Exports the track's decisions on a set of scenarios for the Swift cross-check (crosscheck.swift): every piece the
Python TrackRule decided on, the languages it weighed, the text's languages then, and its decision."""
import json, sys
import lidlib, scenarios, sim
lid = lidlib.TinyLID()
CH = {}  # TrackRule's defaults: the rule as shipped
scs = scenarios.engine_scenarios() + scenarios.fleurs_scenarios(1)[:40] + scenarios.background_scenarios(1)
out = []
for sc in scs:
    r = sim.TrackRule(sc, lid, **CH)
    r.export = []
    r.run()
    out.append(dict(name=sc.name, start=sc.candidates[0], steps=r.export))
json.dump(out, open(sys.argv[1], "w"))
print(len(out), sum(len(o["steps"]) for o in out))
