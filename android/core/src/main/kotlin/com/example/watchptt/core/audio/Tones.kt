package com.example.watchptt.core.audio

import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin
import kotlin.random.Random

/**
 * Radio beeps, modelled after the KRT companion app (BeepService): TX start 800 Hz, RX start
 * 1000 Hz, RX end 700 Hz (100 ms sine with fade in/out) and a squelch-tail hiss at TX end (250 ms).
 * Generated as 16 bit mono PCM.
 */
object Tones {
    private const val BEEP_MS = 100
    private const val LEVEL = 0.3 * 0.5 // KRT: beep volume 0.3, master 0.5

    fun txStart(sampleRate: Int = 48_000): ShortArray = beep(800.0, BEEP_MS, sampleRate)
    fun rxStart(sampleRate: Int = 48_000): ShortArray = beep(1000.0, BEEP_MS, sampleRate)
    fun rxEnd(sampleRate: Int = 48_000): ShortArray = beep(700.0, BEEP_MS, sampleRate)
    fun txEnd(sampleRate: Int = 48_000, random: Random = Random.Default): ShortArray = hiss(250, sampleRate, random)

    fun beep(frequency: Double, durationMs: Int, sampleRate: Int, level: Double = LEVEL): ShortArray {
        val n = sampleRate * durationMs / 1000
        return ShortArray(n) { i ->
            val envelope = when {
                i < n * 0.1 -> i / (n * 0.1)
                i > n * 0.8 -> (n - i) / (n * 0.2)
                else -> 1.0
            }
            toPcm(sin(2 * PI * frequency * i / sampleRate) * level * envelope)
        }
    }

    /** Band-passed noise with a short descending chirp and exponential decay (squelch tail). */
    fun hiss(durationMs: Int, sampleRate: Int, random: Random = Random.Default): ShortArray {
        val n = sampleRate * durationMs / 1000
        val alphaLo = (2 * PI * 800 / (2 * PI * 800 + sampleRate))
        val alphaHi = (2 * PI * 5500 / (2 * PI * 5500 + sampleRate))
        var lp1 = 0.0
        var lp2 = 0.0
        return ShortArray(n) { i ->
            val pos = i.toDouble() / n
            val envelope = exp(-4.5 * pos)
            val chirp = if (pos < 0.15) {
                val f = 3200 - 2000 * (pos / 0.15)
                sin(2 * PI * f * i / sampleRate) * (1.0 - pos / 0.15) * 0.25
            } else {
                0.0
            }
            val noise = random.nextDouble() * 2.0 - 1.0
            lp2 += alphaHi * (noise - lp2)
            lp1 += alphaLo * (lp2 - lp1)
            val band = lp2 - lp1
            toPcm((band + chirp) * 0.4 * 0.5 * envelope)
        }
    }

    private fun toPcm(v: Double): Short = (v.coerceIn(-1.0, 1.0) * Short.MAX_VALUE).toInt().toShort()
}
