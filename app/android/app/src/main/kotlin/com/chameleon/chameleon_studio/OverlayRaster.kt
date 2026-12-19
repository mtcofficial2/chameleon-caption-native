package com.chameleon.chameleon_studio

import android.opengl.GLES20

/** v2.5.4: C++ caption overlay for MP4 export. Native code uploads GLES textures; Kotlin never touches pixels. */
class OverlayRaster(json: String, assets: Map<*, *>?) : AutoCloseable {
    private var handle: Long = 0

    init {
        handle = nativeOpen(json)
        if (handle == 0L) throw IllegalStateException("Could not start the caption renderer for animated export")
        assets?.forEach { (k, v) ->
            if (k is String && v is String && k.isNotBlank() && v.isNotBlank()) nativeAsset(handle, k, v)
        }
        nativeAsset(handle, "__video_frame", "live")
    }

    /** Bind [texId] and upload the overlay for [timeMs]. Returns true when the GPU texture changed. */
    fun updateTexture(texId: Int, w: Int, h: Int, timeMs: Long): Boolean {
        if (handle == 0L || texId == 0 || w <= 0 || h <= 0) return false
        return nativeUpdateOverlayTexture(handle, texId, timeMs.toDouble(), w, h)
    }

    override fun close() {
        if (handle != 0L) nativeClose(handle)
        handle = 0
    }

    companion object {
        init { System.loadLibrary("chameleon_jni") }
        @JvmStatic external fun nativeOpen(json: String): Long
        @JvmStatic external fun nativeAsset(handle: Long, id: String, path: String)
        @JvmStatic external fun nativeUpdateOverlayTexture(handle: Long, texId: Int, animMs: Double, reqW: Int, reqH: Int): Boolean
        @JvmStatic external fun nativeClose(handle: Long)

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

        fun newOverlayTex(): Int {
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
}
