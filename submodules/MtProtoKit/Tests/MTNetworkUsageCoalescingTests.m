#import <XCTest/XCTest.h>

#import <MtProtoKit/MTNetworkUsageManager.h>
#import <MtProtoKit/MTNetworkUsageCalculationInfo.h>

// The usage counters file is rewritten at most every 30 s (it used to be after every second of traffic, a 16 KB page
// each time), and at once when the app goes to the background or terminates.
@interface MTNetworkUsageCoalescingTests : XCTestCase
@end

@implementation MTNetworkUsageCoalescingTests

static int64_t MTTestCounterAtKey(NSString *path, int key) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    int64_t value = 0;
    if (data.length >= (NSUInteger)(key + 1) * 8) {
        [data getBytes:&value range:NSMakeRange((NSUInteger)key * 8, 8)];
    }
    return value;
}

- (MTNetworkUsageManager *)makeManagerWithPath:(NSString *)path {
    MTNetworkUsageCalculationInfo *info = [[MTNetworkUsageCalculationInfo alloc] initWithFilePath:path incomingWWANKey:0 outgoingWWANKey:1 incomingOtherKey:2 outgoingOtherKey:3];
    return [[MTNetworkUsageManager alloc] initWithInfo:info];
}

- (NSString *)temporaryPath {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"net-stats-%@", [[NSUUID UUID] UUIDString]]];
}

- (void)testTrafficIsNotWrittenAfterOneSecond {
    NSString *path = [self temporaryPath];
    MTNetworkUsageManager *manager = [self makeManagerWithPath:path];
    [manager addIncomingBytes:100 interface:MTNetworkUsageManagerInterfaceWWAN];
    [NSThread sleepForTimeInterval:2.0];
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 0, @"the write waits for the coalescing window");
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testBackgroundFlushesPendingBytes {
    NSString *path = [self temporaryPath];
    MTNetworkUsageManager *manager = [self makeManagerWithPath:path];
    [manager addIncomingBytes:100 interface:MTNetworkUsageManagerInterfaceWWAN];
    [manager addOutgoingBytes:40 interface:MTNetworkUsageManagerInterfaceOther];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (MTTestCounterAtKey(path, 0) != 100 && [deadline timeIntervalSinceNow] > 0.0) {
        [NSThread sleepForTimeInterval:0.05];
    }
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 100);
    XCTAssertEqual(MTTestCounterAtKey(path, 3), 40);
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testDeallocationStillFlushes {
    NSString *path = [self temporaryPath];
    @autoreleasepool {
        MTNetworkUsageManager *manager = [self makeManagerWithPath:path];
        [manager addIncomingBytes:7 interface:MTNetworkUsageManagerInterfaceWWAN];
        manager = nil;
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (MTTestCounterAtKey(path, 0) != 7 && [deadline timeIntervalSinceNow] > 0.0) {
        [NSThread sleepForTimeInterval:0.05];
    }
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 7);
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

@end
