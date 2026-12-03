#import "MTNetworkPathHub.h"

#import <MtProtoKit/MTLogging.h>
#import <MtProtoKit/MTQueue.h>
#import <MtProtoKit/MTTime.h>

#import <Network/Network.h>

// A change of link or VPN alone within this long of the previous one waits until it is over (MTNetworkPathSettler).
static double const MTNetworkPathHubSettleInterval = 1.0;

API_AVAILABLE(macos(10.14), ios(12.0))
static bool MTNetworkPathStateFromSystemPath(nw_path_t path, MTNetworkPathState *state) {
    MTNetworkPathStatus status;
    switch (nw_path_get_status(path)) {
        case nw_path_status_satisfied:
            status = MTNetworkPathStatusSatisfied;
            break;
        case nw_path_status_unsatisfied:
            status = MTNetworkPathStatusUnsatisfied;
            break;
        case nw_path_status_satisfiable:
            status = MTNetworkPathStatusSatisfiable;
            break;
        default:
            return false;
    }
    return MTNetworkPathStateMake(status, nw_path_uses_interface_type(path, nw_interface_type_wifi), nw_path_uses_interface_type(path, nw_interface_type_cellular), nw_path_uses_interface_type(path, nw_interface_type_wired), nw_path_uses_interface_type(path, nw_interface_type_other), state);
}

@interface MTNetworkPathHub ()
{
    // All on the availability queue.
    double _settleInterval;
    bool _followsSystemPath;
    NSHashTable<MTNetworkAvailability *> *_instances;
    bool _active;
    uint64_t _generation;
    nw_path_monitor_t _monitor;
    MTNetworkPathSettler _settler;
    NSUInteger _observedCount;
}

@end

@implementation MTNetworkPathHub

+ (MTQueue *)queue {
    static MTQueue *queue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = [[MTQueue alloc] initWithName:"org.mtproto.MTNetwotkAvailability"];
    });
    return queue;
}

+ (MTNetworkPathHub *)shared {
    static MTNetworkPathHub *hub = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        hub = [[MTNetworkPathHub alloc] initWithSettleInterval:MTNetworkPathHubSettleInterval followsSystemPath:true];
    });
    return hub;
}

- (instancetype)initWithSettleInterval:(double)settleInterval followsSystemPath:(bool)followsSystemPath {
    self = [super init];
    if (self != nil) {
        _settleInterval = settleInterval;
        _followsSystemPath = followsSystemPath;
        _instances = [NSHashTable weakObjectsHashTable];
        _settler = MTNetworkPathSettlerMake(settleInterval);
    }
    return self;
}

- (void)addAvailability:(MTNetworkAvailability *)availability {
    [_instances addObject:availability];
    if (!_active) {
        [self startSession];
    }
    if (_settler.hasPublished) {
        // The path the system has now: the published one or, while a link or VPN change waits out the settle
        // interval, that change. A new instance dials on it. Told the published path instead, it would hear the
        // change when the wait ends and drop the connection it has just made.
        [availability pathStatePublished:_settler.latest];
    }
}

- (void)availabilityRemoved {
    // Always later on the queue, never inline: the instance is in its dealloc and must be out of the table.
    dispatch_async([MTNetworkPathHub queue].nativeQueue, ^{
        if (self->_active && [self liveInstanceCount] == 0) {
            [self endSession];
        }
    });
}

- (NSUInteger)liveInstanceCount {
    // The weak table's count includes released entries; its snapshot holds the live ones, so drop it at once.
    @autoreleasepool {
        return _instances.allObjects.count;
    }
}

- (void)startSession {
    _active = true;
    _generation += 1;
    _settler = MTNetworkPathSettlerMake(_settleInterval);
    _observedCount = 0;
    if (!_followsSystemPath) {
        return;
    }
    // Before macOS 10.14 (the Mac packages' floor, never the app's) there is no monitor: the network stays usable.
    if (@available(macOS 10.14, iOS 12.0, *)) {
        nw_path_monitor_t monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(monitor, [MTNetworkPathHub queue].nativeQueue);
        __weak MTNetworkPathHub *weakSelf = self;
        uint64_t generation = _generation;
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            MTNetworkPathState state;
            if (!MTNetworkPathStateFromSystemPath(path, &state)) {
                return;
            }
            [weakSelf observePathState:state generation:generation];
        });
        nw_path_monitor_start(monitor);
        _monitor = monitor;
    }
}

- (void)endSession {
    _active = false;
    _generation += 1;
    if (_monitor != nil) {
        if (@available(macOS 10.14, iOS 12.0, *)) {
            nw_path_monitor_cancel(_monitor);
        }
        _monitor = nil;
    }
    _settler = MTNetworkPathSettlerMake(_settleInterval);
}

- (void)observePathState:(MTNetworkPathState)state {
    [[MTNetworkPathHub queue] dispatchOnQueue:^{
        [self observePathState:state generation:self->_generation];
    }];
}

- (void)observePathState:(MTNetworkPathState)state generation:(uint64_t)generation {
    if (!_active || generation != _generation) {
        return;
    }
    _observedCount += 1;
    double deadline = 0.0;
    if (MTNetworkPathSettlerObserve(&_settler, state, MTAbsoluteSystemTime(), &deadline)) {
        [self publish];
    }
    if (deadline > 0.0) {
        [self scheduleDeadline:deadline];
    }
}

- (void)scheduleDeadline:(double)deadline {
    uint64_t generation = _generation;
    double delay = deadline - MTAbsoluteSystemTime();
    if (!(delay > 0.0)) {
        delay = 0.0;
    }
    __weak MTNetworkPathHub *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * (double)NSEC_PER_SEC)), [MTNetworkPathHub queue].nativeQueue, ^{
        [weakSelf deadlineReached:generation];
    });
}

- (void)deadlineReached:(uint64_t)generation {
    if (!_active || generation != _generation) {
        return;
    }
    double deadline = 0.0;
    if (MTNetworkPathSettlerDeadlineReached(&_settler, MTAbsoluteSystemTime(), &deadline)) {
        [self publish];
    }
    if (deadline > 0.0) {
        [self scheduleDeadline:deadline];
    }
}

- (void)publish {
    MTNetworkPathState state = _settler.published;
    MTShortLog(@"[MTNetworkAvailability path: %@]", MTNetworkPathStateDescription(state));
    // In a pool of its own: the snapshot must not keep instances alive past this call.
    @autoreleasepool {
        for (MTNetworkAvailability *availability in _instances.allObjects) {
            [availability pathStatePublished:state];
        }
    }
}

- (void)inspect:(void (^)(bool, NSUInteger, bool, MTNetworkPathState, NSUInteger))block {
    [[MTNetworkPathHub queue] dispatchOnQueue:^{
        block(self->_monitor != nil, [self liveInstanceCount], self->_settler.hasPublished, self->_settler.published, self->_observedCount);
    } synchronous:true];
}

@end
