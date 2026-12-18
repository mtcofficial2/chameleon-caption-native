package com.chameleon.chameleon_studio

import kotlin.math.max
import kotlin.math.min

/** Normalized 0..1 crop of the composed canvas. Identity when the full frame is kept. */
data class FrameCrop(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width: Float get() = (right - left).coerceAtLeast(0.08f)
    val height: Float get() = (bottom - top).coerceAtLeast(0.08f)
    val active: Boolean get() = left > 0.0005f || top > 0.0005f || right < 0.9995f || bottom < 0.9995f

    fun mapX(x: Float): Float {
        val u = (x + 1f) / 2f
        val u2 = (u - left) / width
        return u2 * 2f - 1f
    }

    fun mapY(y: Float): Float {
        val v = (1f - y) / 2f
        val v2 = (v - top) / height
        return 1f - v2 * 2f
    }

    companion object {
        val identity = FrameCrop(0f, 0f, 1f, 1f)

        fun of(a: Map<*, *>?): FrameCrop {
            if (a == null) return identity
            fun n(k: String, d: Float) = ((a[k] as Number?) ?: d).toFloat()
            var l = n("cropLeft", 0f).coerceIn(0f, 1f)
            var t = n("cropTop", 0f).coerceIn(0f, 1f)
            var r = n("cropRight", 1f).coerceIn(0f, 1f)
            var b = n("cropBottom", 1f).coerceIn(0f, 1f)
            if (r < l) { val s = l; l = r; r = s }
            if (b < t) { val s = t; t = b; b = s }
            if (r - l < 0.08f) {
                val mid = (l + r) / 2f
                l = (mid - 0.04f).coerceIn(0f, 0.92f)
                r = l + 0.08f
            }
            if (b - t < 0.08f) {
                val mid = (t + b) / 2f
                t = (mid - 0.04f).coerceIn(0f, 0.92f)
                b = t + 0.08f
            }
            return FrameCrop(l, t, r, b)
        }

        fun origSize(a: Map<*, *>, outW: Int, outH: Int): Pair<Int, Int> {
            val ow = ((a["origWidth"] as Number?) ?: outW).toInt().coerceAtLeast(2)
            val oh = ((a["origHeight"] as Number?) ?: outH).toInt().coerceAtLeast(2)
            return ow to oh
        }
    }
}

fun evenDim(v: Int): Int = max(2, v and 1.inv())
fun clampDim(v: Int): Int = min(4096, evenDim(v))
