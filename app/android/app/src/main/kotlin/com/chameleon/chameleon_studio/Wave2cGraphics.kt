package com.chameleon.chameleon_studio

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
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
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Wave 2 Phase C colour grade (mirrors gradePixel in document.cpp and ColorGrade.matrix in wave2c.dart). */
data class GradeParams(val brightness: Float = 0f, val contrast: Float = 1f, val saturation: Float = 1f, val warmth: Float = 0f, val vignette: Float = 0f) {
    val identity: Boolean get() = abs(brightness) < 1e-6f && abs(contrast - 1f) < 1e-6f && abs(saturation - 1f) < 1e-6f && abs(warmth) < 1e-6f && vignette < 1e-6f
    companion object {
        fun of(m: Map<*, *>?): GradeParams? {
            if (m == null) return null
            fun f(k: String, d: Float) = ((m[k] as Number?)?.toFloat() ?: d)
            return GradeParams(f("brightness", 0f).coerceIn(-0.5f, 0.5f), f("contrast", 1f).coerceIn(0.5f, 1.5f), f("saturation", 1f).coerceIn(0f, 2f),
                f("warmth", 0f).coerceIn(-0.5f, 0.5f), f("vignette", 0f).coerceIn(0f, 1f)).takeIf { !it.identity }
        }
    }
}

/** Normalized privacy box (x/y top-left), style blur|pixelate, strength 0.2..1. */
data class PrivacyBoxParam(val mode: Int, val x: Float, val y: Float, val w: Float, val h: Float, val strength: Float,
                           val color: Int = Color.BLACK, val startMs: Long? = null, val endMs: Long? = null) {
    /** 0 blur, 1 pixelate, 2 solid redaction bar (v2.2.2). */
    val pixelate: Boolean get() = mode == 1
    val solid: Boolean get() = mode == 2
    /** v2.2.2: visible at edit-timeline [ms] (no window = always). */
    fun activeAt(ms: Long): Boolean = (startMs == null || ms >= startMs) && (endMs == null || ms < endMs)
    companion object {
        fun active(list: List<PrivacyBoxParam>, ms: Long): List<PrivacyBoxParam> = if (list.all { it.startMs == null && it.endMs == null }) list else list.filter { it.activeAt(ms) }
        const val MAX_IN_SHADER = 8
        fun list(a: List<*>?): List<PrivacyBoxParam> = (a ?: emptyList<Any>()).mapNotNull { e ->
            (e as? Map<*, *>)?.let {
                fun f(k: String, d: Float) = ((it[k] as Number?)?.toFloat() ?: d)
                val w = f("w", 0.3f).coerceIn(0.05f, 0.9f); val h = f("h", 0.2f).coerceIn(0.05f, 0.9f)
                val mode = when (it["style"]) { "pixelate" -> 1; "solid" -> 2; else -> 0 }
                PrivacyBoxParam(mode, f("x", 0f).coerceIn(0f, 1f - w), f("y", 0f).coerceIn(0f, 1f - h), w, h, f("strength", 0.7f).coerceIn(0.2f, 1f),
                    Wave2Graphics.parseColor(it["color"] as String?, Color.BLACK), (it["startMs"] as Number?)?.toLong(), (it["endMs"] as Number?)?.toLong())
            }
        }.take(MAX_IN_SHADER)
        /** Same pixel sizes as privacyBlurRadiusPx / privacyCellPx in document.cpp. */
        fun blurPx(s: Float, w: Int, h: Int) = max(2, (s * 0.04f * min(w, h)).roundToInt())
        fun cellPx(s: Float, w: Int, h: Int) = max(4, (s * 0.06f * min(w, h)).roundToInt())
    }
}

/** Freeze-frame moment at edit-timeline [atMs] held for [durationMs] with an optional callout badge. */
data class Freeze(val atMs: Long, val durationMs: Long, val callout: String)

object Wave2c {
    const val FPS = 30

    /** Dip-to-black brightness at [msInto] of a segment [lenMs] long (fade out the last T/2, fade in the first T/2). */
    fun dipFactor(msInto: Double, lenMs: Double, tMs: Double, first: Boolean, last: Boolean): Double {
        val half = tMs / 2
        if (half <= 0) return 1.0
        var f = 1.0
        if (!first) f = min(f, (msInto / half).coerceIn(0.0, 1.0))
        if (!last) f = min(f, ((lenMs - msInto) / half).coerceIn(0.0, 1.0))
        return f
    }

    /** Weight of the held last frame of the previous clip during a crossfade ([msInto] the new clip). */
    fun crossfadePrev(msInto: Double, tMs: Double, first: Boolean): Double = if (first || tMs <= 0) 0.0 else (1.0 - msInto / tMs).coerceIn(0.0, 1.0)

    /** Ken Burns (scale, dx, dy) at progress [t] 0..1; dx/dy are fractions of the frame (mirrors kenBurnsAt in wave2c.dart). */
    fun kenBurns(style: String, t: Double): Triple<Double, Double, Double> {
        val e = 0.5 - 0.5 * cos(PI * t.coerceIn(0.0, 1.0))
        return when (style) {
            // v2.1.4: silky cosine breathe 1.0x -> 1.14x (midpoint) -> 1.0x; mirrors breathe() in wave2c.dart
            "zoomInOut" -> Triple(1.0 + 0.14 * (0.5 - 0.5 * cos(2.0 * PI * t.coerceIn(0.0, 1.0))), 0.0, 0.0)
            "zoomIn" -> Triple(1.0 + 0.14 * e, 0.0, 0.0)
            "zoomOut" -> Triple(1.14 - 0.14 * e, 0.0, 0.0)
            "panLeft" -> Triple(1.14, 0.06 - 0.12 * e, 0.0)
            "panRight" -> Triple(1.14, -0.06 + 0.12 * e, 0.0)
            else -> Triple(1.0, 0.0, 0.0)
        }
    }

    /** Freeze callout badge (bold white on red pill, upper third) as a full-frame bitmap. */
    fun renderCallout(text: String, w: Int, h: Int): Bitmap {
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        if (text.isBlank()) return bmp
        val c = Canvas(bmp)
        val fs = w * 0.05f
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = fs; color = Color.WHITE; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD); letterSpacing = 0.06f }
        val t = text.uppercase()
        val tw = p.measureText(t)
        val padX = fs * 0.7f; val padY = fs * 0.45f
        val top = h * 0.16f
        c.drawRoundRect(RectF((w - tw) / 2 - padX, top, (w + tw) / 2 + padX, top + fs + padY * 2), fs * 0.3f, fs * 0.3f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(217, 45, 32) })
        c.drawText(t, (w - tw) / 2, top + padY + fs * 0.85f, p)
        return bmp
    }
}

/**
 * Single-pass GPU post stage: the clip (or photo) is first drawn into an RGBA framebuffer, then this pass samples it with
 * privacy blur / pixelate boxes, the optional crossfade (held previous frame) and dip-to-black, the photo scrim and the
 * colour grade (brightness, contrast, saturation, warmth, vignette). Only used when one of those is active.
 */
class PostFx(private val w: Int, private val h: Int) {
    val fbo = IntArray(2)
    val tex = IntArray(2)
    var cur = 0
    private var program = 0

    fun setup() {
        GLES20.glGenFramebuffers(2, fbo, 0)
        GLES20.glGenTextures(2, tex, 0)
        for (i in 0 until 2) {
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex[i])
            GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, w, h, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo[i])
            GLES20.glFramebufferTexture2D(GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, tex[i], 0)
            GLES20.glClearColor(0f, 0f, 0f, 1f); GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        }
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        program = GlUtil.link(VS, FS)
    }

    fun bindTarget() { GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo[cur]); GLES20.glViewport(0, 0, w, h) }
    fun unbind() { GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0); GLES20.glViewport(0, 0, w, h) }
    /** Keeps the current frame as the "previous" one and renders the next frames into the other buffer. */
    fun swap() { cur = 1 - cur }

    fun compose(grade: GradeParams?, boxes: List<PrivacyBoxParam>, dip: Float, prevMix: Float, scrim: Boolean) {
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex[cur])
        GLES20.glUniform1i(loc("uSrc"), 0)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE1); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex[1 - cur])
        GLES20.glUniform1i(loc("uPrev"), 1)
        GLES20.glUniform1f(loc("uPrevMix"), prevMix)
        GLES20.glUniform1f(loc("uDip"), dip)
        GLES20.glUniform2f(loc("uTexel"), 1f / w, 1f / h)
        val n = min(boxes.size, PrivacyBoxParam.MAX_IN_SHADER)
        GLES20.glUniform1i(loc("uBoxN"), n)
        if (n > 0) {
            val r = FloatArray(n * 4); val p = FloatArray(n * 2); val cc = FloatArray(n * 3)
            for (i in 0 until n) {
                val b = boxes[i]
                r[i * 4] = b.x; r[i * 4 + 1] = b.y; r[i * 4 + 2] = b.w; r[i * 4 + 3] = b.h
                p[i * 2] = b.mode.toFloat()
                cc[i * 3] = Color.red(b.color) / 255f; cc[i * 3 + 1] = Color.green(b.color) / 255f; cc[i * 3 + 2] = Color.blue(b.color) / 255f
                p[i * 2 + 1] = (if (b.pixelate) PrivacyBoxParam.cellPx(b.strength, w, h) else PrivacyBoxParam.blurPx(b.strength, w, h)).toFloat()
            }
            GLES20.glUniform4fv(loc("uBox"), n, r, 0); GLES20.glUniform2fv(loc("uBoxP"), n, p, 0); GLES20.glUniform3fv(loc("uBoxC"), n, cc, 0)
        }
        GLES20.glUniform1f(loc("uScrim"), if (scrim) 1f else 0f)
        val g = grade ?: GradeParams()
        GLES20.glUniform1f(loc("uGradeOn"), if (grade != null && !grade.identity) 1f else 0f)
        GLES20.glUniform1f(loc("uB"), g.brightness); GLES20.glUniform1f(loc("uC"), g.contrast); GLES20.glUniform1f(loc("uS"), g.saturation)
        GLES20.glUniform1f(loc("uW"), g.warmth); GLES20.glUniform1f(loc("uV"), g.vignette)
        GlUtil.drawQuad(program, GlUtil.fb(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f), GlUtil.fb(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f))
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
    }

    private fun loc(n: String) = GLES20.glGetUniformLocation(program, n)

    fun release() { runCatching { GLES20.glDeleteFramebuffers(2, fbo, 0); GLES20.glDeleteTextures(2, tex, 0); GLES20.glDeleteProgram(program) } }

    companion object {
        const val VS = "attribute vec2 aPos; attribute vec2 aUv; varying vec2 vUv; void main(){ gl_Position = vec4(aPos,0.0,1.0); vUv = aUv; }"
        const val FS = "#ifdef GL_FRAGMENT_PRECISION_HIGH\nprecision highp float;\n#else\nprecision mediump float;\n#endif\n" +
            "varying vec2 vUv; uniform sampler2D uSrc; uniform sampler2D uPrev; uniform float uPrevMix; uniform float uDip; uniform vec2 uTexel;" +
            "uniform int uBoxN; uniform vec4 uBox[8]; uniform vec2 uBoxP[8]; uniform vec3 uBoxC[8]; uniform float uScrim;" +
            "uniform float uGradeOn; uniform float uB; uniform float uC; uniform float uS; uniform float uW; uniform float uV;" +
            "vec3 src(vec2 p){ vec3 c = texture2D(uSrc, p).rgb; if (uPrevMix > 0.0) c = mix(c, texture2D(uPrev, p).rgb, uPrevMix); return c; }" +
            "vec3 srcF(vec2 f){ return src(vec2(f.x, 1.0 - f.y)); }" +
            "void main(){ vec2 f = vec2(vUv.x, 1.0 - vUv.y); vec3 c = src(vUv);" +
            " for (int i = 0; i < 8; i++) { if (i >= uBoxN) break; vec4 b = uBox[i];" +
            "  if (f.x >= b.x && f.x < b.x + b.z && f.y >= b.y && f.y < b.y + b.w) {" +
            "   if (uBoxP[i].x > 1.5) { c = uBoxC[i]; } else if (uBoxP[i].x > 0.5) { vec2 cell = uBoxP[i].y * uTexel; vec2 q = b.xy + (floor((f - b.xy) / cell) + 0.5) * cell; q = min(q, b.xy + b.zw - 0.5 * uTexel); c = srcF(q); }" +
            "   else { vec3 acc = src(vUv); float r = uBoxP[i].y; for (int k = 0; k < 24; k++) { float ring = float(k / 8); float a = float(k) * 0.7853982 + ring * 0.3926991;" +
            "     vec2 q = clamp(f + vec2(cos(a), sin(a)) * r * (ring + 1.0) / 3.0 * uTexel, b.xy, b.xy + b.zw); acc += srcF(q); } c = acc / 25.0; } } }" +
            " if (uScrim > 0.5) { float t = clamp((f.y - 0.45) / 0.55, 0.0, 1.0); c *= 1.0 - 0.55 * t; }" +
            " if (uGradeOn > 0.5) { c = (c + uB - 0.5) * uC + 0.5; float l = dot(c, vec3(0.2126, 0.7152, 0.0722)); c = l + (c - l) * uS;" +
            "  c.r += uW * 0.2; c.b -= uW * 0.2; c = clamp(c, 0.0, 1.0);" +
            "  if (uV > 0.0) { vec2 d = f * 2.0 - 1.0; float t = clamp((length(d) / 1.41421356 - 0.35) / 0.65, 0.0, 1.0); c *= 1.0 - uV * 0.85 * t * t * (3.0 - 2.0 * t); } }" +
            " gl_FragColor = vec4(c * uDip, 1.0); }"
    }
}

object GlUtil {
    /** v2.1.2: compile / link errors are logged and thrown (they used to export a silent black video). */
    fun compile(type: Int, src: String): Int {
        val s = GLES20.glCreateShader(type); GLES20.glShaderSource(s, src); GLES20.glCompileShader(s)
        val ok = IntArray(1); GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0)
        if (ok[0] == 0) {
            val log = GLES20.glGetShaderInfoLog(s); GLES20.glDeleteShader(s)
            android.util.Log.e("ChameleonExport", "shader compile failed: " + log + "\n" + src)
            throw IllegalStateException("GPU shader failed to compile: " + log.trim().take(160))
        }
        return s
    }
    fun link(vs: String, fs: String): Int {
        val p = GLES20.glCreateProgram()
        val a = compile(GLES20.GL_VERTEX_SHADER, vs); val b = compile(GLES20.GL_FRAGMENT_SHADER, fs)
        GLES20.glAttachShader(p, a); GLES20.glAttachShader(p, b)
        GLES20.glLinkProgram(p)
        GLES20.glDeleteShader(a); GLES20.glDeleteShader(b)
        val ok = IntArray(1); GLES20.glGetProgramiv(p, GLES20.GL_LINK_STATUS, ok, 0)
        if (ok[0] == 0) {
            val log = GLES20.glGetProgramInfoLog(p); GLES20.glDeleteProgram(p)
            android.util.Log.e("ChameleonExport", "program link failed: " + log)
            throw IllegalStateException("GPU shader failed to link: " + log.trim().take(160))
        }
        return p
    }
    fun fb(vararg v: Float): FloatBuffer = ByteBuffer.allocateDirect(v.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply { put(v); position(0) }
    fun drawQuad(prog: Int, pos: FloatBuffer, uv: FloatBuffer) {
        val aPos = GLES20.glGetAttribLocation(prog, "aPos"); val aUv = GLES20.glGetAttribLocation(prog, "aUv")
        GLES20.glEnableVertexAttribArray(aPos); GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 0, pos)
        GLES20.glEnableVertexAttribArray(aUv); GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 0, uv)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }
    /** True when this GL context can mipmap non-power-of-two textures (OES_texture_npot, or ES 3.0+, which every modern phone has). */
    fun npotMipmapsOk(): Boolean {
        val ver = GLES20.glGetString(GLES20.GL_VERSION) ?: ""
        val ext = GLES20.glGetString(GLES20.GL_EXTENSIONS) ?: ""
        return ext.contains("GL_OES_texture_npot") || ext.contains("GL_ARB_texture_non_power_of_two") || Regex("OpenGL ES (\\d+)").find(ver)?.groupValues?.get(1)?.toIntOrNull()?.let { it >= 3 } == true
    }
    fun maxTextureSize(): Int { val v = IntArray(1); GLES20.glGetIntegerv(GLES20.GL_MAX_TEXTURE_SIZE, v, 0); return if (v[0] > 0) v[0] else 2048 }
    /** v2.1.7: photo texture with a full mip chain (trilinear) when the GPU supports it, so a downscaled photo is silky instead of aliased; GL_LINEAR magnification when it zooms in. */
    fun tex2dPhoto(bmp: Bitmap): Int {
        val mip = npotMipmapsOk()
        val t = IntArray(1); GLES20.glGenTextures(1, t, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, t[0])
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, if (mip) GLES20.GL_LINEAR_MIPMAP_LINEAR else GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
        if (mip) GLES20.glGenerateMipmap(GLES20.GL_TEXTURE_2D)
        return t[0]
    }
    fun tex2d(bmp: Bitmap?): Int {
        val t = IntArray(1); GLES20.glGenTextures(1, t, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, t[0])
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        if (bmp != null) GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
        return t[0]
    }
}

/**
 * Photo -> MP4 Reel / Short: the photo is drawn every frame with an eased Ken Burns zoom / pan into the PostFx buffer
 * (privacy boxes, scrim, colour grade), the static C++ caption overlay (or the animated base / card / top layers) goes
 * on top, 30 fps H.264 via MediaCodec, optional looping background music (AudioMixer, music only) with a fade-out.
 */
class PhotoVideoExporter(
    private val photo: String,
    private val overlayPng: String?,
    private val outPath: String,
    outW: Int,
    outH: Int,
    private val fitCover: Boolean,
    private val focusX: Float,
    private val focusY: Float,
    private val style: String,
    private val durationSec: Double,
    private val progress: (Double) -> Unit,
    private val cancelled: () -> Boolean,
    private val bitrate: Int = 0,
    private val bgAudio: String? = null,
    private val bgVolume: Double = 0.25,
    private val fadeOutSec: Double = 0.0,
    private val grade: GradeParams? = null,
    private val boxes: List<PrivacyBoxParam> = emptyList(),
    private val scrim: Boolean = false,
    private val layers: List<String>? = null,
    private val layerW: Int = 0,
    private val layerH: Int = 0,
    private val animation: String = "none",
    /** Wave 2 Phase D: animated soundwave bars driven by the music. */
    private val waveform: WaveformParams? = null,
    /** v2.2.2 Wave 3C: timed sticker layers (full-frame PNGs) shown only inside their window (output ms). */
    private val timedLayers: List<TimedLayer> = emptyList(),
    /** v2.2.3 Wave 3D: branded intro / outro stinger cards (null = off). */
    private val stinger: StingerParams? = null,
    private val crop: FrameCrop = FrameCrop.identity,
    private val origW: Int = 0,
    private val origH: Int = 0,
    private val overlayRaster: OverlayRaster? = null,
    private val outFd: java.io.FileDescriptor? = null,
) {
    private val overlayCache: OverlayTexCache? = overlayRaster?.let { OverlayTexCache(it) }
    private val introUs: Long = stinger?.introUs ?: 0L
    private val w = outW and 1.inv()
    private val h = outH and 1.inv()
    private val fitW = if (crop.active && origW > 1) origW else w
    private val fitH = if (crop.active && origH > 1) origH else h
    private fun cx(x: Float) = if (crop.active) crop.mapX(x) else x
    private fun cy(y: Float) = if (crop.active) crop.mapY(y) else y
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    fun run(): Map<String, Any> {
        val totalUs = (durationSec.coerceIn(1.0, 60.0) * 1_000_000).toLong()
        val frames = (durationSec.coerceIn(1.0, 60.0) * Wave2c.FPS).roundToInt()
        var audioFormat: MediaFormat? = null
        var packets: List<AudioMixer.Packet> = emptyList()
        var waveBars: FloatArray? = null
        val audioPool = java.util.concurrent.Executors.newSingleThreadExecutor()
        var audioJob: java.util.concurrent.Future<AudioMixer.Result?>? = null
        if (!bgAudio.isNullOrEmpty() && File(bgAudio).exists()) {
            // mix music on a worker so Ken Burns frames start immediately
            audioJob = audioPool.submit<AudioMixer.Result?> {
                NativeAudio.mix(listOf(Segment(photo, 0, totalUs)), 1.0, 0.0, 0.0, fadeOutSec, bgAudio, bgVolume, waveform != null, false, false, -12.0, emptyList())
                    ?: AudioMixer(listOf(Segment(photo, 0, totalUs)), 1.0, 0.0, 0.0, fadeOutSec, bgAudio, bgVolume, cancelled, waveform = waveform != null) { }.run()
            }
        }
        val base = 0.0
        val fmt = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            // v2.1.7: crisp-by-default bitrate (~20 Mbps at 1080p, scaled with the pixel count) so H.264 never smears photo detail
            val fallbackBps = ((w.toLong() * h) * 20_000_000L / (1080L * 1920L)).coerceIn(6_000_000L, 40_000_000L).toInt()
            setInteger(MediaFormat.KEY_BIT_RATE, if (bitrate > 0) bitrate.coerceIn(300_000, 60_000_000) else fallbackBps)
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
            setInteger(MediaFormat.KEY_FRAME_RATE, Wave2c.FPS)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        // High profile (better detail per bit than Baseline); phones whose encoder refuses it fall back to the default profile.
        var encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        try {
            val hp = MediaFormat(fmt).apply { setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileHigh) }
            encoder.configure(hp, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        } catch (e: Exception) {
            android.util.Log.w("ChameleonExport", "High profile rejected, using the encoder default", e)
            runCatching { encoder.release() }
            encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            encoder.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        }
        val surface = encoder.createInputSurface()
        encoder.start()
        setupEgl(surface)
        val muxer = if (outFd != null && android.os.Build.VERSION.SDK_INT >= 26) MediaMuxer(outFd, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            else MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxVideo = -1; var muxAudio = -1; var started = false
        var waveTex = 0; var waveBmp: Bitmap? = null
        val info = MediaCodec.BufferInfo()
        var pendingVideoFormat: MediaFormat? = null
        val pendingVideo = ArrayList<Triple<ByteArray, Long, Int>>()
        fun tryStartMux(videoFmt: MediaFormat? = pendingVideoFormat) {
            if (started || videoFmt == null) return
            if (audioJob != null && !audioJob!!.isDone) return
            if (audioJob != null && audioJob!!.isDone && audioFormat == null) {
                val r = audioJob!!.get(); if (r != null) { audioFormat = r.format; packets = r.packets; waveBars = r.bars }
                audioJob = null
            }
            muxVideo = muxer.addTrack(videoFmt)
            audioFormat?.let { muxAudio = muxer.addTrack(it) }
            muxer.start(); started = true
            val ai = MediaCodec.BufferInfo()
            for (p in pendingVideo) { ai.set(0, p.first.size, p.second, p.third); muxer.writeSampleData(muxVideo, ByteBuffer.wrap(p.first), ai) }
            pendingVideo.clear()
        }
        fun drain(eos: Boolean) {
            tryStartMux()
            var idle = 0  // v2.1.2: bounded EOS wait (~5 s) instead of spinning forever if the encoder never signals EOS
            while (true) {
                val ix = encoder.dequeueOutputBuffer(info, if (eos) 10_000 else 0)
                if (ix == MediaCodec.INFO_TRY_AGAIN_LATER) { if (eos && ++idle < 500) continue else break }
                if (ix == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    pendingVideoFormat = encoder.outputFormat
                    tryStartMux(pendingVideoFormat)
                    continue
                }
                if (ix < 0) continue
                val out = encoder.getOutputBuffer(ix)!!
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                if (info.size > 0) {
                    out.position(info.offset); out.limit(info.offset + info.size)
                    if (started) muxer.writeSampleData(muxVideo, out, info)
                    else { val copy = ByteArray(info.size); out.get(copy); pendingVideo.add(Triple(copy, info.presentationTimeUs, info.flags)) }
                }
                encoder.releaseOutputBuffer(ix, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            }
        }
        val post = PostFx(w, h)
        val sg = stinger?.let { StingerGl(it, w, h) }
        var photoTex = 0; var overlayTex = 0
        val layerTex = IntArray(3)
        try {
            post.setup()
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(photo, opts)
            // v2.1.7: decode at FULL native resolution. The old code sub-sampled to ~1.3x the video size, so the 1.14x zoom of the
            // zoom-in/out motion was upscaling an already-shrunk photo (visibly soft). Only a photo beyond the GPU texture limit (or an
            // extreme > 40 MP one) is halved, and only as many times as needed.
            val edgeLimit = min(GlUtil.maxTextureSize(), 8192)
            var sample = 1
            while (max(opts.outWidth, opts.outHeight) / sample > edgeLimit || (opts.outWidth.toLong() / sample) * (opts.outHeight / sample) > 40_000_000L) sample *= 2
            var decoded: Bitmap? = null
            while (decoded == null) {
                try {
                    decoded = BitmapFactory.decodeFile(photo, BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 })
                        ?: throw IllegalStateException("Could not read the photo")
                } catch (oom: OutOfMemoryError) {
                    if (sample >= 16) throw oom
                    sample *= 2
                }
            }
            val bmp: Bitmap = decoded
            android.util.Log.i("ChameleonExport", "photo video: source " + opts.outWidth + "x" + opts.outHeight + " decoded " + bmp.width + "x" + bmp.height + " (sample " + sample + ") -> " + w + "x" + h)
            val pw = bmp.width.toFloat(); val ph = bmp.height.toFloat()
            photoTex = GlUtil.tex2dPhoto(bmp); bmp.recycle()
            val ls = layers
            if (animation != "none" && ls != null && ls.size == 3 && layerW > 0 && layerH > 0 && ls.all { File(it).exists() }) {
                for (i in 0 until 3) {
                    val bytes = File(ls[i]).readBytes()
                    val lb = Bitmap.createBitmap(layerW, layerH, Bitmap.Config.ARGB_8888)
                    lb.copyPixelsFromBuffer(ByteBuffer.wrap(bytes, 0, min(bytes.size, layerW * layerH * 4)))
                    layerTex[i] = GlUtil.tex2d(lb); lb.recycle()
                }
            } else if (overlayRaster == null && overlayPng != null && File(overlayPng).exists()) {
                BitmapFactory.decodeFile(overlayPng)?.let { overlayTex = GlUtil.tex2d(it); it.recycle() }
            }
            val timedTex = timedLayers.map { tl -> BitmapFactory.decodeFile(tl.path)?.let { b -> GlUtil.tex2d(b).also { b.recycle() } } ?: 0 }
            val imgProg = GlUtil.link(PostFx.VS, "precision mediump float; varying vec2 vUv; uniform sampler2D uTex; uniform float uAlpha; void main(){ gl_FragColor = texture2D(uTex, vUv) * uAlpha; }")
            fun layer(tex: Int, alpha: Float, dy: Float) {
                if (tex == 0 || alpha <= 0f) return
                GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
                GLES20.glUseProgram(imgProg)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex)
                GLES20.glUniform1i(GLES20.glGetUniformLocation(imgProg, "uTex"), 0)
                GLES20.glUniform1f(GLES20.glGetUniformLocation(imgProg, "uAlpha"), alpha)
                val o = dy * 2f
                GlUtil.drawQuad(imgProg, GlUtil.fb(cx(-1f), cy(-1f - o), cx(1f), cy(-1f - o), cx(-1f), cy(1f - o), cx(1f), cy(1f - o)), GlUtil.fb(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
            }
            sg?.setup()
            sg?.let { g ->  // v2.2.3: intro stinger before the photo motion
                val n = g.frames(true)
                for (k in 0 until n) {
                    if (cancelled()) throw VideoExporter.Cancelled()
                    g.draw(true, if (n > 1) k / (n - 1f) else 1f)
                    EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, k * 1_000_000_000L / Wave2c.FPS)
                    EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                    drain(false)
                }
            }
            for (i in 0 until frames) {
                if (cancelled()) throw VideoExporter.Cancelled()
                val tUs = i * 1_000_000L / Wave2c.FPS
                val (k, dx, dy) = Wave2c.kenBurns(style, if (frames > 1) i / (frames - 1.0) else 0.0)
                post.bindTarget()
                GLES20.glClearColor(0f, 0f, 0f, 1f); GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                val s0 = if (fitCover) max(fitW / pw, fitH / ph) else min(fitW / pw, fitH / ph)
                val s = s0 * k.toFloat()
                val dw = pw * s; val dh = ph * s
                val ox = (fitW - dw) * (if (fitCover) focusX else 0.5f) + dx.toFloat() * fitW
                val oy = (fitH - dh) * (if (fitCover) focusY else 0.5f) + dy.toFloat() * fitH
                val l = cx(ox / fitW * 2 - 1); val r = cx((ox + dw) / fitW * 2 - 1)
                val t = cy(1 - oy / fitH * 2); val b = cy(1 - (oy + dh) / fitH * 2)
                GLES20.glDisable(GLES20.GL_BLEND)
                GLES20.glUseProgram(imgProg)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, photoTex)
                GLES20.glUniform1i(GLES20.glGetUniformLocation(imgProg, "uTex"), 0)
                GLES20.glUniform1f(GLES20.glGetUniformLocation(imgProg, "uAlpha"), 1f)
                GlUtil.drawQuad(imgProg, GlUtil.fb(l, b, r, b, l, t, r, t), GlUtil.fb(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
                post.unbind()
                post.compose(grade, PrivacyBoxParam.active(boxes, tUs / 1000), 1f, 0f, scrim)
                val wp = waveform
                if (wp != null) {
                    val sh = WaveformGraphics.stripH(wp, h)
                    val wb = WaveformGraphics.render(wp, waveBars, AudioDsp.BARS, (tUs * AudioDsp.WAVE_FPS / 1_000_000).toInt(), w, sh, waveBmp)
                    waveBmp = wb
                    if (waveTex == 0) waveTex = GlUtil.tex2d(wb) else { GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, waveTex); GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, wb, 0) }
                    GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
                    GLES20.glUseProgram(imgProg)
                    GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, waveTex)
                    GLES20.glUniform1i(GLES20.glGetUniformLocation(imgProg, "uTex"), 0)
                    GLES20.glUniform1f(GLES20.glGetUniformLocation(imgProg, "uAlpha"), 1f)
                    val top = 1f - WaveformGraphics.stripTop(wp, h) * 2f / h; val bot = top - sh * 2f / h
                    GlUtil.drawQuad(imgProg, GlUtil.fb(-1f, bot, 1f, bot, -1f, top, 1f, top), GlUtil.fb(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
                }
                overlayCache?.let { overlayTex = it.sync(fitW, fitH, tUs / 1000) }
                if (overlayRaster == null && layerTex[1] != 0) {
                    val (a, sy) = VideoExporter.cardAnim(animation, tUs / 1e6)
                    layer(layerTex[0], 1f, 0f); layer(layerTex[1], a.toFloat(), sy.toFloat()); layer(layerTex[2], 1f, 0f)
                } else {
                    val (a, sy) = VideoExporter.cardAnim(animation, tUs / 1e6)
                    layer(overlayTex, a.toFloat(), sy.toFloat())
                }
                for ((ti, tl) in timedLayers.withIndex()) if (tl.activeAt(tUs / 1000)) layer(timedTex[ti], 1f, 0f)
                EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, (tUs + introUs) * 1000)
                EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                drain(false)
                progress(base + (1 - base) * (i + 1.0) / frames * 0.97)
            }
            sg?.let { g ->  // v2.2.3: outro stinger after the last frame
                val n = g.frames(false)
                val startUs = introUs + frames * 1_000_000L / Wave2c.FPS
                for (k in 0 until n) {
                    if (cancelled()) throw VideoExporter.Cancelled()
                    g.draw(false, if (n > 1) k / (n - 1f) else 1f)
                    EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, (startUs + k * 1_000_000L / Wave2c.FPS) * 1000)
                    EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                    drain(false)
                }
            }
            encoder.signalEndOfInputStream()
            drain(true)
            if (audioJob != null) {
                val r = audioJob!!.get(); if (r != null) { audioFormat = r.format; packets = r.packets; waveBars = r.bars }
                audioJob = null
            }
            tryStartMux()
            if (muxAudio >= 0) {
                val ai = MediaCodec.BufferInfo()
                for (p in packets) { if (p.ptsUs > totalUs) break; ai.set(0, p.data.size, p.ptsUs + introUs, p.flags); muxer.writeSampleData(muxAudio, ByteBuffer.wrap(p.data), ai) }
            }
            if (!started) throw IllegalStateException("The video encoder produced no frames on this phone")
            muxer.stop(); started = false  // v2.1.2: a failed stop() is a corrupt MP4: report it instead of saving it
            progress(1.0)
        } finally {
            runCatching { encoder.stop() }; encoder.release()
            runCatching { if (started) muxer.stop() }; muxer.release()
            post.release()
            sg?.release()
            overlayCache?.release()
            if (overlayCache == null && overlayTex != 0) runCatching { GLES20.glDeleteTextures(1, intArrayOf(overlayTex), 0) }
            overlayRaster?.close()
            releaseEgl(); surface.release()
            audioPool.shutdownNow()
        }
        return mapOf("frames" to frames, "width" to w, "height" to h, "audio" to (muxAudio >= 0), "durationMs" to ((totalUs + introUs + (stinger?.outroUs ?: 0L)) / 1000))
    }

    private fun setupEgl(surface: Surface) {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val ver = IntArray(2); EGL14.eglInitialize(eglDisplay, ver, 0, ver, 1)
        val attrs = intArrayOf(EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, 0x3142, 1, EGL14.EGL_NONE)
        val cfgs = arrayOfNulls<EGLConfig>(1); val num = IntArray(1)
        if (!EGL14.eglChooseConfig(eglDisplay, attrs, 0, cfgs, 0, 1, num, 0) || num[0] <= 0 || cfgs[0] == null) {
            // v2.1.2: some drivers expose no RGBA8888 recordable config: retry without alpha before failing clearly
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
