package com.example.watchptt.wear.radio

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Process
import android.util.Log
import androidx.core.content.ContextCompat
import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.audio.RxMixer
import com.example.watchptt.core.audio.StreamKey
import com.example.watchptt.core.radio.AudioFrameSink
import com.example.watchptt.opus.OpusDecoder
import com.example.watchptt.opus.OpusEncoder
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.thread
import kotlin.concurrent.withLock

/**
 * Audio path of the watch (PROTOCOL.md 9.4):
 * - TX: AudioRecord 48 kHz mono (VOICE_COMMUNICATION) → 20 ms frames → Opus → [sendPacket].
 * - RX: one decoder + jitter buffer per stream, mixed with the local beeps → AudioTrack.
 *
 * The playback thread sleeps while nothing is received; the AudioTrack and audio focus are only
 * held while audio is playing.
 */
class AudioEngine(context: Context) : AudioFrameSink {
    private val appContext = context.applicationContext
    private val audioManager = appContext.getSystemService(AudioManager::class.java)

    private val mixer = RxMixer(decoderFactory = { OpusDecoder(SAMPLE_RATE, 1, FRAME_SAMPLES) }, frameSamples = FRAME_SAMPLES)
    private val signalLock = ReentrantLock()
    private val activity = signalLock.newCondition()

    /** Output gain for received speech (0..1). */
    @Volatile
    var volume: Float = 0.8f

    /** Opus bitrate from the server's audio profile. */
    @Volatile
    var bitrate: Int = 32_000

    @Volatile
    private var playbackRunning = false
    private var playbackThread: Thread? = null

    @Volatile
    private var capturing = false
    private var captureThread: Thread? = null

    private val playbackAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    private val focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
        .setAudioAttributes(playbackAttributes)
        .setWillPauseWhenDucked(false)
        .setOnAudioFocusChangeListener { }
        .build()

    // ------------------------------------------------------------------ receive

    override fun onAudio(stream: StreamKey, seq: Long, opus: ByteArray) {
        mixer.push(stream, seq, opus)
        signal()
    }

    /** Ends the streams of a sender (`rx_stop`): remaining packets are played, no concealment. */
    fun markEnded(kind: FrameKind, channel: Int, sender: Int) = mixer.markEnded(kind, channel, sender)

    fun playTone(pcm: ShortArray) {
        mixer.playTone(pcm)
        signal()
    }

    @Synchronized
    fun startPlayback() {
        if (playbackRunning) return
        playbackRunning = true
        playbackThread = thread(name = "watchptt-playback", isDaemon = true) { playbackLoop() }
    }

    @Synchronized
    fun stopPlayback() {
        playbackRunning = false
        signal()
        playbackThread?.join(1_000)
        playbackThread = null
        mixer.clear()
    }

    private fun signal() = signalLock.withLock { activity.signalAll() }

    private fun playbackLoop() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        val silence = ShortArray(FRAME_SAMPLES)
        var track: AudioTrack? = null
        var idleFrames = 0
        try {
            while (playbackRunning) {
                val frame = mixer.pull(volume)
                if (frame == null && !mixer.hasActivity()) {
                    if (track != null) {
                        if (++idleFrames <= IDLE_FRAMES_BEFORE_RELEASE) {
                            track.write(silence, 0, FRAME_SAMPLES, AudioTrack.WRITE_BLOCKING)
                        } else {
                            releaseTrack(track)
                            track = null
                        }
                        continue
                    }
                    signalLock.withLock {
                        if (playbackRunning && !mixer.hasActivity()) activity.await(IDLE_WAIT_MS, TimeUnit.MILLISECONDS)
                    }
                    continue
                }
                idleFrames = 0
                if (track == null) {
                    track = createTrack()
                    if (track == null) {
                        // Output unavailable: keep consuming at real-time pace.
                        Thread.sleep(FRAME_MS)
                        continue
                    }
                    audioManager.requestAudioFocus(focusRequest)
                    track.play()
                }
                track.write(frame ?: silence, 0, FRAME_SAMPLES, AudioTrack.WRITE_BLOCKING)
            }
        } catch (e: RuntimeException) {
            Log.e(TAG, "playback failed", e)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
        } finally {
            track?.let { releaseTrack(it) }
        }
    }

    private fun createTrack(): AudioTrack? = try {
        val minBuffer = AudioTrack.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        AudioTrack.Builder()
            .setAudioAttributes(playbackAttributes)
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build(),
            )
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            .setBufferSizeInBytes(maxOf(minBuffer, FRAME_SAMPLES * 2 * 4))
            .build()
    } catch (e: RuntimeException) {
        Log.e(TAG, "AudioTrack unavailable", e)
        null
    }

    private fun releaseTrack(track: AudioTrack) {
        runCatching {
            track.pause()
            track.flush()
        }
        track.release()
        audioManager.abandonAudioFocusRequest(focusRequest)
    }

    // ------------------------------------------------------------------ transmit

    val isCapturing: Boolean get() = capturing

    /**
     * Starts recording and encoding; every 20 ms Opus packet is passed to [sendPacket] on the
     * capture thread. Returns false without RECORD_AUDIO permission.
     */
    @Synchronized
    fun startCapture(sendPacket: (ByteArray) -> Unit): Boolean {
        if (capturing) return true
        if (!hasRecordPermission()) return false
        capturing = true
        val rate = bitrate
        captureThread = thread(name = "watchptt-capture", isDaemon = true) { captureLoop(rate, sendPacket) }
        return true
    }

    @Synchronized
    fun stopCapture() {
        capturing = false
        captureThread?.join(500)
        captureThread = null
    }

    private fun hasRecordPermission(): Boolean =
        ContextCompat.checkSelfPermission(appContext, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun captureLoop(rate: Int, sendPacket: (ByteArray) -> Unit) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            capturing = false
            return
        }
        val minBuffer = AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val record = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(minBuffer, FRAME_SAMPLES * 2 * 4),
            )
        } catch (e: RuntimeException) {
            Log.e(TAG, "AudioRecord unavailable", e)
            capturing = false
            return
        }
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            capturing = false
            return
        }
        val encoder = try {
            OpusEncoder(sampleRate = SAMPLE_RATE, channels = 1, bitrate = rate, frameSamples = FRAME_SAMPLES)
        } catch (e: RuntimeException) {
            Log.e(TAG, "Opus encoder unavailable", e)
            record.release()
            capturing = false
            return
        }
        val pcm = ShortArray(FRAME_SAMPLES)
        try {
            record.startRecording()
            while (capturing) {
                var filled = 0
                while (filled < FRAME_SAMPLES && capturing) {
                    val n = record.read(pcm, filled, FRAME_SAMPLES - filled, AudioRecord.READ_BLOCKING)
                    if (n <= 0) break
                    filled += n
                }
                if (filled < FRAME_SAMPLES) {
                    if (!capturing) break
                    continue
                }
                sendPacket(encoder.encode(pcm))
            }
        } catch (e: RuntimeException) {
            Log.e(TAG, "capture failed", e)
        } finally {
            runCatching { record.stop() }
            record.release()
            encoder.close()
            capturing = false
        }
    }

    companion object {
        private const val TAG = "WatchPttAudio"
        const val SAMPLE_RATE = 48_000
        const val FRAME_SAMPLES = 960
        private const val FRAME_MS = 20L
        private const val IDLE_FRAMES_BEFORE_RELEASE = 25 // 500 ms of silence after the last audio
        private const val IDLE_WAIT_MS = 1_000L
    }
}
