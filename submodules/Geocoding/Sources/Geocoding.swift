import Foundation
import Contacts
import CoreLocation
import MapKit
import SwiftSignalKit

// MKAddressRepresentations does not expose separate street, state or ocean fields.
// Preserve those fields for map search and the location picker until MapKit exposes them.
private func structuredPlacemark(_ item: MKMapItem) -> CLPlacemark {
    return item.placemark
}

public func geocodeLocation(address: String, locale: Locale? = nil) -> Signal<[CLPlacemark]?, NoError> {
    return Signal { subscriber in
        guard let request = coordinateRequest(address: address, locale: locale) else {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        request.getMapItems { items, _ in
            subscriber.putNext(items?.map(structuredPlacemark))
            subscriber.putCompletion()
        }
        return ActionDisposable {
            request.cancel()
        }
    }
}

func coordinateSearchAddress(_ address: CNPostalAddress) -> String {
    return CNPostalAddressFormatter.string(from: address, style: .mailingAddress)
}

func coordinateRequest(address: String, locale: Locale?) -> MKGeocodingRequest? {
    let query = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty, let request = MKGeocodingRequest(addressString: query) else { return nil }
    request.preferredLocale = locale
    return request
}

/// Resolve a map position when the caller does not need structured street or state fields.
public func geocodeCoordinate(address: String, locale: Locale? = nil) -> Signal<CLLocationCoordinate2D?, NoError> {
    return Signal { subscriber in
        guard let request = coordinateRequest(address: address, locale: locale) else {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        request.getMapItems { items, _ in
            subscriber.putNext(items?.first?.location.coordinate)
            subscriber.putCompletion()
        }
        return ActionDisposable {
            request.cancel()
        }
    }
}

public func geocodeLocation(address: CNPostalAddress, locale: Locale? = nil) -> Signal<(Double, Double)?, NoError> {
    return geocodeCoordinate(address: coordinateSearchAddress(address), locale: locale)
    |> map { coordinate in
        coordinate.map { ($0.latitude, $0.longitude) }
    }
}

public struct ReverseGeocodedPlacemark {
    public let name: String?
    public let street: String?
    public let city: String?
    public let state: String?
    public let country: String?
    public let countryCode: String?
    
    public var compactDisplayAddress: String? {
        if let street = self.street {
            return street
        }
        if let city = self.city {
            return city
        }
        if let country = self.country {
            return country
        }
        return nil
    }
    
    public var fullAddress: String {
        var components: [String] = []
        if let street = self.street {
            components.append(street)
        }
        if let city = self.city {
            components.append(city)
        }
        if let country = self.country {
            components.append(country)
        }
        
        return components.joined(separator: ", ")
    }
}

func reverseCoordinateRequest(latitude: Double, longitude: Double, locale: Locale?) -> MKReverseGeocodingRequest? {
    let location = CLLocation(latitude: latitude, longitude: longitude)
    guard CLLocationCoordinate2DIsValid(location.coordinate),
          let request = MKReverseGeocodingRequest(location: location) else { return nil }
    request.preferredLocale = locale
    return request
}

public func reverseGeocodeLocation(latitude: Double, longitude: Double, locale: Locale? = nil) -> Signal<ReverseGeocodedPlacemark?, NoError> {
    return Signal { subscriber in
        guard let request = reverseCoordinateRequest(latitude: latitude, longitude: longitude, locale: locale) else {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        request.getMapItems { items, _ in
            if let item = items?.first {
                let placemark = structuredPlacemark(item)
                let countryName = placemark.country
                let countryCode = placemark.isoCountryCode
                let result: ReverseGeocodedPlacemark
                if placemark.thoroughfare == nil && placemark.locality == nil && placemark.country == nil {
                    result = ReverseGeocodedPlacemark(name: placemark.name, street: placemark.name, city: nil, state: nil, country: nil, countryCode: nil)
                } else {
                    if placemark.thoroughfare == nil && placemark.locality == nil, let ocean = placemark.ocean {
                        result = ReverseGeocodedPlacemark(name: ocean, street: nil, city: nil, state: nil, country: countryName, countryCode: countryCode)
                    } else {
                        result = ReverseGeocodedPlacemark(name: nil, street: placemark.thoroughfare, city: placemark.locality, state: placemark.administrativeArea, country: countryName, countryCode: countryCode)
                    }
                }
                subscriber.putNext(result)
                subscriber.putCompletion()
            } else {
                subscriber.putNext(nil)
                subscriber.putCompletion()
            }
        }
        return ActionDisposable {
            request.cancel()
        }
    }
}

let customAbbreviations = ["AE": "UAE", "GB": "UK", "US": "USA"]
public func displayCountryName(_ countryCode: String, locale: Locale?) -> String {
    let locale = locale ?? Locale.current
    if locale.identifier.lowercased().contains("en"), let shortName = customAbbreviations[countryCode] {
        return shortName
    } else {
        return locale.localizedString(forRegionCode: countryCode) ?? countryCode
    }
}
