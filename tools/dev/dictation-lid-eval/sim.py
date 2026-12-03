"""The dictation's language decisions replayed without tinyasr: the coordinator's verdict schedule and rules as of
origin/main eea2f1745 (`CurrentRule`, a port of DictationCoordinator's language logic), and the new rule (`TrackRule`).
Text is modelled as a timeline of (capture sample, language): which recognizer's words cover each part of the capture
at the end. A switch with kept words keeps the timeline before its cut and writes the new language from there."""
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


class Base:
    def __init__(self, sc, lid):
        self.sc = sc
        self.lid = lid
        self.capture = sc.audio
        self.n = 0                      # samples appended so far
        self.trim = lidlib.Trim()
        self.res = Result()
        self.route = sc.candidates[0]
        self.timeline = [(0, self.route)]
        self.head_from = 0              # where the current route hears from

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

    def __init__(self, sc, lid):
        super().__init__(sc, lid)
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
        if kind == "final":
            return self.handle_final(v, scores, window, late_start)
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
        self.undo = dict(left=self.confirmed, head=head, window_end=window_end) if self.confirmed is not None else None
        self.kept_head = head
        cut = head[1] if head else 0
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
            self.run_verdict("final")

    def handle_final(self, v, scores, window, late_start):
        late_nothing = late_start is not None and self.confirmed is None
        sure_bar = max(0.60, SWITCH_BAR) if late_nothing else 0.60
        nxt = None
        if v and not v["other"] and v["language"] not in CATCHALL and v["p"] >= sure_bar and window >= 1.0:
            nxt = route_for(v["language"])
        elif late_nothing:
            nxt = None
        else:
            cands = sorted(((p, l) for l, p in scores.items() if p >= 0.10 and l not in CATCHALL and l in ROUTABLE), reverse=True)
            if cands:
                nxt = cands[0][1]
        if nxt is not None and nxt != self.route:
            cut = self.kept_head[1] if self.kept_head else 0
            if self.kept_head:
                self.timeline = list(self.kept_head[0])
            self.set_route(nxt, cut, "stop")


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
    """The new rule: tinylid hears each piece of speech once (a piece closes at a pause, at `max_piece` seconds of
    speech, and at the first `points`); each piece gives every language a log-probability (tempered by `alpha`, the
    mass of `other` and of unlisted classes spread evenly: it names none of them); a Viterbi pass over the pieces of the
    latest `horizon` seconds of speech, with `penalty` nats for each change of language and the starting language
    favoured by `start_bonus` nats, gives the most likely languages; the route follows the latest piece's language and
    its text is rewritten from where that language's run of pieces starts (never before the horizon)."""

    # The defaults are the rule as shipped (LanguageTrack.Configuration and DictationCoordinator.Configuration); the
    # other knobs are the alternatives the tuning tried (engine CLAUDE.md, "The language track: the offline replay").
    def __init__(self, sc, lid, penalty=2.5, alpha=1.0, start_bonus=2.0, max_piece=3.0, min_piece=1.0, pause_close=1.0,
                 points=(1.0, 2.0), horizon=30.0, floor=0.02, weight_ref=None, candidate_bonus=0.0, grow=True,
                 confirm_margin=4.0, close_eps=0.0, close_c=0.2, confirm_provisional=True, decision_margin=0.5, margin_after_track_only=True):
        super().__init__(sc, lid)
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
        self.pieces = []            # dicts: ranges, start, end, seconds, speech_end, e (dict lang -> emission)
        self.open_from = 0          # capture sample where the open piece starts
        self.next_point = 0
        if sc.restrict is not None:
            self.states = [l for l in sc.restrict if l in ROUTABLE]
        else:
            self.states = sorted(ROUTABLE)
        for c in sc.candidates:
            if c not in self.states and c in ROUTABLE:
                self.states.append(c)
        self.close = {l: [m for m in self.states if m != l and frozenset((l, m)) in CLOSE] for l in self.states}
        self.provisional = None
        self.real_confirmed = None
        self.committed = None       # (index of first live piece, language before it)
        self.confirmed = None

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
        close = False
        provisional = False
        if self.next_point < len(self.points) and speech >= self.points[self.next_point]:
            while self.next_point < len(self.points) and speech >= self.points[self.next_point]:
                self.next_point += 1
            if self.grow:
                provisional = True
            else:
                close = True
        sil = self.trim.silence_after()
        if open_speech >= self.min_piece and sil is not None and sil >= self.pause_close:
            close = True
        if open_speech >= self.max_piece:
            close = True
        if close:
            self.close_piece(rng)
        elif provisional and open_speech >= self.min_piece:
            sc, secs = self.scores(rng)
            if sc is not None:
                self._provisional_now = True
                top = max(sc, key=sc.get)
                stands = self.sc.fallback if (top == "other" and self.real_confirmed is None and self.sc.fallback in self.states and bar(secs) is not None and sc["other"] >= bar(secs)) else None
                self.pieces.append(dict(ranges=rng, start=rng[0][0], end=rng[-1][1], seconds=secs, e=self.emission(sc, secs), top=top, scores=sc, stands=stands))
                self.decide()
                self._provisional_now = False
                self.pieces.pop()
                self.committed = None

    def close_piece(self, rng, final=False):
        # The open piece ends at the end of the audio heard (the trim's last kept frame may run to it).
        end = rng[-1][1]
        sc, secs = self.scores(rng)
        self.res.max_decision_lid_seconds = max(self.res.max_decision_lid_seconds, secs)
        self.open_from = end
        if sc is None:
            return
        top = max(sc, key=sc.get) if sc else None
        stands = self.sc.fallback if (top == "other" and self.real_confirmed is None and self.sc.fallback in self.states and bar(secs) is not None and sc["other"] >= bar(secs)) else None
        self.pieces.append(dict(ranges=rng, start=rng[0][0], end=end, seconds=secs, e=self.emission(sc, secs), top=top, scores=sc, stands=stands))
        self.decide()

    def emission(self, sc, secs):
        k = len(self.states)
        raw = {l: sc.get(l, 0.0) for l in self.states}
        fb = self.sc.fallback
        if fb in raw and sc and max(sc, key=sc.get) == "other" and self.real_confirmed is None and bar(secs) is not None and sc["other"] >= bar(secs):
            # `other` on top stands for the fallback (the owner's rule of 2026-11-18), never summed.
            raw[fb] = max(raw[fb], sc["other"])
        rest = max(0.0, 1.0 - sum(raw.values()))
        mass = {}
        for l in self.states:
            c = self.close[l]
            eps = self.close_eps
            if self.close_c > 0:
                eps = min(0.5, self.close_c / max(secs, 1e-3))
            if c and eps > 0:
                mass[l] = (1 - eps) * raw[l] + eps * sum(raw[m] for m in c) / len(c)
            else:
                mass[l] = raw[l]
        w = self.alpha
        if self.weight_ref:
            w *= min(secs, self.weight_ref) / self.weight_ref
        return {l: w * math.log(max(mass[l] + rest / k, self.floor)) for l in self.states}

    def prior(self, l):
        p = 0.0
        if l == self.sc.candidates[0]:
            p += self.start_bonus
        if l in self.sc.candidates:
            p += self.candidate_bonus
        return p

    def viterbi(self, first, before):
        """Best labels for pieces[first:], entering from `before` (None: the dictation's start, scored by `prior`)."""
        states = self.states
        if before is None:
            score = {l: self.prior(l) for l in states}
        else:
            score = {l: (0.0 if l == before else -self.penalty) for l in states}
        back = []
        for i in range(first, len(self.pieces)):
            e = self.pieces[i]["e"]
            if i > first or before is not None:
                if i > first:
                    best_prev = max(score, key=score.get)
                    new = {}
                    bp = {}
                    for l in states:
                        stay = score[l]
                        sw = score[best_prev] - self.penalty
                        if stay > sw or best_prev == l:
                            new[l] = stay
                            bp[l] = l
                        else:
                            new[l] = sw
                            bp[l] = best_prev
                    score = new
                    back.append(bp)
            score = {l: score[l] + e[l] for l in states}
        last = max(score, key=score.get)
        labels = [last]
        for bp in reversed(back):
            labels.append(bp[labels[-1]])
        labels.reverse()
        ordered = sorted(score.values(), reverse=True)
        margin = ordered[0] - ordered[1] if len(ordered) > 1 else 99.0
        self._final_scores = score
        return labels, margin

    def decide(self):
        self._export_decide()

    def _export_decide(self):
        # The live pieces: the latest `horizon` seconds of speech; older ones are committed to their labels.
        n = len(self.pieces)
        total = 0.0
        first = n
        while first > 0 and total + self.pieces[first - 1]["seconds"] <= self.horizon + 1e-9:
            total += self.pieces[first - 1]["seconds"]
            first -= 1
        if first == n:
            first = n - 1
        if self.committed is None or first > self.committed[0]:
            # Pieces leaving the horizon keep the language of the text written for them.
            before = None
            if first > 0:
                before = assigned(self.timeline, max(self.pieces[first - 1]["start"], self.pieces[first - 1]["end"] - 1))
            self.committed = (first, before)
        first, before = self.committed
        labels, margin = self.viterbi(first, before)
        latest = labels[-1]
        j = len(labels) - 1
        while j > 0 and labels[j - 1] == latest:
            j -= 1
        seg_start = self.pieces[first + j]["start"]
        if first + j == 0:
            seg_start = 0
        # Rewrite only where the text isn't that language already: the first point from the run's start on.
        if getattr(self, "export", None) is not None:
            self.export.append(dict(provisional=bool(getattr(self, "_provisional_now", False)), timeline=list(self.timeline),
                                    piece=dict(start=self.pieces[-1]["start"], end=self.pieces[-1]["end"], seconds=self.pieces[-1]["seconds"], scores=self.pieces[-1]["scores"], stands=self.pieces[-1].get("stands")),
                                    states=list(self.states), latest=latest, frm=seg_start, margin=margin))
        cut = effective_cut(self.timeline, latest, seg_start)
        over_route = self._final_scores[latest] - self._final_scores.get(self.route, -1e9)
        margin_needed = self.decision_margin if (getattr(self, "route_from_track", False) or not getattr(self, "margin_after_track_only", False)) else 0.0
        if latest != self.route and over_route < margin_needed:
            pass
        elif latest != self.route:
            self.set_route(latest, cut, "track")
            self.route_from_track = True
        elif cut is not None and cut < self.head_from:
            self.set_route(latest, cut, "recut")
        if margin >= self.confirm_margin and (self.confirm_provisional or not getattr(self, "_provisional_now", False)):
            real = any(self.pieces[i].get("top") == latest for i in range(first + j, len(self.pieces)))
            if self.confirmed != latest or (real and self.real_confirmed != latest):
                self.confirmed = latest
                if real:
                    self.real_confirmed = latest
                    self.res.confirmed.append((latest, self.n))

    def finish(self):
        rng = self.open_ranges()
        if rng and sum(b - a for a, b in rng) >= 0.3 * RATE:
            self.close_piece(rng, final=True)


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
