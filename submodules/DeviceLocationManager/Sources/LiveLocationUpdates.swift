import Foundation
import CoreLocation
import SwiftSignalKit

enum DeviceLocationBackend: Equatable {
    case locationManager
    case liveUpdates
}

/// Live location alone (no compass, Always access) runs on `CLLocationUpdate.liveUpdates`, which stops delivering
/// fixes while the device is stationary, so GNSS can rest during the hours a shared live location mostly sits still.
/// A screen needing the heading keeps the `CLLocationManager` path, and so does the debug-build opt-out
/// (`deviceLocationStationaryUpdatesDefaultsKey` set to false). `alwaysAuthorized` is what the user actually granted:
/// live location asks for Always, but a user who allowed only While Using keeps `CLLocationManager`, whose background
/// delivery under that grant is the one upstream ships.
func deviceLocationBackend(configuration: DeviceLocationConfiguration, stationaryUpdatesEnabled: Bool, alwaysAuthorized: Bool) -> DeviceLocationBackend {
    if stationaryUpdatesEnabled && alwaysAuthorized && configuration.authorization == .always && !configuration.updatesHeading {
        return .liveUpdates
    }
    return .locationManager
}

/// `liveUpdates` has no distance filter: skip moves smaller than the configured one, as `CLLocationManager` did.
func shouldDeliverLiveUpdate(previous: CLLocation?, next: CLLocation, distanceFilter: CLLocationDistance) -> Bool {
    guard let previous else {
        return true
    }
    if distanceFilter == kCLDistanceFilterNone {
        return true
    }
    return next.distance(from: previous) >= distanceFilter
}

/// What every distributed build uses: on since 2026-12-01 (battery first). A release build reads no defaults key, so
/// nothing outside the app's visible settings changes how it behaves.
let deviceLocationStationaryUpdatesShippedDefault = true

/// Debug builds only: `defaults write ... NanogramStationaryLocation -bool NO` or the launch argument
/// `-NanogramStationaryLocation NO` restores the `CLLocationManager` path for live location.
let deviceLocationStationaryUpdatesDefaultsKey = "NanogramStationaryLocation"

/// The value stored under `deviceLocationStationaryUpdatesDefaultsKey`, or nil when nothing is stored. A launch argument
/// arrives as a string; `bool(forKey:)` reads "NO"/"YES" as false/true.
func deviceLocationStationaryUpdatesOverride(defaults: UserDefaults) -> Bool? {
    if defaults.object(forKey: deviceLocationStationaryUpdatesDefaultsKey) == nil {
        return nil
    }
    return defaults.bool(forKey: deviceLocationStationaryUpdatesDefaultsKey)
}

/// Whether live location alone may use `liveUpdates`. Release: the shipped default. Debug: the stored override, if any.
func deviceLocationStationaryUpdatesEnabled(defaults: UserDefaults) -> Bool {
    #if DEBUG
    return deviceLocationStationaryUpdatesOverride(defaults: defaults) ?? deviceLocationStationaryUpdatesShippedDefault
    #else
    return deviceLocationStationaryUpdatesShippedDefault
    #endif
}

/// `.default` is the counterpart of the `CLLocationManager` path's `activityType = .other` (Apple: "activities that one of
/// the other activity types doesn't cover"). The navigation configurations (`.otherNavigation`, used until 2026-12-01) ask
/// for navigation-grade fixes, which cost more energy while moving than the 10 m accuracy live location asks for.
func deviceLiveLocationConfiguration() -> CLLocationUpdate.LiveConfiguration {
    return .default
}

typealias LiveLocationSource = @Sendable () -> AsyncStream<CLLocation>

func systemLiveLocationSource() -> AsyncStream<CLLocation> {
    return AsyncStream { continuation in
        let task = Task.detached(priority: .utility) {
            do {
                for try await update in CLLocationUpdate.liveUpdates(deviceLiveLocationConfiguration()) {
                    if Task.isCancelled {
                        break
                    }
                    if let location = update.location {
                        continuation.yield(location)
                    }
                }
            } catch {
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            task.cancel()
        }
    }
}

final class LiveLocationUpdates: @unchecked Sendable {
    private var task: Task<Void, Never>?
    private var backgroundSession: AnyObject?
    private var serviceSession: AnyObject?
    
    /// `onEnd` runs when the source finishes by itself (the system ended the updates or they threw), not after `stop()`.
    init(source: LiveLocationSource = systemLiveLocationSource, startsSessions: Bool = true, onUpdate: @escaping @Sendable (CLLocation) -> Void, onEnd: (@Sendable () -> Void)? = nil) {
        if startsSessions, #available(iOS 17.0, *) {
            self.backgroundSession = CLBackgroundActivitySession()
            if #available(iOS 18.0, *) {
                self.serviceSession = CLServiceSession(authorization: .always)
            }
        }
        let stream = source()
        self.task = Task.detached(priority: .utility) {
            for await location in stream {
                if Task.isCancelled {
                    break
                }
                onUpdate(location)
            }
            if !Task.isCancelled {
                onEnd?()
            }
        }
    }
    
    deinit {
        self.stop()
    }
    
    func stop() {
        self.task?.cancel()
        self.task = nil
        if #available(iOS 17.0, *) {
            (self.backgroundSession as? CLBackgroundActivitySession)?.invalidate()
        }
        if #available(iOS 18.0, *) {
            (self.serviceSession as? CLServiceSession)?.invalidate()
        }
        self.backgroundSession = nil
        self.serviceSession = nil
    }
}

private final class WeakLocationManager: @unchecked Sendable {
    weak var value: DeviceLocationManager?
    let queue: Queue
    
    init(_ value: DeviceLocationManager) {
        self.value = value
        self.queue = value.queue
    }
}

extension DeviceLocationManager {
    func makeLiveLocationUpdates(generation: Int) -> LiveLocationUpdates {
        let weakSelf = WeakLocationManager(self)
        return LiveLocationUpdates(onUpdate: { location in
            weakSelf.queue.async {
                weakSelf.value?.receivedLiveUpdate(location)
            }
        }, onEnd: {
            weakSelf.queue.async {
                weakSelf.value?.liveUpdatesEnded(generation: generation)
            }
        })
    }
}
