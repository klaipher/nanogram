import Foundation
#if os(macOS)
import Security
#endif

public struct LockdownModeSources: Sendable {
    public var officialState: (@Sendable () -> Bool)?
    public var legacyDefaultsFlag: @Sendable () -> Bool

    public init(officialState: (@Sendable () -> Bool)?, legacyDefaultsFlag: @escaping @Sendable () -> Bool) {
        self.officialState = officialState
        self.legacyDefaultsFlag = legacyDefaultsFlag
    }

    public static func make(hasStateEntitlement: Bool, officialAPI: @escaping @Sendable () -> Bool, defaults: UserDefaults) -> LockdownModeSources {
        nonisolated(unsafe) let defaults = defaults
        return LockdownModeSources(
            officialState: hasStateEntitlement ? officialAPI : nil,
            legacyDefaultsFlag: { defaults.bool(forKey: LockdownMode.legacyDefaultsKey) }
        )
    }

    /// macOS asks the system through `os_lockdown_mode_enabled` when the app holds the state entitlement. iOS reads only
    /// the public `LDMGlobalEnabled` default: no symbol lookup at run time.
    public static var system: LockdownModeSources {
        #if os(macOS)
        return make(
            hasStateEntitlement: LockdownMode.appHoldsStateEntitlement(),
            officialAPI: { LockdownMode.callOfficialAPI() },
            defaults: .standard
        )
        #else
        return make(
            hasStateEntitlement: false,
            officialAPI: { false },
            defaults: .standard
        )
        #endif
    }
}

public enum LockdownMode {
    public static let legacyDefaultsKey = "LDMGlobalEnabled"
    public static let stateEntitlement = "com.apple.developer.lockdown-mode.state"

    public static func isEnabled(sources: LockdownModeSources) -> Bool {
        if let officialState = sources.officialState {
            return officialState()
        }
        return sources.legacyDefaultsFlag()
    }

    public static let current: Bool = isEnabled(sources: .system)

    #if os(macOS)
    static func appHoldsStateEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else {
            return false
        }
        return entitlementValueGrantsAccess(SecTaskCopyValueForEntitlement(task, stateEntitlement as CFString, nil))
    }
    #endif

    /// The official call aborts the process unless the entitlement is granted, so only a boolean `true` counts:
    /// an entitlement present with `false` (or any other value) must fall back to the defaults flag.
    static func entitlementValueGrantsAccess(_ value: Any?) -> Bool {
        guard let value = value as? Bool else {
            return false
        }
        return value
    }

    #if os(macOS)
    static func callOfficialAPI() -> Bool {
        typealias Entry = @convention(c) () -> Bool
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "os_lockdown_mode_enabled") else {
            return false
        }
        return unsafeBitCast(symbol, to: Entry.self)()
    }
    #endif
}
