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
        val bucket = timeMs / 33
        if (bucket == lastMs && lastBmp != null) return lastBmp
        val rgba = nativeRender(renderer, doc, w, h, timeMs.toDouble()) ?: return lastBmp
        val n = w * h
        if (rgba.size < n * 4) return lastBmp
        val px = IntArray(n)
        var i = 0
        for (p in 0 until n) {
            val r = rgba[i].toInt() and 0xff
            val g = rgba[i + 1].toInt() and 0xff
            val b = rgba[i + 2].toInt() and 0xff
            val a = rgba[i + 3].toInt() and 0xff
            px[p] = (a shl 24) or (r shl 16) or (g shl 8) or b
            i += 4
        }
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        bmp.setPixels(px, 0, w, 0, 0, w, h)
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
    }
}
