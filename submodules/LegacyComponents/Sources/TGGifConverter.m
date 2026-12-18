#import <LegacyComponents/TGGifConverter.h>

#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const int32_t TGGifTimescale = 600;
static const size_t TGGifMaximumInputSide = 1600;
static const CGFloat TGGifMaximumOutputSide = 720.0;

// Keep the existing input size limit. Bound total work and duration like the Mac converter.
static CGImageSourceRef TGGifCreateSource(NSData *data, CGSize *outputSize) CF_RETURNS_RETAINED;
static CGImageSourceRef TGGifCreateSource(NSData *data, CGSize *outputSize)
{
    const uint8_t *bytes = data.bytes;
    if (data.length < 13 || (memcmp(bytes, "GIF87a", 6) != 0 && memcmp(bytes, "GIF89a", 6) != 0)) {
        return NULL;
    }
    size_t width = bytes[6] | (bytes[7] << 8);
    size_t height = bytes[8] | (bytes[9] << 8);
    if (width == 0 || height == 0 || width > TGGifMaximumInputSide || height > TGGifMaximumInputSide) {
        return NULL;
    }

    NSDictionary *options = @{(NSString *)kCGImageSourceShouldCache: @NO};
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)options);
    if (source == NULL) {
        return NULL;
    }
    size_t count = CGImageSourceGetCount(source);
    if (![(__bridge NSString *)CGImageSourceGetType(source) isEqualToString:UTTypeGIF.identifier]
        || CGImageSourceGetStatus(source) != kCGImageStatusComplete || count < 2 || count > 4096) {
        CFRelease(source);
        return NULL;
    }

    // Use the same even dimensions for the pool, the encoder and the returned metadata.
    CGFloat scale = MIN(TGGifMaximumOutputSide / MAX(width, height), MAX(1.0, 16.0 / MIN(width, height)));
    *outputSize = CGSizeMake(MAX(16.0, 2.0 * round(width * scale / 2.0)),
                             MAX(16.0, 2.0 * round(height * scale / 2.0)));
    return source;
}

static BOOL TGGifDrawImage(CGImageRef image, CVPixelBufferRef buffer, UIImage **preview)
{
    if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess) {
        return NO;
    }
    size_t width = CVPixelBufferGetWidth(buffer);
    size_t height = CVPixelBufferGetHeight(buffer);
    void *base = CVPixelBufferGetBaseAddress(buffer);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = NULL;
    if (base != NULL && colorSpace != NULL) {
        context = CGBitmapContextCreate(base, width, height, 8, CVPixelBufferGetBytesPerRow(buffer),
                                        colorSpace, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
    }
    BOOL drawn = context != NULL;
    if (drawn) {
        CGRect bounds = CGRectMake(0, 0, width, height);
        CGContextClearRect(context, bounds);
        CGContextDrawImage(context, bounds, image);
        if (preview != NULL) {
            // Snapshot the first rendered frame before returning its buffer to the pool.
            CGImageRef snapshot = CGBitmapContextCreateImage(context);
            if (snapshot != NULL) {
                *preview = [[UIImage alloc] initWithCGImage:snapshot];
                CGImageRelease(snapshot);
            }
        }
        CGContextRelease(context);
    }
    CGColorSpaceRelease(colorSpace);
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return drawn;
}

// One serial queue owns the source, writer, callbacks and output file. Only the cancellation
// flag crosses queues, so disposal can stop a long run of consecutive ready frames.
@interface TGGifConversion : NSObject
@property (atomic, assign, getter=isCancelled) BOOL cancelled;
- (void)startWithData:(NSData *)data subscriber:(SSubscriber *)subscriber;
- (void)cancel;
@end

@implementation TGGifConversion {
    dispatch_queue_t _queue;
    dispatch_source_t _writerDeadline;
    SSubscriber *_subscriber;
    CGImageSourceRef _source;
    CGSize _size;
    NSURL *_url;
    AVAssetWriter *_writer;
    AVAssetWriterInputPixelBufferAdaptor *_adaptor;
    size_t _index;
    double _duration;
    UIImage *_preview;
    BOOL _finishing;
}

- (void)finishWithSuccess:(BOOL)success
{
    SSubscriber *subscriber = _subscriber;
    if (subscriber == nil) {
        return;
    }
    _subscriber = nil;
    if (_writerDeadline != nil) {
        dispatch_source_cancel(_writerDeadline);
        _writerDeadline = nil;
    }
    if (_source != NULL) {
        CFRelease(_source);
        _source = NULL;
    }
    if (!success || self.isCancelled) {
        if (_writer.status == AVAssetWriterStatusWriting) {
            [_writer cancelWriting];
        }
        if (_url != nil) {
            [[NSFileManager defaultManager] removeItemAtURL:_url error:NULL];
        }
        if (!self.isCancelled) {
            [subscriber putError:nil];
        }
        return;
    }
    NSMutableDictionary *result = [@{@"path": _url.path, @"dimensions": [NSValue valueWithCGSize:_size], @"duration": @(_duration)} mutableCopy];
    if (_preview != nil) {
        result[@"previewImage"] = _preview;
    }
    [subscriber putNext:result];
    [subscriber putCompletion];
}

- (void)cancel
{
    self.cancelled = YES;
    dispatch_async(_queue, ^{
        [self finishWithSuccess:NO];
    });
}

- (BOOL)appendFrame
{
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(_source, _index, NULL));
    if (properties == nil || [properties[(NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue] > TGGifMaximumInputSide
        || [properties[(NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue] > TGGifMaximumInputSide) {
        return NO;
    }
    NSDictionary *gif = properties[(NSString *)kCGImagePropertyGIFDictionary];
    NSNumber *delay = gif[(NSString *)kCGImagePropertyGIFUnclampedDelayTime] ?: gif[(NSString *)kCGImagePropertyGIFDelayTime];
    double duration = delay == nil ? 0.1 : delay.doubleValue;
    if (!isfinite(duration) || duration < 0.0 || duration > 655.35) {
        return NO;
    }
    if (duration < 0.011) {
        duration = 0.1;
    }
    if (_duration + duration > 3600.0) {
        return NO;
    }

    CGImageRef image = CGImageSourceCreateImageAtIndex(_source, _index, NULL);
    if (image == NULL) {
        return NO;
    }
    CVPixelBufferRef buffer = NULL;
    CVPixelBufferPoolRef pool = _adaptor.pixelBufferPool;
    UIImage *preview = nil;
    BOOL success = CGImageSourceGetStatusAtIndex(_source, _index) == kCGImageStatusComplete
        && CGImageGetWidth(image) <= TGGifMaximumInputSide && CGImageGetHeight(image) <= TGGifMaximumInputSide
        && pool != NULL && CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess
        && buffer != NULL && TGGifDrawImage(image, buffer, _index == 0 ? &preview : NULL);
    if (success && _index == 0) {
        _preview = preview;
    }
    CGImageRelease(image);
    if (success) {
        success = !self.isCancelled && [_adaptor appendPixelBuffer:buffer withPresentationTime:CMTimeMakeWithSeconds(_duration, TGGifTimescale)];
    }
    if (buffer != NULL) {
        CVPixelBufferRelease(buffer);
    }
    if (success) {
        _duration += duration;
        _index++;
    }
    return success;
}

// A failed writer may never request another buffer. This one-shot deadline applies only
// while waiting for AVFoundation, never to GIF playback or the total conversion time.
- (void)waitForWriter
{
    dispatch_source_set_timer(_writerDeadline, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
}

- (void)provideFrames
{
    if (_subscriber == nil || _finishing) {
        return;
    }
    dispatch_source_set_timer(_writerDeadline, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    size_t count = CGImageSourceGetCount(_source);
    while (_index < count && _adaptor.assetWriterInput.isReadyForMoreMediaData) {
        @autoreleasepool {
            if (self.isCancelled || _writer.status != AVAssetWriterStatusWriting || ![self appendFrame]) {
                [self finishWithSuccess:NO];
                return;
            }
        }
    }
    if (self.isCancelled || _writer.status != AVAssetWriterStatusWriting) {
        [self finishWithSuccess:NO];
        return;
    }
    [self waitForWriter];
    if (_index == count) {
        _finishing = YES;
        // The last frame can have a completely different delay from the previous one.
        [_writer endSessionAtSourceTime:CMTimeMakeWithSeconds(_duration, TGGifTimescale)];
        [_adaptor.assetWriterInput markAsFinished];
        __weak TGGifConversion *weakSelf = self;
        dispatch_queue_t queue = _queue;
        [_writer finishWritingWithCompletionHandler:^{
            dispatch_async(queue, ^{
                TGGifConversion *conversion = weakSelf;
                if (conversion != nil) {
                    [conversion finishWithSuccess:conversion->_writer.status == AVAssetWriterStatusCompleted];
                }
            });
        }];
    }
}

- (void)prepare:(NSData *)data
{
    _source = TGGifCreateSource(data, &_size);
    if (_source == NULL || self.isCancelled) {
        [self finishWithSuccess:NO];
        return;
    }
    _url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mp4"]];
    _writer = [[AVAssetWriter alloc] initWithURL:_url fileType:AVFileTypeMPEG4 error:NULL];
    NSDictionary *settings = @{
        AVVideoCodecKey: AVVideoCodecTypeH264,
        AVVideoWidthKey: @((NSInteger)_size.width),
        AVVideoHeightKey: @((NSInteger)_size.height),
        AVVideoCompressionPropertiesKey: @{AVVideoAverageBitRateKey: @500000}
    };
    if (![_writer canApplyOutputSettings:settings forMediaType:AVMediaTypeVideo]) {
        [self finishWithSuccess:NO];
        return;
    }
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:settings];
    if (input == nil || ![_writer canAddInput:input]) {
        [self finishWithSuccess:NO];
        return;
    }
    [_writer addInput:input];
    NSDictionary *attributes = @{
        (NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (NSString *)kCVPixelBufferWidthKey: @((NSInteger)_size.width),
        (NSString *)kCVPixelBufferHeightKey: @((NSInteger)_size.height),
        (NSString *)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES
    };
    _adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:attributes];
    if (_adaptor == nil || self.isCancelled || ![_writer startWriting]) {
        [self finishWithSuccess:NO];
        return;
    }
    [_writer startSessionAtSourceTime:kCMTimeZero];
    __weak TGGifConversion *weakSelf = self;
    _writerDeadline = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_event_handler(_writerDeadline, ^{
        [weakSelf finishWithSuccess:NO];
    });
    [self waitForWriter];
    dispatch_resume(_writerDeadline);
    [input requestMediaDataWhenReadyOnQueue:_queue usingBlock:^{
        [weakSelf provideFrames];
    }];
}

- (void)startWithData:(NSData *)data subscriber:(SSubscriber *)subscriber
{
    _queue = dispatch_queue_create("org.telegram.gif-conversion", DISPATCH_QUEUE_SERIAL);
    dispatch_async(_queue, ^{
        self->_subscriber = subscriber;
        [self prepare:data];
    });
}

@end

@implementation TGGifConverter

+ (SSignal *)convertGifToMp4:(NSData *)data
{
    NSData *snapshot = [data copy];
    return [[SSignal alloc] initWithGenerator:^id<SDisposable>(SSubscriber *subscriber) {
        TGGifConversion *conversion = [[TGGifConversion alloc] init];
        [conversion startWithData:snapshot subscriber:subscriber];
        return [[SBlockDisposable alloc] initWithBlock:^{
            [conversion cancel];
        }];
    }];
}

@end
