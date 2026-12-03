"""grid.py <split> '<json grid>': the track (sim.TrackRule) over every combination of the knobs given, on one
half of FLEURS plus the engine's clips, the en/ru profile and the background speech; one JSON line per combination."""
import sys, json, itertools, time
import lidlib, scenarios, sim, evaluate
lid = lidlib.TinyLID()
split = int(sys.argv[1])
scs = scenarios.fleurs_scenarios(split) + scenarios.engine_scenarios() + scenarios.fleurs_scenarios(split, profile="enru") + scenarios.background_scenarios(split)
grid = json.loads(sys.argv[2])
keys = list(grid)
results = []
for values in itertools.product(*[grid[k] for k in keys]):
    kw = dict(zip(keys, values))
    t0 = time.time()
    rows = evaluate.run(sim.TrackRule, scs, lid, **kw)
    tot = sum(r["total"] for r in rows); wr = sum(r["wrong"] for r in rows)
    mono = [r for r in rows if "mono" in r["group"] or r["name"].startswith("engine long") or r["name"] in ("engine ru (en,ru)", "engine en (ru,en)")]
    lats = [x for r in rows for x in r["latencies"] if x is not None]
    lats.sort()
    ini = sorted(x for r in rows for x in r["initial"])
    later = sorted(x for r in rows for x in r["latencies"] if x is not None and x not in r["initial"])
    out = dict(kw=kw, ini50=ini[len(ini) // 2] if ini else None, ini90=ini[int(0.9 * (len(ini) - 1))] if ini else None,
               later50=later[len(later) // 2] if later else None, later90=later[int(0.9 * (len(later) - 1))] if later else None,
               early_false=sum(r["early_false"] for r in rows), wrong_confirm=sum(r["wrong_confirm"] for r in rows),
               confirms=sum(r["confirms"] for r in rows), replay_per_min=60 * sum(r["replay"] for r in rows) / sum(r["speech"] for r in rows), wrong_pct=100 * wr / tot, false=sum(r["false"] for r in rows), mono_false=sum(r["false"] for r in mono),
               mono_wrong=sum(r["wrong"] for r in mono), missed=sum(r["missed"] for r in rows), turns=sum(r["turns"] for r in rows),
               lat50=lats[len(lats) // 2] if lats else None, lat90=lats[int(0.9 * (len(lats) - 1))] if lats else None)
    results.append(out)
    print(json.dumps(out), "%.0fs" % (time.time() - t0), flush=True)
lid.save()
