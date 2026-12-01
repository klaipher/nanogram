# tgcalls: SCTP signaling, writable gate, timers, sending before the association, the fast path

Source: Telegram-iOS release-13.5's `submodules/TgVoipWebrtc/CLAUDE.md`, moved here in the 13.5 sync with Nanogram's differences marked **Nanogram**. Upstream's `Sources/`, `PublicHeaders/` and `tests/` of `submodules/TgVoipWebrtc` are the tgcalls fork's `ios/` directory here (`submodules/TgVoipWebrtc/tgcalls/ios/`).

## SCTP Signaling

### Writable Gate (role-based handshake ordering)

tgcalls uses a custom SCTP association (via dc-sctp) over the signaling channel for reliable message delivery. `SignalingSctpConnection` wraps `DcSctpTransport` with a `SignalingPacketTransport` shim.

The SCTP handshake is ordered using DcSctpTransport's writable gate (`MaybeConnectSocket()`), mirroring how WebRTC PeerConnection uses DTLS writable state to control SCTP connection timing:

- **Caller** (`isOutgoing=true`): `SignalingPacketTransport` starts writable → `Connect()` fires immediately → sends INIT
- **Callee** (`isOutgoing=false`): starts not-writable → `Connect()` deferred → on first `receiveExternal()`, `setWritable(true)` fires `SignalWritableState` → `MaybeConnectSocket()` → `Connect()`

The callee's `Connect()` and processing of the caller's INIT happen synchronously within the same `BlockingCall` on the network thread (RFC 4960 §5.2.1 simultaneous-open).

Key files:
- `SignalingSctpConnection.cpp` — `SignalingPacketTransport` writable state, `setWritable()`, constructor takes `isInitiator`
- `InstanceV2Impl.cpp` / `InstanceV2ReferenceImpl.cpp` / `InstanceV2CompatImpl.cpp` — pass `_encryptionKey.isOutgoing` as `isInitiator`
- `third-party/webrtc/webrtc/media/sctp/dcsctp_transport.cc:662-667` — `MaybeConnectSocket()` gate (unmodified)

### Timer Tuning (CustomDcSctpSocket)

WebRTC's stock `DcSctpSocket` has a bug: `max_timer_backoff_duration` is wired to the T3-rtx (data retransmission) timer but **not** to the t1_init and t1_cookie (handshake) timers. The handshake timers use unlimited exponential backoff (1000, 2000, 4000, 8000ms...), causing the SCTP handshake to stall for 20+ seconds under packet loss with simultaneous-open (both sides call `Connect()`).

Fix: `CustomDcSctpSocket` (in `tgcalls/v2/`) is a copy of `DcSctpSocket` with the 6-line fix that passes `max_timer_backoff_duration` to the t1_init and t1_cookie timer constructors, and one more change, in `OnCookieTimerExpiry` (see "The first message travels with the COOKIE ECHO" below). A `CustomDcSctpSocketFactory` in `SignalingSctpConnection.cpp` creates it instead of the stock socket, with configurable timer overrides. WebRTC source is **untouched**.

Default signaling SCTP timer values (set in `SignalingSctpConnection::Options`):

| Setting | WebRTC Default | Signaling Override |
|---|---|---|
| `t1_init_timeout` | 1000ms | 400ms |
| `t1_cookie_timeout` | 1000ms | 400ms |
| `max_timer_backoff_duration` | 3000ms | 750ms |
| `max_init_retransmits` | 8 | unlimited (from `DcSctpTransport::Start`) |

Retry pattern: 400ms, 750ms, 750ms, 750ms... (~18 attempts in 15s). At 30% loss, 100% success rate over 5000 runs.

These values are configurable via JSON custom parameters (`config.customParameters`), read through
`SignalingSctpConnection::Options::fromCustomParameters` by every call version whose signaling
runs over SCTP:

| version | engine | SCTP signaling |
|---|---|---|
| 7.0.0, 8.0.0, 9.0.0 | `InstanceV2Impl` | no (`network_kcp_experiment` moves them onto it) |
| 10.0.0 | `InstanceV2ReferenceImpl` | no |
| **11.0.0** | `InstanceV2ReferenceImpl` | yes |
| **12.0.0, 13.0.0** | `InstanceV2Impl` | yes, unless `network_signaling_nosctp` |
| 14.0.0 | `InstanceV2CompatImpl` | no: 8.0.0's framing (`network_kcp_experiment` moves it onto SCTP); `dev/android`'s CompatImpl still runs 13.0.0's framing without SCTP |
| **18.0.0, 19.0.0** | `CallCoreHost` | yes |

Mind the names: `InstanceV2ReferenceImpl`'s "V2" signaling is the SCTP one, `InstanceV2Impl`'s
"V2" (8.0.0/9.0.0) is not, and its SCTP mode is "V3". Until 2026-10-27 only `InstanceV2Impl` read
the keys; `InstanceV2CompatImpl` gained them that day, and 11.0.0 and 18/19 later the same day
(tgcalls `8d5e7e0`). Before that those engines ran the defaults whatever the server sent.
- `network_sctp_t1_init_ms` — T1-init timeout (default 400ms)
- `network_sctp_t1_cookie_ms` — T1-cookie timeout (default 400ms)
- `network_sctp_max_backoff_ms` — max timer backoff cap (default 750ms)
- `network_sctp_send_before_connected` — hand messages to SCTP before the association is up (off
  unless the server sends `true`, for an A/B arm; see "The first message travels with the COOKIE
  ECHO")
- `network_sctp_fast_path` — send the first messages beside SCTP too (off unless the server sends
  `true`, for an A/B arm; see "The fast path")

An absent key, a non-number or a timer value outside 1–60000 ms (RFC 4960's RTO.Max) keeps the default;
a fraction is truncated. Before the range check a negative value silently ran dcsctp's own
1000/1000/3000 ms, and a seconds-for-milliseconds slip held the first INIT retransmission for
minutes. `//submodules/TgVoipWebrtc:signaling_sctp_options_test` pins this. The constructor takes
`Options` with no default, so a new engine cannot silently skip the overrides.

Every connection logs the values it runs with, e.g. `SignalingSctpConnection: initiator, t1_init
400 ms, t1_cookie 400 ms, max backoff 750 ms, send before connected 0, fast path 0`, so a call log shows whether
an override arrived.
Check an engine with `tgcalls_cli --mode p2p --version V --delay 5000-5000 --custom-params
'{"network_sctp_t1_init_ms":1500,"network_sctp_max_backoff_ms":3000}'` (same for
`--custom-params2`), V being one of the SCTP versions above. The callee's `adding data of 44 bytes`
lines, the caller's INIT retries, must arrive 1.5 s and then 3.0 s apart. With the defaults they
arrive 0.4 s, then every 0.75 s.

### The first message travels with the COOKIE ECHO

The handshake is four one-way signaling legs (INIT, INIT-ACK, COOKIE ECHO, COOKIE ACK). With
`network_sctp_send_before_connected: true` from the server (off by default, for an A/B test;
`Options::sendBeforeConnected`), `SignalingSctpConnection::send` hands messages to
`DcSctpTransport` before the association is up, and dcsctp queues them and sends the first packet's worth with
the COOKIE ECHO (RFC 9260 §5.1). The caller's first messages (11.0.0's offer; 13.0.0's
NegotiateChannels offer, 340 bytes, and InitialSetup, 248) therefore reach the callee after three
legs instead of five, and 11.0.0 connects after four legs instead of six. Only the sender changes:
every receiver must accept DATA after a COOKIE ECHO, and dcsctp's receive path (`HandleCookieEcho`,
then `HandleData` in the same packet) is the one iOS 13.2 and Android 13.2.1 ship.

**Unchanged peers.**
- 11.0.0 has signaled over SCTP since it appeared (tgcalls `9a0b378`, 2022-05).
- Every receiver traced uses dcsctp:
  - iOS: WebRTC's factory defaults to it, tgcalls only ever sets `WebRTC-DataChannel-Dcsctp/Enabled/`, and the build
    has had no usrsctp since 2022-11.
  - Android: its factory creates only dcsctp, and 13.2+ uses it directly.
  - Desktop: tg_owt's factory creates only dcsctp.
- The 2022 fork's dcsctp already dispatched the DATA after a COOKIE ECHO.
- Not run end to end against a real older build: the CLI is one binary.

- **The queued data lives in the TCB until acknowledged.** A COOKIE ECHO that makes the socket drop
  its TCB (RFC 9260 §5.2.4 cases A and B: a restarted peer, or a peer whose INIT and INIT-ACK carry
  different tags) would discard it with nothing left to resend it. tgcalls peers do not produce B:
  the callee's `Connect()` runs synchronously when its transport turns writable, before it handles
  the caller's INIT, so it answers every INIT with its connect tag and the simultaneous open lands in
  case D (TCB kept).

- **One packet before the COOKIE ACK.** dcsctp sends nothing else until the COOKIE ACK (MTU 1191,
  COOKIE ECHO chunk 52 bytes). 11.0.0's first offers are 708–723 bytes (366 production callers),
  so the offer and up to two candidates fit. Whatever does not fit waits for the COOKIE ACK, as all
  of it used to.
- **A lost first packet is resent whole.** `CustomDcSctpSocket::OnCookieTimerExpiry` marks
  outstanding data for retransmission (`HandleT3RtxTimerExpiry`) before resending the COOKIE ECHO.
  Stock dcsctp leaves that data to T3-rtx, which `TransmissionControlBlock` skips while T1-cookie
  runs: the offer then went out only after the COOKIE ACK and a backed-off T3, ~1.25 s after its
  first send. A connection that sent nothing before the association has nothing outstanding there
  and behaves as before.

Check a build with `tgcalls_cli --mode p2p --version 11.0.0 --delay 400-400 --custom-params
'{"network_sctp_send_before_connected":true}' --log-file …` (only the caller's value matters): the
caller logs `sent data of N bytes before the association is up`, and the callee's
`processSignalingData` for the offer comes 1.2 s after start, not 2.0 s.

### The fast path: the first messages beside SCTP

Even with the offer in the COOKIE ECHO, 11.0.0 needs four legs (INIT, INIT-ACK, COOKIE ECHO + offer,
answer); 8.0.0 needs two. With `network_sctp_fast_path: true` (off by default, for an A/B test;
`Options::fastPath`), `SignalingSctpConnection` also sends every message at once in an envelope
straight on the signaling channel until its own association is up, so the offer and the answer
cross in one leg each and 11.0.0 connects as fast as 8.0.0. SCTP still carries every message and
stays the reliable, ordered copy; both options can be on together. The code is
`signaling_fast_path` in `SignalingSctpConnection.{h,cpp}`.

- **Who sends envelopes.** The caller, whenever the option is on. The callee only once it has
  received one: then it also sends envelopes for what it sent before (13.0.0's callee sends its ICE
  candidates at start; without them 13.0.0 took four legs). A peer without the fast path, or with
  it off, never gets one from a
  callee, and the presence of the caller's envelope is the whole negotiation: no server or version
  change.
- **What an older peer does with one.** The envelope looks like an SCTP packet that dcsctp rejects
  whatever its checksum options: ports 0/0, magic `TGFP` where the verification tag goes, a fixed
  non-zero checksum and a chunk header of length 0. The receiver treats it as the peer's first packet
  (the callee's handshake starts) and logs one `DcSctpTransport…OnError(error=PARSE_FAILED,
  message=Failed to parse received SCTP packet)` per envelope, a handful at call start (5 for an
  11.0.0 audio call); the call then runs over SCTP as before. PARSE_FAILED on *every* packet is
  something else: two peers speaking different framings (see "InstanceV2CompatImpl").
- **Delivery: once each, in the sender's order.** The envelope carries the message's position in the
  sender's `send()` order, and SCTP delivers every message in that order, so the receiver's j-th SCTP
  message is position j. `signaling_fast_path::Receiver` delivers each position once from whichever
  copy comes first, holds an envelope that arrives ahead of a gap until the gap fills (from an
  envelope or from SCTP), and drops the other copy after comparing it byte for byte. A copy that
  differs means the positions no longer line up: SCTP's is delivered, the mismatch is logged
  (`does not match the fast-path message at its position`) and SCTP passes straight through for
  the rest of the call. Envelopes go to positions below 64 only.
- **The invariant it rests on: every `send()` enters the SCTP stream, in order.**
  `OnReadyToSend` keeps a failed message and every one after it queued, in order; a message missing
  from the stream would shift every later position.
- **Android:** the caller's first envelope is the callee's first incoming message, the one Android
  13.2.1 drops when it arrives before the call's native instance exists (`VoIPService.onSignalingData`);
  then the call falls back to SCTP. iOS queues it (`CallSessionManager`) and delivers it after the
  native context, and the engine's `start()`, exist.

### What the options measure

CLI, p2p, time to Established, all calls connected unless noted; "both" is both options on:

| fixed one-way delay | off (today) | send before connected | fast path | both |
|---|---|---|---|---|
| 11.0.0, 150 ms | 0.93 s | 0.62 s | 0.32 s | 0.32 s |
| 11.0.0, 400 ms | 2.43 s | 1.63 s | 0.82 s | 0.82 s |
| 13.0.0, 150 / 400 ms | 0.93 / 2.45 s | | 0.32 / 0.82 s | |
| 18.0.0, 150 / 400 ms | 1.00 / 2.51 s | | 0.37 / 0.90 s | |
| 8.0.0, for reference (no SCTP) | 0.31 / 0.83 s | | | |

- Mixed pairings at 150 ms: a fast-path caller against a callee without it 0.93 s (as today), 0.62 s
  if the caller also sends before connected; a callee with it against a caller without it 0.93 s.
- 30% signaling loss, 150 ms, 60 calls each, 11.0.0: off p50 1.84 s / p90 3.10 s; send before
  connected 1.16 / 2.29 s; fast path 0.33 / 1.84 s; both 0.62 / 1.43 s (8.0.0: 0.32 / 5.17 s, 53/60
  connected within 10 s). At 30% loss the offer's and answer's envelopes both arrive in ~49% of calls,
  so the median sits at the edge of the two-leg bucket (31/60 and 28/60 calls there); above it "both"
  is faster, its SCTP copies arriving two legs earlier.
- Reordering (random 0–600 ms delay): 30 calls each with cameras at start, off and both, all with
  video both ways and no mismatch; 13.0.0 with cameras at start and mid-call, 20 each, the same.
  `android-late-cam`'s shape, 30 each: the callee received video in 23 calls off, 30 with both on
  (the offers no longer reach the callee together behind the handshake).
- The CLI's signaling bridge looks the target side up when a packet arrives and holds packets for a
  side main() has not wired yet; a packet emitted while the callee was being created used to vanish
  and cost an INIT retransmission (0.4 s).

`network_signaling_nosctp` drops the SCTP layer altogether (`ExternalSignalingConnection`, same
gzip + `encryptRawPacket` framing). It changes the wire, so every engine that speaks 13.0.0's
signaling must honour it: `InstanceV2CompatImpl` does wherever it runs that framing (13.0.0, or any
version under `network_kcp_experiment`); a side that ignored it sent SCTP INITs its peer could not
parse.

Key files:
- `tgcalls/v2/CustomDcSctpSocket.h/.cpp` — patched `DcSctpSocket` copy (timer backoff, `OnCookieTimerExpiry`)
- `tgcalls/v2/SignalingSctpConnection.h/.cpp` — `CustomDcSctpSocketFactory`, option plumbing, `Options::fromCustomParameters`, sending before the association, `signaling_fast_path`
- `tgcalls/v2/SignalingFastPathTest.cpp` (`//submodules/TgVoipWebrtc:signaling_fast_path_test`) — the envelope (dcsctp must reject it under every checksum option) and the receiver's ordering and duplicates
