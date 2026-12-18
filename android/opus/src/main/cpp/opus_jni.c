/*
 * JNI bridge between com.example.watchptt.opus.OpusNative and libopus.
 * Handles are pointers to OpusEncoder / OpusDecoder states, owned by the Kotlin wrappers.
 */
#include <jni.h>
#include <stddef.h>
#include <stdint.h>
#include <opus.h>

#define MAX_FRAME_SAMPLES 5760 /* 120 ms at 48 kHz, per channel */
#define MAX_CHANNELS 2
#define MAX_PACKET_BYTES 1500

#define JNI_FN(name) JNIEXPORT JNICALL Java_com_example_watchptt_opus_OpusNative_##name

static void throw_state(JNIEnv *env, const char *what, int err) {
    jclass cls = (*env)->FindClass(env, "java/lang/IllegalStateException");
    if (cls == NULL) return;
    char msg[160];
    const char *reason = opus_strerror(err);
    int i = 0;
    for (const char *p = what; *p && i < 80; p++) msg[i++] = *p;
    msg[i++] = ':';
    msg[i++] = ' ';
    for (const char *p = reason; *p && i < 158; p++) msg[i++] = *p;
    msg[i] = '\0';
    (*env)->ThrowNew(env, cls, msg);
}

jstring JNI_FN(version)(JNIEnv *env, jclass clazz) {
    (void) clazz;
    return (*env)->NewStringUTF(env, opus_get_version_string());
}

jlong JNI_FN(encoderCreate)(JNIEnv *env, jclass clazz, jint sampleRate, jint channels, jint bitrate,
                            jint complexity, jint packetLossPercent) {
    (void) clazz;
    int err = OPUS_OK;
    OpusEncoder *enc = opus_encoder_create(sampleRate, channels, OPUS_APPLICATION_VOIP, &err);
    if (err != OPUS_OK || enc == NULL) {
        throw_state(env, "opus_encoder_create", err);
        return 0;
    }
    opus_encoder_ctl(enc, OPUS_SET_BITRATE(bitrate));
    opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY(complexity));
    opus_encoder_ctl(enc, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE));
    opus_encoder_ctl(enc, OPUS_SET_INBAND_FEC(1));
    opus_encoder_ctl(enc, OPUS_SET_PACKET_LOSS_PERC(packetLossPercent));
    opus_encoder_ctl(enc, OPUS_SET_DTX(0));
    return (jlong) (intptr_t) enc;
}

jint JNI_FN(encoderSetBitrate)(JNIEnv *env, jclass clazz, jlong handle, jint bitrate) {
    (void) env;
    (void) clazz;
    OpusEncoder *enc = (OpusEncoder *) (intptr_t) handle;
    if (enc == NULL) return OPUS_BAD_ARG;
    return opus_encoder_ctl(enc, OPUS_SET_BITRATE(bitrate));
}

jint JNI_FN(encode)(JNIEnv *env, jclass clazz, jlong handle, jshortArray pcm, jint frameSize,
                    jint channels, jbyteArray out) {
    (void) clazz;
    OpusEncoder *enc = (OpusEncoder *) (intptr_t) handle;
    if (enc == NULL || pcm == NULL || out == NULL) return OPUS_BAD_ARG;
    if (frameSize <= 0 || frameSize > MAX_FRAME_SAMPLES || channels < 1 || channels > MAX_CHANNELS) return OPUS_BAD_ARG;
    jsize samples = frameSize * channels;
    if ((*env)->GetArrayLength(env, pcm) < samples) return OPUS_BAD_ARG;

    opus_int16 input[MAX_FRAME_SAMPLES * MAX_CHANNELS];
    unsigned char packet[MAX_PACKET_BYTES];
    (*env)->GetShortArrayRegion(env, pcm, 0, samples, input);

    jsize outLen = (*env)->GetArrayLength(env, out);
    opus_int32 maxBytes = outLen < MAX_PACKET_BYTES ? outLen : MAX_PACKET_BYTES;
    opus_int32 n = opus_encode(enc, input, frameSize, packet, maxBytes);
    if (n > 0) {
        (*env)->SetByteArrayRegion(env, out, 0, n, (const jbyte *) packet);
    }
    return n;
}

void JNI_FN(encoderDestroy)(JNIEnv *env, jclass clazz, jlong handle) {
    (void) env;
    (void) clazz;
    OpusEncoder *enc = (OpusEncoder *) (intptr_t) handle;
    if (enc != NULL) opus_encoder_destroy(enc);
}

jlong JNI_FN(decoderCreate)(JNIEnv *env, jclass clazz, jint sampleRate, jint channels) {
    (void) clazz;
    int err = OPUS_OK;
    OpusDecoder *dec = opus_decoder_create(sampleRate, channels, &err);
    if (err != OPUS_OK || dec == NULL) {
        throw_state(env, "opus_decoder_create", err);
        return 0;
    }
    return (jlong) (intptr_t) dec;
}

/*
 * Decodes one packet. packet == NULL runs packet loss concealment; fec != 0 decodes the in-band
 * FEC data of the given packet (the packet following the lost one). Returns samples per channel
 * or a negative libopus error code.
 */
jint JNI_FN(decode)(JNIEnv *env, jclass clazz, jlong handle, jbyteArray packet, jint length,
                    jshortArray out, jint frameSize, jint channels, jboolean fec) {
    (void) clazz;
    OpusDecoder *dec = (OpusDecoder *) (intptr_t) handle;
    if (dec == NULL || out == NULL) return OPUS_BAD_ARG;
    if (frameSize <= 0 || frameSize > MAX_FRAME_SAMPLES || channels < 1 || channels > MAX_CHANNELS) return OPUS_BAD_ARG;
    if ((*env)->GetArrayLength(env, out) < frameSize * channels) return OPUS_BAD_ARG;

    unsigned char data[MAX_PACKET_BYTES];
    const unsigned char *ptr = NULL;
    opus_int32 len = 0;
    if (packet != NULL) {
        jsize available = (*env)->GetArrayLength(env, packet);
        if (length < 0 || length > available || length > MAX_PACKET_BYTES) return OPUS_BAD_ARG;
        (*env)->GetByteArrayRegion(env, packet, 0, length, (jbyte *) data);
        ptr = data;
        len = length;
    }

    opus_int16 pcm[MAX_FRAME_SAMPLES * MAX_CHANNELS];
    int n = opus_decode(dec, ptr, len, pcm, frameSize, fec ? 1 : 0);
    if (n > 0) {
        (*env)->SetShortArrayRegion(env, out, 0, n * channels, pcm);
    }
    return n;
}

void JNI_FN(decoderDestroy)(JNIEnv *env, jclass clazz, jlong handle) {
    (void) env;
    (void) clazz;
    OpusDecoder *dec = (OpusDecoder *) (intptr_t) handle;
    if (dec != NULL) opus_decoder_destroy(dec);
}
