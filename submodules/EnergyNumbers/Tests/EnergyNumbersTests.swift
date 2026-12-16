import XCTest
import EnergyNumbers

final class EnergyNumbersTests: XCTestCase {
    private let unplugged = EnergyContext(batteryPercent: 80, power: .unplugged, lowPowerMode: false, thermal: "nominal")
    private let charging = EnergyContext(batteryPercent: 80, power: .charging, lowPowerMode: false, thermal: "nominal")

    func testTotalsAreWhatGrewSinceTheBase() {
        let base = EnergyCounters(cpuUserSeconds: 1, cpuSystemSeconds: 0.5, taskEnergyNanojoules: 1_000, instructions: 10, cycles: 20)
        let now = EnergyCounters(cpuUserSeconds: 4, cpuSystemSeconds: 1.5, taskEnergyNanojoules: 4_000_000_000, instructions: 110, cycles: 220)
        let totals = now.totals(since: base, wallSeconds: 60, onBatterySeconds: 60)
        XCTAssertEqual(totals.cpuUserSeconds, 3, accuracy: 0.0001)
        XCTAssertEqual(totals.cpuSeconds, 4, accuracy: 0.0001)
        XCTAssertEqual(totals.taskEnergyNanojoules, 3_999_999_000)
        XCTAssertEqual(totals.instructions, 100)
        XCTAssertNil(totals.billedEnergyNanojoules)
    }

    func testACounterThatWentDownIsLeftOut() {
        let base = EnergyCounters(taskEnergyNanojoules: 500, instructions: 9)
        let now = EnergyCounters(taskEnergyNanojoules: 100, instructions: 20)
        let totals = now.totals(since: base, wallSeconds: 10, onBatterySeconds: 10)
        XCTAssertNil(totals.taskEnergyNanojoules)
        XCTAssertEqual(totals.instructions, 11)
    }

    func testOnBatteryTimeIsNeverMoreThanWallTime() {
        let totals = EnergyCounters().totals(since: EnergyCounters(), wallSeconds: 10, onBatterySeconds: 50)
        XCTAssertEqual(totals.onBatterySeconds, 10)
    }

    func testAddingKeepsMissingCountersMissing() {
        var a = EnergyTotals()
        a.wallSeconds = 10
        a.taskEnergyNanojoules = 5
        var b = EnergyTotals()
        b.wallSeconds = 20
        let sum = a + b
        XCTAssertEqual(sum.wallSeconds, 30)
        XCTAssertEqual(sum.taskEnergyNanojoules, 5)
        XCTAssertNil(sum.cycles)
    }

    func testRunTrackerCountsTimeOffTheCharger() {
        let tracker = EnergyRunTracker(uptime: 100, context: self.unplugged)
        tracker.update(uptime: 160, context: self.charging)
        tracker.update(uptime: 220, context: self.charging)
        let elapsed = tracker.elapsed
        XCTAssertEqual(elapsed.wall, 120, accuracy: 0.0001)
        XCTAssertEqual(elapsed.onBattery, 60, accuracy: 0.0001)
    }

    func testUnknownBatteryStateCountsAsOnBattery() {
        let unknown = EnergyContext(batteryPercent: nil, power: .unknown, lowPowerMode: false, thermal: "nominal")
        let tracker = EnergyRunTracker(uptime: 0, context: unknown)
        tracker.update(uptime: 90, context: unknown)
        XCTAssertEqual(tracker.elapsed.onBattery, 90, accuracy: 0.0001)
    }

    func testChangedSwitchStartsFromZeroAndKeepsTheOtherStateForComparison() {
        var ledger = EnergyLedger()
        var base = ledger.beginRun(states: ["a": false])
        XCTAssertEqual(base["a"], EnergyTotals())
        var off = EnergyTotals()
        off.wallSeconds = 600
        ledger.record(experiment: "a", on: false, totals: off)

        base = ledger.beginRun(states: ["a": false])
        XCTAssertEqual(base["a"]?.wallSeconds, 600, "unchanged switch continues its window")

        base = ledger.beginRun(states: ["a": true])
        XCTAssertEqual(base["a"], EnergyTotals(), "changed switch starts again")
        XCTAssertEqual(ledger.totals["a"]?["off"]?.wallSeconds, 600, "the other state stays for comparison")
        XCTAssertEqual(ledger.lastStates["a"], "on")
    }

    func testLedgerSurvivesEncoding() throws {
        var ledger = EnergyLedger()
        _ = ledger.beginRun(states: ["a": true])
        var totals = EnergyTotals()
        totals.cpuUserSeconds = 2
        totals.cycles = 7
        ledger.record(experiment: "a", on: true, totals: totals)
        let decoded = try JSONDecoder().decode(EnergyLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(decoded, ledger)
    }

    func testShortWindowGetsNoRatesAndAHint() {
        var totals = EnergyTotals()
        totals.wallSeconds = 10
        totals.onBatterySeconds = 10
        totals.cpuUserSeconds = 1
        XCTAssertFalse(energyTotalsLines(totals).joined().contains("of one core"))
        XCTAssertNotNil(energyComparabilityNote(totals))
    }

    func testLongWindowOnBatteryHasRatesAndNoNote() {
        var totals = EnergyTotals()
        totals.wallSeconds = 600
        totals.onBatterySeconds = 600
        totals.cpuUserSeconds = 30
        totals.taskEnergyNanojoules = 6_000_000_000
        let lines = energyTotalsLines(totals)
        XCTAssertTrue(lines[0].contains("5.0% of one core"), lines[0])
        XCTAssertTrue(lines[1].contains("600.0 mJ per minute"), lines[1])
        XCTAssertNil(energyComparabilityNote(totals))
    }

    func testChargingWindowIsMarkedNotComparable() {
        var totals = EnergyTotals()
        totals.wallSeconds = 600
        totals.onBatterySeconds = 150
        XCTAssertEqual(energyComparabilityNote(totals), "Not comparable: the device was charging for 75% of this window.")
    }

    func testExperimentLinesShowBothStates() {
        var own = EnergyTotals()
        own.wallSeconds = 300
        own.onBatterySeconds = 300
        var other = own
        other.cpuUserSeconds = 3
        let lines = energyExperimentLines(experiment: "softwareDecodeThreads", on: true, own: own, other: other)
        XCTAssertTrue(lines[0].hasPrefix("softwareDecodeThreads = on: since the switch changed, 5.0 min, 100% of it off the charger"), lines[0])
        XCTAssertTrue(lines.contains { $0.hasPrefix("  with it off (last window)") })
    }

    func testTaskEnergyAbsentIsSaid() {
        var totals = EnergyTotals()
        totals.wallSeconds = 100
        XCTAssertTrue(energyTotalsLines(totals).contains("Task energy: not reported on this device"))
    }

    func testSamplerReadsCpuTime() {
        guard let counters = EnergySampler.read() else {
            XCTFail("no counters")
            return
        }
        XCTAssertGreaterThan(counters.cpuUserSeconds + counters.cpuSystemSeconds, 0)
    }

    private final class Clock: @unchecked Sendable {
        var wall: Double = 1000
        var awake: Double = 1000
        var counters = EnergyCounters()

        /// Moves both clocks: time with the device awake.
        var uptime: Double {
            get {
                return self.awake
            }
            set {
                self.wall += newValue - self.awake
                self.awake = newValue
            }
        }

        /// Moves the wall clock only: the device slept.
        func sleep(_ seconds: Double) {
            self.wall += seconds
        }

        var reading: EnergyClockReading {
            return EnergyClockReading(wall: self.wall, awake: self.awake)
        }
    }

    private func suite() -> UserDefaults {
        let name = "energy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        // The teardown block is main-actor isolated and UserDefaults is not Sendable, so it captures only
        // the suite name; removing a persistent domain works from any UserDefaults instance.
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    private func monitor(_ defaults: UserDefaults, _ states: [String: Bool], _ clock: Clock) -> EnergyMonitor {
        return EnergyMonitor(title: "Test numbers", ledgerKey: "ledger", defaultStates: ["a": false], defaults: defaults, readCounters: { clock.counters }, clock: { clock.reading }, states: { states })
    }

    func testMonitorLaunchTotalsFollowTheCountersAndTheClock() {
        let clock = Clock()
        let monitor = self.monitor(self.suite(), ["a": false], clock)
        monitor.start(context: self.unplugged)
        clock.uptime = 1120
        clock.counters = EnergyCounters(cpuUserSeconds: 12, taskEnergyNanojoules: 2_000_000_000)
        let run = monitor.refresh(context: self.unplugged)
        XCTAssertEqual(run.wallSeconds, 120, accuracy: 0.001)
        XCTAssertEqual(run.cpuUserSeconds, 12, accuracy: 0.001)
        XCTAssertEqual(run.taskEnergyNanojoules, 2_000_000_000)
    }

    func testLaunchWindowReportsEveryCounterTheDeviceHas() {
        let clock = Clock()
        let monitor = self.monitor(self.suite(), ["a": false], clock)
        monitor.start(context: self.unplugged)
        clock.uptime = 1120
        clock.counters = EnergyCounters(cpuUserSeconds: 1, taskEnergyNanojoules: 5, billedEnergyNanojoules: 6, instructions: 7, cycles: 8, diskWriteBytes: 9, wakeups: 10)
        let run = monitor.refresh(context: self.unplugged)
        XCTAssertEqual(run.billedEnergyNanojoules, 6)
        XCTAssertEqual(run.instructions, 7)
        XCTAssertEqual(run.cycles, 8)
        XCTAssertEqual(run.diskWriteBytes, 9)
        XCTAssertEqual(run.wakeups, 10)
    }

    func testMonitorKeepsTheOtherStateAcrossLaunches() {
        let defaults = self.suite()
        let first = Clock()
        let launch1 = self.monitor(defaults, ["a": false], first)
        launch1.start(context: self.unplugged)
        first.uptime = 1600
        first.counters = EnergyCounters(cpuUserSeconds: 30)
        launch1.refresh(context: self.unplugged)

        let second = Clock()
        let launch2 = self.monitor(defaults, ["a": true], second)
        launch2.start(context: self.unplugged)
        second.uptime = 1200
        second.counters = EnergyCounters(cpuUserSeconds: 4)
        let text = launch2.report(context: self.unplugged)
        XCTAssertTrue(text.hasPrefix("Test numbers"), text)
        XCTAssertTrue(text.contains("a = on: since the switch changed, 3.3 min"), text)
        XCTAssertTrue(text.contains("with it off (last window): 10.0 min"), text)
    }

    func testUnchangedDefaultSwitchesAreListedInOneLine() {
        let text = EnergyMonitor.reportText(title: "T", run: EnergyTotals(), context: self.unplugged, startContext: self.unplugged, states: ["a": false, "b": false], ledger: EnergyLedger(), defaultStates: ["a": false, "b": false])
        XCTAssertTrue(text.contains("a=off, b=off"), text)
    }

    func testReportWithoutSwitchesHasNoSwitchSection() {
        let text = EnergyMonitor.reportText(title: "T", run: EnergyTotals(), context: self.unplugged, startContext: self.unplugged, states: [:], ledger: EnergyLedger(), defaultStates: [:])
        XCTAssertTrue(text.contains("This launch:"), text)
        XCTAssertFalse(text.contains("Switches"), text)
        XCTAssertFalse(text.contains("Never changed"), text)
    }

    func testMonitorWithoutStartSaysSo() {
        let monitor = self.monitor(self.suite(), [:], Clock())
        XCTAssertTrue(monitor.report(context: self.unplugged).contains("No numbers"))
    }

    func testCompactTextHasRatesOnlyForLongWindows() {
        var totals = EnergyTotals()
        totals.wallSeconds = 600
        totals.onBatterySeconds = 600
        totals.cpuUserSeconds = 30
        totals.taskEnergyNanojoules = 6_000_000_000
        XCTAssertEqual(energyCompactText(totals), "10.0 min, CPU 5.0%, 600.0 mJ/min")
        totals.wallSeconds = 10
        XCTAssertEqual(energyCompactText(totals), "10 s, too short for rates")
    }

    func testMonitorSummaryNamesBothStates() {
        let defaults = self.suite()
        let first = Clock()
        let launch1 = self.monitor(defaults, ["a": false], first)
        launch1.start(context: self.unplugged)
        first.uptime = 1600
        first.counters = EnergyCounters(cpuUserSeconds: 30)
        launch1.refresh(context: self.unplugged)
        let second = Clock()
        let launch2 = self.monitor(defaults, ["a": true], second)
        launch2.start(context: self.unplugged)
        second.uptime = 1120
        second.counters = EnergyCounters(cpuUserSeconds: 6)
        let lines = launch2.summaryLines(context: self.unplugged)
        XCTAssertEqual(lines[0], "This launch: 2.0 min, CPU 5.0%")
        XCTAssertTrue(lines[1].hasPrefix("a=on: 2.0 min, CPU 5.0%; off before: 10.0 min, CPU 5.0%"), lines[1])
    }

    // MARK: Wall clock, awake time and the split (owner's report 2026-12-03: a 48.5 min launch read as 38.2 min)

    func testClockReadingCountsSleepOnTheWallClockOnly() {
        let now = EnergyClockReading.now()
        // The two clocks are read one after the other and are the same clock until the device sleeps, so the second
        // read can be a few hundred nanoseconds ahead of the first on a device that never slept.
        XCTAssertGreaterThanOrEqual(now.wall + 0.01, now.awake, "the wall clock also counts the time the device slept")
        XCTAssertEqual(now.awake, ProcessInfo.processInfo.systemUptime, accuracy: 1.0, "awake time is systemUptime's clock")
    }

    func testRunTrackerMeasuresWallTimeWithDeviceSleepAndAwakeTimeWithout() {
        let tracker = EnergyRunTracker(clock: EnergyClockReading(wall: 5000, awake: 4000), context: self.unplugged, activity: .foreground)
        tracker.update(clock: EnergyClockReading(wall: 5000 + 2910, awake: 4000 + 2292), context: self.unplugged)
        let totals = tracker.totals(counters: EnergyCounters())
        XCTAssertEqual(totals.wallSeconds, 2910, accuracy: 0.001)
        XCTAssertEqual(totals.awakeSeconds ?? -1, 2292, accuracy: 0.001)
        XCTAssertEqual(totals.asleepSeconds ?? -1, 618, accuracy: 0.001)
        XCTAssertEqual(totals.onBatterySeconds, 2910, accuracy: 0.001, "time off the charger is wall time too")
    }

    func testAwakeTimeNeverExceedsWallTime() {
        let tracker = EnergyRunTracker(clock: EnergyClockReading(wall: 100, awake: 100), context: self.unplugged)
        tracker.update(clock: EnergyClockReading(wall: 160, awake: 200), context: self.unplugged)
        let totals = tracker.totals(counters: EnergyCounters())
        XCTAssertEqual(totals.wallSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(totals.awakeSeconds ?? -1, 60, accuracy: 0.001)
        XCTAssertEqual(totals.asleepSeconds ?? -1, 0, accuracy: 0.001)
    }

    func testActivitySplitFollowsTheTransitions() {
        let tracker = EnergyRunTracker(clock: EnergyClockReading(wall: 0, awake: 0), context: self.unplugged, activity: .foreground)
        tracker.setActivity(.backgroundAwake, clock: EnergyClockReading(wall: 439, awake: 439))
        tracker.setActivity(.backgroundAwake, clock: EnergyClockReading(wall: 500, awake: 500))
        tracker.setActivity(.suspended, clock: EnergyClockReading(wall: 709, awake: 709))
        tracker.update(clock: EnergyClockReading(wall: 2910, awake: 2292), context: self.unplugged)
        XCTAssertEqual(tracker.activity, .suspended)
        let split = tracker.totals(counters: EnergyCounters()).activitySeconds
        XCTAssertEqual(split?.foreground ?? -1, 439, accuracy: 0.001)
        XCTAssertEqual(split?.backgroundAwake ?? -1, 270, accuracy: 0.001)
        XCTAssertEqual(split?.suspended ?? -1, 2201, accuracy: 0.001)
        XCTAssertEqual(split?.total ?? -1, 2910, accuracy: 0.001, "the split covers the whole window")
    }

    func testATrackerNobodyTellsTheActivityHasNoSplit() {
        let tracker = EnergyRunTracker(clock: EnergyClockReading(wall: 0, awake: 0), context: self.unplugged)
        tracker.update(clock: EnergyClockReading(wall: 120, awake: 100), context: self.unplugged)
        let totals = tracker.totals(counters: EnergyCounters())
        XCTAssertNil(totals.activitySeconds)
        XCTAssertEqual(totals.awakeSeconds ?? -1, 100, accuracy: 0.001)
        XCTAssertFalse(energyTotalsLines(totals).joined(separator: "\n").contains("Foreground"))
    }

    func testTimeBeforeTheFirstActivityIsSaidToBeUntracked() {
        let tracker = EnergyRunTracker(clock: EnergyClockReading(wall: 0, awake: 0), context: self.unplugged)
        tracker.setActivity(.foreground, clock: EnergyClockReading(wall: 60, awake: 60))
        tracker.update(clock: EnergyClockReading(wall: 120, awake: 120), context: self.unplugged)
        let totals = tracker.totals(counters: EnergyCounters())
        XCTAssertEqual(totals.activitySeconds?.total ?? -1, 60, accuracy: 0.001)
        let text = energyTotalsLines(totals).joined(separator: "\n")
        XCTAssertTrue(text.contains("Foreground 1.0 min (50%), background-awake 0 s (0%), suspended/asleep 0 s (0%), before tracking began 1.0 min (50%)"), text)
    }

    func testAppActivityFollowsTheWakeupState() {
        XCTAssertEqual(EnergyActivity.app(inForeground: true, holdsBackgroundTime: true), .foreground)
        XCTAssertEqual(EnergyActivity.app(inForeground: true, holdsBackgroundTime: false), .foreground)
        XCTAssertEqual(EnergyActivity.app(inForeground: false, holdsBackgroundTime: true), .backgroundAwake)
        XCTAssertEqual(EnergyActivity.app(inForeground: false, holdsBackgroundTime: false), .suspended)
    }

    func testMonitorTakesAnActivityNotedBeforeItStarted() {
        let clock = Clock()
        let monitor = self.monitor(self.suite(), [:], clock)
        monitor.noteActivity(.backgroundAwake)
        monitor.start(context: self.unplugged, activity: .foreground)
        clock.uptime += 60
        monitor.noteActivity(.suspended)
        clock.sleep(30)
        let run = monitor.refresh(context: self.unplugged)
        XCTAssertEqual(run.activitySeconds?.backgroundAwake ?? -1, 60, accuracy: 0.001, "the wakeup state noted before start wins over the guess at start")
        XCTAssertEqual(run.activitySeconds?.foreground ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(run.activitySeconds?.suspended ?? -1, 30, accuracy: 0.001)
        XCTAssertEqual(run.wallSeconds, 90, accuracy: 0.001)
        XCTAssertEqual(run.awakeSeconds ?? -1, 60, accuracy: 0.001)
    }

    /// The numbers of the owner's 2026-12-03 launch: 48.5 min of wall time, 38.2 of them awake, 7.3 in the
    /// foreground. Rates are per wall minute (the report said 4.3% CPU and 1969.7 mJ per minute, per awake minute).
    func testReportShowsWallAwakeAndTheSplitAndRatesPerWallMinute() {
        let clock = Clock()
        let monitor = self.monitor(self.suite(), [:], clock)
        monitor.start(context: self.unplugged, activity: .foreground)
        clock.uptime += 439
        monitor.noteActivity(.backgroundAwake)
        clock.uptime += 270
        monitor.noteActivity(.suspended)
        clock.sleep(618)
        clock.uptime += 1583
        clock.counters = EnergyCounters(cpuUserSeconds: 79.9, cpuSystemSeconds: 18.1, taskEnergyNanojoules: 75_300_000_000, diskWriteBytes: 237_502_464, wakeups: 59_294)
        let text = monitor.report(context: self.unplugged)
        XCTAssertTrue(text.contains("Rates are per minute of wall-clock time in the window, device sleep, background and suspended time included."), text)
        XCTAssertTrue(text.contains("This launch: 48.5 min, 100% of it off the charger"), text)
        XCTAssertTrue(text.contains("\n    Wall clock 48.5 min (device sleep included), device awake 38.2 min, asleep 10.3 min\n"), text)
        XCTAssertTrue(text.contains("\n    Foreground 7.3 min (15%), background-awake 4.5 min (9%), suspended/asleep 36.7 min (76%)\n"), text)
        XCTAssertTrue(text.contains("3.4% of one core on average"), text)
        XCTAssertTrue(text.contains("Task energy 75.3 J, 1552.6 mJ per minute"), text)
        XCTAssertTrue(text.contains("Disk writes 226.5 MB"), text)
        XCTAssertTrue(text.contains("Wake-ups 1222.6 per minute"), text)
    }

    func testReportShowsTheFootprintAndItsLifetimePeak() {
        let clock = Clock()
        let monitor = self.monitor(self.suite(), [:], clock)
        monitor.start(context: self.unplugged)
        clock.uptime += 120
        clock.counters = EnergyCounters(cpuUserSeconds: 1, footprintBytes: 481_506_099, peakFootprintBytes: 886_466_150)
        let text = monitor.report(context: self.unplugged)
        XCTAssertTrue(text.contains("\n    Memory footprint now 459.2 MB, lifetime peak 845.4 MB\n"), text)
    }

    func testReportWithoutMemoryNumbersLeavesTheLineOut() {
        let text = EnergyMonitor.reportText(title: "T", run: EnergyTotals(), context: self.unplugged, startContext: nil, states: [:], ledger: EnergyLedger(), defaultStates: [:])
        XCTAssertFalse(text.contains("Memory footprint"), text)
    }

    func testLaunchLinesGoInsideTheLaunchBlockWithTheLaunchTotals() {
        let clock = Clock()
        let monitor = self.monitor(self.suite(), [:], clock)
        monitor.start(context: self.unplugged)
        clock.uptime += 120
        clock.counters = EnergyCounters(cpuUserSeconds: 1, diskWriteBytes: 9, footprintBytes: 1_048_576, peakFootprintBytes: 2_097_152)
        let text = monitor.report(context: self.unplugged, launchLines: { run in
            return ["Writers: \(run.diskWriteBytes ?? 0)", "    nested"]
        })
        let lines = text.components(separatedBy: "\n")
        guard let memory = lines.firstIndex(where: { $0.hasPrefix("    Memory footprint") }), let writers = lines.firstIndex(of: "    Writers: 9") else {
            XCTFail(text)
            return
        }
        XCTAssertLessThan(memory, writers, text)
        XCTAssertEqual(lines[writers + 1], "        nested")
    }

    func testTotalsKeepAwakeTimeAndTheSplitOnlyWhereBothSidesHaveThem() {
        var a = EnergyTotals()
        a.wallSeconds = 60
        a.awakeSeconds = 50
        a.activitySeconds = EnergyActivitySeconds(foreground: 60)
        var b = EnergyTotals()
        b.wallSeconds = 30
        b.awakeSeconds = 30
        b.activitySeconds = EnergyActivitySeconds(suspended: 30)
        let sum = a + b
        XCTAssertEqual(sum.awakeSeconds, 80)
        XCTAssertEqual(sum.activitySeconds, EnergyActivitySeconds(foreground: 60, suspended: 30))
        var old = EnergyTotals()
        old.wallSeconds = 600
        XCTAssertNil((old + a).awakeSeconds, "a window saved by an older build measured awake time only")
        XCTAssertNil((a + old).activitySeconds)
        XCTAssertEqual((EnergyTotals() + a).awakeSeconds, 50, "an empty window takes the other side's")
        XCTAssertEqual((a + EnergyTotals()).activitySeconds, a.activitySeconds)
    }

    func testALedgerSavedBeforeAwakeTimeStillLoads() throws {
        let json = #"{"lastStates":{"a":"on"},"totals":{"a":{"on":{"wallSeconds":600,"onBatterySeconds":600,"cpuUserSeconds":3,"cpuSystemSeconds":1}}}}"#
        let ledger = try JSONDecoder().decode(EnergyLedger.self, from: Data(json.utf8))
        XCTAssertEqual(ledger.totals["a"]?["on"]?.wallSeconds, 600)
        XCTAssertNil(ledger.totals["a"]?["on"]?.awakeSeconds)
        XCTAssertNil(ledger.totals["a"]?["on"]?.activitySeconds)
    }

    func testSamplerReadsTheFootprintAndItsLifetimePeak() throws {
        let counters = try XCTUnwrap(EnergySampler.read())
        let footprint = try XCTUnwrap(counters.footprintBytes)
        let peak = try XCTUnwrap(counters.peakFootprintBytes)
        XCTAssertGreaterThan(footprint, 0)
        XCTAssertGreaterThanOrEqual(peak, footprint)
    }

    // The r1215 report had 1638 wake-ups a minute and no way to tell the screen being on from a background task: the
    // counters' growth is split by the activity the app was in.
    func testCountersAreSplitByActivity() {
        var split = EnergyActivityCounterSplit()
        split.attribute(EnergyCounters(diskWriteBytes: 0, wakeups: 10), to: nil)
        split.attribute(EnergyCounters(cpuUserSeconds: 2, diskWriteBytes: 4096, wakeups: 110), to: .foreground)
        split.attribute(EnergyCounters(cpuUserSeconds: 2.5, diskWriteBytes: 4096, wakeups: 120), to: .suspended)
        XCTAssertEqual(split.byActivity[.foreground]?.wakeups, 100)
        XCTAssertEqual(split.byActivity[.foreground]?.diskWriteBytes, 4096)
        XCTAssertEqual(split.byActivity[.suspended]?.wakeups, 10)
        XCTAssertEqual(split.byActivity[.suspended]?.cpuSeconds ?? 0, 0.5, accuracy: 0.001)
        XCTAssertNil(split.byActivity[.backgroundAwake])
        XCTAssertEqual(split.lines().first, "foreground: CPU 2.0 s, wake-ups 100, disk writes 4 KB")
    }
}
