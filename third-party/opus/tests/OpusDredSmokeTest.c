// libopus is built with DRED (Deep REDundancy, format version 12 = Opus 1.6.x) for Opus DRED in calls (tgcalls
// group/GroupOpusDred.h; docs/superpowers/specs/2026-11-26-opus-dred-group-calls-design.md), and, unlike upstream's
// (USE_WEIGHTS_FILE plus a downloaded blob), with every neural model's weights compiled in: deep PLC, OSCE and DRED
// (shared/opus/opus-options.sh). This checks that build: no blob is taken (a USE_WEIGHTS_FILE regression would silently
// leave deep PLC, voice-message enhancement and DRED without weights), DRED is sent, parsed and decoded without one, and
// an encoder that is not asked for DRED sends none.
//
//   ./build-input/bazel-9.2.0-darwin-arm64 test //third-party/opus:opus_dred_smoke_test --test_output=errors

#include <math.h>
#include <stdio.h>
#include <string.h>

#include <opus/opus.h>

static int g_failures = 0;

#define CHECK_TRUE(cond)                                                \
    do {                                                                \
        if (!(cond)) {                                                  \
            printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);      \
            g_failures++;                                               \
        }                                                               \
    } while (0)

enum { kSampleRate = 48000, kFrameSamples = kSampleRate / 1000 * 60, kSeconds = 2 };

// A stand-in for Telegram's blob: a libopus with built-in weights refuses any blob before reading it.
static const unsigned char kNotABlob[64] = { 'D', 'N', 'N', 'w' };

// Voiced test signal: a 120 Hz pulse train through a 2-pole resonator at 700 Hz (r = 0.97), scaled by 900 and
// amplitude-modulated at 4 Hz. A pure tone is no substitute: libopus puts DRED in few packets of a sine.
static void makeVoicedSignal(opus_int16 *out, int samples) {
    const double pi = 3.14159265358979323846;
    const double r = 0.97;
    const double w = 2.0 * pi * 700.0 / kSampleRate;
    double y1 = 0.0, y2 = 0.0;
    for (int i = 0; i < samples; i++) {
        const double t = (double)i / kSampleRate;
        const double x = (i % (kSampleRate / 120) == 0) ? 1.0 : 0.0;
        const double y = x + 2.0 * r * cos(w) * y1 - r * r * y2;
        y2 = y1;
        y1 = y;
        double s = y * 900.0 * (0.55 + 0.45 * sin(2.0 * pi * 4.0 * t));
        if (s > 32767.0) s = 32767.0;
        if (s < -32768.0) s = -32768.0;
        out[i] = (opus_int16)s;
    }
}

// The group-call sender's settings (tgcalls GroupOpusDred.h): 40 kbit/s, no in-band FEC, loss figure 25%, complexity 5,
// and 1 s of DRED when `withDred`.
static OpusEncoder *makeEncoder(int withDred) {
    int error = 0;
    OpusEncoder *encoder = opus_encoder_create(kSampleRate, 1, OPUS_APPLICATION_VOIP, &error);
    CHECK_TRUE(error == OPUS_OK && encoder != NULL);
    if (!encoder) {
        return NULL;
    }
    opus_encoder_ctl(encoder, OPUS_SET_BITRATE(40000));
    opus_encoder_ctl(encoder, OPUS_SET_INBAND_FEC(0));
    opus_encoder_ctl(encoder, OPUS_SET_PACKET_LOSS_PERC(25));
    opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY(5));
    if (withDred) {
        CHECK_TRUE(opus_encoder_ctl(encoder, OPUS_SET_DRED_DURATION(100)) == OPUS_OK);
    }
    return encoder;
}

// Encodes 2 s of the voiced signal and returns the last packet's length (its bytes in `packet`).
static opus_int32 encodeTwoSeconds(OpusEncoder *encoder, unsigned char *packet, opus_int32 capacity) {
    static opus_int16 pcm[kSampleRate * kSeconds];
    makeVoicedSignal(pcm, kSampleRate * kSeconds);
    opus_int32 length = 0;
    for (int offset = 0; offset + kFrameSamples <= kSampleRate * kSeconds; offset += kFrameSamples) {
        length = opus_encode(encoder, pcm + offset, kFrameSamples, packet, capacity);
        CHECK_TRUE(length > 0);
    }
    return length;
}

// Samples of DRED the packet reaches back, parsed by a fresh DRED decoder (no blob). The parse stays in `keep` when
// given, else it is dropped.
static int dredReach(const unsigned char *packet, opus_int32 length, OpusDRED *keep) {
    int error = 0;
    OpusDREDDecoder *dredDecoder = opus_dred_decoder_create(&error);
    CHECK_TRUE(error == OPUS_OK && dredDecoder != NULL);
    OpusDRED *dred = keep ? keep : opus_dred_alloc(&error);
    CHECK_TRUE(dred != NULL);
    int reach = 0;
    if (dredDecoder && dred) {
        int dredEnd = 0;
        reach = opus_dred_parse(dredDecoder, dred, packet, length, kSampleRate, kSampleRate, &dredEnd, 0);
        CHECK_TRUE(reach >= 0);
    }
    if (dred && !keep) {
        opus_dred_free(dred);
    }
    if (dredDecoder) {
        opus_dred_decoder_destroy(dredDecoder);
    }
    return reach > 0 ? reach : 0;
}

static void testVersionIs161(void) {
    CHECK_TRUE(strstr(opus_get_version_string(), "1.6.1") != NULL);
}

// The weights are compiled in: libopus has no OPUS_SET_DNN_BLOB (only a USE_WEIGHTS_FILE build does) and answers
// OPUS_UNIMPLEMENTED on the encoder, the decoder and the DRED decoder, before looking at the data.
static void testNoBlobIsTaken(void) {
    int error = 0;
    OpusEncoder *encoder = opus_encoder_create(kSampleRate, 1, OPUS_APPLICATION_VOIP, &error);
    OpusDecoder *decoder = opus_decoder_create(kSampleRate, 1, &error);
    OpusDREDDecoder *dredDecoder = opus_dred_decoder_create(&error);
    CHECK_TRUE(encoder != NULL && decoder != NULL && dredDecoder != NULL);
    if (encoder) {
        CHECK_TRUE(opus_encoder_ctl(encoder, OPUS_SET_DNN_BLOB(kNotABlob, (opus_int32)sizeof(kNotABlob))) ==
                   OPUS_UNIMPLEMENTED);
        opus_encoder_destroy(encoder);
    }
    if (decoder) {
        CHECK_TRUE(opus_decoder_ctl(decoder, OPUS_SET_DNN_BLOB(kNotABlob, (opus_int32)sizeof(kNotABlob))) ==
                   OPUS_UNIMPLEMENTED);
        opus_decoder_destroy(decoder);
    }
    if (dredDecoder) {
        CHECK_TRUE(opus_dred_decoder_ctl(dredDecoder, OPUS_SET_DNN_BLOB(kNotABlob, (opus_int32)sizeof(kNotABlob))) ==
                   OPUS_UNIMPLEMENTED);
        opus_dred_decoder_destroy(dredDecoder);
    }
}

// A DRED decoder with its weights parses a TOC-only packet (no DRED) to 0; one without weights, or a libopus without
// DRED, answers OPUS_UNIMPLEMENTED. This is the WebRTC fork's WebRtcOpus_DnnWeightsBuiltIn() probe.
static void testTheBuiltInProbe(void) {
    int error = 0;
    OpusDREDDecoder *dredDecoder = opus_dred_decoder_create(&error);
    OpusDRED *dred = opus_dred_alloc(&error);
    CHECK_TRUE(dredDecoder != NULL && dred != NULL);
    if (dredDecoder && dred) {
        const unsigned char tocOnly[1] = { 0xF8 };
        int dredEnd = 0;
        CHECK_TRUE(opus_dred_parse(dredDecoder, dred, tocOnly, 1, kSampleRate, kSampleRate, &dredEnd, 0) == 0);
    }
    if (dred) {
        opus_dred_free(dred);
    }
    if (dredDecoder) {
        opus_dred_decoder_destroy(dredDecoder);
    }
}

static void testPacketsCarryDredWithoutABlob(void) {
    OpusEncoder *encoder = makeEncoder(1);
    if (!encoder) {
        return;
    }
    unsigned char packet[1500];
    const opus_int32 length = encodeTwoSeconds(encoder, packet, (opus_int32)sizeof(packet));
    const int reach = dredReach(packet, length, NULL);
    printf("with DRED: last packet %d bytes, DRED reach %d samples\n", (int)length, reach);
    CHECK_TRUE(reach > 9600);

    // A reset keeps the model; it clears the DRED duration (libopus keeps it among the state it zeroes), so that is
    // set again, as WebRTC's encoder does whenever it recreates an encoder.
    CHECK_TRUE(opus_encoder_ctl(encoder, OPUS_RESET_STATE) == OPUS_OK);
    CHECK_TRUE(opus_encoder_ctl(encoder, OPUS_SET_DRED_DURATION(100)) == OPUS_OK);
    const opus_int32 afterReset = encodeTwoSeconds(encoder, packet, (opus_int32)sizeof(packet));
    CHECK_TRUE(dredReach(packet, afterReset, NULL) > 9600);
    opus_encoder_destroy(encoder);
}

// DRED compiled in changes nothing for an encoder that does not ask for it (voice messages, every call without DRED).
static void testNoDurationNoDred(void) {
    OpusEncoder *encoder = makeEncoder(0);
    if (!encoder) {
        return;
    }
    opus_int32 duration = -1;
    CHECK_TRUE(opus_encoder_ctl(encoder, OPUS_GET_DRED_DURATION(&duration)) == OPUS_OK);
    CHECK_TRUE(duration == 0);
    unsigned char packet[1500];
    const opus_int32 length = encodeTwoSeconds(encoder, packet, (opus_int32)sizeof(packet));
    const int reach = dredReach(packet, length, NULL);
    printf("without DRED: last packet %d bytes, DRED reach %d samples\n", (int)length, reach);
    CHECK_TRUE(reach == 0);
    opus_encoder_destroy(encoder);
}

// The DRED in a packet decodes to audio before the packet, inside its reach, with no blob anywhere.
static void testDredDecodes(void) {
    OpusEncoder *encoder = makeEncoder(1);
    if (!encoder) {
        return;
    }
    unsigned char packet[1500];
    const opus_int32 length = encodeTwoSeconds(encoder, packet, (opus_int32)sizeof(packet));
    opus_encoder_destroy(encoder);
    int error = 0;
    OpusDRED *dred = opus_dred_alloc(&error);
    OpusDecoder *decoder = opus_decoder_create(kSampleRate, 1, &error);
    CHECK_TRUE(dred != NULL && decoder != NULL);
    if (dred && decoder) {
        CHECK_TRUE(dredReach(packet, length, dred) > 4800 + 480);
        CHECK_TRUE(opus_decoder_ctl(decoder, OPUS_SET_COMPLEXITY(5)) == OPUS_OK);
        static opus_int16 out[480];
        const int decoded = opus_decoder_dred_decode(decoder, dred, 4800, out, 480);
        printf("DRED piece 100 ms back: %d samples\n", decoded);
        CHECK_TRUE(decoded == 480);
    }
    if (dred) {
        opus_dred_free(dred);
    }
    if (decoder) {
        opus_decoder_destroy(decoder);
    }
}

// A decoder at complexity 5 (deep concealment with its built-in PLC model) decodes and conceals.
static void testDecoderConceals(void) {
    OpusEncoder *encoder = makeEncoder(1);
    if (!encoder) {
        return;
    }
    unsigned char packet[1500];
    const opus_int32 length = encodeTwoSeconds(encoder, packet, (opus_int32)sizeof(packet));
    opus_encoder_destroy(encoder);
    int error = 0;
    OpusDecoder *decoder = opus_decoder_create(kSampleRate, 1, &error);
    CHECK_TRUE(decoder != NULL);
    if (!decoder) {
        return;
    }
    CHECK_TRUE(opus_decoder_ctl(decoder, OPUS_SET_COMPLEXITY(5)) == OPUS_OK);
    static opus_int16 out[kFrameSamples * 2];
    CHECK_TRUE(opus_decode(decoder, packet, length, out, kFrameSamples * 2, 0) == kFrameSamples);
    for (int i = 0; i < 10; i++) {
        CHECK_TRUE(opus_decode(decoder, NULL, 0, out, kFrameSamples, 0) == kFrameSamples);
    }
    opus_decoder_destroy(decoder);
}

// OSCE is still there beside DRED: NoLACE (complexity 7) and the bandwidth extension (ENABLE_OSCE_BWE) are accepted.
static void testOsceStillThere(void) {
    int error = 0;
    OpusDecoder *decoder = opus_decoder_create(kSampleRate, 1, &error);
    CHECK_TRUE(decoder != NULL);
    if (!decoder) {
        return;
    }
    CHECK_TRUE(opus_decoder_ctl(decoder, OPUS_SET_COMPLEXITY(7)) == OPUS_OK);
    CHECK_TRUE(opus_decoder_ctl(decoder, OPUS_SET_OSCE_BWE(1)) == OPUS_OK);
    opus_decoder_destroy(decoder);
}

int main(void) {
    printf("%s\n", opus_get_version_string());
    testVersionIs161();
    testNoBlobIsTaken();
    testTheBuiltInProbe();
    testPacketsCarryDredWithoutABlob();
    testNoDurationNoDred();
    testDredDecodes();
    testDecoderConceals();
    testOsceStillThere();
    if (g_failures != 0) {
        printf("%d failure(s)\n", g_failures);
        return 1;
    }
    printf("OK\n");
    return 0;
}
