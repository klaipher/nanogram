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

    func testUnsupportedCoordinatesCompleteWithoutSubmittingARequest() {
        var results: [ReverseGeocodedPlacemark?] = []
        var completions = 0
        let work = reverseGeocodeLocation(latitude: 92, longitude: 10).start(
            next: { results.append($0) }, completed: { completions += 1 }
        )
        work.dispose()
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results.allSatisfy { $0 == nil })
        XCTAssertEqual(completions, 1)
    }

    func testReverseRequestPreservesPositionAndLanguage() throws {
        let locale = Locale(identifier: "uk_UA")
        let request = try XCTUnwrap(reverseCoordinateRequest(latitude: 49.84, longitude: 24.03, locale: locale))
        XCTAssertEqual(request.location.coordinate.latitude, 49.84)
        XCTAssertEqual(request.location.coordinate.longitude, 24.03)
        XCTAssertEqual(request.preferredLocale?.identifier, locale.identifier)
        request.cancel()
    }

    func testBlankAddressDoesNotStartARequestForStructuredFields() {
        var emissions = 0
        var completions = 0
        let work = geocodeLocation(address: "   ").start(next: { result in
            XCTAssertNil(result)
            emissions += 1
        }, completed: { completions += 1 })
        work.dispose()
        XCTAssertEqual(emissions, 1)
        XCTAssertEqual(completions, 1)
    }
}
