package com.chameleon.chameleon_studio

import android.graphics.Bitmap

/** v2.5.2: frame-accurate C++ caption overlay for MP4 export while the BREAKING pill blink or publisher typing is active. */
class OverlayRaster(json: String, assets: Map<*, *>?) : AutoCloseable {
    private var doc: Long = 0
    private var renderer: Long = 0
    private var lastMs = Long.MIN_VALUE
    private var lastBmp: Bitmap? = null

    init {
        doc = nativeOpen(json)
        renderer = nativeRenderer()
        if (doc == 0L || renderer == 0L) throw IllegalStateException("Could not start the caption renderer for animated export")
        assets?.forEach { (k, v) ->
            if (k is String && v is String && k.isNotBlank() && v.isNotBlank()) nativeAsset(renderer, k, v)
        }
        nativeAsset(renderer, "__video_frame", "live")
    }

    fun bitmap(w: Int, h: Int, timeMs: Long): Bitmap? {
        if (w <= 0 || h <= 0) return lastBmp
        val bucket = timeMs / 33
        if (bucket == lastMs && lastBmp != null) return lastBmp
        val rgba = try {
            nativeRender(renderer, doc, w, h, timeMs.toDouble())
        } catch (_: Throwable) {
            null
        } ?: return lastBmp
        val decoded = decode(rgba, w, h) ?: return lastBmp
        val bmp = if (decoded.width == w && decoded.height == h) decoded
        else Bitmap.createScaledBitmap(decoded, w, h, true).also { if (it != decoded) decoded.recycle() }
        lastBmp?.recycle()
        lastBmp = bmp
        lastMs = bucket
        return bmp
    }

    override fun close() {
        lastBmp?.recycle(); lastBmp = null
        nativeClose(renderer, doc)
        renderer = 0; doc = 0
    }

    companion object {
        init { System.loadLibrary("chameleon_jni") }
        @JvmStatic external fun nativeOpen(json: String): Long
        @JvmStatic external fun nativeRenderer(): Long
        @JvmStatic external fun nativeAsset(renderer: Long, id: String, path: String)
        @JvmStatic external fun nativeRender(renderer: Long, doc: Long, w: Int, h: Int, timeMs: Double): ByteArray?
        @JvmStatic external fun nativeClose(renderer: Long, doc: Long)

        fun of(a: Map<*, *>): OverlayRaster? {
            if (a["captionMotion"] != true) return null
            val json = a["overlayJson"] as? String ?: return null
            return OverlayRaster(json, a["overlayAssets"] as? Map<*, *>)
        }

        fun list(a: Map<*, *>): List<OverlayRaster>? {
            if (a["captionMotion"] != true) return null
            val jsons = a["overlayJsons"] as? List<*> ?: return of(a)?.let { listOf(it) }
            val assets = a["overlayAssetsList"] as? List<*>
            if (jsons.isEmpty()) return null
            val out = ArrayList<OverlayRaster>(jsons.size)
            try {
                jsons.forEachIndexed { i, raw ->
                    val json = raw as? String ?: throw IllegalStateException("Missing slideshow overlay JSON")
                    out.add(OverlayRaster(json, assets?.getOrNull(i) as? Map<*, *>))
                }
                return out
            } catch (t: Throwable) {
                out.forEach { runCatching { it.close() } }
                throw t
            }
        }

        private fun decode(rgba: ByteArray, reqW: Int, reqH: Int): Bitmap? {
            if (rgba.size < 4) return null
            val pixels = rgba.size / 4
            val bw: Int
            val bh: Int
            when {
                rgba.size >= reqW * reqH * 4 -> { bw = reqW; bh = reqH }
                reqW > 0 && pixels % reqW == 0 -> { bw = reqW; bh = pixels / reqW }
                reqH > 0 && pixels % reqH == 0 -> { bh = reqH; bw = pixels / reqH }
                else -> return null
            }
            if (bw <= 0 || bh <= 0 || rgba.size < bw * bh * 4) return null
            val px = IntArray(bw * bh)
            var i = 0
            for (p in px.indices) {
                val r = rgba[i].toInt() and 0xff
                val g = rgba[i + 1].toInt() and 0xff
                val b = rgba[i + 2].toInt() and 0xff
                val a = rgba[i + 3].toInt() and 0xff
                px[p] = (a shl 24) or (r shl 16) or (g shl 8) or b
                i += 4
            }
            val bmp = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888)
            bmp.setPixels(px, 0, bw, 0, 0, bw, bh)
            return bmp
        }
    }
}
