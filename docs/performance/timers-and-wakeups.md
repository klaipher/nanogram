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
  without an open connection sleeps until its nearest deadline, an hour at most, or a command (one with a connection
  still looks at least every 60 s, since kevent's timeout stops while the device sleeps and the engine's clock does
  not), so every time-based step of a session without a link must be in its `next_deadline` (the engine's explorer
  checks it); usage reports, and a ping or acks due within the last quarter of their wait, ride on turns the thread
  is awake for anyway; the probe samples the kernel send queue on a timer only while 16 KB or more may drain a little
  at a time, or for a ping's few bytes once when its TCP ACK is due (its pong late if that is sooner) and again only
  once the pong is late (a drain is dated when a sample sees it, so a slow link still gets a probe timeout after it;
  an ACK delayed on the path comes with the late pong, and sampling until it came cost a wake-up every 0.25 s). The
  netsim benchmarks cannot show this: on loopback the queue drains at once. Measure a
  change with `bench/nanogram-perf.sh --parts idle` and `mtproto-bench run --suite nanogram-idle-links` (per-thread
  poll() returns from the `bench-stats` counters), never against old numbers.
- **Pings follow what is awaited** (engine L01, the fork's ping cadence): round-trip pings only while an answer is
  awaited; idle, the online main session pings every 15 s and every other session every 60 s, and TelegramCore never
  tells transfer sessions they are online (`Download.swift`). With the wake-up changes above, the idle online engine
  went from 35.6 to 5.6 process wake-ups a minute (30 to 4 pings), 66.6 to 5.8 on a 3g link (2026-12-03, CHANGELOG).
- **Network availability is event-driven: never poll it again** (RUST-WK-07, owner decision 2026-12-03).
  `MTNetworkAvailability` (one per MtProtoKit transport, plus the Rust runtime's, its reachability source) registers
  with `MTNetworkPathHub`: one `nw_path_monitor` for the process on iOS and macOS while any instance exists, no timer
  (upstream: SCNetworkReachability plus a 5 s poll, 12 wake-ups a minute on iOS). The path maps to
  `MTNetworkPathState` (available = satisfied or satisfiable; link kind; a VPN = type other over the link) and a
  delegate hears every change of it: with the network up a link or VPN change arrives as "available" again, which is
  how MTTcpTransport and the Rust runtime learn to drop and redial (a Wi-Fi to cellular switch must keep doing that);
  the first usable path is not news. A link change within 1 s of the previous publication waits for the end of that
  second (`MTNetworkPathSettler`). Since iOS/macOS 26 the monitor also fires on link-quality changes (a Mac's Wi-Fi:
  every 5-15 s); they change no state and publish nothing, and TelegramCore's `Reachability` and the Rust runtime's
  `RustNetworkWatcher` monitors get the same updates. Tests: `MTNetworkPathStateTests`, `MTNetworkAvailabilityTests`.
  Device check of a change here: airplane mode on/off, Wi-Fi to cellular and back, VPN on/off, background then
  foreground; the log's `[MTNetworkAvailability path: ...]` lines show what was published.

## Chat screen wake-ups (owner decisions 2026-12-02)

Each keeps what is drawn and when; each has a test.
- **Animated stickers share one timer.** `DefaultAnimatedStickerNodeImpl.play()` registers with
  `AnimatedStickerFrameDriver` (one GCD timer on the stickers' decode queue); never start a timer per node again. The
  driver follows `AnimatedStickerFrameSchedule`: a sticker's frames on its rate's grid since uptime zero (stickers of a
  rate, and 30/60 fps together, share a wake; 24/25 fps keep exact times), a late wake fires once and keeps the phase.
  A tick sends all due frames to the main thread in one block; a renderer's queue work goes through
  `AnimationRenderHopBatch.dispatch` so the tick's frames make one hop each way. Paused, stopped and off-screen stickers
  are not registered; the driver parks its timer when none is, and in the background. The driver holds a playback
  weakly: whoever started it keeps it (the node's holder), and a released one stops; never give the driver a strong
  reference to it again (a node that goes before its queued `play()` block runs would leave it ticking for good).
  `//submodules/AnimatedStickerNode:AnimatedStickerNodeTests` (`AnimatedStickerFrameScheduleTests`, `AnimatedStickerFrameDriverTests`).
- **A visible timer sleeps until the next visible change.** Compute when the text or shape next changes and arm one
  precise timer for it, instead of polling: the quiz countdown (`PollBubbleTimerSchedule`: a display link only in its
  last minute, paused off screen), the inline video badge (`PlayerPositionTextSchedule`: only while the badge shows the
  position, on screen). A linear progress is one Core Animation animation (`SlowmodeRingProgress`), made again on
  return to the foreground (media time stops while the device sleeps; deadlines are wall-clock).
- **A display link with nothing to move pauses.** The bot-draft reveal pauses while `TextRevealController.isWaitingForText`
  and calls `resume(at:)` before the next update, which replays the skipped ticks so the reveal is unchanged.
- **Read metrics wake only for the 5-minute cap** (`MessageReadMetricsTracker`, shared core): one one-shot timer for the
  earliest cap (`capDeadline`), updated once per entry point; ending all reads never arms one (a deinit cannot form the
  weak reference). `MessageReadMetricsHeartbeatTests`, `ReadMetricsContractTests`.
- **A covered screen whose rows change is redrawn at most once per 10 s** (`NavigationPopPreparation.contentRefreshInterval`);
  a pop in between, by swipe or back button, draws the changed rows as it shows the screen (the back button only when
  rows changed: `popNeedsSynchronousDisplay`). `NavigationPopPreparationTests`, `NavigationContainerPopDisplayTests`.
