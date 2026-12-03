#import <MtProtoKit/MTNetworkAvailability.h>

#import <MtProtoKit/MTLogging.h>
#import <MtProtoKit/MTQueue.h>

#import "MTNetworkPathHub.h"

// Nanogram: follows Network.framework's path through the shared MTNetworkPathHub (one nw_path_monitor for all
// instances, on iOS and macOS) instead of upstream's SCNetworkReachability callback plus a 5 s poll per instance.

@interface MTNetworkAvailability ()
{
    MTNetworkPathHub *_pathHub;
    // What the delegate was last told, or the start assumption. On the availability queue only.
    MTNetworkPathState _toldState;
}

@end

@implementation MTNetworkAvailability

- (instancetype)initWithDelegate:(id<MTNetworkAvailabilityDelegate>)delegate
{
    return [self initWithDelegate:delegate pathHub:[MTNetworkPathHub shared]];
}

- (instancetype)initWithDelegate:(id<MTNetworkAvailabilityDelegate>)delegate pathHub:(MTNetworkPathHub *)pathHub
{
    self = [super init];
    if (self != nil)
    {
        _delegate = delegate;
        _pathHub = pathHub;
        _toldState = MTNetworkPathStateAssumedAtStart();

        // Later on the queue even when created on it, so a delegate never hears from an instance its own init is
        // still making.
        dispatch_async([MTNetworkPathHub queue].nativeQueue, ^{
            [pathHub addAvailability:self];
        });
    }
    return self;
}

- (void)dealloc
{
    [_pathHub availabilityRemoved];
}

- (void)pathStatePublished:(MTNetworkPathState)state
{
    bool notify = MTNetworkPathStateNeedsNotification(_toldState, state);
    _toldState = state;
    if (!notify) {
        return;
    }
    if (MTLogEnabled()) {
        MTLog(@"[MTNetworkAvailability#%p state: %@]", self, MTNetworkPathStateDescription(state));
    }

    id<MTNetworkAvailabilityDelegate> delegate = _delegate;
    if ([delegate respondsToSelector:@selector(networkAvailabilityChanged:networkIsAvailable:)])
        [delegate networkAvailabilityChanged:self networkIsAvailable:state.available];
}

@end
