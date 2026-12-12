package com.chameleon.chameleon_studio

import android.graphics.BitmapFactory
import android.graphics.SurfaceTexture
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.GLUtils
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/**
 * Hardware MP4 export: MediaExtractor -> MediaCodec H.264 decoder -> SurfaceTexture (OES) ->
 * GLES2 composite (video fitted cover/contain with rotation, then the C++ caption/chrome overlay
 * PNG alpha-blended on top) -> encoder input Surface -> MediaCodec H.264 encoder -> MediaMuxer,
 * plus the source AAC track remuxed for [trimStart, trimEnd] with shifted timestamps.
 */
class VideoExporter(
    private val src: String,
    private val overlayPng: String?,
    private val outPath: String,
    outW: Int,
    outH: Int,
    private val fitCover: Boolean,
    private val focusX: Float,
    private val focusY: Float,
    trimStart: Double,
    trimEnd: Double,
    private val withAudio: Boolean,
    private val progress: (Double) -> Unit,
    private val cancelled: () -> Boolean,
    /** Target H.264 bitrate in bits/s from the export preset (0 = automatic). */
    private val bitrate: Int = 0,
) {
    private val w = outW and 1.inv()
    private val h = outH and 1.inv()
    private val startUs = (trimStart * 1_000_000).toLong()
    private val endUs = (trimEnd * 1_000_000).toLong()

    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var program = 0
    private var overlayProgram = 0
    private var blurProgram = 0
    private var oesTex = 0
    private var overlayTex = 0
    private val frameLock = Object()
    private var frameAvailable = false

    class Cancelled : Exception("cancelled")

    fun run(): Map<String, Any> {
        val rotation = runCatching {
            val m = MediaMetadataRetriever(); m.setDataSource(src)
            val r = m.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            m.release(); r
        }.getOrDefault(0)
        val vEx = MediaExtractor().apply { setDataSource(src) }
        val vTrack = (0 until vEx.trackCount).firstOrNull { vEx.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true }
            ?: throw IllegalStateException("No video track in this clip")
        vEx.selectTrack(vTrack)
        val inFormat = vEx.getTrackFormat(vTrack)
        val srcW = inFormat.getInteger(MediaFormat.KEY_WIDTH)
        val srcH = inFormat.getInteger(MediaFormat.KEY_HEIGHT)

        val outFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, if (bitrate > 0) bitrate.coerceIn(300_000, 20_000_000) else if (w * h >= 1080 * 1080) 10_000_000 else 6_000_000)
            if (bitrate > 0 && android.os.Build.VERSION.SDK_INT >= 21) setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
            setInteger(MediaFormat.KEY_FRAME_RATE, 30)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        encoder.configure(outFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val encSurface = encoder.createInputSurface()
        encoder.start()
        setupEgl(encSurface)
        setupGl()

        val glThread = HandlerThread("cc-export-frames").apply { start() }
        val st = SurfaceTexture(oesTex)
        st.setOnFrameAvailableListener({ synchronized(frameLock) { frameAvailable = true; frameLock.notifyAll() } }, Handler(glThread.looper))
        val decSurface = Surface(st)
        val decoder = MediaCodec.createDecoderByType(inFormat.getString(MediaFormat.KEY_MIME)!!)
        // We apply rotation ourselves in the GL pass, so stop the codec from rotating the surface output.
        if (android.os.Build.VERSION.SDK_INT >= 23) inFormat.setInteger(MediaFormat.KEY_ROTATION, 0)
        decoder.configure(inFormat, decSurface, null, 0)
        decoder.start()

        // Audio track (optional)
        var aEx: MediaExtractor? = null
        var aTrackFormat: MediaFormat? = null
        if (withAudio) {
            val ex = MediaExtractor().apply { setDataSource(src) }
            val at = (0 until ex.trackCount).firstOrNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/mp4a") == true }
            if (at != null) { ex.selectTrack(at); aEx = ex; aTrackFormat = ex.getTrackFormat(at) } else ex.release()
        }

        val muxer = MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxVideo = -1
        var muxAudio = -1
        var muxStarted = false
        val info = MediaCodec.BufferInfo()
        val st16 = FloatArray(16)
        var inputDone = false
        var decodeDone = false
        var encodeDone = false
        var frames = 0
        val spanUs = (endUs - startUs).coerceAtLeast(1)
        vEx.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
        try {
            while (!encodeDone) {
                if (cancelled()) throw Cancelled()
                if (!inputDone) {
                    val ix = decoder.dequeueInputBuffer(10_000)
                    if (ix >= 0) {
                        val buf = decoder.getInputBuffer(ix)!!
                        val n = vEx.readSampleData(buf, 0)
                        if (n < 0 || vEx.sampleTime > endUs) {
                            decoder.queueInputBuffer(ix, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM); inputDone = true
                        } else { decoder.queueInputBuffer(ix, 0, n, vEx.sampleTime, 0); vEx.advance() }
                    }
                }
                if (!decodeDone) {
                    val ox = decoder.dequeueOutputBuffer(info, 10_000)
                    if (ox >= 0) {
                        val eos = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        val pts = info.presentationTimeUs
                        val keep = info.size > 0 && pts >= startUs && pts <= endUs
                        decoder.releaseOutputBuffer(ox, keep)
                        if (keep) {
                            synchronized(frameLock) {
                                val t0 = System.currentTimeMillis()
                                while (!frameAvailable) { frameLock.wait(500); if (System.currentTimeMillis() - t0 > 2500) throw IllegalStateException("decoder frame timeout") }
                                frameAvailable = false
                            }
                            st.updateTexImage()
                            st.getTransformMatrix(st16)
                            drawFrame(st16, srcW, srcH, rotation)
                            EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, (pts - startUs) * 1000)
                            EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                            frames++
                            progress(((pts - startUs).toDouble() / spanUs).coerceIn(0.0, 0.97))
                        }
                        if (eos) { encoder.signalEndOfInputStream(); decodeDone = true }
                    }
                }
                // drain encoder
                while (true) {
                    val ex = encoder.dequeueOutputBuffer(info, if (decodeDone) 10_000 else 0)
                    if (ex == MediaCodec.INFO_TRY_AGAIN_LATER) break
                    if (ex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        muxVideo = muxer.addTrack(encoder.outputFormat)
                        if (aTrackFormat != null) muxAudio = muxer.addTrack(aTrackFormat)
                        if (rotation == 0) { /* frames are already upright: the GL pass applied rotation */ }
                        muxer.start(); muxStarted = true
                        continue
                    }
                    if (ex < 0) continue
                    val out = encoder.getOutputBuffer(ex)!!
                    if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                    if (info.size > 0 && muxStarted) { out.position(info.offset); out.limit(info.offset + info.size); muxer.writeSampleData(muxVideo, out, info) }
                    encoder.releaseOutputBuffer(ex, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) { encodeDone = true; break }
                }
            }
            // audio remux with shifted timestamps
            val ae = aEx
            if (ae != null && muxAudio >= 0) {
                ae.seekTo(startUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                val buf = ByteBuffer.allocateDirect(1 shl 20)
                val ai = MediaCodec.BufferInfo()
                while (true) {
                    if (cancelled()) throw Cancelled()
                    val n = ae.readSampleData(buf, 0)
                    if (n < 0) break
                    val t = ae.sampleTime
                    if (t > endUs) break
                    if (t >= startUs) {
                        ai.set(0, n, t - startUs, if (ae.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                        muxer.writeSampleData(muxAudio, buf, ai)
                    }
                    ae.advance()
                }
            }
            progress(1.0)
        } finally {
            runCatching { decoder.stop() }; decoder.release()
            runCatching { encoder.stop() }; encoder.release()
            runCatching { if (muxStarted) muxer.stop() }; muxer.release()
            vEx.release(); aEx?.release()
            decSurface.release(); st.release(); glThread.quitSafely()
            releaseEgl(); encSurface.release()
        }
        Log.i("ChameleonExport", "frames=" + frames + " out=" + w + "x" + h + " audio=" + (muxAudio >= 0))
        return mapOf("frames" to frames, "width" to w, "height" to h, "audio" to (muxAudio >= 0), "durationMs" to (spanUs / 1000))
    }

    private fun setupEgl(surface: Surface) {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val ver = IntArray(2); EGL14.eglInitialize(eglDisplay, ver, 0, ver, 1)
        val attrs = intArrayOf(EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, 0x3142 /* EGL_RECORDABLE_ANDROID */, 1, EGL14.EGL_NONE)
        val cfgs = arrayOfNulls<EGLConfig>(1); val num = IntArray(1)
        EGL14.eglChooseConfig(eglDisplay, attrs, 0, cfgs, 0, 1, num, 0)
        eglContext = EGL14.eglCreateContext(eglDisplay, cfgs[0], EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
        eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, cfgs[0], surface, intArrayOf(EGL14.EGL_NONE), 0)
        EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
    }

    private fun releaseEgl() {
        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(eglDisplay, eglSurface); EGL14.eglDestroyContext(eglDisplay, eglContext)
            EGL14.eglReleaseThread(); EGL14.eglTerminate(eglDisplay)
        }
        eglDisplay = EGL14.EGL_NO_DISPLAY
    }

    private fun compile(type: Int, src: String): Int {
        val s = GLES20.glCreateShader(type); GLES20.glShaderSource(s, src); GLES20.glCompileShader(s); return s
    }

    private fun link(vs: String, fs: String): Int {
        val p = GLES20.glCreateProgram()
        GLES20.glAttachShader(p, compile(GLES20.GL_VERTEX_SHADER, vs)); GLES20.glAttachShader(p, compile(GLES20.GL_FRAGMENT_SHADER, fs))
        GLES20.glLinkProgram(p); return p
    }

    private fun setupGl() {
        val vs = "attribute vec2 aPos; attribute vec2 aUv; uniform mat4 uSt; varying vec2 vUv; void main(){ gl_Position = vec4(aPos,0.0,1.0); vUv = (uSt * vec4(aUv,0.0,1.0)).xy; }"
        program = link(vs, "#extension GL_OES_EGL_image_external : require\nprecision mediump float; varying vec2 vUv; uniform samplerExternalOES uTex; void main(){ gl_FragColor = texture2D(uTex, vUv); }")
        // contain-fit backdrop: cover-scaled, blurred (two-ring disc, 25 taps) and dimmed
        blurProgram = link("attribute vec2 aPos; attribute vec2 aUv; varying vec2 vRaw; void main(){ gl_Position = vec4(aPos,0.0,1.0); vRaw = aUv; }",
            "#extension GL_OES_EGL_image_external : require\nprecision mediump float; varying vec2 vRaw; uniform mat4 uSt; uniform vec2 uR; uniform samplerExternalOES uTex;" +
            "vec4 tap(vec2 o){ vec2 p = clamp(vRaw + o, 0.0, 1.0); return texture2D(uTex, (uSt * vec4(p,0.0,1.0)).xy); }" +
            "void main(){ vec4 c = tap(vec2(0.0)); for (int i = 0; i < 12; i++) { float a = float(i) * 0.5235988; vec2 d = vec2(cos(a), sin(a)); c += tap(d * uR * 0.5); c += tap(d * uR); } gl_FragColor = vec4(c.rgb / 25.0 * 0.65, 1.0); }")
        overlayProgram = link("attribute vec2 aPos; attribute vec2 aUv; varying vec2 vUv; void main(){ gl_Position = vec4(aPos,0.0,1.0); vUv = aUv; }",
            "precision mediump float; varying vec2 vUv; uniform sampler2D uTex; void main(){ gl_FragColor = texture2D(uTex, vUv); }")
        val t = IntArray(2); GLES20.glGenTextures(2, t, 0); oesTex = t[0]; overlayTex = t[1]
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTex)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        val png = overlayPng
        if (png != null && File(png).exists()) {
            val opts = BitmapFactory.Options().apply { inPremultiplied = true }
            val bmp = BitmapFactory.decodeFile(png, opts)
            if (bmp != null) {
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, overlayTex)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
                GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
                bmp.recycle()
            } else overlayTex = 0
        } else overlayTex = 0
    }

    private fun fb(vararg v: Float): FloatBuffer = ByteBuffer.allocateDirect(v.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply { put(v); position(0) }

    private fun drawQuad(prog: Int, pos: FloatBuffer, uv: FloatBuffer) {
        val aPos = GLES20.glGetAttribLocation(prog, "aPos"); val aUv = GLES20.glGetAttribLocation(prog, "aUv")
        GLES20.glEnableVertexAttribArray(aPos); GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 0, pos)
        GLES20.glEnableVertexAttribArray(aUv); GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 0, uv)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    private fun drawFrame(st: FloatArray, srcW: Int, srcH: Int, rotation: Int) {
        GLES20.glViewport(0, 0, w, h)
        GLES20.glClearColor(0f, 0f, 0f, 1f); GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        val rotated = rotation == 90 || rotation == 270
        val dispW = (if (rotated) srcH else srcW).toFloat(); val dispH = (if (rotated) srcW else srcH).toFloat()
        val s = if (fitCover) maxOf(w / dispW, h / dispH) else minOf(w / dispW, h / dispH)
        val dw = dispW * s; val dh = dispH * s
        val ox = (w - dw) * (if (fitCover) focusX else 0.5f); val oy = (h - dh) * (if (fitCover) focusY else 0.5f)
        // NDC rect (y up); top-left of the output is (-1, 1)
        val l = ox / w * 2 - 1; val r = (ox + dw) / w * 2 - 1
        val t = 1 - oy / h * 2; val b = 1 - (oy + dh) / h * 2
        val pos = fb(l, b, r, b, l, t, r, t)
        // texture corners for an upright picture; rotate the corner assignment by the metadata rotation
        val corners = arrayOf(floatArrayOf(0f, 0f), floatArrayOf(1f, 0f), floatArrayOf(0f, 1f), floatArrayOf(1f, 1f)) // BL, BR, TL, TR
        val order = when (rotation) { 90 -> intArrayOf(1, 3, 0, 2); 180 -> intArrayOf(3, 2, 1, 0); 270 -> intArrayOf(2, 0, 3, 1); else -> intArrayOf(0, 1, 2, 3) }
        val uv = fb(*order.flatMap { corners[it].toList() }.toFloatArray())
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTex)
        GLES20.glUniform1i(GLES20.glGetUniformLocation(program, "uTex"), 0)
        GLES20.glUniformMatrix4fv(GLES20.glGetUniformLocation(program, "uSt"), 1, false, st, 0)
        GLES20.glDisable(GLES20.GL_BLEND)
        if (!fitCover) {
            val cs = maxOf(w / dispW, h / dispH); val cw = dispW * cs; val ch = dispH * cs
            val cl = (w - cw) / 2 / w * 2 - 1; val cr = ((w - cw) / 2 + cw) / w * 2 - 1
            val ct = 1 - (h - ch) / 2 / h * 2; val cb = 1 - ((h - ch) / 2 + ch) / h * 2
            GLES20.glUseProgram(blurProgram)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTex)
            GLES20.glUniform1i(GLES20.glGetUniformLocation(blurProgram, "uTex"), 0)
            GLES20.glUniformMatrix4fv(GLES20.glGetUniformLocation(blurProgram, "uSt"), 1, false, st, 0)
            // ~4% of the output short edge, expressed in source uv units
            val rad = 0.04f * minOf(w, h) / cs
            GLES20.glUniform2f(GLES20.glGetUniformLocation(blurProgram, "uR"), rad / srcW, rad / srcH)
            drawQuad(blurProgram, fb(cl, cb, cr, cb, cl, ct, cr, ct), uv)
            GLES20.glUseProgram(program)
            GLES20.glUniform1i(GLES20.glGetUniformLocation(program, "uTex"), 0)
            GLES20.glUniformMatrix4fv(GLES20.glGetUniformLocation(program, "uSt"), 1, false, st, 0)
        }
        drawQuad(program, pos, uv)
        if (overlayTex != 0) {
            GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA) // premultiplied
            GLES20.glUseProgram(overlayProgram)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, overlayTex)
            GLES20.glUniform1i(GLES20.glGetUniformLocation(overlayProgram, "uTex"), 0)
            drawQuad(overlayProgram, fb(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f), fb(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
        }
    }
}
