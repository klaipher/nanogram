import Foundation
import XCTest
import TelegramUIPreferences
@testable import TelegramPresentationData

// Each return to the foreground rebuilt the presentation data (a new theme, and new strings for any language but
// English) with nothing changed, and the app re-themed every screen because it compares themes and strings by identity.
// `PresentationDataReuse` hands back the last data built in a settings scope while its volatile inputs are the same.
final class PresentationDataReuseTests: XCTestCase {
    private func inputs(autoNight: Bool = false, dateTimeFormat: PresentationDateTimeFormat = PresentationDateTimeFormat(), nameSortOrder: PresentationPersonNameOrder = .firstLast, chatFontSize: PresentationFontSize = .regular, listsFontSize: PresentationFontSize = .regular) -> PresentationDataVolatileInputs {
        return PresentationDataVolatileInputs(autoNightModeTriggered: autoNight, dateTimeFormat: dateTimeFormat, nameSortOrder: nameSortOrder, chatFontSize: chatFontSize, listsFontSize: listsFontSize)
    }

    func testTheSameInputsGiveTheSameObjectWithoutABuild() {
        let reuse = PresentationDataReuse()
        var builds = 0
        let first = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (defaultPresentationData(), true)
        })
        let second = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (defaultPresentationData(), true)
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
            self.inputs(listsFontSize: .small)
        ]
        for changed in changes {
            let reuse = PresentationDataReuse()
            let first = reuse.data(for: self.inputs(), build: {
                return (defaultPresentationData(), true)
            })
            var rebuilt = false
            let second = reuse.data(for: changed, build: {
                rebuilt = true
                return (defaultPresentationData(), true)
            })
            XCTAssertTrue(rebuilt, "\(changed) did not rebuild")
            XCTAssertFalse(first === second)
        }
    }

    func testTheLatestBuildIsTheOneKept() {
        let reuse = PresentationDataReuse()
        let _ = reuse.data(for: self.inputs(), build: { (defaultPresentationData(), true) })
        let night = reuse.data(for: self.inputs(autoNight: true), build: { (defaultPresentationData(), true) })
        var builds = 0
        let again = reuse.data(for: self.inputs(autoNight: true), build: {
            builds += 1
            return (defaultPresentationData(), true)
        })
        XCTAssertTrue(night === again)
        XCTAssertEqual(builds, 0)
    }

    // A theme that fell back to the default (its cloud file was not on disk yet) is built again next time.
    func testANonReusableBuildIsNotKept() {
        let reuse = PresentationDataReuse()
        var builds = 0
        let first = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (defaultPresentationData(), false)
        })
        let second = reuse.data(for: self.inputs(), build: {
            builds += 1
            return (defaultPresentationData(), true)
        })
        XCTAssertEqual(builds, 2)
        XCTAssertFalse(first === second)
    }
}
