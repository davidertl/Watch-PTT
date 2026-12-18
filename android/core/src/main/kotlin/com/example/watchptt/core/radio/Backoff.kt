package com.example.watchptt.core.radio

import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.random.Random

/**
 * Exponential reconnect back-off with jitter (same parameters as the KRT companion app:
 * 1 s initial, factor 2, 30 s cap, +/-30 % jitter, at least 500 ms).
 */
class Backoff(
    private val initialMs: Long = 1_000,
    private val maxMs: Long = 30_000,
    private val factor: Double = 2.0,
    private val jitter: Double = 0.3,
    private val random: Random = Random.Default,
) {
    /** Delay before reconnect attempt number [attempt] (0-based). */
    fun delayMs(attempt: Int): Long {
        val base = min(initialMs * factor.pow(attempt.coerceIn(0, 30)), maxMs.toDouble())
        val j = base * jitter * (random.nextDouble() * 2 - 1)
        return max(500L, (base + j).toLong())
    }
}
