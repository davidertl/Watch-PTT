package com.example.watchptt.opus

/** JNI declarations; implemented in src/main/cpp/opus_jni.c. */
internal object OpusNative {
    init {
        System.loadLibrary("watchptt_opus")
    }

    @JvmStatic external fun version(): String

    @JvmStatic external fun encoderCreate(sampleRate: Int, channels: Int, bitrate: Int, complexity: Int, packetLossPercent: Int): Long

    @JvmStatic external fun encoderSetBitrate(handle: Long, bitrate: Int): Int

    @JvmStatic external fun encode(handle: Long, pcm: ShortArray, frameSize: Int, channels: Int, out: ByteArray): Int

    @JvmStatic external fun encoderDestroy(handle: Long)

    @JvmStatic external fun decoderCreate(sampleRate: Int, channels: Int): Long

    @JvmStatic external fun decode(
        handle: Long,
        packet: ByteArray?,
        length: Int,
        out: ShortArray,
        frameSize: Int,
        channels: Int,
        fec: Boolean,
    ): Int

    @JvmStatic external fun decoderDestroy(handle: Long)
}
