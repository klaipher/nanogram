#import <Foundation/Foundation.h>

#import <MtProtoKit/MTNetworkAvailability.h>

#import "MTNetworkPathState.h"

@class MTQueue;

NS_ASSUME_NONNULL_BEGIN

/// Nanogram: one path watcher for all MTNetworkAvailability instances (one per MTTransport, plus the Rust
/// engine runtime's). While it has instances, the shared hub follows the system's default path with one
/// nw_path_monitor: no timer, it runs only when the path changes (upstream polls SCNetworkReachability
/// every 5 s per instance). It settles what the monitor reports (MTNetworkPathSettler) and tells every
/// instance on the availability queue. When the last instance goes the monitor is cancelled; the next
/// instance starts a new one and assumes a usable network until its first path.
@interface MTNetworkPathHub : NSObject

/// The availability queue: the hub's state, the monitor's updates and the delegate calls all run on it.
+ (MTQueue *)queue;

/// The hub every MTNetworkAvailability made with -initWithDelegate: uses (settle interval 1 s).
+ (MTNetworkPathHub *)shared;

/// Tests: a hub of its own. Unless `followsSystemPath`, it never starts a monitor and knows only the states
/// fed through -observePathState:.
- (instancetype)initWithSettleInterval:(double)settleInterval followsSystemPath:(bool)followsSystemPath;

- (instancetype)init NS_UNAVAILABLE;

/// Tests: a path state, as the system monitor would report it. Ignored while the hub has no instances.
- (void)observePathState:(MTNetworkPathState)state;

/// Tests: runs `block` on the availability queue (synchronously) with whether the system monitor runs, how
/// many instances the hub has, the published state (if any) and how many path states arrived since start.
- (void)inspect:(void (^)(bool monitorRunning, NSUInteger instanceCount, bool hasPublished, MTNetworkPathState published, NSUInteger observedCount))block;

/// Called by MTNetworkAvailability: on the availability queue when an instance starts (it starts from the path
/// the system has now, even while a change of it waits to be published), from its dealloc on any thread when it
/// is gone.
- (void)addAvailability:(MTNetworkAvailability *)availability;
- (void)availabilityRemoved;

@end

@interface MTNetworkAvailability ()

/// Tests: an instance on its own hub.
- (instancetype)initWithDelegate:(id<MTNetworkAvailabilityDelegate>)delegate pathHub:(MTNetworkPathHub *)pathHub;

/// The hub published `state`, or registered the instance on the current path (availability queue). Tells the
/// delegate when MTNetworkPathStateNeedsNotification.
- (void)pathStatePublished:(MTNetworkPathState)state;

@end

NS_ASSUME_NONNULL_END
