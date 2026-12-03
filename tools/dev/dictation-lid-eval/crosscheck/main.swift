// Cross-check: the Swift LanguageTrack against the Python replay's decisions (export.py's JSON), piece for piece: the
// languages the coordinator weighed, the route it preferred and whether the track chose it, and every field of the
// decision (language, run start, lead, lead over the route, whether the route may change, whether tinylid named it).
import Foundation

let path = CommandLine.arguments[1]
guard let data = FileManager.default.contents(atPath: path), let root = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
    print("can't read \(path)")
    exit(1)
}
var steps = 0
var mismatches = 0
var maxLeadDiff = 0.0
var maxOverDiff = 0.0
var languageCounts = Set<Int>()
var undecisive = 0
var unnamed = 0
for scenario in root {
    guard let name = scenario["name"] as? String, let start = scenario["start"] as? String, let list = scenario["steps"] as? [[String: Any]] else {
        continue
    }
    var track = LanguageTrack(start: start)
    for step in list {
        guard let pieceInfo = step["piece"] as? [String: Any], let states = step["states"] as? [String], let timeline = step["timeline"] as? [[Any]],
              let provisional = step["provisional"] as? Bool, let latest = step["latest"] as? String, let from = step["frm"] as? Int, let margin = step["margin"] as? Double,
              let route = step["route"] as? String, let chosen = step["chosen"] as? Bool, let named = step["named"] as? Bool, let over = step["over"] as? Double,
              let decisive = step["decisive"] as? Bool,
              let pieceStart = pieceInfo["start"] as? Int, let pieceEnd = pieceInfo["end"] as? Int, let seconds = pieceInfo["seconds"] as? Double,
              let scores = pieceInfo["scores"] as? [String: Double] else {
            print("bad step in \(name)")
            exit(1)
        }
        let piece = LanguageTrack.Piece(start: pieceStart, end: pieceEnd, seconds: seconds, scores: scores, otherStandsFor: pieceInfo["stands"] as? String)
        let parts: [(Int, String)] = timeline.compactMap { entry in
            guard entry.count == 2, let from = entry[0] as? Int, let language = entry[1] as? String else {
                return nil
            }
            return (from, language)
        }
        let textLanguage: (Int) -> String? = { sample in
            parts.last(where: { $0.0 <= sample })?.1
        }
        languageCounts.insert(states.count)
        let decision: LanguageTrack.Decision?
        if provisional {
            decision = track.decide(languages: states, preferring: route, preferredWasChosen: chosen, provisional: piece)
        } else {
            track.add(piece, textLanguage: textLanguage)
            decision = track.decide(languages: states, preferring: route, preferredWasChosen: chosen)
        }
        steps += 1
        guard let decision else {
            mismatches += 1
            print("\(name): no decision")
            continue
        }
        let leadDiff = abs(decision.lead - margin)
        let overDiff = abs(decision.leadOverPreferred - over)
        if decision.language != latest || decision.from != from || leadDiff > 1e-9 || overDiff > 1e-9 || decision.isNamed != named || decision.isDecisive != decisive {
            mismatches += 1
            if mismatches <= 20 {
                print("\(name) step \(steps): swift \(decision.language) from \(decision.from) lead \(decision.lead) over \(decision.leadOverPreferred) named \(decision.isNamed) decisive \(decision.isDecisive); python \(latest) from \(from) lead \(margin) over \(over) named \(named) decisive \(decisive)")
            }
        } else {
            maxLeadDiff = max(maxLeadDiff, leadDiff)
            maxOverDiff = max(maxOverDiff, overDiff)
            undecisive += decisive ? 0 : 1
            unnamed += named ? 0 : 1
        }
    }
}
print("steps \(steps), mismatches \(mismatches), max lead difference \(maxLeadDiff), max lead-over-route difference \(maxOverDiff); languages weighed per step: \(languageCounts.sorted()); under the margin \(undecisive), unnamed \(unnamed)")
