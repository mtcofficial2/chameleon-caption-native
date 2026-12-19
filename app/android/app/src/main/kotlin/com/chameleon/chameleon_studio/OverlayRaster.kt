package com.chameleon.chameleon_studio

import android.graphics.Bitmap
import android.opengl.GLES20
import android.opengl.GLUtils

/** v2.5.3: frame-accurate C++ caption overlay for MP4 export, cached by discrete blink / typing state. */
class OverlayRaster(json: String, assets: Map<*, *>?) : AutoCloseable {
    private var doc: Long = 0
    private var renderer: Long = 0
    private var lastKey = Long.MIN_VALUE
    private var lastBmp: Bitmap? = null
    private var px: IntArray? = null
    private val retired = ArrayList<Bitmap>()
    private val cache = object : LinkedHashMap<Long, Bitmap>(8, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, Bitmap>?): Boolean {
            if (size <= maxCached) return false
            eldest?.value?.let { retired.add(it) }
            return true
        }
    }
    val motionFlags: Int
    val blinkOnly: Boolean get() = motionFlags == 1
    var rasterCount: Int = 0
        private set

    init {
        doc = nativeOpen(json)
        renderer = nativeRenderer()
        if (doc == 0L || renderer == 0L) throw IllegalStateException("Could not start the caption renderer for animated export")
        assets?.forEach { (k, v) ->
            if (k is String && v is String && k.isNotBlank() && v.isNotBlank()) nativeAsset(renderer, k, v)
        }
        nativeAsset(renderer, "__video_frame", "live")
        motionFlags = nativeMotionFlags(doc)
    }

    private val maxCached: Int get() = if (blinkOnly) 2 else 8

    fun stateKey(timeMs: Long): Long = nativeAnimState(doc, timeMs.toDouble())

    fun bitmap(w: Int, h: Int, timeMs: Long): Bitmap? {
        if (w <= 0 || h <= 0) return lastBmp
        val key = stateKey(timeMs)
        cache[key]?.let {
            lastKey = key
            lastBmp = it
            return it
        }
        if (key == lastKey && lastBmp != null) return lastBmp
        val rgba = try {
            nativeRender(renderer, doc, w, h, timeMs.toDouble())
        } catch (_: Throwable) {
            null
        } ?: return lastBmp
        val decoded = decodeInto(rgba, w, h) ?: return lastBmp
        val bmp = if (decoded.width == w && decoded.height == h) decoded
        else Bitmap.createScaledBitmap(decoded, w, h, true).also { if (it !== decoded) decoded.recycle() }
        cache[key] = bmp
        lastBmp = bmp
        lastKey = key
        rasterCount++
        return bmp
    }

    override fun close() {
        cache.values.forEach { if (!it.isRecycled) it.recycle() }
        retired.forEach { if (!it.isRecycled) it.recycle() }
        cache.clear()
        retired.clear()
        lastBmp = null
        px = null
        nativeClose(renderer, doc)
        renderer = 0; doc = 0
    }

    private fun decodeInto(rgba: ByteArray, reqW: Int, reqH: Int): Bitmap? {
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
        val n = bw * bh
        val buf = px?.takeIf { it.size == n } ?: IntArray(n).also { px = it }
        var i = 0
        for (p in 0 until n) {
            val r = rgba[i].toInt() and 0xff
            val g = rgba[i + 1].toInt() and 0xff
            val b = rgba[i + 2].toInt() and 0xff
            val a = rgba[i + 3].toInt() and 0xff
            buf[p] = (a shl 24) or (r shl 16) or (g shl 8) or b
            i += 4
        }
        val bmp = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888)
        bmp.setPixels(buf, 0, bw, 0, 0, bw, bh)
        return bmp
    }

    companion object {
        init { System.loadLibrary("chameleon_jni") }
        @JvmStatic external fun nativeOpen(json: String): Long
        @JvmStatic external fun nativeRenderer(): Long
        @JvmStatic external fun nativeAsset(renderer: Long, id: String, path: String)
        @JvmStatic external fun nativeAnimState(doc: Long, timeMs: Double): Long
        @JvmStatic external fun nativeMotionFlags(doc: Long): Int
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
    }
}

/** GPU textures keyed by the discrete caption-motion state so unchanged frames skip JNI, raster, and texImage2D. */
class OverlayTexCache(private val raster: OverlayRaster) {
    private val textures = LinkedHashMap<Long, Int>(8, 0.75f, true)
    var tex: Int = 0
        private set
    var uploads: Int = 0
        private set

    fun sync(w: Int, h: Int, timeMs: Long): Int {
        val key = raster.stateKey(timeMs)
        textures[key]?.let {
            tex = it
            return it
        }
        val bmp = raster.bitmap(w, h, timeMs) ?: return tex
        val id = newTex()
        GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
        textures[key] = id
        tex = id
        uploads++
        val max = if (raster.blinkOnly) 2 else 8
        while (textures.size > max) {
            val eldest = textures.entries.iterator().next()
            textures.remove(eldest.key)
            if (eldest.value != tex) GLES20.glDeleteTextures(1, intArrayOf(eldest.value), 0)
        }
        return tex
    }

    fun release() {
        val ids = textures.values.toIntArray()
        if (ids.isNotEmpty()) runCatching { GLES20.glDeleteTextures(ids.size, ids, 0) }
        textures.clear()
        tex = 0
    }

    private fun newTex(): Int {
        val t = IntArray(1)
        GLES20.glGenTextures(1, t, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, t[0])
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        return t[0]
    }
}
