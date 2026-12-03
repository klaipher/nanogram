# Timers and wake-ups

## Timers and wake-ups (SwiftSignalKit, Network.framework keepalive)

- **`SwiftSignalKit.Timer` has leeway by default.** Timeouts of 1 s or longer get
  `min(10% of the timeout, 1 s)` (`TimerLeeway.automatic`), so the kernel can fire them together
  with other wake-ups (Mac benchmark, 40 staggered 1-5 s repeating timers: 15.1 -> 4.3 wake-ups/s).
  `delay()`/`timeout()` inherit it. Pass `leeway: .precise` for any timer the user can see:
  count-downs, recording and playback timers, animation loops, gestures (long press), typing
  indicators, and timers that show or hide UI. A new visible timer without it can tick up to 1 s late.
  Legacy (`SwiftSignalKit/Source`, iOS) and v2 (`SwiftSignalKit2/Source`, macOS SwiftPM) must keep
  the same API; the shared `SwiftSignalKitTesting/Behavior` tests compile against both.
- **`suspendAwareDelay` is one wall-clock deadline** (`DispatchWallTime`, `granularity` as leeway)
  in both libraries. Do not reintroduce a repeating check: ~45 per-account pollers sit in hour-long
  delays and the old 4 s loop caused most background wake-ups (`Stress/IdleWakeupTests`, 2362 -> 10
  wake-ups/s with 200 pending delays).
- **Network.framework TCP keepalive is 30 s idle / 10 s interval / 3 probes**
  (`configureNetworkFrameworkTcpOptions`, was 5/5/2). Dead connections are also caught by the
  viability handler and MTProto pings (the better-path handler is still commented out). Before
  tuning it further, or if reconnects look slower, run the device check from the 2026-11 deep audit:
  Power Profiler on cellular, 5 min idle with the old and new values, and time a reconnect after a
  Wi-Fi to cellular switch for each.

## Rust MTProto engine reactor threads

- **A reactor thread wakes only for work that is due** (engine `docs/protocol-coverage.md` §18, W01-W04): a thread
  without an open connection sleeps until its nearest deadline or a command (one with a connection still looks at
  least every 60 s, since kevent's timeout stops while the device sleeps and the engine's clock does not); usage reports,
  and a ping or acks due within the last quarter of their wait, ride on turns the thread is awake for anyway; the
  probe samples the kernel send queue on a timer only while 16 KB or more may drain a little at a time, or once a pong
  is late (a drain is dated when a sample sees it, so a slow link still gets a probe timeout after it). Measure a
  change with `bench/nanogram-perf.sh --parts idle` and `mtproto-bench run --suite nanogram-idle-links` (per-thread
  poll() returns from the `bench-stats` counters), never against old numbers.
- **Pings follow what is awaited** (engine L01, the fork's ping cadence): round-trip pings only while an answer is
  awaited; idle, the online main session pings every 15 s and every other session every 60 s, and TelegramCore never
  tells transfer sessions they are online (`Download.swift`). With the wake-up changes above, the idle online engine
  went from 35.6 to 5.6 process wake-ups a minute (30 to 4 pings), 66.6 to 5.8 on a 3g link (2026-12-03, CHANGELOG).
- **Open item: MtProtoKit's reachability poll on iOS.** `MTNetworkAvailability` (also the Rust runtime's reachability
  source) runs one shared 5 s `dispatch_source` timer on iOS for as long as any instance exists: 12 wake-ups a minute,
  more than the whole idle engine (3.2 a minute offline after W01-W04). macOS uses `nw_path_monitor` with no poll. The
  iOS state string also changes on a Wi-Fi/cellular switch with the network still up, which makes the Rust runtime
  reset its connections, so a replacement must keep that (derive the interface kind from the `nw_path`) and needs a
  device check of a Wi-Fi to cellular switch before it ships.
