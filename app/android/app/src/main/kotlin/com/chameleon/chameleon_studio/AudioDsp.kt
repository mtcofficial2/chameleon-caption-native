package com.chameleon.chameleon_studio

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Wave 2 Phase D: JNI bridge to the C++20 audio DSP in libchameleon_core.so (WSOLA time-stretch, 80 Hz high-pass +
 * adaptive denoiser, K-weighted loudness meter, soft-knee limiter, speech ducker, waveform bar analyzer).
 * Buffers are interleaved float PCM; every handle is released with [free].
 */
object AudioDsp {
    init { System.loadLibrary("chameleon_jni") }
    @JvmStatic external fun free(h: Long)
    @JvmStatic external fun wsolaCreate(channels: Int, rate: Int, speed: Double): Long
    @JvmStatic external fun wsolaPush(h: Long, buf: FloatArray, channels: Int, frames: Int)
    @JvmStatic external fun wsolaFinish(h: Long)
    @JvmStatic external fun wsolaPull(h: Long, out: FloatArray, channels: Int, maxFrames: Int): Int
    @JvmStatic external fun cleanerCreate(channels: Int, rate: Int): Long
    @JvmStatic external fun cleanerProcess(h: Long, buf: FloatArray, channels: Int, frames: Int)
    @JvmStatic external fun loudnessCreate(channels: Int, rate: Int): Long
    @JvmStatic external fun loudnessAdd(h: Long, buf: FloatArray, channels: Int, frames: Int)
    @JvmStatic external fun loudnessLufs(h: Long): Double
    @JvmStatic external fun normalizeGain(measuredLufs: Double, targetLufs: Double): Double
    @JvmStatic external fun limiterCreate(channels: Int, rate: Int, ceilingDb: Double): Long
    @JvmStatic external fun limiterProcess(h: Long, buf: FloatArray, channels: Int, frames: Int)
    @JvmStatic external fun duckerCreate(rate: Int, duckDb: Double): Long
    @JvmStatic external fun duckerProcess(h: Long, speech: FloatArray, channels: Int, frames: Int, gains: FloatArray)
    @JvmStatic external fun waveformCreate(rate: Int, bars: Int): Long
    @JvmStatic external fun waveformWindow(h: Long): Int
    @JvmStatic external fun waveformFrame(h: Long, mono: FloatArray, n: Int, out: FloatArray)
    @JvmStatic external fun resampleCreate(srcRate: Int, srcCh: Int, dstRate: Int, dstCh: Int, speed: Double): Long
    @JvmStatic external fun resampleFree(h: Long)
    @JvmStatic external fun resamplePushI16(h: Long, buf: ShortArray, frames: Int, channels: Int)
    @JvmStatic external fun resamplePushF32(h: Long, buf: FloatArray, frames: Int)
    @JvmStatic external fun resamplePullF32(h: Long, out: FloatArray, maxFrames: Int): Int
    @JvmStatic external fun resampleNeedsMore(h: Long): Boolean
    @JvmStatic external fun nativeResampleMixPcm(src: ShortArray, srcFrames: Int, srcCh: Int, srcRate: Int, dst: ShortArray, dstFrames: Int, dstCh: Int, dstRate: Int, speed: Double, pos: DoubleArray): Int
    @JvmStatic external fun nativeProcessAudioBlock(input: FloatArray, out: ShortArray, frames: Int, channels: Int, gain: Float, t0: Double, totalSec: Double, fadeIn: Double, fadeOut: Double)
    @JvmStatic external fun nativeMixStereoF32(clip: FloatArray?, voice: FloatArray?, music: FloatArray?, out: FloatArray, frames: Int, clipGain: Float, voiceGain: Float, musicGain: Float)

    const val TARGET_LUFS = -16.0
    const val CEILING_DB = -1.0
    const val BARS = 28
    const val WAVE_FPS = 30

    /** Per-frame bar envelope (frames x [BARS], 0..1) of a mono track at [rate] sampled at [fps]. */
    fun envelope(mono: FloatArray, frames: Int, rate: Int, fps: Int): FloatArray {
        val h = waveformCreate(rate, BARS)
        try {
            val win = waveformWindow(h)
            val count = ((frames.toLong() * fps + rate - 1) / rate).toInt()
            val out = FloatArray(count * BARS)
            val buf = FloatArray(win); val bars = FloatArray(BARS)
            for (i in 0 until count) {
                val c = (i.toLong() * rate / fps).toInt(); val s0 = c - win / 2
                for (k in 0 until win) { val s = s0 + k; buf[k] = if (s in 0 until frames) mono[s] else 0f }
                waveformFrame(h, buf, win, bars)
                System.arraycopy(bars, 0, out, i * BARS, BARS)
            }
            return out
        } finally { free(h) }
    }
}

/** Clip audio at [speed] with natural pitch: PcmStream at 1x -> C++ WSOLA. */
class StretchedPcm(private val src: PcmSource, private val speed: Double) {
    private val h = if (speed != 1.0) AudioDsp.wsolaCreate(2, AudioMixer.RATE, speed) else 0L
    private val tmp = FloatArray(4096 * 2)
    private var srcDone = false
    fun read(out: FloatArray, frames: Int): Int {
        if (h == 0L) return src.read(out, frames)
        var n = 0
        val part = FloatArray(frames * 2)
        while (n < frames) {
            val got = AudioDsp.wsolaPull(h, part, 2, frames - n)
            if (got > 0) { System.arraycopy(part, 0, out, n * 2, got * 2); n += got; continue }
            if (srcDone) break
            val r = src.read(tmp, 4096)
            if (r <= 0) { srcDone = true; AudioDsp.wsolaFinish(h) } else AudioDsp.wsolaPush(h, tmp, 2, r)
        }
        return n
    }
    fun release() { src.release(); if (h != 0L) AudioDsp.free(h) }
}

/** Waveform overlay settings (mirrors WaveformSettings in wave2d.dart). */
data class WaveformParams(val style: String, val color: Int, val yPos: Double, val height: Double) {
    companion object {
        fun of(m: Map<*, *>?): WaveformParams? {
            if (m == null || m["enabled"] != true) return null
            val st = (m["style"] as String?).takeIf { it == "mirror" || it == "pill" } ?: "bars"
            return WaveformParams(st, Wave2Graphics.parseColor(m["color"] as String?, Color.WHITE),
                ((m["yPos"] as Number?) ?: 0.78).toDouble().coerceIn(0.1, 0.9), ((m["height"] as Number?) ?: 0.08).toDouble().coerceIn(0.04, 0.16))
        }
    }
}

object WaveformGraphics {
    const val SPAN = 0.84
    const val MIN_LEVEL = 0.06f
    /** Strip height and top (px) in a w x h frame: centred on yPos. */
    fun stripH(p: WaveformParams, h: Int): Int = max(8, (h * p.height).toInt())
    fun stripTop(p: WaveformParams, h: Int): Int = ((h * p.yPos) - stripH(p, h) / 2.0).toInt().coerceIn(0, h - stripH(p, h))

    /** Bars for output frame [frame] (levels = frames x bars, or null for silence) drawn into a w x stripH bitmap. */
    fun render(p: WaveformParams, levels: FloatArray?, bands: Int, frame: Int, w: Int, sh: Int, into: Bitmap?): Bitmap {
        val bmp = if (into != null && into.width == w && into.height == sh) into else Bitmap.createBitmap(w, sh, Bitmap.Config.ARGB_8888)
        bmp.eraseColor(Color.TRANSPARENT)
        val c = Canvas(bmp)
        val n = bands
        val span = w * SPAN; val x0 = (w - span) / 2f
        val slot = (span / n).toFloat(); val bw = slot * 0.62f
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = p.color }
        if (p.style == "pill") {
            val bg = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(115, 0, 0, 0) }
            c.drawRoundRect(RectF(x0.toFloat() - slot, 0f, (x0 + span).toFloat() + slot, sh.toFloat()), sh / 2f, sh / 2f, bg)
        }
        val base = if (levels != null && frame >= 0 && (frame + 1) * n <= levels.size) frame * n else -1
        for (i in 0 until n) {
            val v = max(MIN_LEVEL, if (base >= 0) levels!![base + i] else 0f)
            val left = (x0 + i * slot + (slot - bw) / 2).toFloat()
            val r = when (p.style) {
                "mirror" -> { val hh = v * sh / 2f; RectF(left, sh / 2f - hh, left + bw, sh / 2f + hh) }
                "pill" -> { val hh = v * sh * 0.35f; RectF(left, sh / 2f - hh, left + bw, sh / 2f + hh) }
                else -> RectF(left, sh * (1 - v), left + bw, sh.toFloat())
            }
            c.drawRoundRect(r, bw / 2, bw / 2, paint)
        }
        return bmp
    }
}

/**
 * In-app voiceover: AudioRecord 44.1 kHz mono 16-bit PCM -> WAV in filesDir/voiceovers, RMS levels streamed to Flutter
 * (~20 per second) through [onLevel]. RECORD_AUDIO is requested by MainActivity only when Record is tapped.
 */
class VoiceoverRecorder(private val dir: File, private val onLevel: (Double, Long) -> Unit) {
    private var rec: AudioRecord? = null
    private var thread: Thread? = null
    @Volatile private var running = false
    private var file: File? = null
    private var dataBytes = 0L
    private val main = Handler(Looper.getMainLooper())

    @SuppressLint("MissingPermission")
    fun start(): String {
        stop()
        val rate = RATE
        val minBuf = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val r = AudioRecord(MediaRecorder.AudioSource.MIC, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, max(minBuf, rate / 5 * 2))
        if (r.state != AudioRecord.STATE_INITIALIZED) { r.release(); throw IllegalStateException("Microphone unavailable") }
        dir.mkdirs()
        val f = File(dir, "vo_" + System.currentTimeMillis() + ".wav")
        val raf = RandomAccessFile(f, "rw"); raf.setLength(0); raf.write(wavHeader(0, rate))
        file = f; dataBytes = 0; rec = r; running = true
        r.startRecording()
        thread = Thread {
            val buf = ShortArray(rate / 20)
            val bytes = ByteBuffer.allocate(buf.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            try {
                while (running) {
                    val n = r.read(buf, 0, buf.size)
                    if (n <= 0) continue
                    bytes.clear(); var sum = 0.0
                    for (i in 0 until n) { bytes.putShort(buf[i]); val v = buf[i] / 32768.0; sum += v * v }
                    raf.write(bytes.array(), 0, n * 2); dataBytes += n * 2
                    val level = min(1.0, sqrt(sum / n) * 4)
                    val ms = dataBytes / 2 * 1000 / rate
                    main.post { onLevel(level, ms) }
                }
            } finally {
                runCatching { raf.seek(0); raf.write(wavHeader(dataBytes, rate)) }
                raf.close()
            }
        }.apply { name = "cc-voiceover"; start() }
        return f.absolutePath
    }

    /** Stops and returns {path, durationMs}, or null when nothing was recording. */
    fun stop(): Map<String, Any>? {
        val r = rec ?: return null
        running = false
        runCatching { r.stop() }
        thread?.join(2000)
        r.release(); rec = null; thread = null
        val f = file ?: return null
        return mapOf("path" to f.absolutePath, "durationMs" to dataBytes / 2 * 1000 / RATE)
    }

    fun cancel() { stop(); file?.delete(); file = null }

    companion object {
        const val RATE = 44100
        fun wavHeader(data: Long, rate: Int): ByteArray {
            val b = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            b.put("RIFF".toByteArray()); b.putInt((36 + data).toInt()); b.put("WAVE".toByteArray())
            b.put("fmt ".toByteArray()); b.putInt(16); b.putShort(1); b.putShort(1); b.putInt(rate); b.putInt(rate * 2); b.putShort(2); b.putShort(16)
            b.put("data".toByteArray()); b.putInt(data.toInt())
            return b.array()
        }
    }
}
