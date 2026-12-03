#import <XCTest/XCTest.h>

#import <MtProtoKit/MTNetworkAvailability.h>
#import <MtProtoKit/MTQueue.h>

#import <Network/Network.h>

#import "MTNetworkPathHub.h"

static bool MTNetworkAvailabilityTestsWaitUntil(NSTimeInterval timeout, bool (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition()) {
        if ([deadline timeIntervalSinceNow] <= 0.0) {
            return condition();
        }
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return true;
}

static void MTNetworkAvailabilityTestsSpin(NSTimeInterval duration) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:duration]];
}

static MTNetworkPathState MTNetworkAvailabilityTestsState(MTNetworkPathStatus status, bool wifi, bool cellular, bool other) {
    MTNetworkPathState state = MTNetworkPathStateAssumedAtStart();
    MTNetworkPathStateMake(status, wifi, cellular, false, other, &state);
    return state;
}

static MTNetworkPathState MTNetworkAvailabilityTestsWifi(void) {
    return MTNetworkAvailabilityTestsState(MTNetworkPathStatusSatisfied, true, false, false);
}

static MTNetworkPathState MTNetworkAvailabilityTestsCellular(void) {
    return MTNetworkAvailabilityTestsState(MTNetworkPathStatusSatisfied, false, true, false);
}

static MTNetworkPathState MTNetworkAvailabilityTestsWifiVpn(void) {
    return MTNetworkAvailabilityTestsState(MTNetworkPathStatusSatisfied, true, false, true);
}

static MTNetworkPathState MTNetworkAvailabilityTestsOffline(void) {
    return MTNetworkAvailabilityTestsState(MTNetworkPathStatusUnsatisfied, false, false, false);
}

@interface MTNetworkAvailabilityTestsDelegate : NSObject <MTNetworkAvailabilityDelegate>

- (NSArray<NSNumber *> *)calls;
- (bool)calledOffTheAvailabilityQueue;

@end

@implementation MTNetworkAvailabilityTestsDelegate
{
    NSMutableArray<NSNumber *> *_calls;
    bool _calledOffTheAvailabilityQueue;
}

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _calls = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)networkAvailabilityChanged:(MTNetworkAvailability *)__unused networkAvailability networkIsAvailable:(bool)networkIsAvailable {
    bool onQueue = [[MTNetworkPathHub queue] isCurrentQueue];
    @synchronized (self) {
        [_calls addObject:@(networkIsAvailable)];
        if (!onQueue) {
            _calledOffTheAvailabilityQueue = true;
        }
    }
}

- (NSArray<NSNumber *> *)calls {
    @synchronized (self) {
        return [_calls copy];
    }
}

- (bool)calledOffTheAvailabilityQueue {
    @synchronized (self) {
        return _calledOffTheAvailabilityQueue;
    }
}

@end

@interface MTNetworkAvailabilityTests : XCTestCase
@end

@implementation MTNetworkAvailabilityTests

- (NSUInteger)instanceCountOf:(MTNetworkPathHub *)hub {
    __block NSUInteger result = 0;
    [hub inspect:^(__unused bool monitorRunning, NSUInteger instanceCount, __unused bool hasPublished, __unused MTNetworkPathState published, __unused NSUInteger observedCount) {
        result = instanceCount;
    }];
    return result;
}

- (MTNetworkAvailability *)availabilityOn:(MTNetworkPathHub *)hub delegate:(MTNetworkAvailabilityTestsDelegate *)delegate {
    NSUInteger before = [self instanceCountOf:hub];
    MTNetworkAvailability *availability = [[MTNetworkAvailability alloc] initWithDelegate:delegate pathHub:hub];
    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(2.0, ^bool{
        return [self instanceCountOf:hub] > before;
    }), @"the instance registers on the availability queue");
    return availability;
}

#pragma mark - Delegates hear about changes, not about the start

- (void)testAUsableFirstPathIsNotReportedOnAnyLink {
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:0.0 followsSystemPath:false];
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    [hub observePathState:MTNetworkAvailabilityTestsCellular()];
    MTNetworkAvailabilityTestsSpin(0.3);
    XCTAssertEqualObjects(delegate.calls, @[], @"a transport made on cellular keeps its first connection");
}

- (void)testLosingAndRegainingTheNetworkIsReported {
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:0.0 followsSystemPath:false];
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    [hub observePathState:MTNetworkAvailabilityTestsOffline()];
    [hub observePathState:MTNetworkAvailabilityTestsOffline()];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(2.0, ^bool{
        return delegate.calls.count >= 2;
    }));
    MTNetworkAvailabilityTestsSpin(0.1);
    XCTAssertEqualObjects(delegate.calls, (@[@false, @true]));
    XCTAssertFalse(delegate.calledOffTheAvailabilityQueue);
}

- (void)testALinkOrVpnChangeIsReportedAsAvailableAgain {
    // MTTcpTransport and the Rust runtime drop and redial their connections on every call: this is how a Wi-Fi to
    // cellular hand-over with the network still up reaches them (upstream: the WWAN flag in its state string).
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:0.0 followsSystemPath:false];
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    [hub observePathState:MTNetworkAvailabilityTestsCellular()];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    [hub observePathState:MTNetworkAvailabilityTestsWifiVpn()];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(2.0, ^bool{
        return delegate.calls.count >= 4;
    }));
    MTNetworkAvailabilityTestsSpin(0.1);
    XCTAssertEqualObjects(delegate.calls, (@[@true, @true, @true, @true]));
}

- (void)testAnInstanceMadeWhileOfflineHearsItAtOnce {
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:0.0 followsSystemPath:false];
    MTNetworkAvailabilityTestsDelegate *firstDelegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *first = [self availabilityOn:hub delegate:firstDelegate];
    [hub observePathState:MTNetworkAvailabilityTestsOffline()];
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(2.0, ^bool{
        return delegate.calls.count >= 1;
    }));
    XCTAssertEqualObjects(delegate.calls, @[@false]);
    XCTAssertEqualObjects(firstDelegate.calls, @[@false]);
}

#pragma mark - Settling

- (void)testLinkChangesWithinTheSettleIntervalAreReportedOnceAfterIt {
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:0.5 followsSystemPath:false];
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    NSDate *start = [NSDate date];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    [hub observePathState:MTNetworkAvailabilityTestsCellular()];
    [hub observePathState:MTNetworkAvailabilityTestsWifiVpn()];
    MTNetworkAvailabilityTestsSpin(0.2);
    XCTAssertEqualObjects(delegate.calls, @[], @"still within the interval");
    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(3.0, ^bool{
        return delegate.calls.count >= 1;
    }));
    XCTAssertGreaterThanOrEqual(-[start timeIntervalSinceNow], 0.45);
    MTNetworkAvailabilityTestsSpin(0.7);
    XCTAssertEqualObjects(delegate.calls, @[@true], @"one reconnect for the burst");
    __block MTNetworkPathState published = MTNetworkPathStateAssumedAtStart();
    [hub inspect:^(__unused bool monitorRunning, __unused NSUInteger instanceCount, __unused bool hasPublished, MTNetworkPathState state, __unused NSUInteger observedCount) {
        published = state;
    }];
    XCTAssertTrue(MTNetworkPathStateEqual(published, MTNetworkAvailabilityTestsWifiVpn()), @"the burst's last state");
}

- (void)testALinkThatComesBackWithinTheSettleIntervalIsNotReported {
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:0.3 followsSystemPath:false];
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    [hub observePathState:MTNetworkAvailabilityTestsCellular()];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    MTNetworkAvailabilityTestsSpin(0.8);
    XCTAssertEqualObjects(delegate.calls, @[]);
}

- (void)testAnInstanceMadeWhileALinkChangeWaitsKeepsItsNewConnection {
    // A transport made during a settle wait dials on the path the system has then, the waiting change, not on the
    // last published one. When the wait ends and publishes that change, it must not drop its new connection.
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:1.0 followsSystemPath:false];
    MTNetworkAvailabilityTestsDelegate *firstDelegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *first = [self availabilityOn:hub delegate:firstDelegate];
    [hub observePathState:MTNetworkAvailabilityTestsWifi()];
    [hub observePathState:MTNetworkAvailabilityTestsCellular()];
    // Registers right after the cellular path, well within the 1 s wait.
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(3.0, ^bool{
        return firstDelegate.calls.count >= 1;
    }));
    // A synchronous call on the availability queue: the publication has reached every instance.
    [self instanceCountOf:hub];
    XCTAssertEqualObjects(firstDelegate.calls, @[@true], @"the instance made on Wi-Fi redials on cellular");
    XCTAssertEqualObjects(delegate.calls, @[], @"the instance made on cellular keeps its connection");
}

#pragma mark - The system monitor

- (void)testTheSystemMonitorRunsOnlyWhileTheHubHasInstances {
    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:1.0 followsSystemPath:true];
    __block bool running = true;
    __block bool hasPath = false;
    [hub inspect:^(bool monitorRunning, __unused NSUInteger instanceCount, __unused bool hasPublished, __unused MTNetworkPathState published, __unused NSUInteger observedCount) {
        running = monitorRunning;
    }];
    XCTAssertFalse(running);

    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    @autoreleasepool {
        NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [[MTNetworkAvailability alloc] initWithDelegate:delegate pathHub:hub];
        XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(5.0, ^bool{
            [hub inspect:^(bool monitorRunning, __unused NSUInteger instanceCount, bool hasPublished, __unused MTNetworkPathState published, __unused NSUInteger observedCount) {
                running = monitorRunning;
                hasPath = hasPublished;
            }];
            return running && hasPath;
        }), @"nw_path_monitor reports the current path soon after it starts");
    }

    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(2.0, ^bool{
        [hub inspect:^(bool monitorRunning, __unused NSUInteger instanceCount, bool hasPublished, __unused MTNetworkPathState published, __unused NSUInteger observedCount) {
            running = monitorRunning;
            hasPath = hasPublished;
        }];
        return !running && !hasPath;
    }), @"the last instance gone, the monitor is cancelled and the next one starts from the assumption");
}

- (void)testTheHubGetsNoPathUpdatesBeyondTheSystemMonitors {
    if (@available(macOS 10.14, iOS 12.0, *)) {
        [self checkTheHubGetsNoPathUpdatesBeyondTheSystemMonitors];
    }
}

- (void)checkTheHubGetsNoPathUpdatesBeyondTheSystemMonitors API_AVAILABLE(macos(10.14), ios(12.0)) {
    // Upstream re-read the reachability flags every 5 s per instance (12 wake-ups a minute on iOS). The hub only
    // gets what nw_path_monitor delivers: the current path at start, then changes. Since iOS/macOS 26 that includes
    // link-quality changes (seen on a Mac's Wi-Fi every 5-15 s), which the state ignores; so compare with a plain
    // monitor watching the same window instead of expecting silence, and expect no delegate call either way.
    __block NSUInteger rawCount = 0;
    dispatch_queue_t rawQueue = dispatch_queue_create("MTNetworkAvailabilityTests.raw", DISPATCH_QUEUE_SERIAL);
    nw_path_monitor_t raw = nw_path_monitor_create();
    nw_path_monitor_set_queue(raw, rawQueue);
    nw_path_monitor_set_update_handler(raw, ^(__unused nw_path_t path) {
        rawCount += 1;
    });
    nw_path_monitor_start(raw);

    MTNetworkPathHub *hub = [[MTNetworkPathHub alloc] initWithSettleInterval:1.0 followsSystemPath:true];
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    NS_VALID_UNTIL_END_OF_SCOPE MTNetworkAvailability *availability = [self availabilityOn:hub delegate:delegate];
    __block MTNetworkPathState published = MTNetworkPathStateAssumedAtStart();
    __block NSUInteger hubCount = 0;
    void (^read)(NSUInteger *, NSUInteger *) = ^(NSUInteger *hubValue, NSUInteger *rawValue) {
        [hub inspect:^(__unused bool monitorRunning, __unused NSUInteger instanceCount, __unused bool hasPublished, MTNetworkPathState state, NSUInteger observedCount) {
            hubCount = observedCount;
            published = state;
        }];
        dispatch_sync(rawQueue, ^{
            *rawValue = rawCount;
        });
        *hubValue = hubCount;
    };
    // One edge of the window: both counts, taken once neither has moved for 0.3 s. The two monitors get each system
    // update on queues of their own, one a few milliseconds after the other. Read in that gap, the update would fall
    // inside the window for one count and outside it for the other, and the hub could seem to get one update more
    // than the plain monitor (with either read order: whichever monitor the system serves first). This test runs in
    // the pre-push hook and must not fail by chance. With both counts still around the read, every update falls on
    // the same side of the edge for both, so the comparison stays exact, and a 5 s poll coming back (one update more
    // in the window) still fails it, which a slack of 1 would let through. If the counts do not hold still within 10
    // tries (updates more often than every 0.3 s for 3 s), that edge allows the hub one update of slack.
    bool (^settledRead)(NSUInteger *, NSUInteger *) = ^bool(NSUInteger *hubValue, NSUInteger *rawValue) {
        for (int attempt = 0; attempt < 10; attempt++) {
            NSUInteger hubFirst = 0;
            NSUInteger rawFirst = 0;
            read(&hubFirst, &rawFirst);
            MTNetworkAvailabilityTestsSpin(0.3);
            read(hubValue, rawValue);
            if (*hubValue == hubFirst && *rawValue == rawFirst) {
                return true;
            }
        }
        return false;
    };
    NSUInteger hubBefore = 0;
    NSUInteger rawBefore = 0;
    XCTAssertTrue(MTNetworkAvailabilityTestsWaitUntil(5.0, ^bool{
        NSUInteger hubValue = 0;
        NSUInteger rawValue = 0;
        read(&hubValue, &rawValue);
        return hubValue >= 1 && rawValue >= 1;
    }));
    MTNetworkAvailabilityTestsSpin(0.2);
    bool startSettled = settledRead(&hubBefore, &rawBefore);
    NSDate *windowStart = [NSDate date];
    MTNetworkAvailabilityTestsSpin(5.5);
    NSUInteger hubAfter = 0;
    NSUInteger rawAfter = 0;
    bool endSettled = settledRead(&hubAfter, &rawAfter);
    NSTimeInterval window = -[windowStart timeIntervalSinceNow];
    nw_path_monitor_cancel(raw);
    NSUInteger slack = (startSettled ? 0 : 1) + (endSettled ? 0 : 1);
    NSLog(@"MTNetworkAvailability: path %@; in %.1f s the hub got %lu path updates, a plain monitor %lu (slack %lu)", MTNetworkPathStateDescription(published), window, (unsigned long)(hubAfter - hubBefore), (unsigned long)(rawAfter - rawBefore), (unsigned long)slack);
    XCTAssertLessThanOrEqual(hubAfter - hubBefore, rawAfter - rawBefore + slack);
    if (published.available) {
        XCTAssertEqualObjects(delegate.calls, @[], @"updates that change nothing the state shows are not reported");
    } else {
        XCTAssertEqualObjects(delegate.calls, @[@false], @"an offline host is reported once");
    }
    XCTAssertFalse([MTNetworkAvailability instancesRespondToSelector:NSSelectorFromString(@"updateFlags:")]);
}

- (void)testTheSharedHubIsTheDefault {
    MTNetworkAvailabilityTestsDelegate *delegate = [[MTNetworkAvailabilityTestsDelegate alloc] init];
    MTNetworkAvailability *availability = [[MTNetworkAvailability alloc] initWithDelegate:delegate];
    XCTAssertEqual([availability valueForKey:@"pathHub"], [MTNetworkPathHub shared]);
}

@end
