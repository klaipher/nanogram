//
//  ASCGImageBuffer.mm
//  Texture
//
//  Copyright (c) Pinterest, Inc.  All rights reserved.
//  Licensed under Apache 2.0: http://www.apache.org/licenses/LICENSE-2.0
//

#import <AsyncDisplayKit/ASCGImageBuffer.h>

#import <atomic>
#import <sys/mman.h>
#import <mach/mach_init.h>
#import <mach/vm_map.h>
#import <mach/vm_statistics.h>
#import <execinfo.h>
#import <dlfcn.h>
#import <os/lock.h>

static const NSInteger kBucketCount = 6;
static std::atomic<int64_t> gLiveCounts[kBucketCount];
static std::atomic<int64_t> gLiveBytes[kBucketCount];

static NSInteger ASCGImageBufferBucketForLength(NSUInteger length)
{
  if (length <= 16384) return 0;
  if (length <= 24576) return 1;
  if (length <= 28672) return 2;
  if (length <= 65536) return 3;
  if (length <= 131072) return 4;
  return 5;
}

static void ASCGImageBufferCount(NSUInteger length, int64_t sign)
{
  NSInteger bucket = ASCGImageBufferBucketForLength(length);
  gLiveCounts[bucket].fetch_add(sign, std::memory_order_relaxed);
  gLiveBytes[bucket].fetch_add(sign * (int64_t)length, std::memory_order_relaxed);
}

// Who allocates the buffers that stay alive (the r1215 report: 25 600 and 16 384 byte buffers piling up at ~24 a
// second in one chat, while the animation renderer frees all of its frames). One in kSiteSampleEvery buffers of 12-28 KB
// records its call stack; a site counts its sampled buffers that are still alive. The memory log prints the sites
// holding the most, as image+offset frames to symbolize with the build's dSYM.
static const int kSiteFrames = 16;
static const int kSiteSkipFrames = 2;
static const int kMaxSites = 64;
static const uint32_t kSiteSampleEvery = 8;

typedef struct {
  uint64_t hash;
  NSUInteger length;
  void *frames[kSiteFrames];
  int frameCount;
  int64_t live;
  int64_t total;
} ASCGImageBufferSite;

static ASCGImageBufferSite gSites[kMaxSites];
static int gSiteCount = 0;
static os_unfair_lock gSitesLock = OS_UNFAIR_LOCK_INIT;
static std::atomic<uint32_t> gSiteSampleCounter;

static int ASCGImageBufferSampleSite(NSUInteger length)
{
  if (length < 12288 || length > 28672) {
    return -1;
  }
  if (gSiteSampleCounter.fetch_add(1, std::memory_order_relaxed) % kSiteSampleEvery != 0) {
    return -1;
  }
  void *raw[kSiteFrames + kSiteSkipFrames];
  int rawCount = backtrace(raw, kSiteFrames + kSiteSkipFrames);
  int frameCount = rawCount > kSiteSkipFrames ? rawCount - kSiteSkipFrames : 0;
  uint64_t hash = 1469598103934665603ULL ^ (uint64_t)length;
  for (int i = 0; i < frameCount; i++) {
    hash = (hash ^ (uint64_t)(uintptr_t)raw[kSiteSkipFrames + i]) * 1099511628211ULL;
  }
  int index = -1;
  os_unfair_lock_lock(&gSitesLock);
  for (int i = 0; i < gSiteCount; i++) {
    if (gSites[i].hash == hash && gSites[i].length == length) {
      index = i;
      break;
    }
  }
  if (index < 0 && gSiteCount < kMaxSites) {
    index = gSiteCount;
    gSiteCount += 1;
  } else if (index < 0) {
    // The table is full: a site with no live buffer left is reused (no buffer holds its index), so a leak that starts
    // late in a long session still gets a slot.
    for (int i = 0; i < gSiteCount; i++) {
      if (gSites[i].live == 0) {
        index = i;
        break;
      }
    }
  }
  if (index >= 0 && (gSites[index].hash != hash || gSites[index].length != length || gSites[index].total == 0)) {
    ASCGImageBufferSite *site = &gSites[index];
    site->total = 0;
    site->live = 0;
    site->hash = hash;
    site->length = length;
    site->frameCount = frameCount;
    for (int i = 0; i < frameCount; i++) {
      site->frames[i] = raw[kSiteSkipFrames + i];
    }
  }
  if (index >= 0) {
    gSites[index].live += 1;
    gSites[index].total += 1;
  }
  os_unfair_lock_unlock(&gSitesLock);
  return index;
}

static void ASCGImageBufferReleaseSite(int index)
{
  if (index < 0) {
    return;
  }
  os_unfair_lock_lock(&gSitesLock);
  gSites[index].live -= 1;
  os_unfair_lock_unlock(&gSitesLock);
}

static NSString *ASCGImageBufferDescribeFrame(void *address)
{
  Dl_info info;
  if (dladdr(address, &info) == 0 || info.dli_fname == NULL) {
    return [NSString stringWithFormat:@"%p", address];
  }
  const char *slash = strrchr(info.dli_fname, '/');
  const char *image = slash ? slash + 1 : info.dli_fname;
  uintptr_t offset = (uintptr_t)address - (uintptr_t)info.dli_fbase;
  if (info.dli_sname != NULL) {
    return [NSString stringWithFormat:@"%s+0x%lx(%s)", image, (unsigned long)offset, info.dli_sname];
  }
  return [NSString stringWithFormat:@"%s+0x%lx", image, (unsigned long)offset];
}

NSString *ASCGImageBufferTopSites(NSInteger maxSites, int64_t minSampledLive)
{
  ASCGImageBufferSite copy[kMaxSites];
  int count = 0;
  os_unfair_lock_lock(&gSitesLock);
  for (int i = 0; i < gSiteCount; i++) {
    if (gSites[i].live >= minSampledLive && gSites[i].live > 0) {
      copy[count] = gSites[i];
      count += 1;
    }
  }
  os_unfair_lock_unlock(&gSitesLock);
  // The few holding the most, largest first.
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  for (NSInteger n = 0; n < maxSites; n++) {
    int best = -1;
    for (int i = 0; i < count; i++) {
      if (copy[i].live > 0 && (best < 0 || copy[i].live > copy[best].live)) {
        best = i;
      }
    }
    if (best < 0) {
      break;
    }
    ASCGImageBufferSite site = copy[best];
    copy[best].live = 0;
    NSMutableArray<NSString *> *frames = [NSMutableArray array];
    for (int i = 0; i < site.frameCount; i++) {
      [frames addObject:ASCGImageBufferDescribeFrame(site.frames[i])];
    }
    [lines addObject:[NSString stringWithFormat:@"%luB live~%lld made~%lld at %@", (unsigned long)site.length, (long long)(site.live * kSiteSampleEvery), (long long)(site.total * kSiteSampleEvery), [frames componentsJoinedByString:@" < "]]];
  }
  return [lines componentsJoinedByString:@" | "];
}

BOOL ASCGImageBufferTopSiteAtRank(NSInteger rank, NSUInteger *outLength, int64_t *outSampledLive, int64_t *outSampledMade)
{
  NSUInteger length = 0;
  int64_t live = 0;
  int64_t made = 0;
  if (rank >= 0 && rank < kMaxSites) {
    // The sites by sampled live count, largest first (ties by table order, so the ranking is stable); the one at `rank`.
    bool taken[kMaxSites] = {};
    os_unfair_lock_lock(&gSitesLock);
    for (NSInteger n = 0; n <= rank; n++) {
      int best = -1;
      for (int i = 0; i < gSiteCount; i++) {
        if (!taken[i] && gSites[i].live > 0 && (best < 0 || gSites[i].live > gSites[best].live)) {
          best = i;
        }
      }
      if (best < 0) {
        length = 0;
        live = 0;
        made = 0;
        break;
      }
      taken[best] = true;
      length = gSites[best].length;
      live = gSites[best].live;
      made = gSites[best].total;
    }
    os_unfair_lock_unlock(&gSitesLock);
  }
  if (outLength) {
    *outLength = length;
  }
  if (outSampledLive) {
    *outSampledLive = live;
  }
  if (outSampledMade) {
    *outSampledMade = made;
  }
  return live > 0;
}

BOOL ASCGImageBufferTopSite(NSUInteger *outLength, int64_t *outSampledLive, int64_t *outSampledMade)
{
  return ASCGImageBufferTopSiteAtRank(0, outLength, outSampledLive, outSampledMade);
}

// Watched buffers (the memory log's leak witnesses): a frame that died registers its buffer's bytes, and a later read
// says whether that buffer was freed since, with no reference held to it. Frees check the table only while a watch is
// registered.
static const int kMaxWatches = 64;
static const void *gWatchBytes[kMaxWatches];
static uint8_t gWatchStates[kMaxWatches];
static std::atomic<int> gWatchCount;
static os_unfair_lock gWatchLock = OS_UNFAIR_LOCK_INIT;

NSInteger ASCGImageBufferWatchBytes(const void *bytes)
{
  if (bytes == NULL) {
    return -1;
  }
  NSInteger slot = -1;
  os_unfair_lock_lock(&gWatchLock);
  for (int i = 0; i < kMaxWatches; i++) {
    if (gWatchStates[i] == 0) {
      gWatchStates[i] = 1;
      gWatchBytes[i] = bytes;
      slot = i;
      gWatchCount.fetch_add(1, std::memory_order_relaxed);
      break;
    }
  }
  os_unfair_lock_unlock(&gWatchLock);
  return slot;
}

NSInteger ASCGImageBufferWatchState(NSInteger slot)
{
  if (slot < 0 || slot >= kMaxWatches) {
    return 0;
  }
  os_unfair_lock_lock(&gWatchLock);
  NSInteger state = gWatchStates[slot];
  os_unfair_lock_unlock(&gWatchLock);
  return state;
}

void ASCGImageBufferWatchRelease(NSInteger slot)
{
  if (slot < 0 || slot >= kMaxWatches) {
    return;
  }
  os_unfair_lock_lock(&gWatchLock);
  if (gWatchStates[slot] != 0) {
    gWatchStates[slot] = 0;
    gWatchBytes[slot] = NULL;
    gWatchCount.fetch_sub(1, std::memory_order_relaxed);
  }
  os_unfair_lock_unlock(&gWatchLock);
}

static void ASCGImageBufferNoteFreedForWatches(const void *bytes)
{
  if (gWatchCount.load(std::memory_order_relaxed) <= 0) {
    return;
  }
  os_unfair_lock_lock(&gWatchLock);
  for (int i = 0; i < kMaxWatches; i++) {
    // Only a live watch turns freed: the address is reused once freed, and a later buffer there is not the watched one.
    if (gWatchStates[i] == 1 && gWatchBytes[i] == bytes) {
      gWatchStates[i] = 2;
    }
  }
  os_unfair_lock_unlock(&gWatchLock);
}

int64_t ASCGImageBufferSiteSampleEvery(void)
{
  return kSiteSampleEvery;
}

NSInteger ASCGImageBufferBucketCount(void)
{
  return kBucketCount;
}

NSString *ASCGImageBufferBucketName(NSInteger bucket)
{
  switch (bucket) {
    case 0: return @"<=16K";
    case 1: return @"<=24K";
    case 2: return @"<=28K";
    case 3: return @"<=64K";
    case 4: return @"<=128K";
    case 5: return @">128K";
  }
  return @"";
}

void ASCGImageBufferLiveStats(NSInteger bucket, int64_t *outCount, int64_t *outBytes)
{
  int64_t count = 0;
  int64_t bytes = 0;
  if (bucket >= 0 && bucket < kBucketCount) {
    count = gLiveCounts[bucket].load(std::memory_order_relaxed);
    bytes = gLiveBytes[bucket].load(std::memory_order_relaxed);
  }
  if (outCount) {
    *outCount = count;
  }
  if (outBytes) {
    *outBytes = bytes;
  }
}

/**
 * The behavior of this class is modeled on the private function
 * _CGDataProviderCreateWithCopyOfData, which is the function used
 * by CGBitmapContextCreateImage.
 *
 * If the buffer is larger than a page, we use mmap and mark it as
 * read-only when they are finished drawing. Then we wrap the VM
 * in an NSData
 */
@implementation ASCGImageBuffer {
  BOOL _createdData;
  BOOL _isVM;
  NSUInteger _length;
  int _site;
}

- (instancetype)initWithLength:(NSUInteger)length
{
  if (self = [super init]) {
    _site = -1;
    _length = length;
    if (length == 0) {
      return nil;
    }

    _isVM = false;//(length >= vm_page_size);
    if (_isVM) {
      _mutableBytes = mmap(NULL, length, PROT_WRITE | PROT_READ, MAP_ANONYMOUS | MAP_PRIVATE, VM_MAKE_TAG(VM_MEMORY_COREGRAPHICS_DATA), 0);
      if (_mutableBytes == MAP_FAILED) {
        NSAssert(NO, @"Failed to map for CG image data.");
        _isVM = NO;
      }
    }
    
    // Check the VM flag again because we may have failed above.
    if (!_isVM) {
      _mutableBytes = malloc(length);
      if (_mutableBytes == NULL) {
        return nil;
      }
    }
    ASCGImageBufferCount(_length, 1);
    _site = ASCGImageBufferSampleSite(_length);
  }
  return self;
}

- (void)dealloc
{
  if (!_createdData) {
    [ASCGImageBuffer deallocateBuffer:_mutableBytes length:_length isVM:_isVM site:_site];
  }
}

- (CGDataProviderRef)createDataProviderAndInvalidate
{
  NSAssert(!_createdData, @"Should not create data provider from buffer multiple times.");
  _createdData = YES;
  
  // Mark the pages as read-only.
  if (_isVM) {
    __unused kern_return_t result = vm_protect(mach_task_self(), (vm_address_t)_mutableBytes, _length, true, VM_PROT_READ);
    NSAssert(result == noErr, @"Error marking buffer as read-only: %@", [NSError errorWithDomain:NSMachErrorDomain code:result userInfo:nil]);
  }
  
  // Wrap in an NSData
  BOOL isVM = _isVM;
  int site = _site;
  NSData *d = [[NSData alloc] initWithBytesNoCopy:_mutableBytes length:_length deallocator:^(void * _Nonnull bytes, NSUInteger length) {
    [ASCGImageBuffer deallocateBuffer:bytes length:length isVM:isVM site:site];
  }];
  return CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
}

+ (void)deallocateBuffer:(void *)buf length:(NSUInteger)length isVM:(BOOL)isVM site:(int)site
{
  if (isVM) {
    __unused kern_return_t result = vm_deallocate(mach_task_self(), (vm_address_t)buf, length);
    NSAssert(result == noErr, @"Failed to unmap cg image buffer: %@", [NSError errorWithDomain:NSMachErrorDomain code:result userInfo:nil]);
  } else {
    free(buf);
  }
  if (buf != NULL) {
    ASCGImageBufferCount(length, -1);
    ASCGImageBufferReleaseSite(site);
    ASCGImageBufferNoteFreedForWatches(buf);
  }
}

@end
