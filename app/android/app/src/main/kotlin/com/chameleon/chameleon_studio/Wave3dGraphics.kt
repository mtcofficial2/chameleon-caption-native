package com.chameleon.chameleon_studio

import android.graphics.BitmapFactory
import android.opengl.GLES20
import java.io.File

/**
 * v2.2.3 Wave 3D: branded intro / outro stingers. The cards are full-frame PNGs rendered by the C++ core
 * (cc_render_stinger_png); here they are faded / zoomed in on the GPU before the first and after the last frame of the MP4.
 * Absent (null) = exports stay byte-for-byte what they were.
 */
data class StingerParams(val introPath: String?, val introMs: Long, val outroPath: String?, val outroMs: Long) {
    val introUs: Long get() = if (introPath != null) introMs * 1000 else 0L
    val outroUs: Long get() = if (outroPath != null) outroMs * 1000 else 0L
    companion object {
        fun from(a: Map<*, *>): StingerParams? {
            fun path(k: String) = (a[k] as? String)?.takeIf { it.isNotEmpty() && File(it).exists() }
            fun ms(k: String) = ((a[k] as? Number)?.toLong() ?: 1500L).coerceIn(500L, 4000L)
            val i = path("introPath"); val o = path("outroPath")
            if (i == null && o == null) return null
            return StingerParams(i, ms("introMs"), o, ms("outroMs"))
        }

        /** Opacity at progress p (0..1): the intro fades up from black then out to black; the outro fades up and holds. */
        fun alpha(p: Float, intro: Boolean): Float {
            val x = p.coerceIn(0f, 1f)
            val up = (x / 0.22f).coerceAtMost(1f)
            val down = if (intro) ((1f - x) / 0.2f).coerceAtMost(1f) else 1f
            return (up * down).coerceIn(0f, 1f)
        }

        /** Gentle zoom: the intro settles from 1.08 to 1.0, the outro pushes in from 1.0 to 1.06. */
        fun zoom(p: Float, intro: Boolean): Float {
            val x = p.coerceIn(0f, 1f)
            val e = 1f - (1f - x) * (1f - x)
            return if (intro) 1.08f - 0.08f * e else 1f + 0.06f * e
        }
    }
}

class StingerGl(private val p: StingerParams, private val w: Int, private val h: Int) {
    private var prog = 0
    private var introTex = 0
    private var outroTex = 0

    fun setup() {
        prog = GlUtil.link(PostFx.VS, "precision mediump float; varying vec2 vUv; uniform sampler2D uTex; uniform float uAlpha; void main(){ gl_FragColor = vec4(texture2D(uTex, vUv).rgb * uAlpha, 1.0); }")
        p.introPath?.let { BitmapFactory.decodeFile(it)?.let { b -> introTex = GlUtil.tex2d(b); b.recycle() } }
        p.outroPath?.let { BitmapFactory.decodeFile(it)?.let { b -> outroTex = GlUtil.tex2d(b); b.recycle() } }
    }

    fun frames(intro: Boolean): Int {
        val us = if (intro) p.introUs else p.outroUs
        return if ((if (intro) introTex else outroTex) == 0) 0 else (us * 30 / 1_000_000).toInt()
    }

    /** Draws one stinger frame (progress 0..1) into the default framebuffer (the encoder surface). */
    fun draw(intro: Boolean, progress: Float) {
        val tex = if (intro) introTex else outroTex
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        GLES20.glViewport(0, 0, w, h)
        GLES20.glClearColor(0f, 0f, 0f, 1f); GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        if (tex == 0) return
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glUseProgram(prog)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex)
        GLES20.glUniform1i(GLES20.glGetUniformLocation(prog, "uTex"), 0)
        GLES20.glUniform1f(GLES20.glGetUniformLocation(prog, "uAlpha"), StingerParams.alpha(progress, intro))
        val z = StingerParams.zoom(progress, intro)
        GlUtil.drawQuad(prog, GlUtil.fb(-z, -z, z, -z, -z, z, z, z), GlUtil.fb(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
    }

    fun release() {
        val t = intArrayOf(introTex, outroTex).filter { it != 0 }.toIntArray()
        if (t.isNotEmpty()) GLES20.glDeleteTextures(t.size, t, 0)
        if (prog != 0) GLES20.glDeleteProgram(prog)
    }
}
