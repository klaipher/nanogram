#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// An Ogg Opus file (a voice message) decoded by libopus straight to mono float PCM at a rate libopus decodes to (8000,
/// 12000, 16000, 24000 or 48000 Hz), for speech recognition at 16 kHz: no 48 kHz pass, no resampler, no second codec.
/// The stream's pre-skip is dropped, its end trimmed to the last granule position and the header's output gain applied,
/// as opusfile does; a stereo stream is mixed down to mono, (L + R) / 2. Only what Telegram's voice messages are: the
/// file's one Opus stream, channel mapping family 0 (mono or stereo). Anything else (another container, a chained or
/// multiplexed file, a surround mapping) is refused, for the caller's general decoder. Any thread; not thread-safe.
@interface OggOpusPCMDecoder : NSObject

/// Reads the header and walks the pages without decoding; nil when `data` isn't an Ogg Opus file this decodes or
/// `sampleRate` isn't one libopus decodes to. `data` is kept (a mapped file is never copied whole).
- (instancetype _Nullable)initWithData:(NSData *)data sampleRate:(int32_t)sampleRate;

/// How many samples `decodeInto:capacity:` writes: the stream's length less the pre-skip, at `sampleRate`.
@property (nonatomic, readonly) NSInteger sampleCount;

/// Decodes the whole stream into `samples` (room for `capacity`); returns how many were written (at most
/// `sampleCount`, fewer only when `capacity` is), or -1 when a packet doesn't decode.
- (NSInteger)decodeInto:(float *)samples capacity:(NSInteger)capacity NS_SWIFT_NAME(decode(into:capacity:));

@end

NS_ASSUME_NONNULL_END
