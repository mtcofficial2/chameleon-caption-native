package com.chameleon.chameleon_studio

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.opengl.GLUtils
import android.view.Surface
import java.io.File
import java.io.OutputStream
import java.nio.ByteBuffer
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** v2.2.0 Wave 3A: native JPEG still encoding (Android Bitmap -> libjpeg-turbo). */
object StillEncoder {
    /** Decodes the lossless PNG at [png], flattens it over an opaque [background] (JPEG has no alpha) and writes JPEG [quality] to [out]. */
    fun pngToJpeg(png: String, out: OutputStream, quality: Int, background: Int = Color.WHITE) {
        val src = BitmapFactory.decodeFile(png, BitmapFactory.Options().apply { inPreferredConfig = Bitmap.Config.ARGB_8888 })
            ?: throw IllegalStateException("Could not read the exported image")
        val flat = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
        try {
            val c = Canvas(flat)
            c.drawColor(background or 0xFF000000.toInt())
            c.drawBitmap(src, 0f, 0f, Paint(Paint.FILTER_BITMAP_FLAG))
            if (!flat.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(40, 100), out)) throw IllegalStateException("JPEG encoding failed")
        } finally { src.recycle(); flat.recycle() }
    }
}

/**
 * v2.2.0 Wave 3A: carousel slides -> one MP4. Each slide is a full C++-rendered PNG; it is held for [secondsPerSlide] and handed over
 * with a cut, a crossfade or a dip to black. 30 fps H.264 (High profile, VBR) through MediaCodec + OpenGL ES; optional looping
 * background music (AudioMixer) with fade-in / fade-out. Only the current and next slide textures are kept on the GPU.
 */
class SlideshowExporter(
    private val slides: List<String>,
    private val outPath: String,
    outW: Int,
    outH: Int,
    private val secondsPerSlide: Double,
    private val transition: String,
    private val transitionMs: Int,
    private val progress: (Double) -> Unit,
    private val cancelled: () -> Boolean,
    private val bitrate: Int = 0,
    private val bgAudio: String? = null,
    private val bgVolume: Double = 0.6,
    private val fadeInSec: Double = 0.0,
    private val fadeOutSec: Double = 0.0,
    private val overlayRasters: List<OverlayRaster>? = null,
) {
    private val w = outW and 1.inv()
    private val h = outH and 1.inv()
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    fun run(): Map<String, Any> {
        require(slides.isNotEmpty()) { "No slides to export" }
        val per = secondsPerSlide.coerceIn(1.0, 10.0)
        val totalSec = per * slides.size
        val totalUs = (totalSec * 1_000_000).toLong()
        val frames = (totalSec * Wave2c.FPS).roundToInt()
        val trSec = if (transition == "cut") 0.0 else (transitionMs / 1000.0).coerceIn(0.0, per / 2)
        var audioFormat: MediaFormat? = null
        var packets: List<AudioMixer.Packet> = emptyList()
        if (!bgAudio.isNullOrEmpty() && File(bgAudio).exists()) {
            val r = AudioMixer(listOf(Segment(slides[0], 0, totalUs)), 1.0, 0.0, fadeInSec, fadeOutSec, bgAudio, bgVolume, cancelled) { p -> progress(p * 0.15) }.run()
            if (r != null) { audioFormat = r.format; packets = r.packets }
        }
        val base = if (audioFormat != null) 0.15 else 0.0
        val fmt = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            val fallbackBps = ((w.toLong() * h) * 20_000_000L / (1080L * 1920L)).coerceIn(6_000_000L, 40_000_000L).toInt()
            setInteger(MediaFormat.KEY_BIT_RATE, if (bitrate > 0) bitrate.coerceIn(300_000, 60_000_000) else fallbackBps)
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
            setInteger(MediaFormat.KEY_FRAME_RATE, Wave2c.FPS)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        var encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        try {
            val hp = MediaFormat(fmt).apply { setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileHigh) }
            encoder.configure(hp, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        } catch (e: Exception) {
            runCatching { encoder.release() }
            encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            encoder.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        }
        val surface = encoder.createInputSurface()
        encoder.start()
        setupEgl(surface)
        val muxer = MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxVideo = -1; var muxAudio = -1; var started = false
        val info = MediaCodec.BufferInfo()
        fun drain(eos: Boolean) {
            var idle = 0
            while (true) {
                val ix = encoder.dequeueOutputBuffer(info, if (eos) 10_000 else 0)
                if (ix == MediaCodec.INFO_TRY_AGAIN_LATER) { if (eos && ++idle < 500) continue else break }
                if (ix == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    muxVideo = muxer.addTrack(encoder.outputFormat)
                    audioFormat?.let { muxAudio = muxer.addTrack(it) }
                    muxer.start(); started = true; continue
                }
                if (ix < 0) continue
                val out = encoder.getOutputBuffer(ix)!!
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                if (info.size > 0 && started) { out.position(info.offset); out.limit(info.offset + info.size); muxer.writeSampleData(muxVideo, out, info) }
                encoder.releaseOutputBuffer(ix, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            }
        }
        // slide index -> (texture, width, height); at most two live at a time
        val texCache = HashMap<Int, Triple<Int, Int, Int>>()
        var overlayTex = 0
        val overlayTexIds = overlayRasters?.let { IntArray(it.size) }
        val edgeLimit = min(GlUtil.maxTextureSize(), 8192)
        fun tex(i: Int): Triple<Int, Int, Int> = texCache.getOrPut(i) {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(slides[i], opts)
            var sample = 1
            while (max(opts.outWidth, opts.outHeight) / sample > edgeLimit) sample *= 2
            val bmp = BitmapFactory.decodeFile(slides[i], BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 })
                ?: throw IllegalStateException("Could not read slide " + (i + 1))
            val t = Triple(GlUtil.tex2dPhoto(bmp), bmp.width, bmp.height); bmp.recycle(); t
        }
        fun dropBefore(i: Int) {
            for (k in texCache.keys.filter { it < i }) { GLES20.glDeleteTextures(1, intArrayOf(texCache[k]!!.first), 0); texCache.remove(k) }
        }
        try {
            val prog = GlUtil.link(PostFx.VS, "precision mediump float; varying vec2 vUv; uniform sampler2D uTex; uniform float uAlpha; void main(){ gl_FragColor = vec4(texture2D(uTex, vUv).rgb, 1.0); }")
            val overlayProg = GlUtil.link(PostFx.VS, "precision mediump float; varying vec2 vUv; uniform sampler2D uTex; uniform float uAlpha; void main(){ gl_FragColor = texture2D(uTex, vUv) * uAlpha; }")
            fun draw(i: Int, alpha: Float) {
                if (alpha <= 0f) return
                val (t, pw, ph) = tex(i)
                // contain-fit (slides share the carousel's aspect, so this is normally full-frame)
                val s = min(w / pw.toFloat(), h / ph.toFloat())
                val dw = pw * s; val dh = ph * s
                val ox = (w - dw) / 2f; val oy = (h - dh) / 2f
                val l = ox / w * 2 - 1; val r = (ox + dw) / w * 2 - 1
                val top = 1 - oy / h * 2; val b = 1 - (oy + dh) / h * 2
                GLES20.glUseProgram(prog)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, t)
                GLES20.glUniform1i(GLES20.glGetUniformLocation(prog, "uTex"), 0)
                GLES20.glUniform1f(GLES20.glGetUniformLocation(prog, "uAlpha"), 1f)
                // fades blend against what is already drawn (the previous slide, or black for a dip) with a constant alpha
                if (alpha < 1f) { GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendColor(0f, 0f, 0f, alpha); GLES20.glBlendFunc(GLES20.GL_CONSTANT_ALPHA, GLES20.GL_ONE_MINUS_CONSTANT_ALPHA) } else GLES20.glDisable(GLES20.GL_BLEND)
                GlUtil.drawQuad(prog, GlUtil.fb(l, b, r, b, l, top, r, top), GlUtil.fb(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
                GLES20.glDisable(GLES20.GL_BLEND)
            }
            for (f in 0 until frames) {
                if (cancelled()) throw VideoExporter.Cancelled()
                val tUs = f * 1_000_000L / Wave2c.FPS
                val t = tUs / 1e6
                val i = floor(t / per).toInt().coerceIn(0, slides.size - 1)
                val local = t - i * per
                dropBefore(i)
                GLES20.glViewport(0, 0, w, h)
                GLES20.glClearColor(0f, 0f, 0f, 1f); GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                val inTr = trSec > 0 && i < slides.size - 1 && local >= per - trSec
                if (!inTr) draw(i, 1f) else {
                    val mix = ((local - (per - trSec)) / trSec).coerceIn(0.0, 1.0).toFloat()
                    if (transition == "dip") {
                        if (mix < 0.5f) draw(i, 1f - mix * 2f) else draw(i + 1, (mix - 0.5f) * 2f)
                    } else { draw(i, 1f); draw(i + 1, mix) }
                }
                overlayRasters?.getOrNull(i)?.let { raster ->
                    val ids = overlayTexIds ?: return@let
                    if (ids[i] == 0) ids[i] = OverlayRaster.newOverlayTex()
                    overlayTex = ids[i]
                    raster.updateTexture(overlayTex, w, h, tUs / 1000)
                    if (overlayTex == 0) return@let
                    GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
                    GLES20.glUseProgram(overlayProg)
                    GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, overlayTex)
                    GLES20.glUniform1i(GLES20.glGetUniformLocation(overlayProg, "uTex"), 0)
                    GLES20.glUniform1f(GLES20.glGetUniformLocation(overlayProg, "uAlpha"), 1f)
                    GlUtil.drawQuad(overlayProg, GlUtil.fb(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f), GlUtil.fb(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
                    GLES20.glDisable(GLES20.GL_BLEND)
                }
                EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, tUs * 1000)
                EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                drain(false)
                progress(base + (1 - base) * (f + 1.0) / frames * 0.97)
            }
            encoder.signalEndOfInputStream()
            drain(true)
            if (muxAudio >= 0) {
                val ai = MediaCodec.BufferInfo()
                for (p in packets) { if (p.ptsUs > totalUs) break; ai.set(0, p.data.size, p.ptsUs, p.flags); muxer.writeSampleData(muxAudio, ByteBuffer.wrap(p.data), ai) }
            }
            if (!started) throw IllegalStateException("The video encoder produced no frames on this phone")
            muxer.stop(); started = false
            progress(1.0)
        } finally {
            for (v in texCache.values) runCatching { GLES20.glDeleteTextures(1, intArrayOf(v.first), 0) }
            overlayTexIds?.let { ids ->
                val live = ids.filter { it != 0 }.toIntArray()
                if (live.isNotEmpty()) runCatching { GLES20.glDeleteTextures(live.size, live, 0) }
            }
            overlayRasters?.forEach { runCatching { it.close() } }
            runCatching { encoder.stop() }; encoder.release()
            runCatching { if (started) muxer.stop() }; muxer.release()
            releaseEgl(); surface.release()
        }
        return mapOf("frames" to frames, "width" to w, "height" to h, "audio" to (muxAudio >= 0), "durationMs" to (totalUs / 1000), "slides" to slides.size)
    }

    private fun setupEgl(surface: Surface) {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val ver = IntArray(2); EGL14.eglInitialize(eglDisplay, ver, 0, ver, 1)
        val attrs = intArrayOf(EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, 0x3142, 1, EGL14.EGL_NONE)
        val cfgs = arrayOfNulls<EGLConfig>(1); val num = IntArray(1)
        if (!EGL14.eglChooseConfig(eglDisplay, attrs, 0, cfgs, 0, 1, num, 0) || num[0] <= 0 || cfgs[0] == null) {
            attrs[7] = 0
            if (!EGL14.eglChooseConfig(eglDisplay, attrs, 0, cfgs, 0, 1, num, 0) || num[0] <= 0 || cfgs[0] == null)
                throw IllegalStateException("This phone's GPU has no recordable EGL config for video export")
        }
        eglContext = EGL14.eglCreateContext(eglDisplay, cfgs[0], EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
        eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, cfgs[0], surface, intArrayOf(EGL14.EGL_NONE), 0)
        if (eglContext == EGL14.EGL_NO_CONTEXT || eglSurface == EGL14.EGL_NO_SURFACE || !EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext))
            throw IllegalStateException("Could not start the GPU for video export (EGL error 0x" + Integer.toHexString(EGL14.eglGetError()) + ")")
    }

    private fun releaseEgl() {
        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(eglDisplay, eglSurface); EGL14.eglDestroyContext(eglDisplay, eglContext)
            EGL14.eglReleaseThread(); EGL14.eglTerminate(eglDisplay)
        }
        eglDisplay = EGL14.EGL_NO_DISPLAY
    }
}
