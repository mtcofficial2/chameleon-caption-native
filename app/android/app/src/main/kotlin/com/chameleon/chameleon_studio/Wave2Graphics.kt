package com.chameleon.chameleon_studio

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.SpannableString
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.ForegroundColorSpan
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/** One spoken word inside a subtitle cue (edit-timeline ms). */
data class Word(val text: String, val startMs: Long, val endMs: Long)

/** Scrolling breaking-news ticker (mirrors TickerSettings in wave2b.dart). */
data class Ticker(val items: List<String>, val speed: String, val bgColor: Int, val textColor: Int, val label: String) {
    val text: String get() = items.joinToString("   \u2022   ")
}

/** Timed lower-third speaker card (mirrors LowerThird in wave2b.dart). */
data class LowerThird(val name: String, val role: String, val startMs: Long, val endMs: Long, val accent: Int, val right: Boolean)

/**
 * Wave 2 Phase B burn-in graphics for VideoExporter: word-by-word highlighted subtitles, the scrolling news
 * ticker strip and lower-third speaker cards. Pure math lives here too so it mirrors wave2b.dart exactly.
 */
object Wave2Graphics {
    const val LT_ANIM_MS = 350.0
    const val TICKER_H = 0.058      // bar height as a fraction of the frame height
    const val TICKER_GAP = 1.2      // gap between loops, in bar heights

    fun parseColor(s: String?, def: Int): Int = runCatching { if (s != null && s.matches(Regex("^#[0-9a-fA-F]{6}$"))) Color.parseColor(s) else def }.getOrDefault(def)

    /** px per second for a frame [w] pixels wide (slow / normal / fast). */
    fun tickerSpeedPx(speed: String, w: Int): Double = w * when (speed) { "slow" -> 0.08; "fast" -> 0.22; else -> 0.14 }

    /** Left scroll offset (0 until [loopPx]) at [seconds]; the content repeats every [loopPx]. */
    fun tickerOffset(seconds: Double, speedPx: Double, loopPx: Double): Double = if (loopPx <= 0) 0.0 else ((seconds * speedPx) % loopPx + loopPx) % loopPx

    /** Spreads [startMs, endMs] across the words of [text] by character length (same as interpolateWords in Dart / C++). */
    fun interpolate(text: String, startMs: Long, endMs: Long): List<Word> {
        val ws = text.split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (ws.isEmpty()) return emptyList()
        val end = max(endMs, startMs)
        val total = ws.sumOf { max(1, it.codePointCount(0, it.length)) }.toDouble()
        var acc = 0
        return ws.map { wd ->
            val a = startMs + ((end - startMs) * (acc / total)).toLong()
            acc += max(1, wd.codePointCount(0, wd.length))
            Word(wd, a, startMs + ((end - startMs) * (acc / total)).toLong())
        }
    }

    /** The cue's own whisper words when they still match its text, else interpolated timings. */
    fun wordsOf(c: Cue): List<Word> {
        val tokens = c.text.split(Regex("\\s+")).filter { it.isNotEmpty() }
        return if (c.words.isNotEmpty() && c.words.map { it.text } == tokens) c.words else interpolate(c.text, c.startMs, c.endMs)
    }

    /** Index of the word spoken at [ms] (held through gaps until the next word starts), or -1 before the first word. */
    fun activeWord(words: List<Word>, ms: Long): Int {
        var hit = -1
        for (i in words.indices) { if (words[i].startMs <= ms) hit = i else break }
        return hit
    }

    /** Progress 0..1 of a lower third at [ms]: 0.35 s ease-in after start, ease-out before end (0 = hidden). */
    fun lowerThirdProgress(lt: LowerThird, ms: Long): Double {
        if (ms < lt.startMs || ms >= lt.endMs) return 0.0
        val len = (lt.endMs - lt.startMs).toDouble()
        val anim = min(LT_ANIM_MS, len / 2)
        val p = min((ms - lt.startMs) / anim, (lt.endMs - ms) / anim).coerceIn(0.0, 1.0)
        return 1 - (1 - p).pow(3)
    }

    /** Subtitle with the active word highlighted: "color" recolors it, "pop" recolors and scales it up 1.15x. */
    fun renderSubtitle(text: String, words: List<Word>, active: Int, mode: String, highlight: Int, w: Int, h: Int, style: String, size: Double, y: Double): Bitmap {
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val fs = (w * 0.045 * size).toFloat()
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = fs; color = Color.WHITE; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD) }
        val maxW = (w * 0.84).toInt()
        var range: IntRange? = null
        if (mode != "off" && active >= 0 && active < words.size) {
            var from = 0
            for (i in 0..active) {
                val k = text.indexOf(words[i].text, from)
                if (k < 0) { range = null; break }
                if (i == active) range = k until k + words[i].text.length
                from = k + words[i].text.length
            }
        }
        fun spanned(colorFor: Int): CharSequence {
            val r = range ?: return text
            val s = SpannableString(text)
            s.setSpan(ForegroundColorSpan(colorFor), r.first, r.last + 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            return s
        }
        val pop = mode == "pop" && range != null
        val body = spanned(if (pop) Color.TRANSPARENT else highlight)
        @Suppress("DEPRECATION")
        val layout = StaticLayout(body, paint, maxW, Layout.Alignment.ALIGN_CENTER, 1.08f, 0f, false)
        var lw = 0f
        for (i in 0 until layout.lineCount) lw = max(lw, layout.getLineWidth(i))
        val padX = fs * 0.6f; val padY = fs * 0.32f
        val blockH = layout.height + padY * 2
        val top = ((h - blockH) * y).toFloat()
        if (style == "boxed") {
            val bg = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(200, 0, 0, 0) }
            c.drawRoundRect(RectF((w - lw) / 2 - padX, top, (w + lw) / 2 + padX, top + blockH), fs * 0.45f, fs * 0.45f, bg)
        }
        c.save()
        c.translate((w - maxW) / 2f, top + padY)
        val stroke = TextPaint(paint).apply { this.style = Paint.Style.STROKE; strokeWidth = fs * 0.14f; color = Color.argb(230, 0, 0, 0); strokeJoin = Paint.Join.ROUND }
        if (style != "boxed") {
            @Suppress("DEPRECATION")
            StaticLayout(if (pop) spanned(Color.TRANSPARENT) else text, stroke, maxW, Layout.Alignment.ALIGN_CENTER, 1.08f, 0f, false).draw(c)
        }
        layout.draw(c)
        val r = range
        if (pop && r != null) {
            val line = layout.getLineForOffset(r.first)
            val x0 = layout.getPrimaryHorizontal(r.first)
            val word = text.substring(r.first, r.last + 1)
            val ww = paint.measureText(word)
            val base = layout.getLineBaseline(line).toFloat()
            c.save()
            c.scale(1.15f, 1.15f, x0 + ww / 2, base - fs * 0.35f)
            if (style != "boxed") c.drawText(word, x0, base, stroke)
            c.drawText(word, x0, base, TextPaint(paint).apply { color = highlight })
            c.restore()
        }
        c.restore()
        return bmp
    }

    /** The ticker strip ([w] x bar height): pinned badge on the left, seamlessly looping headlines behind it. */
    fun renderTicker(t: Ticker, w: Int, h: Int, offsetPx: Double, into: Bitmap?): Bitmap {
        val bh = max(8, (h * TICKER_H).toInt())
        val bmp = if (into != null && into.width == w && into.height == bh) into.apply { eraseColor(Color.TRANSPARENT) } else Bitmap.createBitmap(w, bh, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawColor(t.bgColor)
        val fs = bh * 0.5f
        val p = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = fs; color = t.textColor; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD) }
        val base = bh / 2f - (p.descent() + p.ascent()) / 2
        val txt = t.text
        if (txt.isNotEmpty()) {
            val loop = p.measureText(txt) + bh * TICKER_GAP.toFloat()
            var x = -(offsetPx.toFloat() % loop)
            while (x < w) { c.drawText(txt, x, base, p); x += loop }
        }
        if (t.label.isNotBlank()) {
            val lp = TextPaint(p).apply { textSize = fs * 0.92f; color = t.bgColor; letterSpacing = 0.06f }
            val lw = lp.measureText(t.label) + bh * 0.9f
            c.drawRect(0f, 0f, lw + bh * 0.25f, bh.toFloat(), Paint().apply { color = t.bgColor })
            c.drawRect(0f, 0f, lw, bh.toFloat(), Paint().apply { color = t.textColor })
            c.drawText(t.label, bh * 0.45f, bh / 2f - (lp.descent() + lp.ascent()) / 2, lp)
        }
        return bmp
    }

    fun loopPx(t: Ticker, w: Int, h: Int): Double {
        val bh = max(8, (h * TICKER_H).toInt())
        val p = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = bh * 0.5f; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD) }
        return (p.measureText(t.text) + bh * TICKER_GAP).toDouble()
    }

    /** Lower-third cards visible now, drawn into a full frame; [shiftUp] keeps them above the ticker. */
    fun renderLowerThirds(list: List<Pair<LowerThird, Double>>, w: Int, h: Int, shiftUp: Float): Bitmap {
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        for ((lt, prog) in list) {
            val nameP = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = w * 0.046f; color = Color.WHITE; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD) }
            val roleP = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = w * 0.032f; color = Color.argb(205, 255, 255, 255) }
            val pad = w * 0.035f
            val bar = w * 0.012f
            val tw = max(nameP.measureText(lt.name), if (lt.role.isBlank()) 0f else roleP.measureText(lt.role)).coerceAtMost(w * 0.78f)
            val bw = tw + pad * 2 + bar
            val nameH = nameP.descent() - nameP.ascent()
            val roleH = if (lt.role.isBlank()) 0f else roleP.descent() - roleP.ascent()
            val bhgt = nameH + roleH + pad * 1.1f
            val margin = w * 0.05f
            val bottom = h * 0.80f - shiftUp
            val slide = ((1 - prog) * w * 0.12).toFloat() * (if (lt.right) 1 else -1)
            val left = (if (lt.right) w - margin - bw else margin) + slide
            val a = (prog * 255).toInt().coerceIn(0, 255)
            val top = bottom - bhgt
            c.drawRoundRect(RectF(left, top, left + bw, bottom), w * 0.01f, w * 0.01f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb((a * 0.82).toInt(), 12, 14, 20) })
            val accent = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = (lt.accent and 0x00FFFFFF) or (a shl 24) }
            val bx = if (lt.right) left + bw - bar else left
            c.drawRect(bx, top, bx + bar, bottom, accent)
            val tx = if (lt.right) left + pad * 0.8f else left + bar + pad
            nameP.alpha = a; roleP.alpha = (a * 0.8).toInt()
            c.save(); c.clipRect(tx, top, tx + tw + 1, bottom)
            c.drawText(lt.name, tx, top + pad * 0.55f - nameP.ascent(), nameP)
            if (lt.role.isNotBlank()) c.drawText(lt.role, tx, top + pad * 0.55f + nameH - roleP.ascent(), roleP)
            c.restore()
        }
        return bmp
    }
}
