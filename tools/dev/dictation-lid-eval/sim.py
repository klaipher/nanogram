"""The dictation's language decisions replayed without tinyasr: the coordinator's verdict schedule and rules as of
origin/main eea2f1745 (`CurrentRule`, a port of DictationCoordinator's language logic), and the language track
(`TrackRule`, a port of LanguageTrack and the coordinator's use of it). Text is modelled as a timeline of (capture
sample, language): which recognizer's words cover each part of the capture at the end. A switch keeps the timeline
before the words it can keep and writes the new language from there.

What a switch keeps (`Base.head_before`, the coordinator's `head(before:)` and `keptHead(of:before:)`):
- `keeps_unsure=False` (origin/main, and the track as first written, 5b2a585cd): only the words tinyasr has committed
  (finalized) by then. tinyasr commits a sentence at an end of utterance (a pause the end-of-turn head hears as the
  end) or, with no pause, once it has heard 1.5 s more and two re-decodes agree on the sentence end; the words between
  the last commit and the cut are replayed in the new language. The model of that (`commits`): a clip's end is a
  sentence end; it is committed at the pause after it (a trim gap of 0.25 s or more, about 0.5 s of silence: 0.4 s
  after the clip's speech), or 2 s after it when the recognizer writing it is the clip's language and so is the next
  clip's (tinyasr hearing another language after a sentence end didn't commit it on the real models: the en→ru replay
  clip, 2026-12-03); with no commit for 20 s of audio, at the longest pause (tinyasr's CAP). Sentence ends inside a
  clip are not modelled (FLEURS clips are mostly one sentence), so the model errs on keeping too little.
- `keeps_unsure=True` (the track since the review of 5b2a585cd): every word shown that ends by the cut, committed or
  not, since the recognizer that wrote them is replaced there. Modelled as every word before the cut: a live
  recognizer's words lag the audio by well under the 3 s or more between a run's start and the decision.
A recognizer replaying the capture after a switch is taken to be caught up at once. At the stop the recognizer has
finished, so every word is committed."""
import math
import numpy as np
import lidlib

RATE = 16000
CHUNK = 1600
CLOSE = {frozenset(("ru", "uk")), frozenset(("id", "ms"))}
ROUTABLE = {"en", "ru", "uk", "es", "it", "pt", "uz", "fa", "km"}
CATCHALL = {"other", "nospeech"}
SWITCH_BAR = 0.80


def bar(seconds):
    if seconds < 1.0:
        return None
    if seconds < 2.0:
        return 0.85
    if seconds < 5.0:
        return 0.75
    if seconds < 10.0:
        return 0.60
    return 0.50


def judge(scores, seconds, confirmed, fallback=None):
    if not scores:
        return None
    top = max(scores.items(), key=lambda kv: (kv[1], [-ord(c) for c in kv[0]]))
    lang, p = top
    is_other = False
    if lang == "other" and fallback:
        lang, is_other = fallback, True
    sure = False
    b = bar(seconds)
    if lang not in CATCHALL and b is not None:
        if confirmed is not None and confirmed != lang:
            b = max(b, SWITCH_BAR)
        sure = p >= b
    return dict(language=lang, p=p, sure=sure, other=is_other)


class Result:
    def __init__(self):
        self.timeline = []      # [(start sample, language)]
        self.switches = []      # dicts: at (capture sample when decided), speech (s), to, cut, kind
        self.confirmed = []
        self.lid_calls = 0
        self.lid_seconds = 0.0
        self.max_decision_lid_seconds = 0.0
        self.final_route = None
        self.log = []


EOU_GAP = int(0.25 * RATE)      # a trim gap after a clip's speech that tinyasr's end of utterance commits at
EOU_AFTER = int(0.4 * RATE)     # how long after the clip's speech (its trim end) that commit comes
SENTENCE_AFTER = 2 * RATE       # a sentence end committed with no pause: 1.5 s more heard, two re-decodes agreeing
CAP = 20 * RATE                 # tinyasr cuts at the longest pause after this much open audio


def sentence_ends(sc):
    """The clips' ends as tinyasr's commit points: dicts with `p` (where the kept words end: the middle of the pause),
    `lang` and `next` (the clip's and the next clip's language), `eou` (the capture sample by which an end of utterance
    commits it, or None with no pause) and `sentence` (the sample by which the sentence-end rule does)."""
    key = id(sc)
    if key in _ENDS:
        return _ENDS[key][1]
    tr = lidlib.Trim()
    tr.append(sc.audio)
    kept = tr.kept_ranges()
    out = []
    clips = sc.truth
    for k, (a, b, lang) in enumerate(clips):
        if k + 1 >= len(clips):
            break
        inside = [r for r in kept if r[0] < b and r[1] > a]
        if not inside:
            continue
        if inside[-1][1] > clips[k + 1][0]:
            # The trim joins this clip's speech to the next one's: no pause.
            end = nxt = b
        else:
            end = inside[-1][1]
            later = [r for r in kept if r[0] >= end]
            if not later:
                continue
            nxt = later[0][0]
        out.append(dict(p=(end + nxt) // 2, lang=lang, next=clips[k + 1][2], eou=end + EOU_AFTER if nxt - end >= EOU_GAP else None,
                        sentence=end + SENTENCE_AFTER))
    _ENDS[key] = (sc, out, kept)
    return out


_ENDS = {}


class Base:
    def __init__(self, sc, lid, keeps_unsure=False):
        self.sc = sc
        self.lid = lid
        self.capture = sc.audio
        self.n = 0                      # samples appended so far
        self.trim = lidlib.Trim()
        self.res = Result()
        self.route = sc.candidates[0]
        self.timeline = [(0, self.route)]
        self.head_from = 0              # where the current route hears from
        self.keeps_unsure = keeps_unsure  # a switch keeps the words shown before its cut, committed or not

    def commits(self):
        """The capture samples up to which the route's recognizer has committed its words by now (after `head_from`)."""
        points = []
        for e in sentence_ends(self.sc):
            if e["p"] <= self.head_from:
                continue
            if e["eou"] is not None and e["eou"] <= self.n:
                points.append(e["p"])
            elif e["lang"] == self.route and e["next"] == self.route and e["sentence"] <= self.n:
                points.append(e["p"])
        # CAP: 20 s of open audio with no commit are cut at the longest pause in them.
        kept = _ENDS[id(self.sc)][2]
        points.sort()
        result = []
        last = self.head_from
        i = 0
        while True:
            nxt = points[i] if i < len(points) else None
            if (nxt if nxt is not None else self.n) - last > CAP and last + CAP <= self.n:
                gaps = [(kept[j + 1][0] - kept[j][1], (kept[j][1] + kept[j + 1][0]) // 2) for j in range(len(kept) - 1)
                        if kept[j][1] > last and kept[j + 1][0] <= last + CAP]
                if gaps:
                    last = max(gaps)[1]
                    result.append(last)
                    continue
            if nxt is None:
                break
            result.append(nxt)
            last = nxt
            i += 1
        return result

    def head_before(self, cut, finished=False):
        """Where the words a rewrite from `cut` keeps end (the route that follows hears from there): 0 for none. The
        kept words of an earlier switch are final (a cut inside them keeps those before it); after them, the route's
        last commit by the cut (`commits`), else the earlier kept words."""
        if cut <= 0:
            return 0
        if self.keeps_unsure or finished or cut <= self.head_from:
            return cut
        best = self.head_from
        for p in self.commits():
            if p <= cut:
                best = max(best, p)
        return best

    def stop_verdict(self, confirmed, from_other, route_from_track):
        """The stop's last verdict (DictationCoordinator.runFinalVerdict / handleFinalVerdict), with nothing confirmed
        in the speech itself: tinylid on the latest 30 s; a real language sure at 0.60 (0.80 past the window with
        nothing confirmed) moves the text; else `routeAmong` (the likeliest routable language at 0.10); else `other`
        sure at 0.60 with no real language at the floor stands for the fallback. Not modelled: a remembered start and
        `routeAmong`'s margin for the current language on another pack (one pack writes en, ru and uk). Returns the
        route to pass to and the language found sure (or None)."""
        ranges = lidlib.latest(self.trim.kept_ranges(), 30 * RATE)
        kept = self.trim.kept_ranges()
        first_speech = kept[0][0] if kept else 0
        late_start = ranges[0][0] if ranges and ranges[0][0] > first_speech else None
        scores, window = self.scores(ranges)
        self.res.max_decision_lid_seconds = max(self.res.max_decision_lid_seconds, window)
        if scores is None:
            return None, None
        v = judge(scores, window, None if from_other else confirmed, self.sc.fallback)
        self.res.log.append("check %.1f s (final): %s" % (window, v and "%s %.2f" % (v["language"], v["p"])))
        late_nothing = late_start is not None and confirmed is None
        sure_bar = max(0.60, SWITCH_BAR) if late_nothing else 0.60
        writes_at_floor = any(p >= 0.10 and l not in CATCHALL and l in ROUTABLE for l, p in scores.items())
        if v and not v["other"] and v["language"] not in CATCHALL and v["p"] >= sure_bar and window >= 1.0:
            nxt = route_for(v["language"])
            return nxt, (v["language"] if nxt else None)
        if late_nothing:
            return None, None
        cands = sorted(((p, l) for l, p in scores.items() if p >= 0.10 and l not in CATCHALL and l in ROUTABLE), reverse=True)
        if cands:
            return cands[0][1], None
        if v and v["other"] and not from_other and v["p"] >= 0.60 and window >= 1.0 and not writes_at_floor:
            return route_for(v["language"]), None
        return None, None

    def scores(self, ranges):
        samples = lidlib.gather(self.capture, ranges)
        if len(samples) == 0:
            return None, 0.0
        self.res.lid_calls += 1
        self.res.lid_seconds += len(samples) / RATE
        return self.lid.scores(samples, self.sc.restrict), len(samples) / RATE

    def set_route(self, lang, cut, kind):
        if cut is None:
            cut = self.n
        cut = max(0, cut)
        self.timeline = [(s, l) for s, l in self.timeline if s < cut] + [(cut, lang)]
        self.res.switches.append(dict(at=self.n, speech=self.trim.speech_seconds(), frm=self.route, to=lang, cut=cut, kind=kind))
        self.route = lang
        self.head_from = cut

    def run(self):
        total = len(self.capture)
        snaps = snapshots(self.sc)
        i = 0
        while self.n < total:
            end = min(self.n + CHUNK, total)
            self.trim = snaps[i]
            i += 1
            self.n = end
            self.step()
        self.finish()
        self.res.timeline = self.timeline
        self.res.final_route = self.route
        return self.res


class Snapshot:
    """The trim's answers after one chunk (computed once per scenario)."""
    def __init__(self, kept, silence, frames):
        self._kept = kept
        self._silence = silence
        self._speech = sum(b - a for a, b in kept) / RATE
        self.energies_count = frames

    def kept_ranges(self):
        return self._kept

    def speech_seconds(self):
        return self._speech

    def silence_after(self):
        return self._silence


_SNAPS = {}


def snapshots(sc):
    key = id(sc)
    if key in _SNAPS:
        return _SNAPS[key][1]
    trim = lidlib.Trim()
    out = []
    n = 0
    total = len(sc.audio)
    while n < total:
        end = min(n + CHUNK, total)
        trim.append(sc.audio[n:end])
        n = end
        out.append(Snapshot(trim.kept_ranges(), trim.silence_after(), len(trim.energies)))
    _SNAPS[key] = (sc, out)
    return out


def route_for(lang):
    return lang if lang in ROUTABLE else None


class CurrentRule(Base):
    """DictationCoordinator at eea2f1745: verdicts at 1/2/5/10 s and pauses on the latest 30 s, `judge`'s bars and
    switch bar, a late switch's walk (`findTurn`, `turnPieces`, `walkRanges`), the undo, the stop's verdict."""
    points = [1.0, 2.0, 5.0, 10.0]

    def __init__(self, sc, lid, keeps_unsure=False):
        super().__init__(sc, lid, keeps_unsure=keeps_unsure)
        self.next_point = 0
        self.last_speech = 0.0
        self.last_ranges = None
        self.confirmed = None
        self.from_other = False
        self.last_real = None
        self.kept_head = None       # (timeline prefix, from) or None
        self.undo = None            # dict(left, head, window_end)

    def verdict_ranges(self):
        return lidlib.latest(self.trim.kept_ranges(), 30 * RATE)

    def step(self):
        speech = self.trim.speech_seconds()
        if self.next_point < len(self.points) and speech >= self.points[self.next_point]:
            while self.next_point < len(self.points) and speech >= self.points[self.next_point]:
                self.next_point += 1
            self.run_verdict("point")
            return
        sil = self.trim.silence_after()
        if speech >= self.points[0] and speech - self.last_speech > 0.1 and sil is not None and sil >= 1.0:
            r = self.verdict_ranges()
            if r == self.last_ranges:
                self.last_speech = speech
                return
            self.run_verdict("pause")

    def run_verdict(self, kind):
        ranges = self.verdict_ranges()
        kept = self.trim.kept_ranges()
        first_speech = kept[0][0] if kept else 0
        late_start = ranges[0][0] if ranges and ranges[0][0] > first_speech else None
        self.last_speech = self.trim.speech_seconds()
        self.last_ranges = ranges
        scores, window = self.scores(ranges)
        self.decision_seconds = window
        if scores is None:
            return
        self.handle(kind, scores, window, ranges, late_start)
        self.res.max_decision_lid_seconds = max(self.res.max_decision_lid_seconds, self.decision_seconds)

    def bar_confirmation(self):
        return self.last_real if self.from_other else self.confirmed

    def handle(self, kind, scores, window, ranges, late_start):
        v = judge(scores, window, self.bar_confirmation(), self.sc.fallback)
        self.res.log.append("check %.1f s (%s): %s%s" % (window, kind, v and "%s %.2f" % (v["language"], v["p"]), v and v["sure"] and " sure" or ""))
        if v and v["sure"] and route_for(v["language"]):
            nxt = route_for(v["language"])
            if nxt != self.route:
                if late_start is not None and self.confirmed is not None:
                    pieces = turn_pieces(self.walk_ranges(ranges, v), 2 * RATE)
                    return self.find_turn(v, nxt, ranges[-1][1], pieces)
                if late_start is not None and self.confirmed is None and v["p"] < SWITCH_BAR:
                    return
                head = None if self.confirmed is None else self.kept_head
                self.switch_route(nxt, head, ranges[-1][1], "window")
            elif self.undo is not None and ranges[0][0] >= self.undo["window_end"]:
                self.undo = None
            self.confirm(v["language"], v["other"])

    def walk_ranges(self, ranges, v):
        if self.undo is None or self.undo["left"] != v["language"]:
            return ranges
        cut = self.undo["head"][1] if self.undo["head"] else 0
        first = ranges[0]
        if cut >= first[0]:
            return ranges
        before = []
        for a, b in self.trim.kept_ranges():
            lo, hi = max(a, cut), min(b, first[0])
            if lo < hi:
                before.append((lo, hi))
        window = list(ranges)
        if before and before[-1][1] == first[0]:
            last = before.pop()
            window[0] = (last[0], first[1])
        return before + window

    def find_turn(self, v, nxt, window_end, pieces):
        turn = window_end
        heard = 0
        stopped = None
        for piece in pieces:
            sc, secs = self.scores(piece)
            self.decision_seconds += secs
            heard += 1
            if sc is not None:
                pv = judge(sc, secs, v["language"])
                if pv and pv["sure"] and pv["language"] != v["language"]:
                    stopped = pv
                    break
            turn = piece[0][0]
        self.res.log.append("walk: %d heard, stopped by %s, turn %.2f s" % (heard, stopped and stopped["language"], turn / RATE))
        if heard == 1 and stopped is not None and stopped["language"] == self.confirmed:
            return
        head = self.kept_head
        kind = "late"
        if stopped is None and self.undo is not None and self.undo["left"] == v["language"]:
            head = self.undo["head"]
            kind = "undo"
        else:
            kh = self.kept_head_before(turn)
            if kh is not None:
                head = kh
        self.switch_route(nxt, head, window_end, kind)
        self.confirm(v["language"], v["other"])

    def kept_head_before(self, turn):
        kept = self.trim.kept_ranges()
        if not kept or turn <= kept[0][0]:
            return None
        return ([(s, l) for s, l in self.timeline if s < turn], turn)

    def switch_route(self, nxt, head, window_end, kind):
        # Only the words committed by the cut are kept (`head_before`).
        cut = self.head_before(head[1]) if head else 0
        head = ([(s, l) for s, l in head[0] if s < cut], cut) if head and cut > 0 else None
        self.undo = dict(left=self.confirmed, head=head, window_end=window_end) if self.confirmed is not None else None
        self.kept_head = head
        if head:
            self.timeline = list(head[0])
        self.set_route(nxt, cut, kind)

    def confirm(self, lang, from_other):
        if not from_other:
            self.last_real = lang
        if self.confirmed != lang:
            self.confirmed = lang
            self.from_other = from_other
        elif self.from_other and not from_other:
            self.from_other = False
        else:
            return
        if not from_other:
            self.res.confirmed.append((lang, self.n))

    def needs_final(self):
        return self.confirmed is None or (self.from_other and self.last_real is None)

    def finish(self):
        if self.needs_final() and self.trim.speech_seconds() > 0:
            nxt, found = self.stop_verdict(self.confirmed, self.from_other, False)
            if nxt is not None and nxt != self.route:
                cut = self.kept_head[1] if self.kept_head else 0
                if self.kept_head:
                    self.timeline = list(self.kept_head[0])
                self.set_route(nxt, cut, "stop")
            if found is not None:
                self.confirm(found, False)


def turn_pieces(ranges, minimum):
    pieces = []
    piece = []
    count = 0
    for r in reversed(ranges):
        piece.insert(0, r)
        count += r[1] - r[0]
        if count >= minimum:
            pieces.append(piece)
            piece = []
            count = 0
    if piece:
        if pieces:
            earliest = pieces.pop()
            pieces.append(piece + earliest)
        else:
            pieces.append(piece)
    return pieces


class TrackRule(Base):
    """The language track (LanguageTrack.swift) and the coordinator's use of it (DictationCoordinator: `scheduleVerdict`,
    `handlePiece`, `follow`, `rewriteStart`, `head(before:)`, the stop): tinylid hears each piece of speech once (a piece
    closes at a pause once it holds `min_piece`, at `max_piece` seconds of speech; at the first `points` the open piece
    is heard as it is, not kept); each piece gives every language weighed a log-probability (`evidence`: `other`'s and
    unlisted classes' share spread evenly, a close language's share mixed in for short pieces, `floor` the least); a
    Viterbi pass over the pieces of the latest `horizon` seconds of speech, with `penalty` nats for each change and the
    starting language `start_bonus` ahead, names the latest piece's language and where its run starts; the route follows
    it (a route the track chose only `decision_margin` behind) and the text from the run's start is rewritten in it,
    from a sentence end within `snap` seconds before it when there is one (`sentence_cut`; 0 for none, as 5b2a585cd),
    the words before that staying (`Base.head_before`: every word shown, by default; with `keeps_unsure=False` only the
    committed ones, as 5b2a585cd did). Confirmed at a lead of `confirm_margin`, reported only when some piece of the run
    has the language as tinylid's top class.

    The languages weighed are the coordinator's: the candidates, the text's languages, the route's, the start's, the
    language before the horizon, those tinylid gives 0.10 or more in a piece on the path, and what `other` stood for,
    those a route writes (`route_for`). The stop: with a real language confirmed, the open piece (at least `min_piece`)
    is a last piece and a route it names is one pass from the run's start; with none, the stop's verdict (`stop_verdict`).

    `legacy=True` is the tuning-time model (before the review of 2026-12-03): a fixed list of languages (the scenario's
    restricted list, or every routable one), ties among them by list order, a pause closing the open piece even at a
    point, a report for any confirmation with one piece of its run on top and no clearing at a switch, and the stop
    closing any open piece of 0.3 s through the track as a live piece; with `keeps_unsure=True` it gives the tuning's
    numbers exactly. The other knobs
    are the alternatives the tuning tried (engine CLAUDE.md, "The language track: the offline replay"); the defaults are
    the rule as shipped (LanguageTrack.Configuration, DictationCoordinator.Configuration)."""

    def __init__(self, sc, lid, penalty=2.5, alpha=1.0, start_bonus=2.0, max_piece=3.0, min_piece=1.0, pause_close=1.0,
                 points=(1.0, 2.0), horizon=30.0, floor=0.02, weight_ref=None, candidate_bonus=0.0, grow=True,
                 confirm_margin=4.0, close_eps=0.0, close_c=0.2, confirm_provisional=True, decision_margin=0.5,
                 margin_after_track_only=True, legacy=False, keeps_unsure=True, snap=None):
        super().__init__(sc, lid, keeps_unsure=keeps_unsure)
        self.snap = (0.0 if legacy else max_piece) if snap is None else snap
        self.penalty = penalty
        self.alpha = alpha
        self.start_bonus = start_bonus
        self.max_piece = max_piece
        self.min_piece = min_piece
        self.pause_close = pause_close
        self.points = list(points)
        self.horizon = horizon
        self.floor = floor
        self.weight_ref = weight_ref
        self.candidate_bonus = candidate_bonus
        self.grow = grow
        self.confirm_margin = confirm_margin
        self.close_eps = close_eps
        self.close_c = close_c
        self.confirm_provisional = confirm_provisional
        self.decision_margin = decision_margin
        self.margin_after_track_only = margin_after_track_only
        self.legacy = legacy
        self.start = sc.candidates[0]
        self.live = []              # LanguageTrack.pieces: dicts start, end, seconds, scores, top, stands
        self.before = None          # LanguageTrack.before
        self.open_from = 0          # DictationCoordinator.pieceFrom
        self.next_point = 0
        self.route_from_track = False
        self.confirmed = None       # confirmedLanguage
        self.from_other = False     # isConfirmedFromOther
        self.real_confirmed = None  # lastRealConfirmed
        self.export = None
        if sc.restrict is not None:
            self.states = [l for l in sc.restrict if l in ROUTABLE]
        else:
            self.states = sorted(ROUTABLE)
        for c in sc.candidates:
            if c not in self.states and c in ROUTABLE:
                self.states.append(c)

    # -- the coordinator's piece schedule

    def open_ranges(self):
        out = []
        for a, b in self.trim.kept_ranges():
            lo = max(a, self.open_from)
            if lo < b:
                out.append((lo, b))
        return out

    def step(self):
        rng = self.open_ranges()
        open_speech = sum(b - a for a, b in rng) / RATE
        if open_speech <= 0:
            return
        speech = self.trim.speech_seconds()
        sil = self.trim.silence_after()
        at_point = False
        if self.next_point < len(self.points) and speech >= self.points[self.next_point]:
            while self.next_point < len(self.points) and speech >= self.points[self.next_point]:
                self.next_point += 1
            at_point = True
            if not self.legacy and open_speech >= self.min_piece:
                self.hear(rng, "point" if self.grow else "piece")
                return
        if self.legacy:
            # The tuning's schedule: a pause or the longest piece closes the open piece even at a point.
            close = at_point and not self.grow
            if open_speech >= self.min_piece and sil is not None and sil >= self.pause_close:
                close = True
            if open_speech >= self.max_piece:
                close = True
            if close:
                self.hear(rng, "piece")
            elif at_point and self.grow and open_speech >= self.min_piece:
                self.hear(rng, "point")
            return
        if open_speech < self.min_piece:
            return
        if sil is not None and sil >= self.pause_close:
            self.hear(rng, "pause")
        elif open_speech >= self.max_piece:
            self.hear(rng, "piece")

    def hear(self, rng, kind):
        sc, secs = self.scores(rng)
        self.res.max_decision_lid_seconds = max(self.res.max_decision_lid_seconds, secs)
        if kind != "point":
            self.open_from = rng[-1][1]
        if not sc:
            return
        top = max(sc.items(), key=lambda kv: (kv[1], [-ord(c) for c in kv[0]]))[0]
        fb = self.sc.fallback
        stands = None
        if top == "other" and self.real_confirmed is None and fb and (fb in self.states or not self.legacy) and bar(secs) is not None and sc["other"] >= bar(secs):
            stands = fb
        piece = dict(start=rng[0][0], end=rng[-1][1], seconds=secs, scores=sc, top=top, stands=stands)
        if kind != "point":
            self.add(piece)
        provisional = piece if kind == "point" else None
        langs = self.languages(provisional)
        d = self.decide(langs, preferring=self.route, chosen=self.route_from_track, provisional=provisional)
        if d is None:
            return
        if self.export is not None:
            self.export.append(dict(provisional=provisional is not None, timeline=list(self.timeline),
                                    piece=dict(start=piece["start"], end=piece["end"], seconds=secs, scores=sc, stands=stands),
                                    states=langs, route=self.route, chosen=self.route_from_track,
                                    latest=d["language"], frm=d["frm"], margin=d["lead"], named=d["named"],
                                    over=d["over"], decisive=d["decisive"]))
        self.follow(d, piece, kind)

    # -- LanguageTrack

    def add(self, piece):
        """LanguageTrack.add: pieces past the horizon leave, keeping the language their text was written in."""
        self.live.append(piece)
        total = sum(p["seconds"] for p in self.live)
        leaving = None
        while len(self.live) > 1 and total > self.horizon + 1e-9:
            leaving = self.live.pop(0)
            total -= leaving["seconds"]
        if leaving is not None:
            lang = assigned(self.timeline, max(leaving["start"], leaving["end"] - 1))
            if lang is not None:
                self.before = lang

    def languages(self, provisional=None):
        """LanguageTrack.languages(including:...) as the coordinator calls it."""
        if self.legacy:
            return list(self.states)
        langs = set(self.sc.candidates) | {l for _, l in self.timeline} | {self.route, self.start}
        if self.before is not None:
            langs.add(self.before)
        for p in self.live + ([provisional] if provisional else []):
            for l, v in p["scores"].items():
                if v >= 0.10 and l not in CATCHALL:
                    langs.add(l)
            if p["stands"]:
                langs.add(p["stands"])
        return sorted(l for l in langs if l and l not in CATCHALL and route_for(l))

    def evidence(self, piece, lang, langs):
        """LanguageTrack.evidence (with the tuning's knobs: `alpha`, `weight_ref`, `close_eps`)."""
        sc = piece["scores"]
        raw = {l: max(0.0, sc.get(l, 0.0)) for l in langs}
        st = piece["stands"]
        if st is not None and st in raw and "other" in sc:
            raw[st] = max(raw[st], sc["other"])
        rest = max(0.0, 1.0 - sum(raw[l] for l in langs))
        p = raw[lang]
        close = [m for m in langs if m != lang and frozenset((lang, m)) in CLOSE]
        eps = min(0.5, self.close_c / max(piece["seconds"], 1e-3)) if self.close_c > 0 else self.close_eps
        if close and eps > 0:
            p = (1 - eps) * p + eps * sum(raw[m] for m in close) / len(close)
        p += rest / len(langs)
        w = self.alpha
        if self.weight_ref:
            w *= min(piece["seconds"], self.weight_ref) / self.weight_ref
        return w * math.log(max(p, self.floor))

    def prior(self, l):
        p = 0.0
        if l == self.start:
            p += self.start_bonus
        if l in self.sc.candidates:
            p += self.candidate_bonus
        return p

    def decide(self, langs, preferring=None, chosen=False, provisional=None):
        """LanguageTrack.decide: the best path's latest language, its run's start, its lead over every other language,
        over the preferred one, whether the route may change to it, whether tinylid named it."""
        pieces = self.live + ([provisional] if provisional else [])
        if not pieces or not langs:
            return None
        n = len(langs)
        pen = self.penalty
        tie = None if self.legacy else preferring

        def better(a, b, score):
            if score[a] != score[b]:
                return score[a] > score[b]
            if tie is not None and (langs[a] == tie or langs[b] == tie):
                return langs[a] == tie
            return a < b

        def best(score):
            i = 0
            for c in range(1, n):
                if better(c, i, score):
                    i = c
            return i

        if self.before is not None:
            score = [0.0 if l == self.before else -pen for l in langs]
        else:
            score = [self.prior(l) for l in langs]
        back = []
        for pos, piece in enumerate(pieces):
            if pos > 0:
                prev = best(score)
                nxt = list(score)
                links = list(range(n))
                for i in range(n):
                    if i == prev:
                        continue
                    sw = score[prev] - pen
                    # On a tie the change is taken as late as it can be.
                    if sw >= score[i]:
                        nxt[i] = sw
                        links[i] = prev
                score = nxt
                back.append(links)
            for i in range(n):
                score[i] += self.evidence(piece, langs[i], langs)
        last = best(score)
        run = len(pieces) - 1
        state = last
        while run > 0:
            prev = back[run - 1][state]
            if prev != last:
                break
            state = prev
            run -= 1
        lead = 1.7976931348623157e308 if n > 1 else 0.0
        for i in range(n):
            if i != last:
                lead = min(lead, score[last] - score[i])
        language = langs[last]
        frm = 0 if (run == 0 and self.before is None) else pieces[run]["start"]
        named = any(p["top"] == language for p in pieces[run:])
        over = 0.0
        if preferring is not None and preferring != language and preferring in langs:
            over = score[last] - score[langs.index(preferring)]
        margin = self.decision_margin if (chosen or not self.margin_after_track_only) else 0.0
        decisive = preferring is None or preferring == language or preferring not in langs or over >= margin
        confirmed = lead >= self.confirm_margin and (self.confirm_provisional or provisional is None)
        return dict(language=language, frm=frm, lead=lead, confirmed=confirmed, named=named, over=over, decisive=decisive)

    def sentence_cut(self, cut):
        """DictationCoordinator.sentenceCut: the track places a turn to a piece; a sentence end the text shows within
        `snap` seconds before the run's start (not before the pieces on the path, nor back across text another language
        wrote: after the start of the text part the cut falls in, where a part begun at a sentence end starts) is where
        the turn is taken (the clips' ends are the sentence ends here, so the replay knows them better than tinyasr's
        punctuation does, and every turn in the data is at one: the gain is the best case; a turn mid-sentence loses
        the old language's words after the last sentence end, up to a piece of them). Measured, not taken: snapping
        forward too, to a sentence end inside the run's first piece, gave 1.1% held out (1.2% only to one followed by
        a pause), but a later decision would cut back again unless the forward turn is found the same way every
        time."""
        floor = self.live[0]["start"] if self.before is not None and self.live else 0
        part = max((s for s, _ in self.timeline if s <= cut), default=0)
        ends = [e["p"] for e in sentence_ends(self.sc)
                if max(floor, cut - self.snap * RATE) <= e["p"] <= cut and (part == 0 or e["p"] > part)]
        return max(ends) if ends else cut

    # -- DictationCoordinator.follow

    def follow(self, d, latest, kind):
        lang = d["language"]
        at_stop = kind == "last"
        if d["decisive"] and route_for(lang):
            cut = effective_cut(self.timeline, lang, d["frm"])
            if cut is not None and cut == d["frm"] and self.snap > 0:
                cut = self.sentence_cut(cut)
            if cut is not None:
                differs = lang != self.route
                head = self.head_before(cut, finished=at_stop)
                if differs or head < self.head_from:
                    self.set_route(lang, head, "stop" if at_stop else ("track" if differs else "recut"))
                    if at_stop:
                        # One pass from the run's start: the language it was sure of is confirmed once it writes.
                        if self.confirmed != lang:
                            self.confirmed = None
                            self.from_other = False
                        if d["confirmed"] and d["named"]:
                            self.confirm(lang, False)
                        return
                    self.route_from_track = True
                    if self.confirmed != lang and not self.legacy:
                        self.confirmed = None
                        self.from_other = False
        if self.legacy:
            if d["confirmed"] and (self.confirmed != lang or (d["named"] and self.real_confirmed != lang)):
                self.confirmed = lang
                if d["named"]:
                    self.real_confirmed = lang
                    self.res.confirmed.append((lang, self.n))
        elif d["confirmed"]:
            self.confirm(lang, not d["named"])
        elif latest["stands"] == lang and self.route == lang:
            self.confirm(lang, True)

    def confirm(self, lang, from_other):
        """DictationCoordinator.confirm."""
        if not from_other:
            self.real_confirmed = lang
        if self.confirmed != lang:
            self.confirmed = lang
            self.from_other = from_other
        elif self.from_other and not from_other:
            self.from_other = False
        else:
            return
        if not from_other:
            self.res.confirmed.append((lang, self.n))

    def finish(self):
        if self.legacy:
            rng = self.open_ranges()
            if rng and sum(b - a for a, b in rng) >= 0.3 * RATE:
                self.hear(rng, "pause")
            return
        if self.trim.speech_seconds() <= 0:
            return
        if self.real_confirmed is None:
            nxt, found = self.stop_verdict(self.confirmed, self.from_other, self.route_from_track)
            if nxt is not None and nxt != self.route:
                self.set_route(nxt, self.head_from, "stop")
            if found is not None:
                self.confirm(found, False)
            return
        rng = self.open_ranges()
        if rng and sum(b - a for a, b in rng) >= self.min_piece * RATE:
            self.hear(rng, "last")


def effective_cut(timeline, lang, start):
    """The first sample at or after `start` where the text's language (`timeline`) isn't `lang`; None when it is
    `lang` all the way."""
    for i, (s, l) in enumerate(timeline):
        end = timeline[i + 1][0] if i + 1 < len(timeline) else None
        if end is not None and end <= start:
            continue
        if l != lang:
            return max(s, start)
    return None


def assigned(timeline, x):
    lang = None
    for s, l in timeline:
        if s <= x:
            lang = l
    return lang
