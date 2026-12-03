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
