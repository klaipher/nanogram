#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Nanogram: what MTNetworkAvailability tells its delegates about, taken from Network.framework's path
/// (nw_path_monitor) instead of polling SCNetworkReachability every 5 s. Pure, so the decisions are tested
/// without a device: which path counts as usable, when a delegate must hear of a change, and how a burst of
/// changes is settled.

/// The kind of link that carries the default route. `Unknown` is only the assumption a new instance starts
/// with (the network is taken to be usable until a path says otherwise); a path never maps to it.
typedef NS_ENUM(uint8_t, MTNetworkPathInterface) {
    MTNetworkPathInterfaceUnknown = 0,
    MTNetworkPathInterfaceNone = 1,
    MTNetworkPathInterfaceWifi = 2,
    MTNetworkPathInterfaceCellular = 3,
    MTNetworkPathInterfaceWired = 4,
    MTNetworkPathInterfaceOther = 5
};

/// Mirrors nw_path_status_t (same values), so the mapping can be tested without Network.framework.
typedef NS_ENUM(uint8_t, MTNetworkPathStatus) {
    MTNetworkPathStatusInvalid = 0,
    MTNetworkPathStatusSatisfied = 1,
    MTNetworkPathStatusUnsatisfied = 2,
    MTNetworkPathStatusSatisfiable = 3
};

typedef struct {
    /// A route exists now (satisfied), or a connection attempt brings one up (satisfiable: VPN on demand).
    bool available;
    /// `None` exactly when not available.
    MTNetworkPathInterface interface;
    /// The route goes through a virtual interface (a VPN) over `interface`. Never set when not available.
    bool tunnel;
} MTNetworkPathState;

/// What a new instance assumes before any path: usable, link unknown (as MTTransport and the Rust runtime do).
MTNetworkPathState MTNetworkPathStateAssumedAtStart(void);

/// The state for a path with `status` that uses interfaces of these types (nw_path_uses_interface_type, which
/// also counts the link a VPN forwards through). Returns false for an invalid path, which carries no news.
/// A path both on Wi-Fi and on cellular counts as cellular, as TelegramCore's Reachability does.
bool MTNetworkPathStateMake(MTNetworkPathStatus status, bool usesWifi, bool usesCellular, bool usesWired, bool usesOther, MTNetworkPathState *state);

bool MTNetworkPathStateEqual(MTNetworkPathState lhs, MTNetworkPathState rhs);

/// Whether a delegate that was last told `told` (or assumed it at start) must now be told about `next`.
/// Any difference counts: availability, link kind (Wi-Fi to cellular with the network still up: the
/// delegates drop and redial their connections on it), and a VPN coming or going. The first path after
/// the start assumption is news only when the network is not usable.
bool MTNetworkPathStateNeedsNotification(MTNetworkPathState told, MTNetworkPathState next);

/// Short form for logs: "-" when not available, else "+wifi", "+cellular+vpn", ...
NSString *MTNetworkPathStateDescription(MTNetworkPathState state);

/// Settles the states the system reports before instances hear of them. The first path and every change
/// of availability are passed on at once. A change of link or VPN alone is passed on at once too, unless
/// the previous passed-on change is less than `settleInterval` old: then it waits until that interval is
/// over and passes on the state the path has then, if that still differs (a quick flap back is dropped).
/// So a burst of hand-overs costs at most one reconnect per interval, and the last state always arrives.
/// Times are seconds of one monotonic clock.
typedef struct {
    double settleInterval;
    bool hasPublished;
    MTNetworkPathState published;
    double publishedAt;
    MTNetworkPathState latest;
    bool hasPending;
    double pendingDeadline;
} MTNetworkPathSettler;

MTNetworkPathSettler MTNetworkPathSettlerMake(double settleInterval);

/// A path state arrived at `now`. Returns true when `published` changed (pass it on now). When this state
/// starts a wait, `*deadline` (if not NULL) is set to the time MTNetworkPathSettlerDeadlineReached is due;
/// otherwise (nothing waits, or a wait already runs and keeps its time) to 0.
bool MTNetworkPathSettlerObserve(MTNetworkPathSettler *settler, MTNetworkPathState state, double now, double *deadline);

/// The time a previous call named has come. Returns true when `published` changed (pass it on now). Called
/// early (or when nothing waits any more) it changes nothing; `*deadline` names a still pending time, or 0.
bool MTNetworkPathSettlerDeadlineReached(MTNetworkPathSettler *settler, double now, double *deadline);

#ifdef __cplusplus
}
#endif
