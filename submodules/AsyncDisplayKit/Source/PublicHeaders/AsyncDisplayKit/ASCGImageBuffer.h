//
//  ASCGImageBuffer.h
//  Texture
//
//  Copyright (c) Pinterest, Inc.  All rights reserved.
//  Licensed under Apache 2.0: http://www.apache.org/licenses/LICENSE-2.0
//

#import <Foundation/Foundation.h>
#import <AsyncDisplayKit/ASBaseDefines.h>
#import <CoreGraphics/CGDataProvider.h>

NS_ASSUME_NONNULL_BEGIN

/// Live bitmap buffers by size, for the memory log (all of them are malloc blocks, so the heap census sees only their
/// size classes). Buckets: 0 up to 16 KB, 1 up to 24 KB, 2 up to 28 KB, 3 up to 64 KB, 4 up to 128 KB, 5 larger.
AS_EXTERN NSInteger ASCGImageBufferBucketCount(void);

/// Name of a bucket ("<=16K", ...), empty for an unknown one.
AS_EXTERN NSString *ASCGImageBufferBucketName(NSInteger bucket);

/// Buffers alive now in a bucket (created and not yet freed, whether still being drawn into or wrapped by an image)
/// and their total bytes. Two relaxed atomic loads, no lock.
AS_EXTERN void ASCGImageBufferLiveStats(NSInteger bucket, int64_t *_Nullable outCount, int64_t *_Nullable outBytes);

/// The allocation sites holding the most live 12-28 KB buffers, from one buffer in eight sampled at creation: up to
/// `maxSites` sites with at least `minSampledLive` sampled buffers alive, "<length>B live~<n> made~<n> at <frames>",
/// frames as image+offset (symbolize with the build's dSYM), sites separated by " | ". Empty when none qualifies.
AS_EXTERN NSString *ASCGImageBufferTopSites(NSInteger maxSites, int64_t minSampledLive);

/// The site holding the most live sampled buffers (the first one ASCGImageBufferTopSites names): its buffer length and
/// its sampled live and made counts (multiply by the sampling rate, 8, for estimates). NO, and zeros, when no site holds
/// a live buffer.
AS_EXTERN BOOL ASCGImageBufferTopSite(NSUInteger *_Nullable outLength, int64_t *_Nullable outSampledLive, int64_t *_Nullable outSampledMade);

/// The site at `rank` (0 the top one, 1 the second, ...) by live sampled buffers, as ASCGImageBufferTopSite. NO, and
/// zeros, when fewer sites hold a live buffer.
AS_EXTERN BOOL ASCGImageBufferTopSiteAtRank(NSInteger rank, NSUInteger *_Nullable outLength, int64_t *_Nullable outSampledLive, int64_t *_Nullable outSampledMade);

/// Watches the buffer whose bytes start at `bytes` (an ASCGImageBuffer's mutableBytes, while it is alive) without
/// holding it: ASCGImageBufferWatchState says later whether it was freed. A slot (0-63), or -1 when all 64 are in use.
/// Diagnostics for the memory log; a free checks the table only while a slot is in use.
AS_EXTERN NSInteger ASCGImageBufferWatchBytes(const void *bytes);

/// 1 while the watched buffer lives, 2 once it was freed, 0 for a slot not in use.
AS_EXTERN NSInteger ASCGImageBufferWatchState(NSInteger slot);

/// Gives a slot back.
AS_EXTERN void ASCGImageBufferWatchRelease(NSInteger slot);

/// How many buffers one site sample stands for.
AS_EXTERN int64_t ASCGImageBufferSiteSampleEvery(void);

AS_SUBCLASSING_RESTRICTED
@interface ASCGImageBuffer : NSObject

/// Init a zero-filled buffer with the given length.
- (nullable instancetype)initWithLength:(NSUInteger)length;

@property (readonly) void *mutableBytes NS_RETURNS_INNER_POINTER;

/// Don't do any drawing or call any methods after calling this.
- (CGDataProviderRef)createDataProviderAndInvalidate CF_RETURNS_RETAINED;

@end

NS_ASSUME_NONNULL_END
