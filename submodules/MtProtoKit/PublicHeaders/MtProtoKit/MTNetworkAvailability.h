

#import <Foundation/Foundation.h>

@class MTNetworkAvailability;

@protocol MTNetworkAvailabilityDelegate <NSObject>

@optional

/// Called on the availability queue whenever the network the device uses changes: it became usable or not, or,
/// while usable, its link (Wi-Fi, cellular, wired, other) or a VPN on it changed. Then `networkIsAvailable` is
/// true again, and callers drop and redial their connections. Until the first call an instance assumes a usable
/// network; the first path is reported only when it is not usable.
- (void)networkAvailabilityChanged:(MTNetworkAvailability *)networkAvailability networkIsAvailable:(bool)networkIsAvailable;

@end

@interface MTNetworkAvailability : NSObject

@property (nonatomic, weak) id<MTNetworkAvailabilityDelegate> delegate;

- (instancetype)initWithDelegate:(id<MTNetworkAvailabilityDelegate>)delegate;

@end
