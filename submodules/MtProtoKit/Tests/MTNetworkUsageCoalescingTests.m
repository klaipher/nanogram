#import <XCTest/XCTest.h>

#import <MtProtoKit/MTNetworkUsageManager.h>
#import <MtProtoKit/MTNetworkUsageCalculationInfo.h>
#import <MtProtoKit/MTSignal.h>

// The usage counters file is rewritten at most every 30 s (it used to be after every second of traffic, a 16 KB page
// each time), and at once when the app goes to the background or terminates.
@interface MTNetworkUsageCoalescingTests : XCTestCase
@end

@implementation MTNetworkUsageCoalescingTests

- (void)setUp {
    // Earlier tests post the background notification; the process-wide state must start in the foreground.
    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationWillEnterForegroundNotification" object:nil];
}

static NSDictionary *MTTestStats(MTNetworkUsageManager *manager, NSArray<NSNumber *> *keys) {
    __block NSDictionary *result = nil;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    [[manager currentStatsForKeys:keys] startWithNext:^(id next) {
        result = next;
        dispatch_semaphore_signal(semaphore);
    }];
    dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    return result;
}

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
    // The adds reach the pending bytes on the manager's queue, so the background flush can land between them; a byte
    // added after it goes out with the background's 1 s window. Wait for both counters, not only the first.
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while ((MTTestCounterAtKey(path, 0) != 100 || MTTestCounterAtKey(path, 3) != 40) && [deadline timeIntervalSinceNow] > 0.0) {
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

- (void)testBackgroundShortensTheWindowAndForegroundRestoresIt {
    NSString *path = [self temporaryPath];
    MTNetworkUsageManager *manager = [self makeManagerWithPath:path];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    [manager addIncomingBytes:11 interface:MTNetworkUsageManagerInterfaceWWAN];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4.0];
    while (MTTestCounterAtKey(path, 0) != 11 && [deadline timeIntervalSinceNow] > 0.0) {
        [NSThread sleepForTimeInterval:0.05];
    }
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 11, @"traffic after the app went to the background is written within about a second");
    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationWillEnterForegroundNotification" object:nil];
    [manager addIncomingBytes:5 interface:MTNetworkUsageManagerInterfaceWWAN];
    [NSThread sleepForTimeInterval:2.0];
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 11, @"back in the foreground the 30 s window applies again");
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testBytesAddedAfterBackgroundDoNotWaitForTheForegroundTimer {
    // RR-01: a manager that armed its 30 s timer in the foreground kept it after the app went to the background.
    NSString *path = [self temporaryPath];
    MTNetworkUsageManager *manager = [self makeManagerWithPath:path];
    [manager addIncomingBytes:100 interface:MTNetworkUsageManagerInterfaceWWAN];
    [NSThread sleepForTimeInterval:0.3];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 100);
    [manager addIncomingBytes:50 interface:MTNetworkUsageManagerInterfaceWWAN];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (MTTestCounterAtKey(path, 0) != 150 && [deadline timeIntervalSinceNow] > 0.0) {
        [NSThread sleepForTimeInterval:0.05];
    }
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 150, @"background traffic is written within about a second, not after the leftover 30 s timer");
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testTerminateFlushesBeforeThePostReturns {
    NSString *path = [self temporaryPath];
    MTNetworkUsageManager *manager = [self makeManagerWithPath:path];
    [manager addIncomingBytes:9 interface:MTNetworkUsageManagerInterfaceWWAN];
    [NSThread sleepForTimeInterval:0.3];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationWillTerminateNotification" object:nil];
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 9, @"synchronous: nothing is left for a queue that never runs");
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testAnotherInstanceSeesPendingBytes {
    NSString *path = [self temporaryPath];
    MTNetworkUsageManager *a = [self makeManagerWithPath:path];
    MTNetworkUsageManager *b = [self makeManagerWithPath:path];
    [a addIncomingBytes:100 interface:MTNetworkUsageManagerInterfaceWWAN];
    [b addOutgoingBytes:7 interface:MTNetworkUsageManagerInterfaceOther];
    [NSThread sleepForTimeInterval:0.3];
    NSDictionary *stats = MTTestStats(b, @[@0, @3]);
    XCTAssertEqualObjects(stats[@0], @100, @"bytes pending in instance A are counted by B's read");
    XCTAssertEqualObjects(stats[@3], @7);
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testResetIsNotFollowedByStaleBytesFromAnotherInstance {
    NSString *path = [self temporaryPath];
    MTNetworkUsageManager *a = [self makeManagerWithPath:path];
    MTNetworkUsageManager *b = [self makeManagerWithPath:path];
    [a addIncomingBytes:100 interface:MTNetworkUsageManagerInterfaceWWAN];
    [NSThread sleepForTimeInterval:0.3];
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    [b resetKeys:@[@0] setKeys:@{} completion:^{
        dispatch_semaphore_signal(semaphore);
    }];
    dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    XCTAssertEqual(MTTestCounterAtKey(path, 0), 0, @"the pre-reset bytes of A were flushed before the reset, not after");
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)testConcurrentFlushesFromManyInstancesLoseNothing {
    NSString *path = [self temporaryPath];
    NSMutableArray *managers = [[NSMutableArray alloc] init];
    for (int i = 0; i < 8; i++) {
        [managers addObject:[self makeManagerWithPath:path]];
    }
    dispatch_group_t group = dispatch_group_create();
    for (MTNetworkUsageManager *manager in managers) {
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            for (int i = 0; i < 50; i++) {
                [manager addIncomingBytes:1 interface:MTNetworkUsageManagerInterfaceWWAN];
                if (i % 10 == 0) {
                    [[NSNotificationCenter defaultCenter] postNotificationName:@"UIApplicationDidEnterBackgroundNotification" object:nil];
                }
            }
        });
    }
    dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    NSDictionary *stats = MTTestStats(managers[0], @[@0]);
    XCTAssertEqualObjects(stats[@0], @400);
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

@end
