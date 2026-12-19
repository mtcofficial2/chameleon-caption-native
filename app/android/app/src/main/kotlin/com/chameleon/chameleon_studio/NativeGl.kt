package com.chameleon.chameleon_studio

import android.opengl.GLES20

/** v2.6.0: cached GLES2 compositor. Falls back to the Kotlin draw path if init fails. */
object NativeGl {
    init { System.loadLibrary("chameleon_jni") }
    @Volatile var ready: Boolean = false
        private set

    fun init(): Boolean {
        ready = runCatching { nativeInit() }.getOrDefault(false)
        return ready
    }

    fun release() {
        runCatching { nativeRelease() }
        ready = false
    }

    fun drawOes(tex: Int, st: FloatArray, pos: FloatArray, uv: FloatArray, blend: Boolean = false) {
        if (ready) nativeDrawOes(tex, st, pos, uv, blend)
    }

    fun drawBlur(tex: Int, st: FloatArray, pos: FloatArray, uv: FloatArray, rx: Float, ry: Float) {
        if (ready) nativeDrawBlur(tex, st, pos, uv, rx, ry)
    }

    fun drawLayer(tex: Int, alpha: Float, pos: FloatArray, uv: FloatArray) {
        if (ready) nativeDrawLayer(tex, alpha, pos, uv)
    }

    fun drawTicker(tex: Int, u0: Float, u1: Float, top: Float) {
        if (ready) nativeDrawTicker(tex, u0, u1, top)
    }

    fun drawWaveform(tex: Int, bot: Float, top: Float) {
        if (ready) nativeDrawWaveform(tex, bot, top)
    }

    fun rasterWaveform(levels: FloatArray?, bands: Int, frame: Int, w: Int, stripH: Int, style: String, argb: Int): ByteArray? =
        runCatching { nativeRasterWaveform(levels, bands, frame, w, stripH, style, argb) }.getOrNull()

    fun rasterTickerLoop(text: String, barH: Int, bg: Int, fg: Int, loopOut: DoubleArray, widthOut: IntArray): ByteArray? =
        runCatching { nativeRasterTickerLoop(text, barH, bg, fg, loopOut, widthOut) }.getOrNull()

    fun rasterTickerLabel(label: String, barH: Int, bg: Int, fg: Int, widthOut: IntArray): ByteArray? =
        runCatching { nativeRasterTickerLabel(label, barH, bg, fg, widthOut) }.getOrNull()

    fun uploadWaveform(tex: Int, levels: FloatArray?, bands: Int, frame: Int, w: Int, stripH: Int, style: String, argb: Int, full: Boolean): Boolean =
        runCatching { nativeUploadWaveform(tex, levels, bands, frame, w, stripH, style, argb, full) }.getOrDefault(false)

    fun tickerUv(offset: Double, loop: Double, viewW: Int, out: FloatArray) {
        runCatching { nativeTickerUv(offset, loop, viewW, out) }
    }

    fun uploadRgba(tex: Int, rgba: ByteArray, w: Int, h: Int, full: Boolean, x: Int = 0, y: Int = 0, dw: Int = w, dh: Int = h): Boolean =
        runCatching { nativeUploadRgba(tex, rgba, w, h, x, y, dw, dh, full) }.getOrDefault(false)

    fun newTex(): Int {
        val t = IntArray(1)
        GLES20.glGenTextures(1, t, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, t[0])
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        return t[0]
    }

    @JvmStatic external fun nativeInit(): Boolean
    @JvmStatic external fun nativeRelease()
    @JvmStatic external fun nativeDrawOes(tex: Int, st: FloatArray, pos: FloatArray, uv: FloatArray, blend: Boolean)
    @JvmStatic external fun nativeDrawBlur(tex: Int, st: FloatArray, pos: FloatArray, uv: FloatArray, rx: Float, ry: Float)
    @JvmStatic external fun nativeDrawLayer(tex: Int, alpha: Float, pos: FloatArray, uv: FloatArray)
    @JvmStatic external fun nativeDrawTicker(tex: Int, u0: Float, u1: Float, top: Float)
    @JvmStatic external fun nativeDrawWaveform(tex: Int, bot: Float, top: Float)
    @JvmStatic external fun nativeRasterWaveform(levels: FloatArray?, bands: Int, frame: Int, w: Int, stripH: Int, style: String, argb: Int): ByteArray?
    @JvmStatic external fun nativeRasterTickerLoop(text: String, barH: Int, bg: Int, fg: Int, loopOut: DoubleArray, widthOut: IntArray): ByteArray?
    @JvmStatic external fun nativeRasterTickerLabel(label: String, barH: Int, bg: Int, fg: Int, widthOut: IntArray): ByteArray?
    @JvmStatic external fun nativeUploadWaveform(tex: Int, levels: FloatArray?, bands: Int, frame: Int, w: Int, stripH: Int, style: String, argb: Int, full: Boolean): Boolean
    @JvmStatic external fun nativeTickerUv(offset: Double, loop: Double, viewW: Int, outUv: FloatArray)
    @JvmStatic external fun nativeUploadRgba(tex: Int, rgba: ByteArray, w: Int, h: Int, x: Int, y: Int, dw: Int, dh: Int, full: Boolean): Boolean
}
