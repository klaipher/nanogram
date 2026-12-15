#import <MtProtoKit/MTNetworkUsageManager.h>

#include <sys/mman.h>
#include <sys/file.h>
#import <objc/message.h>
#import <os/lock.h>

#import <MtProtoKit/MTNetworkUsageCalculationInfo.h>
#import <MtProtoKit/MTSignal.h>
#import <MtProtoKit/MTTimer.h>
#import <MtProtoKit/MTQueue.h>
#import <MtProtoKit/MTAtomic.h>

static int offsetForInterface(MTNetworkUsageCalculationInfo *info, MTNetworkUsageManagerInterface interface, bool incoming) {
    switch (interface) {
        case MTNetworkUsageManagerInterfaceWWAN:
            if (incoming) {
                return info.incomingWWANKey * 8;
            } else {
                return info.outgoingWWANKey * 8;
            }
        case MTNetworkUsageManagerInterfaceOther:
            if (incoming) {
                return info.incomingOtherKey * 8;
            } else {
                return info.outgoingOtherKey * 8;
            }
    }
}

// Counters are rewritten at most this often while the app is in the foreground: every sync dirties a 16 KB page, and a
// sync after every second of traffic was up to 16 KB/s of file writes (r1215 device profile). In the background and in
// an app extension (which get no UIApplication notifications and may be suspended or killed at any time) the old 1 s
// window stays. Reads, resets, the app entering the background and its termination flush at once.
static const NSTimeInterval MTNetworkUsageForegroundSyncDelay = 30.0;
static const NSTimeInterval MTNetworkUsageShortSyncDelay = 1.0;

// Traffic is counted by many manager instances (one per socket, per Rust session, per connection, one in Network) that
// share one file. Pending bytes live in one process-wide store per file path, so a read or a reset through any instance
// flushes everybody's bytes first. Lock order: the file lock, then the pending lock. The file lock also covers the
// flock(2) on the file, because the notification service extension writes the same file.
static os_unfair_lock MTNetworkUsagePendingLock = OS_UNFAIR_LOCK_INIT;
// path -> (byte offset in the file -> bytes not written yet)
static NSMutableDictionary<NSString *, NSMutableDictionary<NSNumber *, NSNumber *> *> *MTNetworkUsagePending() {
    static NSMutableDictionary *pending = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pending = [[NSMutableDictionary alloc] init];
    });
    return pending;
}
static bool MTNetworkUsageIsInBackground = false;

static NSLock *MTNetworkUsageFileLock() {
    static NSLock *lock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSLock alloc] init];
    });
    return lock;
}

static void MTNetworkUsageAddPending(NSString *path, off_t offset, int64_t bytes) {
    os_unfair_lock_lock(&MTNetworkUsagePendingLock);
    NSMutableDictionary<NSNumber *, NSNumber *> *forPath = MTNetworkUsagePending()[path];
    if (forPath == nil) {
        forPath = [[NSMutableDictionary alloc] init];
        MTNetworkUsagePending()[path] = forPath;
    }
    forPath[@(offset)] = @([forPath[@(offset)] longLongValue] + bytes);
    os_unfair_lock_unlock(&MTNetworkUsagePendingLock);
}

// The file lock must be held.
static void MTNetworkUsageFlushPathLocked(NSString *path) {
    os_unfair_lock_lock(&MTNetworkUsagePendingLock);
    NSDictionary<NSNumber *, NSNumber *> *taken = MTNetworkUsagePending()[path];
    [MTNetworkUsagePending() removeObjectForKey:path];
    os_unfair_lock_unlock(&MTNetworkUsagePendingLock);
    if (taken.count == 0) {
        return;
    }
    int32_t fd = open([path UTF8String], O_RDWR | O_CREAT, S_IRUSR | S_IWUSR);
    if (fd >= 0) {
        flock(fd, LOCK_EX);
        [taken enumerateKeysAndObjectsUsingBlock:^(NSNumber *nOffset, NSNumber *nValue, __unused BOOL *stop) {
            off_t offset = (off_t)[nOffset longLongValue];
            int64_t currentValue = 0;
            pread(fd, &currentValue, 8, offset);
            currentValue += [nValue longLongValue];
            pwrite(fd, &currentValue, 8, offset);
        }];
        flock(fd, LOCK_UN);
        close(fd);
    }
}

static void MTNetworkUsageFlushPath(NSString *path) {
    NSLock *lock = MTNetworkUsageFileLock();
    [lock lock];
    MTNetworkUsageFlushPathLocked(path);
    [lock unlock];
}

static void MTNetworkUsageFlushAll() {
    NSLock *lock = MTNetworkUsageFileLock();
    [lock lock];
    os_unfair_lock_lock(&MTNetworkUsagePendingLock);
    NSArray<NSString *> *paths = [MTNetworkUsagePending() allKeys];
    os_unfair_lock_unlock(&MTNetworkUsagePendingLock);
    for (NSString *path in paths) {
        MTNetworkUsageFlushPathLocked(path);
    }
    [lock unlock];
}

static bool MTNetworkUsageIsExtension() {
    static bool result = false;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        result = [[[NSBundle mainBundle] bundlePath] hasSuffix:@".appex"];
    });
    return result;
}

static NSTimeInterval MTNetworkUsageSyncDelay() {
    if (MTNetworkUsageIsExtension()) {
        return MTNetworkUsageShortSyncDelay;
    }
    os_unfair_lock_lock(&MTNetworkUsagePendingLock);
    bool isInBackground = MTNetworkUsageIsInBackground;
    os_unfair_lock_unlock(&MTNetworkUsagePendingLock);
    return isInBackground ? MTNetworkUsageShortSyncDelay : MTNetworkUsageForegroundSyncDelay;
}

static void MTNetworkUsageSetInBackground(bool value) {
    os_unfair_lock_lock(&MTNetworkUsagePendingLock);
    MTNetworkUsageIsInBackground = value;
    os_unfair_lock_unlock(&MTNetworkUsagePendingLock);
}

// Registered once. Names are strings so one file serves iOS and macOS (a name the platform never posts does nothing).
// The handlers run on the posting thread and finish before it returns: a terminating process gets no second chance.
static void MTNetworkUsageInstallLifecycleObservers() {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserverForName:@"UIApplicationDidEnterBackgroundNotification" object:nil queue:nil usingBlock:^(__unused NSNotification *notification) {
            MTNetworkUsageSetInBackground(true);
            MTNetworkUsageFlushAll();
        }];
        [center addObserverForName:@"UIApplicationWillEnterForegroundNotification" object:nil queue:nil usingBlock:^(__unused NSNotification *notification) {
            MTNetworkUsageSetInBackground(false);
        }];
        for (NSString *name in @[@"UIApplicationWillTerminateNotification", @"NSApplicationWillTerminateNotification"]) {
            [center addObserverForName:name object:nil queue:nil usingBlock:^(__unused NSNotification *notification) {
                MTNetworkUsageFlushAll();
            }];
        }
        // An app launched into the background (push, background fetch) posts no DidEnterBackground.
        dispatch_async(dispatch_get_main_queue(), ^{
            Class applicationClass = NSClassFromString(@"UIApplication");
            if (applicationClass != nil && !MTNetworkUsageIsExtension()) {
                id application = ((id (*)(id, SEL))objc_msgSend)(applicationClass, NSSelectorFromString(@"sharedApplication"));
                if (application != nil) {
                    NSInteger state = ((NSInteger (*)(id, SEL))objc_msgSend)(application, NSSelectorFromString(@"applicationState"));
                    if (state == 2) {
                        MTNetworkUsageSetInBackground(true);
                    }
                }
            }
        });
    });
}

@interface MTNetworkUsageManagerImpl : NSObject {
    MTQueue *_queue;
    MTNetworkUsageCalculationInfo *_info;
    MTTimer *_timer;
    NSTimeInterval _timerDelay;
}

@end

@implementation MTNetworkUsageManagerImpl

- (instancetype)initWithQueue:(MTQueue *)queue info:(MTNetworkUsageCalculationInfo *)info {
    self = [super init];
    if (self != nil) {
        _queue = queue;
        _info = info;
        MTNetworkUsageInstallLifecycleObservers();
    }
    return self;
}

- (void)dealloc {
    [self sync];
}

- (void)scheduleSync {
    NSTimeInterval delay = MTNetworkUsageSyncDelay();
    // A timer armed in the foreground (30 s) must not outlive the switch to the background (1 s window): re-arm it.
    if (_timer != nil && _timerDelay > delay) {
        [_timer invalidate];
        _timer = nil;
    }
    if (_timer == nil) {
        __weak MTNetworkUsageManagerImpl *weakSelf = self;
        _timerDelay = delay;
        _timer = [[MTTimer alloc] initWithTimeout:delay repeat:false completion:^{
            __strong MTNetworkUsageManagerImpl *strongSelf = weakSelf;
            [strongSelf sync];
        } queue:_queue.nativeQueue];
        [_timer start];
    }
}

// Writes the bytes every instance of this file has pending.
- (void)sync {
    [_timer invalidate];
    _timer = nil;
    MTNetworkUsageFlushPath(_info.filePath);
}

- (void)addIncomingBytes:(NSUInteger)incomingBytes interface:(MTNetworkUsageManagerInterface)interface {
    MTNetworkUsageAddPending(_info.filePath, offsetForInterface(_info, interface, true), (int64_t)incomingBytes);
    [self scheduleSync];
}

- (void)addOutgoingBytes:(NSUInteger)outgoingBytes interface:(MTNetworkUsageManagerInterface)interface {
    MTNetworkUsageAddPending(_info.filePath, offsetForInterface(_info, interface, false), (int64_t)outgoingBytes);
    [self scheduleSync];
}

- (void)resetKeys:(NSArray<NSNumber *> *)keys setKeys:(NSDictionary<NSNumber *, NSNumber *> *)setKeys completion:(void (^)())completion {
    [_timer invalidate];
    _timer = nil;
    NSLock *lock = MTNetworkUsageFileLock();
    [lock lock];
    // Everybody's pending bytes first, so none of them is added on top of the reset values later.
    MTNetworkUsageFlushPathLocked(_info.filePath);
    int32_t fd = open([_info.filePath UTF8String], O_RDWR | O_CREAT, S_IRUSR | S_IWUSR);
    if (fd >= 0) {
        flock(fd, LOCK_EX);
        for (NSNumber *nKey in keys) {
            int64_t currentValue = 0;
            pwrite(fd, &currentValue, 8, (off_t)[nKey intValue] * 8);
        }
        [setKeys enumerateKeysAndObjectsUsingBlock:^(NSNumber *nKey, NSNumber *nValue, __unused BOOL *stop) {
            int64_t currentValue = [nValue longLongValue];
            pwrite(fd, &currentValue, 8, (off_t)[nKey intValue] * 8);
        }];
        flock(fd, LOCK_UN);
        close(fd);
    }
    [lock unlock];
    if (completion) {
        completion();
    }
}

- (NSDictionary *)currentStatsForKeys:(NSArray<NSNumber *> *)keys {
    NSMutableDictionary *result = [[NSMutableDictionary alloc] init];
    [_timer invalidate];
    _timer = nil;
    NSLock *lock = MTNetworkUsageFileLock();
    [lock lock];
    MTNetworkUsageFlushPathLocked(_info.filePath);
    int32_t fd = open([_info.filePath UTF8String], O_RDWR | O_CREAT, S_IRUSR | S_IWUSR);
    if (fd >= 0) {
        flock(fd, LOCK_SH);
        for (NSNumber *nKey in keys) {
            int64_t currentValue = 0;
            pread(fd, &currentValue, 8, (off_t)[nKey intValue] * 8);
            result[nKey] = @(currentValue);
        }
        flock(fd, LOCK_UN);
        close(fd);
    }
    [lock unlock];
    return result;
}

@end

@interface MTNetworkUsageManagerImplHolder: NSObject

@property (nonatomic) void *impl;
@property (nonatomic) bool deallocated;

@end

@implementation MTNetworkUsageManagerImplHolder

@end

@interface MTNetworkUsageManager () {
    MTQueue *_queue;
    MTAtomic *_holder;
}

@end

@implementation MTNetworkUsageManager

- (instancetype)initWithInfo:(MTNetworkUsageCalculationInfo *)info {
    self = [super init];
    if (self != nil) {
        _queue = [[MTQueue alloc] init];
        _holder = [[MTAtomic alloc] initWithValue:[[MTNetworkUsageManagerImplHolder alloc] init]];
        [_queue dispatchOnQueue:^{
            [_holder with:^id (MTNetworkUsageManagerImplHolder *holder) {
                if (!holder.deallocated) {
                    holder.impl = (void *)CFBridgingRetain([[MTNetworkUsageManagerImpl alloc] initWithQueue:_queue info:info]);
                }
                return nil;
            }];
        }];
    }
    return self;
}

- (void)dealloc {
    MTAtomic *holder = _holder;
    [holder with:^id (MTNetworkUsageManagerImplHolder *holder) {
        holder.deallocated = true;
        return nil;
    }];
    [_queue dispatchOnQueue:^{
        __block void *impl = nil;
        [holder with:^id (MTNetworkUsageManagerImplHolder *holder) {
            impl = holder.impl;
            holder.impl = nil;
            return nil;
        }];
        CFBridgingRelease(impl);
    }];
}

- (void)with:(void (^)(MTNetworkUsageManagerImpl *))f {
    [_queue dispatchOnQueue:^{
        __block __strong MTNetworkUsageManagerImpl *impl = nil;
        [_holder with:^id (MTNetworkUsageManagerImplHolder *holder) {
            impl = (__bridge MTNetworkUsageManagerImpl *)holder.impl;
            return nil;
        }];
        f(impl);
    }];
}

- (void)addIncomingBytes:(NSUInteger)incomingBytes interface:(MTNetworkUsageManagerInterface)interface {
    [self with:^(MTNetworkUsageManagerImpl *impl) {
        [impl addIncomingBytes:incomingBytes interface:interface];
    }];
}

- (void)addOutgoingBytes:(NSUInteger)outgoingBytes interface:(MTNetworkUsageManagerInterface)interface {
    [self with:^(MTNetworkUsageManagerImpl *impl) {
        [impl addOutgoingBytes:outgoingBytes interface:interface];
    }];
}

- (void)resetKeys:(NSArray<NSNumber *> *)keys setKeys:(NSDictionary<NSNumber *, NSNumber *> *)setKeys completion:(void (^)())completion {
    [self with:^(MTNetworkUsageManagerImpl *impl) {
        [impl resetKeys:keys setKeys:setKeys completion:completion];
    }];
}

- (MTSignal *)currentStatsForKeys:(NSArray<NSNumber *> *)keys {
    return [[MTSignal alloc] initWithGenerator:^id<MTDisposable>(MTSubscriber *subscriber) {
        [self with:^(MTNetworkUsageManagerImpl *impl) {
            NSDictionary *result = [impl currentStatsForKeys:keys];
            [subscriber putNext:result];
            [subscriber putCompletion];
        }];
        return nil;
    }];
}

@end
