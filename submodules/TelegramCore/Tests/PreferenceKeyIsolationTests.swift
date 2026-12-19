import XCTest
import TelegramCore

final class PreferenceKeyIsolationTests: XCTestCase {
    func testMutatingOneLookupDoesNotChangeAnother() {
        let first = PreferencesKeys.appConfiguration
        let second = PreferencesKeys.appConfiguration
        XCTAssertEqual(first.getInt32(0), 14)
        first.setInt32(0, value: 99)
        XCTAssertEqual(second.getInt32(0), 14)
        XCTAssertEqual(PreferencesKeys.appConfiguration.getInt32(0), 14)

        let contacts = Namespaces.UnorderedItemList.synchronizedDeviceContacts.value
        contacts.setUInt8(0, value: 42)
        XCTAssertEqual(Namespaces.UnorderedItemList.synchronizedDeviceContacts.value.getUInt8(0), 0)
    }
}
