"""Exports the track's decisions on a set of scenarios for the Swift cross-check (crosscheck/main.swift): every piece
the Python TrackRule decided on, the languages it weighed, the text's languages then, the route it preferred and whether
the track chose it, and its decision (language, run start, lead, lead over the route, whether the route may change,
whether tinylid named the language)."""
import json, sys
import lidlib, scenarios, sim
lid = lidlib.TinyLID()
scs = scenarios.engine_scenarios() + scenarios.fleurs_scenarios(1)[:40] + scenarios.background_scenarios(1)
out = []
for sc in scs:
    r = sim.TrackRule(sc, lid)
    r.export = []
    r.run()
    out.append(dict(name=sc.name, start=sc.candidates[0], steps=r.export))
json.dump(out, open(sys.argv[1], "w"))
print(len(out), sum(len(o["steps"]) for o in out))
