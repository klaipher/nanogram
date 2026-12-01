# tgcalls: InstanceV2CompatImpl

Source: Telegram-iOS release-13.5's `submodules/TgVoipWebrtc/CLAUDE.md`, moved here in the 13.5 sync with Nanogram's differences marked **Nanogram**. Upstream's `Sources/`, `PublicHeaders/` and `tests/` of `submodules/TgVoipWebrtc` are the tgcalls fork's `ios/` directory here (`submodules/TgVoipWebrtc/tgcalls/ios/`). **Nanogram**: the engine is upstream's file plus our call-log redaction, bounded bitrate history, int64 log timestamps, audio-levels callback, `configureDebugLogging` and the neural-concealment trial (`audio-device-and-field-trials.md`); the fork's `NANOGRAM-CHANGES.md` has the list.

## InstanceV2CompatImpl (version 14.0.0)

A 13.0.0-protocol endpoint whose media engine is a WebRTC PeerConnection. It speaks `InstanceV2Impl`'s
signaling (`InitialSetupMessage`, `NegotiateChannelsMessage`, `CandidatesMessage`, `MediaStateMessage`)
and interoperates with itself and with `InstanceV2Impl`. Under **its own version, 14.0.0, it speaks
8.0.0's wire**: the server serves 14.0.0 to one end of a call and 8.0.0 (`InstanceV2Impl`) to the
other, an A/B of this engine against unchanged 8.0.0 clients. Constructed as 7.0.0, 8.0.0, 9.0.0,
12.0.0 or 13.0.0 (the CLI's `compat:` versions) it talks to an unchanged client of that version.
Design record: telegram-ios `docs/superpowers/specs/2026-10-11-tgcalls-compatimpl-v2-protocol-design.md`.

### The framing is chosen by `descriptor.version`

Only the signaling framing differs between `InstanceV2Impl`'s versions (`_signalingProtocolVersion`
is its one version-dependent branch); messages, channel protocol and glare rules are the same since
2022-03, before 8.0.0 existed, and the message parser is unchanged since 8.0.0 shipped (2022-05)
apart from the rotation-field fix and the empty-ssrc-group check. CompatImpl mirrors the map, and
gives its own version the framing of the peer it is served against
(`tgcalls/v2/CompatSignalingFraming.h`, pinned by `//submodules/TgVoipWebrtc:compat_signaling_framing_test`):

| version | framing | transport |
|---|---|---|
| 7.0.0 | `encryptRawPacket`, no gzip | `ExternalSignalingConnection` |
| 8.0.0, 9.0.0, **14.0.0** | EncryptedConnection's reliable messages (`prepareForSendingRawMessage(msg, true)` / `handleIncomingRawPacket`, seq + acks + resends after 3–5 s), no gzip | `ExternalSignalingConnection` |
| anything else (12.0.0, 13.0.0) | gzip + `encryptRawPacket` | SCTP, or bare under `network_signaling_nosctp` |

`network_kcp_experiment` moves any version to the last row, as in `InstanceV2Impl`; both ends get
the same custom parameters, so it is how a 14.0.0 end talks to a 13.0.0 one. An unknown version is
V3 here and V2 in `InstanceV2Impl`. 9.0.0 was SCTP-framed from 2022-05 to 2023-04, so a 9.0.0
client built in that window speaks V3 and will not interoperate (with `InstanceV2Impl` either).

**Each end frames by its own version, and nothing in-band names the peer's.** Each end builds
`library_versions[0]` of the `phoneCall` the server sends *it* (`CallSessionManager.swift`), and
the server may send the two ends different versions, as its v8 + v14 A/B does. So a version's
framing must be the framing of the peer it is served against. `Meta::Create` builds whatever the
client registered for the version, and `Meta::RegisterOne` keeps the *first* registration: the app
registers `InstanceV2Impl` first and CompatImpl's `GetVersions` lists only 14.0.0, so 8.0.0 always
gets `InstanceV2Impl`. The CLI runs CompatImpl under another version with `--version compat:8.0.0`.

**A 14.0.0 build without `CompatSignalingFraming.h` speaks 13.0.0's framing** (gzip over SCTP).
Against an 8.0.0 end no message crosses either way: its side logs `DcSctpTransport…OnError(error=PARSE_FAILED`
for every peer packet, the 8.0.0 side `ERROR! Bad incoming data hash.`, and the call ends
not_inited whatever the network (every call of the 2026-11-06 production sample,
`getlogstgcalls/analysis/FINDINGS-v14-v8.md`). It fails the same way against a 14.0.0 build that
has the map. Serve 14.0.0 only to builds that have it: tgcalls `d96e244` or a cherry-pick of it.

**The target is "compat + 8.0.0 no worse than 8.0.0 + 8.0.0"**, against clients that cannot change.
`tools/cli/run-parity-tests.sh` measures exactly that (CompatImpl as caller and as callee against
8 ↔ 8, per scenario: failures with a Fisher p, first audio and first video per side); `-c 14.0.0`
runs the served pairing, 14.0.0 against 8.0.0. Two CompatImpl defects stood between the framing
alone and parity; both are fixed, and both are V2-only, so they apply to 14.0.0 and not to 12.0.0
or 13.0.0:

- **A message sent with nothing queued had no resend timer.** `EncryptedConnection` arms its 5 s
  resend timer only from a packet sent while an earlier message still waits for its ack
  (`prepareForSendingMessageInternal` calls `appendAdditionalMessages` before queueing the new
  message, and that returns early on an empty queue). `InstanceV2Impl` never meets it for answers:
  it answers synchronously, ahead of the ack packet for the offer, and that packet arms the timer.
  CompatImpl answers from the PeerConnection's callbacks, after the ack, so a lost answer was resent
  only when something else went out — never, in a quiet call: the callee then never sent the video
  it had just offered (4/48 vs 0/48 as callee) and every later exchange was skewed. CompatImpl now
  sends one service packet (`prepareForSendingService(0)`, ~21 bytes) after each V2 message, which
  arms the timer. 8.0.0's *own* offers keep the quirk (resent only inside its next ack); that is
  part of the baseline.
- **An offer sent right behind an answer crossed the callee's.** A 13.0.0-protocol callee keeps its
  changes while its offer awaits our answer and offers them the moment the answer lands; an offer
  sent straight after the answer crossed it, and the callee drops its offer for good (see "Known
  limitation"). With V2's 3–5 s resends changes pile up behind a lost answer, so this was common.
  As caller, under V2, CompatImpl holds its own offers for 1 s after sending an answer
  (`kPostAnswerOfferHoldMs`; the callee's offer arrived 0.2–0.3 s after the answer in the CLI, so it
  is sized for that plus margin — real signaling RTT may be larger). CompatImpl also cannot apply a
  NegotiateChannels before the peer's InitialSetup, which 8.0.0 sends after its offer and resends
  3–5 s after a loss; that wait is what most often put our answer and our camera offer back to back.

Measured 2026-10-27, against today's `InstanceV2Impl` under 8.0.0 (not a 2022 binary), on a shared
host under heavy load:

- `run-parity-tests.sh`, all eight scenarios (528 calls, `-j 16`): no failure in any scenario
  without signaling loss (delay, cameras at start and mid-call, mute), in either role; at 30% loss
  audio-only and with cameras at start, at most one failure per pairing (0–1 vs 0–1). As **caller**
  CompatImpl connects and gets first audio and video 0.06–0.16 s later at p50 in the no-loss
  scenarios: applying the callee's answer and offer and answering it are three PeerConnection
  operations where `InstanceV2Impl` answers synchronously (measured under heavy host load, which
  inflates them). As callee it is level or faster on every timing.
- The stress case (30% loss, cameras at 3 s / 5 s), 64 calls per arm at `-j 6`: the callee's video
  is lost in 33/64 with CompatImpl as caller vs 32/64 for 8 ↔ 8 (p = 0.50), 44/64 (p = 0.02) without
  the post-answer hold; the caller's video in 1/64 vs 2/64; callee first video within 6.5 s 26/64 vs
  25/64. CompatImpl as callee: 1/64 and 0/64 against 32/64 and 2/64, since it re-offers after
  yielding.
- Earlier batches (32–64 calls in parallel, before the CLI read its counts before teardown) are not
  comparable: an overloaded host stalled teardowns for minutes while media kept flowing, which
  counted late media as received.
- 7.0.0 has no ordering at all: at 100–300 ms random delay a callee's offer overtakes its own answer
  and the caller ignores it as glare. 7 ↔ 7 loses the callee's video in 4/6 runs, CompatImpl in either
  role 2/4 (before the two fixes above, which do not apply to V1). 9.0.0 connected with video both
  ways in 4/4 per role.

```
PeerConnection <-> SignalingTranslator <-> EncryptedConnection <-> SignalingSctpConnection
```

### The protocol it implements (ContentNegotiation.cpp, InstanceV2Impl.cpp)

- Media is a set of **one-way channels**. An offer lists the sender's **own outgoing channels, the
  complete set** (the receiver replaces what it had). An answer **echoes the offer's exchangeId** and
  lists the offerer's channels it accepted (offerer's ssrc). **Each side offers its own channels**:
  the callee answers the caller's first offer and then offers its own.
- A NegotiateChannels is an answer iff a local offer is pending and its exchangeId matches;
  everything else is an offer. Never decide by role. On glare the caller ignores the remote offer
  and the callee drops its own and answers.
- The data channel is **never negotiated**: SCTP on port 5000 over the same DTLS (or mtproto)
  transport, max message 262144, stream 0, caller opens with DCEP. 13.0.0 sends MediaState **only**
  on it and parses every data-channel text message as signaling.
- DTLS: caller client, callee server, for the whole call. 13.0.0 applies `setup` from every
  InitialSetup it receives, so a mid-call `actpass` from a callee would flip a 13.0.0 caller's role.
- 13.0.0 sends its InitialSetup **asynchronously, after** the answer and offer that need it.

### How CompatImpl maps it onto JSEP

The local PeerConnection negotiates against a remote description `SignalingTranslator` synthesises;
two 14.0.0 PeerConnections never see each other's SDP, only the wire.

- Outgoing audio and video are `kSendOnly` transceivers; remote channels get the `kRecvOnly`
  transceivers PeerConnection creates when it applies a remote offer. One video transceiver per call:
  camera off is `kInactive` with no track (the channel drops out of the next offer), camera on reuses it.
- Remote channel m-lines get mids of our choosing (`r<ssrc>`); the remote description's m-line order
  follows our local one, new remote channels appended. The caller's data channel section is accepted
  in every remote description (a callee's first remote offer adds one, mid `d`).
- **Invariants nothing enforces at compile time:**
  - **The MID / RID / repaired-RID header extensions are stripped everywhere.** Mids are local to each
    side and `RtpDemuxer` drops RTP carrying a MID it does not know (`rtp_demuxer.cc:297`).
  - **A section the peer only receives carries no ssrc.** `convertSignalingContentToContentInfo` adds
    `content.ssrc` unconditionally; two ssrc-0 streams in one BUNDLE group fail demuxing
    (`Failed to set up audio demuxing for mid='1'`).
  - **Rejected m-lines stay out of the BUNDLE group.**
  - **The remote `setup` is pinned by role** (remote `passive` for our caller, `active` for our
    callee) and our InitialSetup's `setup` is `actpass`/`passive` by role, never from our SDP.
  - **InitialSetup is applied on receipt**, not in order with NegotiateChannels: it is the peer's
    current ICE agent, and 13.0.0's arrives after its answer (a queued setup deadlocked 14→13).
  - **Remote NegotiateChannels are classified on receipt** (the pending exchangeId is cleared there,
    so the offer that trails an answer is not mistaken for glare) **and applied one at a time**,
    only while no SetLocal/RemoteDescription is in flight and no answer is owed.
  - Candidates are parsed with an empty mid and m-line 0: our mids are not the peer's.
  - A remote offer that fails SetRemoteDescription is not rolled back and needs no repair: the
    translator has already recorded its channels, but every remote offer resets `isOffered` and
    rebuilds the m-line list from the local description, and `makeAnswer` (which reads the
    remembered exchangeId) runs only after a successful SetRemoteDescription(offer) and
    SetLocalDescription(answer).
- Offers: either side, from `requestRenegotiation` (renegotiation-needed, capture change, ICE
  restart, an unassociated transceiver after a rollback), only from a quiet `kStable`. The callee
  waits for the caller's first offer; the caller waits (up to 10 s) for the callee's first offer, or
  under loss a crossing camera offer makes a 13.0.0 callee drop its audio offer for good.
- A failed remote answer rolls our offer back (a caller in have-local-offer would ignore every remote
  offer), a failed local answer rolls the remote offer back; automatic re-offers stop after 3
  consecutive failures.

### Known limitation (13.0.0's, not ours)

When both sides turn a camera on within one signaling round trip and the peer is a 13.0.0 callee,
the caller-wins rule makes that callee drop its offer, and 13.0.0 never re-offers (its
`_needNegotiation` was cleared when the offer was made): its camera stays unnegotiated until its next
camera change. 13 ↔ 13 does the same (5/8 at 30% signaling loss with both cameras toggled 2 s apart;
14 → 13 measured identically). 14 ↔ 14 is not affected: a CompatImpl callee re-offers after yielding.
Under 8.0.0's framing a CompatImpl caller holds its offers for 1 s after each answer, which removes
the crossings it would otherwise add (see "Legacy call versions"); the ones 8 ↔ 8 has remain.

### Testing

`tgcalls_cli` p2p prints `Remote media state` and, with `--video`/`--video-late`, `Video frames`
per side; "exit 0" alone never proved two-way media here. A healthy run: two audio send SSRCs (three
after a callee glare rollback), two signalled audio receive streams, no `Description failed`, one
`OPEN_ACK`, media state and frames both ways.

```bash
# the served pairing, both roles, join-time and mid-call cameras (callee at 3 s, caller at 5 s)
tgcalls_cli --mode p2p --version 14.0.0 --version2 8.0.0 --duration 10 --video-late --log-file …
tgcalls_cli --mode p2p --version 8.0.0 --version2 14.0.0 --duration 10 --video --log-file …
# against 13.0.0 (13.0.0's framing: compat:13.0.0, or 14.0.0 with network_kcp_experiment on both ends)
tgcalls_cli --mode p2p --version compat:13.0.0 --version2 13.0.0 --duration 10 --video-late --log-file …
# lossy signaling
tgcalls_cli --mode p2p --version 14.0.0 --duration 25 --drop-rate 0.3 --delay 50-200 --video-late
```

Measured 2026-10-11, when 14.0.0 ran 13.0.0's framing (the 14.0.0 ↔ 13.0.0 pairings are
`compat:13.0.0` today; 8 runs each): field-like delay (`--delay 100-300`) 8/8 in all six
pairing/video combinations; 30% loss with `--video`, audio-only, and 14 ↔ 14 `--video-late` 8/8;
`network_use_mtproto` on both ends works in all three pairings (data channel included, zero DTLS
handshakes). **Not exercised: the caller's ICE restart**, and with it every path that only a
credential change reaches: a second InitialSetup on the wire (each run above sends exactly one per
side), 13.0.0's `setRemoteParams` with a new ufrag mid-call, and PeerConnection detecting the
restart in a synthesised description. The CLI cannot fail ICE in p2p.

**A 14.0.0 build from before 2026-10-11 does not interoperate with one after it**, and the mixed
pairing is worse than old ↔ old. An old callee answers with its own counter (`exchangeId` 0), which
a new caller classifies as an offer and ignores as glare while its own offer is pending; the new
caller never leaves have-local-offer and **no media flows either way**. An old caller never applies a
new callee's offer (it needs an InitialSetup with every NegotiateChannels). Both are 14.0.0 on the
wire, so before serving 14.0.0 either bump the version string or wait until no pre-2026-10-11 build
can be selected for it.

Also ported 2026-10-11 from `InstanceV2ReferenceImpl`'s June–September fixes: ICE `failed` is not
terminal (caller-only `RestartIce`, 5 s throttle), Failed comes from a 20 s watchdog armed at start,
Reconnecting is debounced 2 s, a baseline network record is emitted at start, `onTransceiverRemoved`
finds the transceiver by receiver, and it reads `network_reflector_resolve_remote_candidate_ip` and
`network_use_mtproto`. Deliberately not ported: 11.0.0's `AddTrack` transceivers (`network_reference_use_addtrack`,
default on there since 2026-10-12; tgcalls `CLAUDE.md` "Do not implement" for CompatImpl) and `network_reference_allow_hostname_ice_servers` (`SocketAddress::IsComplete()`
is already true for a hostname with a port, so the gate it lifts never dropped a hostname).

Ported 2026-10-27, from the other engines:

- **13.0.0's signaling options**: `network_sctp_t1_init_ms` / `_t1_cookie_ms` / `_max_backoff_ms`
  and `network_signaling_nosctp` (see "SCTP Signaling" above), read wherever CompatImpl runs 13.0.0's
  framing (`compat:13.0.0`, or 14.0.0 under `network_kcp_experiment`; 14.0.0 alone has no SCTP).
  With `--drop-rate 1.0` and the timers set to 1500/3000 the caller's INITs go out at 0, 1.5, 4.5,
  7.5 s, as 13.0.0's do (the defaults: 0, 0.4, 1.17, 1.91 s).
- **Mute stops the audio send stream** (`applyOutgoingAudioMuteState`, the sender's
  `encodings[0].active`), as 13.0.0's `OutgoingAudioChannel::setIsMuted` does and as
  `GroupInstanceReferenceImpl` was fixed to on 2026-09-15. A disabled track alone kept encoding and
  sending a zeroed Opus stream for the whole time the user was muted. No renegotiation; the ADM
  microphone mute is not applied (13.0.0's 1:1 path does not either). Check: `--mute-participants 0
  --unmute-after 4 --log-file …` must show the muted side's `AudioSendStream::Start` and `First audio
  RTP packet sent to pacer` only after the `tgcalls_cli: unmuting` marker. 11.0.0 still mutes by
  disabling the track.

  **`active` does not survive a rollback by itself, so `onNegotiationStepCompleted` re-applies it.**
  `RtpSenderBase::SetSsrc` applies the sender's init encodings once; a rollback
  (`sdp_offer_answer.cc`, `set_init_send_encodings`) restores the ones saved at the transceiver's
  first `SetLocalDescription`, and the re-sent offer applies them to a new SSRC, whatever the mute
  state is by then. A callee that unmuted between its first offer and a glare stayed **silent for the
  rest of the call** (a callee muted in that window would send again). Reproduce:
  13.0.0 → compat:13.0.0, `--delay 0-1200 --mute-participants 1 --unmute-after 3`, caller camera swept with
  `--video-late-caller-ms 1000…4000` (the 13.0.0 caller's camera offer crosses the callee's first
  audio offer in ~27 of 31 runs): without the re-apply the callee's last audio SSRC never logs
  `AudioSendStream::Start` in 1, 17 and 11 of 31 runs for an unmute at 2, 3 and 4 s; with it, 0.

  **The video encoding is re-applied the same way** (`reapplyOutgoingVideoEncodingIfReset`): a camera switched
  to a screen share while its first offer was pending went out with the camera's encoding (1228800 bps, no
  frame-rate cap) for the rest of the call once a glare rolled that offer back. Each step reads the sender's
  encoding back and logs `a negotiation step reset the outgoing video encoding … applying it again` when it
  differs. Reproduce: 13.0.0 → compat:13.0.0, `--delay 300-300 --video-late-caller-ms 4000 --video-late-callee-ms
  4000 --video-screen-callee-ms 4100` (the two camera offers cross): without the re-apply every later step
  reads 1228800 back, 5 of 5 runs (switch at 4050…4250 ms); with it, one reset right after the rollback and
  2000000 (the screen capture's cap) from then on. Camera-only and screen-only calls never log it.

Checked and not needed here: 11.0.0's DTLS-role backstop (2026-10-12) — `SignalingTranslator` pins
`setup` by role in both directions, so a rejected answer cannot leave this engine without a role or
make both sides clients; its `OnRenegotiationNeeded` → `requestRenegotiation` (2026-10-22) and the
initial camera folded into the first offer (2026-09-17) were already in the 2026-10-11 rewrite.
From the Android branch (`github/dev/android`, `45fc400`): its `InstanceV2Impl::setVideoCapture`
reorder concerns 13.0.0's separate screencast channel, which this engine does not have, and its
`audioLevelsUpdated(float, float)` is an Android-only API change. Neither PeerConnection engine
fires `audioLevelUpdated` (13.0.0 does, from a raw audio sink): an older gap, not a recent fix.

Key files:
- `tgcalls/v2/InstanceV2CompatImpl.h/.cpp` — engine, negotiation queue, glare rules
- `tgcalls/v2/SignalingTranslator.h/.cpp` — the 13.0.0 protocol ↔ JSEP mapping
- `tgcalls/v2/Signaling.h/.cpp` — shared conversion functions (`convertContentInfoToSignalingContent`, `convertSignalingContentToContentInfo`)
