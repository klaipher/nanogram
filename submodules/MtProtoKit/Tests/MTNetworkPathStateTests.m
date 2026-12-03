#import <XCTest/XCTest.h>

#import "MTNetworkPathState.h"

static MTNetworkPathState MTNetworkPathStateTestsState(MTNetworkPathStatus status, bool wifi, bool cellular, bool wired, bool other) {
    MTNetworkPathState state = MTNetworkPathStateAssumedAtStart();
    bool valid = MTNetworkPathStateMake(status, wifi, cellular, wired, other, &state);
    NSCAssert(valid, @"a valid status");
    (void)valid;
    return state;
}

static MTNetworkPathState MTNetworkPathStateTestsWifi(void) {
    return MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfied, true, false, false, false);
}

static MTNetworkPathState MTNetworkPathStateTestsCellular(void) {
    return MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfied, false, true, false, false);
}

static MTNetworkPathState MTNetworkPathStateTestsWired(void) {
    return MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfied, false, false, true, false);
}

static MTNetworkPathState MTNetworkPathStateTestsWifiVpn(void) {
    return MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfied, true, false, false, true);
}

static MTNetworkPathState MTNetworkPathStateTestsOffline(void) {
    return MTNetworkPathStateTestsState(MTNetworkPathStatusUnsatisfied, false, false, false, false);
}

@interface MTNetworkPathStateTests : XCTestCase
@end

@implementation MTNetworkPathStateTests

#pragma mark - Path to state

- (void)testASatisfiedPathIsAvailableOnItsLink {
    MTNetworkPathState wifi = MTNetworkPathStateTestsWifi();
    XCTAssertTrue(wifi.available);
    XCTAssertEqual(wifi.interface, MTNetworkPathInterfaceWifi);
    XCTAssertFalse(wifi.tunnel);
    XCTAssertEqual(MTNetworkPathStateTestsCellular().interface, MTNetworkPathInterfaceCellular);
    XCTAssertEqual(MTNetworkPathStateTestsWired().interface, MTNetworkPathInterfaceWired);
    MTNetworkPathState other = MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfied, false, false, false, true);
    XCTAssertTrue(other.available);
    XCTAssertEqual(other.interface, MTNetworkPathInterfaceOther);
    XCTAssertFalse(other.tunnel, @"a link of type other with nothing under it is the link itself, not a VPN");
}

- (void)testAVpnIsATunnelOverThePhysicalLink {
    // nw_path_uses_interface_type counts both the VPN's interface (other) and the link it forwards through.
    MTNetworkPathState wifiVpn = MTNetworkPathStateTestsWifiVpn();
    XCTAssertTrue(wifiVpn.available);
    XCTAssertEqual(wifiVpn.interface, MTNetworkPathInterfaceWifi);
    XCTAssertTrue(wifiVpn.tunnel);
    MTNetworkPathState cellularVpn = MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfied, false, true, false, true);
    XCTAssertEqual(cellularVpn.interface, MTNetworkPathInterfaceCellular);
    XCTAssertTrue(cellularVpn.tunnel);
}

- (void)testAPathThatAConnectionBringsUpIsAvailable {
    // Satisfiable: a VPN on demand (or another attachment) comes up when a connection is attempted. Treating it
    // as unusable would leave the app waiting for a network that only its own connection starts.
    MTNetworkPathState onDemand = MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfiable, true, false, false, true);
    XCTAssertTrue(onDemand.available);
    XCTAssertEqual(onDemand.interface, MTNetworkPathInterfaceWifi);
}

- (void)testAnUnsatisfiedPathIsUnavailableWhateverItsLink {
    MTNetworkPathState offline = MTNetworkPathStateTestsOffline();
    XCTAssertFalse(offline.available);
    XCTAssertEqual(offline.interface, MTNetworkPathInterfaceNone);
    XCTAssertFalse(offline.tunnel);
    // Cellular data turned off for the app, or a captive Wi-Fi: unsatisfied although an interface is there.
    MTNetworkPathState denied = MTNetworkPathStateTestsState(MTNetworkPathStatusUnsatisfied, true, true, false, true);
    XCTAssertTrue(MTNetworkPathStateEqual(denied, offline), @"offline states do not differ by link, so nothing changes while offline");
}

- (void)testAnInvalidPathCarriesNoState {
    MTNetworkPathState state = MTNetworkPathStateTestsWifi();
    XCTAssertFalse(MTNetworkPathStateMake(MTNetworkPathStatusInvalid, true, false, false, false, &state));
    XCTAssertFalse(MTNetworkPathStateMake((MTNetworkPathStatus)7, true, false, false, false, &state));
    XCTAssertTrue(MTNetworkPathStateEqual(state, MTNetworkPathStateTestsWifi()), @"left as it was");
}

- (void)testAPathOnWifiAndCellularCountsAsCellular {
    // As TelegramCore's Reachability.networkType decides it.
    XCTAssertEqual(MTNetworkPathStateTestsState(MTNetworkPathStatusSatisfied, true, true, false, false).interface, MTNetworkPathInterfaceCellular);
}

- (void)testDescriptions {
    XCTAssertEqualObjects(MTNetworkPathStateDescription(MTNetworkPathStateTestsOffline()), @"-");
    XCTAssertEqualObjects(MTNetworkPathStateDescription(MTNetworkPathStateTestsWifi()), @"+wifi");
    XCTAssertEqualObjects(MTNetworkPathStateDescription(MTNetworkPathStateTestsWifiVpn()), @"+wifi+vpn");
    XCTAssertEqualObjects(MTNetworkPathStateDescription(MTNetworkPathStateAssumedAtStart()), @"+unknown");
}

#pragma mark - When a delegate is told

- (void)testTheFirstUsablePathIsNotNewsWhateverItsLink {
    // Upstream told a new instance on cellular "available" (its start state was Wi-Fi), so a transport created on
    // cellular dropped its connection right away. A usable first path keeps the start assumption.
    MTNetworkPathState start = MTNetworkPathStateAssumedAtStart();
    XCTAssertFalse(MTNetworkPathStateNeedsNotification(start, MTNetworkPathStateTestsWifi()));
    XCTAssertFalse(MTNetworkPathStateNeedsNotification(start, MTNetworkPathStateTestsCellular()));
    XCTAssertFalse(MTNetworkPathStateNeedsNotification(start, MTNetworkPathStateTestsWifiVpn()));
}

- (void)testAFirstPathWithoutANetworkIsNews {
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateAssumedAtStart(), MTNetworkPathStateTestsOffline()));
}

- (void)testLosingAndRegainingTheNetworkIsNews {
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsWifi(), MTNetworkPathStateTestsOffline()));
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsOffline(), MTNetworkPathStateTestsWifi()));
}

- (void)testALinkChangeWithTheNetworkUpIsNews {
    // The "network changed" signal: transports drop the connection on the old link and redial.
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsWifi(), MTNetworkPathStateTestsCellular()));
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsCellular(), MTNetworkPathStateTestsWifi()));
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsWired(), MTNetworkPathStateTestsWifi()));
}

- (void)testAVpnComingOrGoingIsNews {
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsWifi(), MTNetworkPathStateTestsWifiVpn()));
    XCTAssertTrue(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsWifiVpn(), MTNetworkPathStateTestsWifi()));
}

- (void)testTheSameStateIsNotNews {
    XCTAssertFalse(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsWifi(), MTNetworkPathStateTestsWifi()));
    XCTAssertFalse(MTNetworkPathStateNeedsNotification(MTNetworkPathStateTestsOffline(), MTNetworkPathStateTestsOffline()));
}

#pragma mark - Settling

- (void)testTheFirstPathIsPublishedAtOnce {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = -1.0;
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.0, &deadline));
    XCTAssertEqual(deadline, 0.0);
    XCTAssertTrue(settler.hasPublished);
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsCellular()));
}

- (void)testAvailabilityChangesArePublishedAtOnceEvenInABurst {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline));
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsOffline(), 100.1, &deadline));
    XCTAssertEqual(deadline, 0.0);
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.2, &deadline));
    XCTAssertEqual(deadline, 0.0);
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsCellular()));
}

- (void)testALinkChangeAfterTheIntervalIsPublishedAtOnce {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline);
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 101.0, &deadline));
    XCTAssertEqual(deadline, 0.0);
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 160.0, &deadline));
}

- (void)testALinkChangeWithinTheIntervalWaitsForItsEnd {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline);
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.3, &deadline));
    XCTAssertEqualWithAccuracy(deadline, 101.0, 1e-9);
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsWifi()), @"instances still have the old state");
    double next = -1.0;
    XCTAssertTrue(MTNetworkPathSettlerDeadlineReached(&settler, 101.0, &next));
    XCTAssertEqual(next, 0.0);
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsCellular()));
    XCTAssertEqualWithAccuracy(settler.publishedAt, 101.0, 1e-9);
}

- (void)testABurstOfLinkChangesIsPublishedOnceAsItsLastState {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline);
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.2, &deadline));
    XCTAssertEqualWithAccuracy(deadline, 101.0, 1e-9);
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifiVpn(), 100.4, &deadline));
    XCTAssertEqual(deadline, 0.0, @"the running wait keeps its time: one timer per wait");
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWired(), 100.6, &deadline));
    XCTAssertEqual(deadline, 0.0);
    XCTAssertTrue(MTNetworkPathSettlerDeadlineReached(&settler, 101.0, &deadline));
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsWired()));
    // The next change is again within an interval of a publication.
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 101.5, &deadline));
    XCTAssertEqualWithAccuracy(deadline, 102.0, 1e-9);
}

- (void)testAFlapBackWithinTheIntervalIsDropped {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline);
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.2, &deadline));
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.4, &deadline));
    XCTAssertFalse(settler.hasPending);
    XCTAssertFalse(MTNetworkPathSettlerDeadlineReached(&settler, 101.0, &deadline), @"no reconnect for a link that came back");
    XCTAssertEqual(deadline, 0.0);
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsWifi()));
}

- (void)testLosingTheNetworkDuringAWaitIsPublishedAtOnceAndEndsTheWait {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline);
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.2, &deadline);
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsOffline(), 100.4, &deadline));
    XCTAssertFalse(settler.hasPending);
    XCTAssertFalse(MTNetworkPathSettlerDeadlineReached(&settler, 101.0, &deadline));
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsOffline()));
}

- (void)testAnEarlyDeadlineChangesNothingAndNamesTheTimeAgain {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline);
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.2, &deadline);
    double next = 0.0;
    XCTAssertFalse(MTNetworkPathSettlerDeadlineReached(&settler, 100.5, &next));
    XCTAssertEqualWithAccuracy(next, 101.0, 1e-9);
    XCTAssertTrue(settler.hasPending);
    // A timer that wakes a hair early (nanosecond rounding) still counts.
    XCTAssertTrue(MTNetworkPathSettlerDeadlineReached(&settler, 101.0 - 0.0005, &next));
    XCTAssertTrue(MTNetworkPathStateEqual(settler.published, MTNetworkPathStateTestsCellular()));
}

- (void)testAZeroIntervalPublishesEveryChange {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(0.0);
    double deadline = 0.0;
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline));
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsCellular(), 100.0, &deadline));
    XCTAssertTrue(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline));
    XCTAssertEqual(deadline, 0.0);
}

- (void)testAnUnchangedPathPublishesNothing {
    MTNetworkPathSettler settler = MTNetworkPathSettlerMake(1.0);
    double deadline = 0.0;
    MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.0, &deadline);
    // nw_path_monitor also reports changes this state does not show (DNS, expensive, constrained, gateways).
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 100.1, &deadline));
    XCTAssertFalse(MTNetworkPathSettlerObserve(&settler, MTNetworkPathStateTestsWifi(), 200.0, &deadline));
    XCTAssertEqual(deadline, 0.0);
    XCTAssertEqualWithAccuracy(settler.publishedAt, 100.0, 1e-9);
}

@end
