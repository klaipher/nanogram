import Contacts
import CoreLocation
import Foundation
import MapKit
import SwiftSignalKit
import XCTest
@testable import Geocoding

final class CoordinateGeocodingTests: XCTestCase {
    func testEmptyInputCompletesWithOneMissingCoordinate() {
        var results: [CLLocationCoordinate2D?] = []
        var completions = 0
        let work = geocodeCoordinate(address: "  \n\t ").start(next: { results.append($0) }, completed: { completions += 1 })
        work.dispose()
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results.first.map { $0 == nil } ?? false)
        XCTAssertEqual(completions, 1)
    }

    func testPostalAddressRetainsStreetAndCity() {
        let address = CNMutablePostalAddress()
        address.street = "1 Apple Park Way"
        address.city = "Cupertino"
        address.isoCountryCode = "US"
        let query = coordinateSearchAddress(address)
        XCTAssertTrue(query.contains(address.street))
        XCTAssertTrue(query.contains(address.city))
    }

    func testRequestPreservesLocaleAndAddress() throws {
        let locale = Locale(identifier: "uk_UA")
        let request = try XCTUnwrap(coordinateRequest(address: "  Львів, Україна\n", locale: locale))
        XCTAssertEqual(request.addressString, "Львів, Україна")
        XCTAssertEqual(request.preferredLocale?.identifier, locale.identifier)
        request.cancel()
    }
}
