#import "OggOpusPCMDecoder.h"

#include <string.h>
#include <opus/opus.h>
#include <ogg/ogg.h>

/// Bytes handed to libogg at a time, so the file is never copied whole.
static const size_t OggOpusPCMDecoderFeedSize = 64 * 1024;

typedef struct {
    int channels;
    /// 48 kHz samples to drop at the start (RFC 7845, 4.2).
    int preskip;
    /// Q7.8 dB.
    int gain;
} OggOpusPCMHeader;

/// `samples48k` 48 kHz samples (0 or more) as samples at `sampleRate` (at most 48000), rounded down, for ANY value up to
/// INT64_MAX: a granule position is the file's to say, and `samples48k * sampleRate` overflowed signed 64-bit arithmetic
/// from 1.9e14 on (undefined behaviour; in practice a negative count and nothing decoded). Split by 48000 it is exact:
/// q * rate + (r * rate) / 48000 = floor(samples48k * rate / 48000), never more than `samples48k`, with no step past it.
static int64_t OggOpusPCMDecoderAtRate(int64_t samples48k, int32_t sampleRate) {
    if (samples48k <= 0) {
        return 0;
    }
    int64_t whole = samples48k / 48000;
    int64_t part = samples48k % 48000;
    return whole * sampleRate + part * sampleRate / 48000;
}

/// The identification header (RFC 7845, 5.1); false for anything but version 0.x, mapping family 0, 1 or 2 channels.
static bool OggOpusPCMDecoderParseHead(const unsigned char *packet, long length, OggOpusPCMHeader *header) {
    if (length < 19 || memcmp(packet, "OpusHead", 8) != 0) {
        return false;
    }
    if ((packet[8] & 0xf0) != 0) {
        return false;
    }
    int channels = packet[9];
    if (packet[18] != 0 || channels < 1 || channels > 2) {
        return false;
    }
    header->channels = channels;
    header->preskip = packet[10] | (packet[11] << 8);
    header->gain = (int16_t)(packet[16] | (packet[17] << 8));
    return true;
}

/// Walks the file's one Opus stream: its header (into `header`), the comment header, then `packet` for each audio
/// packet in order, and the last granule position its pages carry (`lastGranule`, -1 for none). False when the file
/// isn't one (no Opus stream first, another logical stream in it, a page or header that doesn't read) or `packet`
/// returns false.
static bool OggOpusPCMDecoderWalk(NSData *data, OggOpusPCMHeader *header, int64_t *lastGranule, bool (^packet)(const unsigned char *bytes, long length)) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t length = data.length;
    size_t offset = 0;
    ogg_sync_state sync;
    ogg_stream_state stream;
    ogg_page page;
    ogg_packet op;
    bool haveStream = false;
    bool ok = true;
    int headers = 0;
    *lastGranule = -1;
    if (ogg_sync_init(&sync) != 0) {
        return false;
    }
    while (ok) {
        int pageResult = ogg_sync_pageout(&sync, &page);
        if (pageResult == 0) {
            if (offset >= length) {
                break;
            }
            size_t count = MIN(OggOpusPCMDecoderFeedSize, length - offset);
            char *buffer = ogg_sync_buffer(&sync, (long)count);
            if (buffer == NULL) {
                ok = false;
                break;
            }
            memcpy(buffer, bytes + offset, count);
            if (ogg_sync_wrote(&sync, (long)count) != 0) {
                ok = false;
                break;
            }
            offset += count;
            continue;
        }
        if (pageResult < 0) {
            // Bytes skipped to the next page: libogg resynchronizes.
            continue;
        }
        if (!haveStream) {
            if (!ogg_page_bos(&page) || ogg_stream_init(&stream, ogg_page_serialno(&page)) != 0) {
                ok = false;
                break;
            }
            haveStream = true;
        } else if (ogg_page_serialno(&page) != stream.serialno) {
            // Another logical stream, multiplexed or chained: not a voice message.
            ok = false;
            break;
        }
        if (ogg_stream_pagein(&stream, &page) != 0) {
            ok = false;
            break;
        }
        if (ogg_page_granulepos(&page) >= 0) {
            *lastGranule = ogg_page_granulepos(&page);
        }
        while (ok) {
            int packetResult = ogg_stream_packetout(&stream, &op);
            if (packetResult == 0) {
                break;
            }
            if (packetResult < 0) {
                // A gap (a page lost): the packets after it still decode.
                continue;
            }
            if (headers == 0) {
                ok = OggOpusPCMDecoderParseHead(op.packet, op.bytes, header);
                headers = 1;
            } else if (headers == 1) {
                ok = op.bytes >= 8 && memcmp(op.packet, "OpusTags", 8) == 0;
                headers = 2;
            } else {
                ok = packet(op.packet, op.bytes);
            }
        }
    }
    if (haveStream) {
        ogg_stream_clear(&stream);
    }
    ogg_sync_clear(&sync);
    return ok && headers == 2;
}

@interface OggOpusPCMDecoder () {
    NSData *_data;
    int32_t _sampleRate;
    OggOpusPCMHeader _header;
    /// The pre-skip at `_sampleRate`.
    int64_t _skip;
}

@end

@implementation OggOpusPCMDecoder

- (instancetype _Nullable)initWithData:(NSData *)data sampleRate:(int32_t)sampleRate {
    self = [super init];
    if (self != nil) {
        if (sampleRate != 8000 && sampleRate != 12000 && sampleRate != 16000 && sampleRate != 24000 && sampleRate != 48000) {
            return nil;
        }
        _data = data;
        _sampleRate = sampleRate;
        __block int64_t decoded = 0;
        int64_t lastGranule = -1;
        bool read = OggOpusPCMDecoderWalk(data, &_header, &lastGranule, ^bool(const unsigned char *bytes, long length) {
            // A packet whose table of contents doesn't read is skipped, here and when decoding (opusfile skips it too).
            int samples = opus_packet_get_nb_samples(bytes, (opus_int32)length, sampleRate);
            if (samples > 0) {
                decoded += samples;
            }
            return true;
        });
        if (!read) {
            return nil;
        }
        _skip = OggOpusPCMDecoderAtRate(_header.preskip, sampleRate);
        int64_t count = decoded - _skip;
        if (lastGranule >= _header.preskip) {
            // The last granule position counts 48 kHz samples from the stream's start, the pre-skip included: what is
            // decoded past it is the encoder's padding of the last packet. A crafted one far past the audio trims nothing.
            int64_t byGranule = OggOpusPCMDecoderAtRate(lastGranule - _header.preskip, sampleRate);
            count = MIN(count, byGranule);
        }
        _sampleCount = (NSInteger)MAX((int64_t)0, count);
    }
    return self;
}

- (NSInteger)decodeInto:(float *)samples capacity:(NSInteger)capacity {
    int error = OPUS_OK;
    // A stereo stream is decoded as stereo and mixed down here, (L + R) / 2, which is opusfile's stereo output averaged
    // to the bit: libopus's own mono output of a stereo stream is something else (up to 0.35 of full scale apart on
    // the Watch app's stereo test file).
    int channels = _header.channels;
    OpusDecoder *decoder = opus_decoder_create(_sampleRate, channels, &error);
    if (decoder == NULL || error != OPUS_OK) {
        return -1;
    }
    if (_header.gain != 0) {
        opus_decoder_ctl(decoder, OPUS_SET_GAIN(_header.gain));
    }
    // The longest packet, 120 ms.
    int maximumFrame = _sampleRate * 120 / 1000;
    float *frame = malloc(sizeof(float) * (size_t)maximumFrame * (size_t)channels);
    if (frame == NULL) {
        opus_decoder_destroy(decoder);
        return -1;
    }
    int32_t sampleRate = _sampleRate;
    int64_t limit = MIN((int64_t)MAX((NSInteger)0, capacity), (int64_t)_sampleCount);
    __block int64_t skip = _skip;
    __block int64_t written = 0;
    OggOpusPCMHeader header;
    int64_t lastGranule = -1;
    bool read = OggOpusPCMDecoderWalk(_data, &header, &lastGranule, ^bool(const unsigned char *bytes, long length) {
        if (opus_packet_get_nb_samples(bytes, (opus_int32)length, sampleRate) <= 0) {
            return true;
        }
        int count = opus_decode_float(decoder, bytes, (opus_int32)length, frame, maximumFrame, 0);
        if (count < 0) {
            return false;
        }
        int64_t from = MIN(skip, (int64_t)count);
        skip -= from;
        int64_t take = MIN((int64_t)count - from, limit - written);
        if (take > 0) {
            if (channels == 2) {
                for (int64_t index = 0; index < take; index++) {
                    samples[written + index] = (frame[(from + index) * 2] + frame[(from + index) * 2 + 1]) * 0.5f;
                }
            } else {
                memcpy(samples + written, frame + from, sizeof(float) * (size_t)take);
            }
            written += take;
        }
        return true;
    });
    free(frame);
    opus_decoder_destroy(decoder);
    return read ? (NSInteger)written : -1;
}

@end
