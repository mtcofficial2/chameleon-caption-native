package com.chameleon.chameleon_studio

import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/**
 * v2.2.2 Wave 3C auto silence removal: decodes a clip range to 44.1 kHz stereo PCM on-device (MediaExtractor + MediaCodec via
 * PcmSource) and returns the RMS level in dBFS of every [windowMs] window. The Flutter side (wave3c.dart detectSpeech) turns
 * the envelope into speech intervals with the user's threshold / minimum pause / padding, so the sliders preview instantly
 * without decoding again.
 */
object SilenceDetector {
    const val FLOOR_DB = -100.0

    fun levels(path: String, startMs: Long, endMs: Long, windowMs: Int, cancelled: () -> Boolean = { false }): DoubleArray {
        val win = max(1, AudioMixer.RATE * windowMs.coerceIn(10, 200) / 1000)
        val src = PcmSource.open(path, startMs * 1000, endMs * 1000, 1.0, false, "clip audio")
        val out = ArrayList<Double>()
        val buf = FloatArray(win * 2)
        try {
            while (true) {
                if (cancelled()) break
                val got = src.read(buf, win)
                if (got <= 0) break
                var sum = 0.0
                for (i in 0 until got * 2) sum += buf[i].toDouble() * buf[i]
                out.add(dbfs(sqrt(sum / (got * 2))))
                if (got < win) break
            }
        } finally { src.release() }
        return out.toDoubleArray()
    }

    fun dbfs(rms: Double): Double = if (rms <= 1e-5) FLOOR_DB else (20 * log10(rms)).coerceAtLeast(FLOOR_DB)
}
