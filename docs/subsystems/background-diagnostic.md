# Background diagnostic and the lock task

## Background diagnostic and the "lock" task

With Settings ▸ Debug "Log to File" on, the app logs a `Background diagnostic:` line 5 s and 60 s after entering
the background (`BackgroundDiagnostics` module, `AppDelegate.logBackgroundDiagnostics`): footprint by kind
(`task_vm_info`: internal, compressed, graphics, media, purgeable, malloc), background time remaining, the background
tasks the app holds, whether the audio session is active, display links, and cache sizes. `after` far above the
scheduled time means the process was suspended in between. Nothing leaves the device. The "lock" task begun on
entering the background is a `OneShotBackgroundTask`: ended once, by its 5 s deadline or the expiration handler.

**Memory in the short log, whatever "Log to File" says.** "Log to File" is off by default on TestFlight, so the file
log's memory lines (the 30 s `Memory detail:`, `Memory purge`, the background diagnostic) are usually missing from
testers' reports. A compact `Memory <reason>:` line (`MemoryShortLogLine`: footprint before/after for a purge, peak,
malloc, compressed, graphics, headroom, the largest malloc zone and its block count; at most 256 bytes) goes to
`Logger.shortLog` (the `critlog-*` files) at launch, on entering the background and on a memory warning (each at
most once a minute), and every 10 minutes at most while the footprint is above 1 GB (`MemoryShortLogBudget`, pinned
by `MemoryShortLogTests`). That is at most a few hundred lines a day, against tens of thousands of network and
Postbox lines. A purge's "after" is measured right after `malloc_zone_pressure_relief`; the Postbox caches are
cleared later on their own queue, so their release shows in the next line, not in that one.

**Database writes stop before the app lets iOS suspend it (0xdead10cc).** The account databases are in the shared
app-group container, and a suspended app holding their SQLite lock is killed (MetricKit `fileLock`). So every
background task the app ends in the background (the "lock" task's 5 s deadline, `SharedWakeupManager`'s
"background-wakeup", "explicit-extension" and "transaction-window" tasks), every push/background-fetch completion
handler it calls, and every `BGContinuedProcessingTask` it completes goes through
`SharedWakeupManager.releaseBackgroundTime`, after the state that held it was dropped and `checkTasks` ran. Unless
writes stay enabled (something else keeps the app awake), it pauses transactions and ends the task once the running
one committed, or after `BackgroundTaskRelease.drainTimeout` at the latest: until 2 s before
`backgroundTimeRemaining` runs out, at least 1 s, at most 25 s (3 s for a push/fetch completion or a BG task, whose
deadline is its own, and when the value is DBL_MAX). A fixed 3 s cap ended the "explicit-extension" task under a
background transaction that ran longer (chat-list replay reading peer data from disk after `clearCaches()`), and iOS
killed the suspended app (`fileLock`, 24 Nov 2026).

**The task's expiration ends a drain at once.** A task held past its expiration is a task-timeout kill, and once a
release has taken a task its own handler no longer knows it (the "explicit-extension" timer fired, "background-wakeup"
is no longer `currentTask`, `transactionWindowTask` is nil). So `release` returns a `BackgroundTaskRelease.Drain`, and
`SharedWakeupManager` begins its tasks through `beginManagedBackgroundTask` and releases them through
`releaseBackgroundTask`: an expiration that comes while the drain waits calls `Drain.endNow()` and logs `background
task <name> expired while draining`. The 2 s margin is the backstop. The "lock" task is a `OneShotBackgroundTask`,
whose expiration already ends it. "audio-end-drain" waits up to 25 s even when `backgroundTimeRemaining` still reads
DBL_MAX (the audio assertion being let go), because its expiration bounds it.

`allowBackgroundTimeExtension`'s 2 s window holds its own "transaction-window" task, because it re-enables transactions (and runs the queued ones)
on a push whose completion handler may be called at once. Calling `endBackgroundTask` or a completion directly
there brings the crash back. The order is pinned by `BackgroundTaskReleaseTests` (host test,
`//submodules/BackgroundDiagnostics:BackgroundDiagnosticsTests`). The notification service and share extensions
hold a `performExpiringActivity` instead (`ExtensionRequestCompletion`, `ShareProcessActivity`).

**Writes stay enabled only while a task was granted.** `beginBackgroundTask` can return `.invalid`, and an invalid id
keeps nothing awake. Then the "explicit-extension" 20 s timer is not started; the window does not enable writes
(`updateAccounts` counts the window's deadline timer only while "transaction-window" is held); and "background-wakeup"
is not held. When the new "background-wakeup" is refused, the one it replaces goes through the release after
`updateAccounts` (not ended at once, not dropped), and `isInBackgroundExtension` becomes false
(`BackgroundTaskRotation`, `BackgroundTaskRotationTests`). When the audio session ends in the background (audio kept
writes enabled), a short "audio-end-drain" task is held through `releaseBackgroundTime`, so the running transaction
commits before iOS can suspend the app.

**Short-log lines** (written with "Log to File" off, so a background kill explains itself): `Wakeup: app
background/foreground`; `enableBeginTransactions: true (<holders>)` / `false` on each change; `background task <name>
not granted (invalid)`; `explicit-extension not granted`; `background task <name> expired while draining: ended now,
running: ...`; and `drain timeout after <s> s (remaining at release <s> s):
writes not paused, running: <file:line> for <ms> ms`, logged just before the task ends (the end flushes the logs).
The running transaction comes from `Postbox.runningTransaction()`, an atomic read that does not wait for the busy
Postbox queue.

## Send Report: the energy part (`energy/energy.txt`, `energy/first-frame.txt`)

`energy/energy.txt` holds the main app process's numbers since it launched (`EnergyMonitor`, one source with the watch:
`Telegram/WatchApp/Shared/EnergyNumbers.swift`; the phone's part is `DebugSettingsUI/Sources/DebugEnergy.swift`).

- **Window and clocks.** The launch window is measured on two clocks: wall time (`CLOCK_MONOTONIC_RAW`, counts device
  sleep) and awake time (`CLOCK_UPTIME_RAW`, the clock of `ProcessInfo.systemUptime`). Every per-minute rate (CPU share,
  mJ per minute, wake-ups per minute) is per **wall** minute. The line `Wall clock 48.5 min (device sleep included),
  device awake 38.2 min, asleep 10.3 min` gives both. A report without that line comes from a build that measured the
  window on systemUptime alone: its "This launch" length leaves device sleep out and its rates are per awake minute
  (the owner's 2026-12-03 report showed 38.2 min for a 48.5 min launch, every rate 1.27 times too high). Time off the
  charger is wall time too.
- **Split.** `Foreground 7.3 min (15%), background-awake 4.5 min (9%), suspended/asleep 36.7 min (76%)`, wall time per
  activity, from `SharedWakeupManager.updateAccounts` (`debugEnergyNoteAppActivity`): foreground is its `inForeground`
  (the short log's `app foreground/background`); background-awake is the background while database writes are enabled
  (`enableBeginTransactions: true (<holders>)`: a background task, audio, location, a push's window, the cleanup task),
  which is when the app holds background time; suspended/asleep is the rest (writes paused: iOS may suspend the app,
  and the device may sleep). Before the wakeup manager's first update the activity is taken from
  `UIApplication.applicationState` at start. A wakeup that runs code without enabling writes counts as suspended. To
  compare launches, normalise by foreground or foreground + background-awake minutes, not by the wall window.
- **Memory.** `Memory footprint now X MB, lifetime peak Y MB`: `ri_phys_footprint` and `ri_lifetime_max_phys_footprint`
  (the same kernel ledger as `task_vm_info.ledger_phys_footprint_peak`, the critical log's `Memory …: peak`).
- **Disk writes by writer.** Below the kernel's `Disk writes` (`ri_logical_writes`, what MetricKit's
  `logicalDiskWrites` counts): `Disk writes by writer, this launch, largest first: writers A of the kernel's B,
  unattributed C`, then one line per `DiskWriteAccounting` category (`name size (n writes)`, at most 20, the rest as
  `others`) with `unattributed` (B minus A, what no writer reported) at its rank, then `Postbox WAL by call site, this
  launch: …`. The in-memory counters are the process's since it started (the hourly and transition reports take deltas
  for the per-day ledger and never reset them), so no snapshot at launch is needed. `sqlite.wal.*` can include frames
  an extension appended since our last commit (they land on our next one), so the unattributed part is approximate;
  when the writers report more than the kernel counted, the header says so.

`energy/first-frame.txt` is `metrickit/disk-writes.json`'s `launch.firstFrame` and `resume.firstFrame` histograms
(`LaunchHistogram`) as text, one line per day, kind and app build, newest first: `2026-12-03 resume.firstFrame, build
202612031543: 33 times, mean 134.0 ms, 24% within 100 ms, 3 over 250 ms (le100ms 8, le250ms 22, le500ms 3)`. The app's
reporter is installed with its `CFBundleVersion` and files the counters of each day under `countersByBuild.<build>` in
the ledger; a day's plain `counters` are from builds before the per-build keys (shown as `build not recorded`, such a
day can mix builds) or from a reporter without a build (the Mac). Tests: `EnergyNumbersTests`, `DiskWriteAccountingTests`.

Reading `metrickit/disk-writes.json` in a script (`DiskWriteLedger`, saved with sorted keys, at most 14 days):

    {"days": {"2026-12-03": {"bytes": {category: bytes}, "writes": {category: writes},
                             "siteBytes": {call site: bytes}, "siteWrites": {call site: commits},
                             "counters": {name: value},
                             "countersByBuild": {"<CFBundleVersion>": {name: value}}}}}

`bytes`, `writes` and the call sites are per day only. The counters are the launch and resume histograms:
`launch.firstFrame.*` and `resume.firstFrame.*`, each with `count`, `sumMs` and disjoint buckets `le100ms`, `le250ms`
(101 to 250 ms), … `gt5000ms`. Builds with cc45136d9 (after 13.5 202612031543) file them only under
`countersByBuild.<build>`, so a script that reads `days[d]["counters"]` alone finds no launch or resume counters on the
days such a build wrote. Read each build's counters from `countersByBuild`, which is left out when empty (older days, the
Mac), and take the day's `counters` (can be `{}`, and is missing in files from builds before 32b947721) as the part
with no build; a day's total is their sum.
