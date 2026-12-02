import Foundation
import XCTest
import TelegramUIPreferences
@testable import TelegramPresentationData

// Each return to the foreground rebuilt the presentation data (a new theme, and new strings for any language but
// English) with nothing changed, and the app re-themed every screen because it compares themes and strings by identity.
// `PresentationDataReuse` hands back the last data built in a settings scope while its volatile inputs are the same.
//
// The reuse keeps any object, so these tests use a stand-in: a real PresentationData reads the app's localization
// resources, which an unhosted test runner does not have.
final class PresentationDataReuseTests: XCTestCase {
    private final class Built {}

    // Dec 2 2026 01:10, Dec 2 23:50 and Dec 3 08:00 at UTC+1.
    private let earlyOnDec2: time_t = 1796170200
    private let lateOnDec2: time_t = 1796251800
    private let morningOfDec3: time_t = 1796281200

    private func inputs(autoNight: Bool = false, dateTimeFormat: PresentationDateTimeFormat = PresentationDateTimeFormat(), nameSortOrder: PresentationPersonNameOrder = .firstLast, chatFontSize: PresentationFontSize = .regular, listsFontSize: PresentationFontSize = .regular, localDay: PresentationDataLocalDay = PresentationDataLocalDay(year: 126, dayOfYear: 335, secondsFromGMT: 3600)) -> PresentationDataVolatileInputs {
        return PresentationDataVolatileInputs(autoNightModeTriggered: autoNight, dateTimeFormat: dateTimeFormat, nameSortOrder: nameSortOrder, chatFontSize: chatFontSize, listsFontSize: listsFontSize, localDay: localDay)
    }

    // Runs `body` with the process time zone set to a POSIX zone (no zone file needed), then restores it.
    private func inTimeZone<T>(_ posixZone: String, _ body: () -> T) -> T {
        let previous = getenv("TZ").map { String(cString: $0) }
        setenv("TZ", posixZone, 1)
        tzset()
        defer {
            if let previous {
                setenv("TZ", previous, 1)
            } else {
                unsetenv("TZ")
            }
            tzset()
        }
        return body()
    }

    func testTheSameInputsGiveTheSameObjectWithoutABuild() {
        let reuse = PresentationDataReuse<Built>()
        var builds = 0
        let first = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (Built(), true)
        })
        let second = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (Built(), true)
        })
        XCTAssertTrue(first === second, "a resume with nothing changed made a new presentation data")
        XCTAssertEqual(builds, 1)
    }

    func testEachVolatileInputRebuilds() {
        let twentyFourHours = PresentationDateTimeFormat(timeFormat: .military, dateFormat: .dayFirst, dateSeparator: ".", dateSuffix: "", requiresFullYear: false, decimalSeparator: ",", groupingSeparator: " ")
        let changes: [PresentationDataVolatileInputs] = [
            self.inputs(autoNight: true),
            self.inputs(dateTimeFormat: twentyFourHours),
            self.inputs(nameSortOrder: .lastFirst),
            self.inputs(chatFontSize: .large),
            self.inputs(listsFontSize: .small),
            self.inputs(localDay: PresentationDataLocalDay(year: 126, dayOfYear: 336, secondsFromGMT: 3600)),
            self.inputs(localDay: PresentationDataLocalDay(year: 127, dayOfYear: 335, secondsFromGMT: 3600)),
            self.inputs(localDay: PresentationDataLocalDay(year: 126, dayOfYear: 335, secondsFromGMT: -18000))
        ]
        for changed in changes {
            let reuse = PresentationDataReuse<Built>()
            let first = reuse.data(for: self.inputs(), build: {
                return (Built(), true)
            })
            var rebuilt = false
            let second = reuse.data(for: changed, build: {
                rebuilt = true
                return (Built(), true)
            })
            XCTAssertTrue(rebuilt, "\(changed) did not rebuild")
            XCTAssertFalse(first === second)
        }
    }

    func testTheLatestBuildIsTheOneKept() {
        let reuse = PresentationDataReuse<Built>()
        let _ = reuse.data(for: self.inputs(), build: { (Built(), true) })
        let night = reuse.data(for: self.inputs(autoNight: true), build: { (Built(), true) })
        var builds = 0
        let again = reuse.data(for: self.inputs(autoNight: true), build: {
            builds += 1
            return (Built(), true)
        })
        XCTAssertTrue(night === again)
        XCTAssertEqual(builds, 0)
    }

    // A theme that fell back to the default (its cloud file was not on disk yet) is built again next time.
    func testANonReusableBuildIsNotKept() {
        let reuse = PresentationDataReuse<Built>()
        var builds = 0
        let first = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (Built(), false)
        })
        let second = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (Built(), true)
        })
        XCTAssertEqual(builds, 2)
        XCTAssertFalse(first === second)
    }

    // Chat-list dates are laid out against now (`stringForRelativeTimestamp`: a time today, a weekday this week, a date
    // before), and the re-theme of a resume is what lays idle rows out again. Suspended at 23:50 and resumed at 08:00
    // the next day, a resume must build again, or a "23:40" from the day before keeps reading as today.
    func testAResumeOnTheNextDayBuildsAgain() {
        let (late, morning) = self.inTimeZone("AAA-1") {
            (PresentationDataLocalDay(timestamp: self.lateOnDec2), PresentationDataLocalDay(timestamp: self.morningOfDec3))
        }
        let reuse = PresentationDataReuse<Built>()
        let before = reuse.data(for: self.inputs(localDay: late), build: { (Built(), true) })
        var rebuilt = false
        let after = reuse.data(for: self.inputs(localDay: morning), build: {
            rebuilt = true
            return (Built(), true)
        })
        XCTAssertTrue(rebuilt, "a resume on the next day handed back the data laid out on the day before")
        XCTAssertFalse(before === after)
    }

    // Times are shown in the current zone: after travel, idle rows must be laid out again in the new one.
    func testAResumeInAnotherTimeZoneBuildsAgain() {
        let home = self.inTimeZone("AAA-1") {
            PresentationDataLocalDay(timestamp: self.lateOnDec2)
        }
        let away = self.inTimeZone("BBB5") {
            PresentationDataLocalDay(timestamp: self.lateOnDec2)
        }
        XCTAssertNotEqual(home, away)
        let reuse = PresentationDataReuse<Built>()
        let before = reuse.data(for: self.inputs(localDay: home), build: { (Built(), true) })
        var rebuilt = false
        let after = reuse.data(for: self.inputs(localDay: away), build: {
            rebuilt = true
            return (Built(), true)
        })
        XCTAssertTrue(rebuilt, "a resume in another time zone handed back the data laid out in the old one")
        XCTAssertFalse(before === after)
    }

    // The day is the one the date labels read (`localtime_r`), so resumes within one local day keep the savings.
    func testTheLocalDayIsTheLabelsDay() {
        self.inTimeZone("AAA-1") {
            let early = PresentationDataLocalDay(timestamp: self.earlyOnDec2)
            let late = PresentationDataLocalDay(timestamp: self.lateOnDec2)
            let morning = PresentationDataLocalDay(timestamp: self.morningOfDec3)
            XCTAssertEqual(early, late)
            XCTAssertNotEqual(late, morning)
            XCTAssertEqual(late, PresentationDataLocalDay(year: 126, dayOfYear: 335, secondsFromGMT: 3600))
            XCTAssertEqual(morning, PresentationDataLocalDay(year: 126, dayOfYear: 336, secondsFromGMT: 3600))
        }
    }
}
