package com.chameleon.chameleon_studio

import android.opengl.GLES20

/** v2.5.4: frame-accurate C++ caption overlay for MP4 export, uploaded on the GL thread with dirty rects. */
class OverlayRaster(json: String, assets: Map<*, *>?) : AutoCloseable {
    private var doc: Long = 0
    private var renderer: Long = 0
    val motionFlags: Int
    val blinkOnly: Boolean get() = motionFlags == 1
    var rasterCount: Int = 0
        private set

    init {
        doc = nativeOpen(json)
        renderer = nativeRenderer()
        if (doc == 0L || renderer == 0L) throw IllegalStateException("Could not start the caption renderer for animated export")
        nativeBind(renderer, doc)
        assets?.forEach { (k, v) ->
            if (k is String && v is String && k.isNotBlank() && v.isNotBlank()) nativeAsset(renderer, k, v)
        }
        nativeAsset(renderer, "__video_frame", "live")
        motionFlags = nativeMotionFlags(doc)
    }

    fun stateKey(timeMs: Long): Long = nativeAnimState(doc, timeMs.toDouble())

    /** Direct GLES upload. Returns true when the texture changed. Must run on the export GL thread. */
    fun renderLayers(w: Int, h: Int): Array<ByteArray>? =
        if (renderer == 0L || doc == 0L) null else nativeRenderLayers(renderer, doc, w, h)

    fun updateTexture(texId: Int, w: Int, h: Int, timeMs: Long): Boolean {
        if (renderer == 0L || texId == 0 || w <= 0 || h <= 0) return false
        val uploaded = nativeUpdateOverlayTexture(renderer, texId, timeMs.toDouble(), w, h)
        if (uploaded) rasterCount++
        return uploaded
    }

    override fun close() {
        nativeClose(renderer, doc)
        renderer = 0; doc = 0
    }

    companion object {
        init { System.loadLibrary("chameleon_jni") }
        @JvmStatic external fun nativeOpen(json: String): Long
        @JvmStatic external fun nativeRenderer(): Long
        @JvmStatic external fun nativeBind(renderer: Long, doc: Long)
        @JvmStatic external fun nativeAsset(renderer: Long, id: String, path: String)
        @JvmStatic external fun nativeAnimState(doc: Long, timeMs: Double): Long
        @JvmStatic external fun nativeMotionFlags(doc: Long): Int
        @JvmStatic external fun nativeRender(renderer: Long, doc: Long, w: Int, h: Int, timeMs: Double): ByteArray?
        @JvmStatic external fun nativeUpdateOverlayTexture(handle: Long, texId: Int, animMs: Double, reqW: Int, reqH: Int): Boolean
        @JvmStatic external fun nativeRenderLayers(renderer: Long, doc: Long, w: Int, h: Int): Array<ByteArray>?
        @JvmStatic external fun nativeClose(renderer: Long, doc: Long)

        fun of(a: Map<*, *>): OverlayRaster? {
            if (a["captionMotion"] != true) return null
            val json = a["overlayJson"] as? String ?: return null
            return OverlayRaster(json, a["overlayAssets"] as? Map<*, *>)
        }

        fun layersOf(a: Map<*, *>): OverlayRaster? {
            val json = a["layerJson"] as? String ?: a["overlayJson"] as? String ?: return null
            if (a["nativeLayers"] != true && a["captionMotion"] != true) return null
            return OverlayRaster(json, (a["overlayAssets"] as? Map<*, *>) ?: (a["layerAssets"] as? Map<*, *>))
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

/** One GPU texture updated in C++: unchanged blink/typing frames skip raster and GL uploads. */
class OverlayTexCache(private val raster: OverlayRaster) {
    var tex: Int = 0
        private set
    var uploads: Int = 0
        private set

    fun sync(w: Int, h: Int, timeMs: Long): Int {
        if (tex == 0) tex = newTex()
        if (raster.updateTexture(tex, w, h, timeMs)) uploads++
        return tex
    }

    fun release() {
        if (tex != 0) runCatching { GLES20.glDeleteTextures(1, intArrayOf(tex), 0) }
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
