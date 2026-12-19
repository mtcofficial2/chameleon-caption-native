package com.chameleon.chameleon_studio

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.graphics.Typeface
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
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.Log
import android.view.Surface
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.Executors
import java.util.concurrent.Future
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToLong

/** One piece of the edit: [startUs, endUs] of a source clip. */
data class Segment(val path: String, val startUs: Long, val endUs: Long, val volume: Double = 1.0)
/** v2.2.2 Wave 3C: a timed sticker layer (full-frame transparent PNG from the C++ core) visible in [startMs, endMs) of the edit timeline. */
data class TimedLayer(val path: String, val startMs: Long?, val endMs: Long?) {
    fun activeAt(ms: Long): Boolean = (startMs == null || ms >= startMs) && (endMs == null || ms < endMs)
    companion object {
        fun list(a: List<*>?): List<TimedLayer> = (a ?: emptyList<Any>()).mapNotNull { e -> (e as? Map<*, *>)?.let { m ->
            (m["path"] as String?)?.takeIf { File(it).exists() }?.let { TimedLayer(it, (m["startMs"] as Number?)?.toLong(), (m["endMs"] as Number?)?.toLong()) } } }
    }
}
data class Cue(val startMs: Long, val endMs: Long, val text: String, val words: List<Word> = emptyList())

/**
 * Hardware MP4 export: for each ordered segment, MediaExtractor -> MediaCodec decoder -> SurfaceTexture (OES) ->
 * GLES2 composite (video fitted cover/contain with rotation, C++ caption overlay on top, optionally split into
 * base / animated card / top layers, plus the active timed subtitle) -> one H.264 encoder -> MediaMuxer.
 * Audio: untouched single clips keep the AAC passthrough; volume / fades / speed / music / multi-clip are decoded
 * to PCM, mixed in Kotlin (44.1 kHz stereo, soft limiter) and re-encoded to AAC.
 */
class VideoExporter(
    private val segments: List<Segment>,
    private val overlayPng: String?,
    private val outPath: String,
    outW: Int,
    outH: Int,
    private val fitCover: Boolean,
    private val focusX: Float,
    private val focusY: Float,
    private val withAudio: Boolean,
    private val progress: (Double) -> Unit,
    private val cancelled: () -> Boolean,
    private val bitrate: Int = 0,
    private val speed: Double = 1.0,
    private val clipVolume: Double = 1.0,
    private val fadeInSec: Double = 0.0,
    private val fadeOutSec: Double = 0.0,
    private val bgAudio: String? = null,
    private val bgVolume: Double = 0.25,
    /** Raw premultiplied RGBA layers (base, card, top) + size, used for the card entrance animation. */
    private val layers: List<String>? = null,
    private val layerW: Int = 0,
    private val layerH: Int = 0,
    private val animation: String = "none",
    private val cues: List<Cue> = emptyList(),
    private val subStyle: String = "boxed",
    private val subSize: Double = 1.0,
    private val subY: Double = 0.82,
    /** Wave 2 Phase B: word highlight (off / color / pop), news ticker, lower-third speaker cards. */
    private val wordHighlight: String = "off",
    private val highlightColor: Int = Color.rgb(255, 214, 10),
    private val ticker: Ticker? = null,
    private val lowerThirds: List<LowerThird> = emptyList(),
    /** Wave 2 Phase C: blurred cover fill behind a contained clip, colour grade, privacy boxes, transitions, freeze frames. */
    private val blurBg: Boolean = false,
    private val blurRadius: Double = 0.5,
    private val grade: GradeParams? = null,
    private val boxes: List<PrivacyBoxParam> = emptyList(),
    private val transition: String = "none",
    private val transitionMs: Int = 400,
    private val freezes: List<Freeze> = emptyList(),
    /** Wave 2 Phase D: voiceover, auto-duck, one-tap cleanup, waveform overlay. */
    private val voiceover: VoiceoverParams? = null,
    private val voiceovers: List<VoiceoverParams> = emptyList(),
    private val autoDuck: Boolean = false,
    private val duckDb: Double = -12.0,
    private val audioCleanup: Boolean = false,
    private val waveform: WaveformParams? = null,
    /** v2.2.1 Wave 3B: user rotate (clockwise 0/90/180/270) then mirror of the clip, applied in the UV mapping. */
    private val bgRotation: Int = 0,
    private val bgFlipH: Boolean = false,
    private val bgFlipV: Boolean = false,
    private val timedLayers: List<TimedLayer> = emptyList(),
    /** v2.2.3 Wave 3D: branded intro / outro stinger cards (null = off). */
    private val stinger: StingerParams? = null,
    /** v2.4.0: freeform crop of the composed canvas. Output size is already cropped; origW/origH are the uncropped canvas. */
    private val crop: FrameCrop = FrameCrop.identity,
    private val origW: Int = 0,
    private val origH: Int = 0,
    /** v2.5.2: live C++ overlay raster when the BREAKING pill blink or publisher typing is active. */
    private val overlayRaster: OverlayRaster? = null,
    /** v2.6.0: API 26+ MediaStore file descriptor; muxer writes the MP4 without a second 20 MB copy. */
    private val outFd: java.io.FileDescriptor? = null,
    private val layerRaster: OverlayRaster? = null,
) {
    private val overlayCache: OverlayTexCache? = overlayRaster?.let { OverlayTexCache(it) }
    private val introUs: Long = stinger?.introUs ?: 0L
    private var stingerGl: StingerGl? = null
    private val timedTex = IntArray(timedLayers.size)
    private fun tlMs(tlUs: Long): Long = (tlUs / 1000.0 * speed).toLong()
    private var waveBars: FloatArray? = null
    private var waveTex = 0
    private var waveBmp: Bitmap? = null
    private var waveFrame = -1
    private var tickOff = Double.NaN
    private val quadPos = ByteBuffer.allocateDirect(8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private val quadUv = ByteBuffer.allocateDirect(8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private val videoPos = ByteBuffer.allocateDirect(8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private val videoUv = ByteBuffer.allocateDirect(8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private val w = outW and 1.inv()
    private val h = outH and 1.inv()
    private val fitW = if (crop.active && origW > 1) origW else w
    private val fitH = if (crop.active && origH > 1) origH else h
    private fun cx(x: Float) = if (crop.active) crop.mapX(x) else x
    private fun cy(y: Float) = if (crop.active) crop.mapY(y) else y

    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var program = 0
    private var overlayProgram = 0
    private var blurProgram = 0
    private var oesTex = 0
    private var overlayTex = 0
    private val layerTex = IntArray(3)
    private var subTex = 0
    private var subCue: Cue? = null
    private var subVisible = false
    private var subWord = -2
    private var tickTex = 0
    private var tickBmp: Bitmap? = null
    private var ltTex = 0
    private var ltKey = ""
    private var post: PostFx? = null
    private var calloutTex = 0
    private var calloutText = ""
    private val usePost: Boolean get() = (grade != null && !grade.identity) || boxes.isNotEmpty() || transition != "none" || freezes.isNotEmpty()
    private val frameLock = Object()
    private var frameAvailable = false

    class Cancelled : Exception("cancelled")

    private fun clipLabel(i: Int) = if (segments.size > 1) "video clip " + (i + 1) else "video clip"

    private val passthrough: Boolean get() = segments.size == 1 && freezes.isEmpty() && speed == 1.0 && abs(clipVolume - 1.0) < 1e-6 && segments.all { abs(it.volume - 1.0) < 1e-6 } && fadeInSec <= 0 && fadeOutSec <= 0 && bgAudio.isNullOrEmpty() && voiceover == null && voiceovers.isEmpty() && !audioCleanup
    // Zero-copy AAC remux whenever the clip is otherwise untouched. Waveform bars come from a fast native RMS pass.

    private fun rotationOf(path: String): Int = runCatching {
        val m = MediaSources.openRetriever(path, "video clip")
        try { m.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0 } finally { m.release() }
    }.getOrDefault(0)

    /** v2.1.2: AAC can be remuxed as-is; any other audio codec must be decoded + re-encoded (MP4 passthrough would be silent / rejected). */
    private fun clipAudioIsAacOrAbsent(path: String): Boolean = runCatching {
        val ex = MediaSources.openExtractor(path, "clip audio")
        try {
            val mimes = (0 until ex.trackCount).mapNotNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME) }.filter { it.startsWith("audio/") }
            mimes.isEmpty() || mimes.any { it.startsWith("audio/mp4a") }
        } finally { ex.release() }
    }.getOrDefault(true)

    fun run(): Map<String, Any> {
        if (segments.isEmpty()) throw IllegalStateException("Choose a video first")
        val t0 = android.os.SystemClock.elapsedRealtime()
        var tSetup = 0L; var tAudio = 0L; var tVideo = 0L; var tMux = 0L
        // v2.1.1: fail fast with a readable message (missing / empty clip) before any codec or muxer is created
        for ((i, s) in segments.withIndex()) MediaSources.requireReadable(s.path, clipLabel(i))
        val baseOutUs = segments.sumOf { ((it.endUs - it.startUs) / speed).roundToLong() }
        // freeze points in output microseconds of the un-frozen edit (edit-timeline ms / speed), inside the clip
        val freezeList = freezes.filter { it.atMs * 1000.0 / speed < baseOutUs }.sortedBy { it.atMs }
        val totalOutUs = (baseOutUs + freezeList.sumOf { it.durationMs * 1000 }).coerceAtLeast(1)
        val tMs = transitionMs.toDouble().coerceIn(200.0, 800.0)

        // ---- audio: passthrough is prepared up front; mixed audio runs on a worker in parallel with video
        var audioFormat: MediaFormat? = null
        var passEx: MediaExtractor? = null
        var packets: List<AudioMixer.Packet> = emptyList()
        val pass = passthrough && clipAudioIsAacOrAbsent(segments[0].path)
        val audioPool = Executors.newSingleThreadExecutor()
        var audioJob: Future<AudioMixer.Result?>? = null
        var waveJob: Future<FloatArray?>? = null
        val audioElapsedMs = java.util.concurrent.atomic.AtomicLong(0)
        if (withAudio) {
            if (pass) {
                // a clip whose audio can't be opened still exports (silent) instead of aborting
                val ex = runCatching { MediaSources.openExtractor(segments[0].path, clipLabel(0)) }
                    .onFailure { Log.w("ChameleonExport", "clip audio unavailable, exporting without it", it) }.getOrNull()
                if (ex != null) {
                    val at = runCatching { (0 until ex.trackCount).firstOrNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/mp4a") == true } }.getOrNull()
                    if (at != null) { ex.selectTrack(at); passEx = ex; audioFormat = ex.getTrackFormat(at) } else ex.release()
                }
                if (waveform != null) {
                    val seg = segments[0]
                    waveJob = audioPool.submit<FloatArray?> {
                        val tA = android.os.SystemClock.elapsedRealtime()
                        try { NativeAudio.waveform(seg.path, seg.startUs, seg.endUs) } finally { audioElapsedMs.set(android.os.SystemClock.elapsedRealtime() - tA) }
                    }
                }
            } else {
                // the voiceover was recorded in output time from the playhead; freezes before it push it later
                fun shift(p: VoiceoverParams) = p.copy(startOutUs = p.startOutUs + freezeList.filter { it.atMs * 1000.0 / speed < p.startOutUs }.sumOf { it.durationMs * 1000 })
                val vos = (if (voiceovers.isNotEmpty()) voiceovers else listOfNotNull(voiceover)).map(::shift)
                val freezePairs = freezeList.map { (it.atMs * 1000.0 / speed).roundToLong() to it.durationMs * 1000 }
                audioJob = audioPool.submit<AudioMixer.Result?> {
                    val tA = android.os.SystemClock.elapsedRealtime()
                    try {
                        val native = NativeAudio.mix(segments, speed, clipVolume, fadeInSec, fadeOutSec, bgAudio, bgVolume, waveform != null, audioCleanup, autoDuck, duckDb, vos, freezePairs)
                        native ?: AudioMixer(segments, speed, clipVolume, fadeInSec, fadeOutSec, bgAudio, bgVolume, cancelled, freezePairs,
                            voiceover = vos.firstOrNull(), voiceovers = vos, autoDuck = autoDuck, duckDb = duckDb, cleanup = audioCleanup, waveform = waveform != null) { }.run()
                    } finally { audioElapsedMs.set(android.os.SystemClock.elapsedRealtime() - tA) }
                }
            }
        }
        val vBase = 0.0

        val outFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, if (bitrate > 0) bitrate.coerceIn(300_000, 60_000_000) else if (w * h >= 1080 * 1080) 16_000_000 else 8_000_000)
            if (bitrate > 0) setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
            setInteger(MediaFormat.KEY_FRAME_RATE, 30)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        configureFast(encoder, outFormat, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val encSurface = encoder.createInputSurface()
        encoder.start()
        setupEgl(encSurface)
        setupGl()
        NativeGl.init()
        tSetup = android.os.SystemClock.elapsedRealtime() - t0
        Log.i("ChameleonExport", "setup_ms=" + tSetup)
        val tVideo0 = android.os.SystemClock.elapsedRealtime()
        stinger?.let { stingerGl = StingerGl(it, w, h).also { g -> g.setup() } }

        val glThread = HandlerThread("cc-export-frames").apply { start() }
        val st = SurfaceTexture(oesTex)
        st.setOnFrameAvailableListener({ synchronized(frameLock) { frameAvailable = true; frameLock.notifyAll() } }, Handler(glThread.looper))
        val decSurface = Surface(st)

        val muxer = if (outFd != null && android.os.Build.VERSION.SDK_INT >= 26) MediaMuxer(outFd, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            else MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxVideo = -1
        var muxAudio = -1
        var muxStarted = false
        val info = MediaCodec.BufferInfo()
        val st16 = FloatArray(16)
        var frames = 0
        var lastOutUs = -1L
        var offsetUs = 0L
        var freezeShiftUs = 0L
        var nextFreeze = 0

        val pendingVideo = ArrayList<Triple<ByteArray, Long, Int>>()
        fun flushPendingVideo() {
            if (!muxStarted || muxVideo < 0) return
            val ai = MediaCodec.BufferInfo()
            for (p in pendingVideo) {
                ai.set(0, p.first.size, p.second, p.third)
                muxer.writeSampleData(muxVideo, ByteBuffer.wrap(p.first), ai)
            }
            pendingVideo.clear()
        }
        var pendingVideoFormat: MediaFormat? = null
        fun tryStartMux(videoFmt: MediaFormat? = pendingVideoFormat) {
            if (muxStarted || videoFmt == null) return
            if (withAudio && !pass && audioFormat == null && audioJob != null && !audioJob!!.isDone) return
            if (audioJob != null && audioJob!!.isDone && audioFormat == null) {
                val r = audioJob!!.get()
                if (r != null) { audioFormat = r.format; packets = r.packets; waveBars = r.bars }
                audioJob = null
            }
            if (waveBars == null && waveJob != null && waveJob!!.isDone) waveBars = waveJob!!.get()
            muxVideo = muxer.addTrack(videoFmt)
            val af = audioFormat
            if (af != null) muxAudio = muxer.addTrack(af)
            muxer.start(); muxStarted = true
            flushPendingVideo()
        }
        fun drain(endOfStream: Boolean) {
            tryStartMux()
            var idle = 0  // v2.1.2: bounded EOS wait (~5 s) instead of spinning forever if the encoder never signals EOS
            while (true) {
                val ex = encoder.dequeueOutputBuffer(info, if (endOfStream) 10_000 else 0)
                if (ex == MediaCodec.INFO_TRY_AGAIN_LATER) { if (endOfStream && ++idle < 500) continue else break }
                if (ex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    pendingVideoFormat = encoder.outputFormat
                    tryStartMux(pendingVideoFormat)
                    continue
                }
                if (ex < 0) continue
                val out = encoder.getOutputBuffer(ex)!!
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                if (info.size > 0) {
                    out.position(info.offset); out.limit(info.offset + info.size)
                    if (muxStarted) muxer.writeSampleData(muxVideo, out, info)
                    else {
                        val copy = ByteArray(info.size); out.get(copy)
                        pendingVideo.add(Triple(copy, info.presentationTimeUs, info.flags))
                    }
                }
                encoder.releaseOutputBuffer(ex, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            }
        }

        try {
            // v2.2.3: intro stinger frames first (the edit starts introUs later)
            stingerGl?.let { g ->
                val n = g.frames(true)
                for (k in 0 until n) {
                    if (cancelled()) throw Cancelled()
                    g.draw(true, if (n > 1) k / (n - 1f) else 1f)
                    EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, k * 1_000_000_000L / 30)
                    EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                    drain(false)
                }
            }
            for ((segIndex, seg) in segments.withIndex()) {
                if (cancelled()) throw Cancelled()
                val segOutMs = (seg.endUs - seg.startUs) / speed / 1000.0
                val first = segIndex == 0; val last = segIndex == segments.size - 1
                if (!first && transition == "crossfade") post?.swap()  // the previous clip's last frame stays in the other buffer
                val rotation = rotationOf(seg.path)
                val vEx = MediaSources.openExtractor(seg.path, clipLabel(segIndex))
                val vTrack = (0 until vEx.trackCount).firstOrNull { vEx.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true }
                if (vTrack == null) { vEx.release(); throw IllegalStateException("No video track in this clip") }
                vEx.selectTrack(vTrack)
                val inFormat = vEx.getTrackFormat(vTrack)
                val srcW = inFormat.getInteger(MediaFormat.KEY_WIDTH)
                val srcH = inFormat.getInteger(MediaFormat.KEY_HEIGHT)
                if (android.os.Build.VERSION.SDK_INT >= 23) inFormat.setInteger(MediaFormat.KEY_ROTATION, 0)
                val decoder = MediaCodec.createDecoderByType(inFormat.getString(MediaFormat.KEY_MIME)!!)
                configureFast(decoder, inFormat, decSurface, 0)
                decoder.start()
                vEx.seekTo(seg.startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                var inputDone = false
                var decodeDone = false
                try {
                    while (!decodeDone) {
                        if (cancelled()) throw Cancelled()
                        var fed = false
                        while (!inputDone) {
                            val ix = decoder.dequeueInputBuffer(0)
                            if (ix < 0) break
                            val buf = decoder.getInputBuffer(ix)!!
                            val n = vEx.readSampleData(buf, 0)
                            if (n < 0 || vEx.sampleTime > seg.endUs) {
                                decoder.queueInputBuffer(ix, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM); inputDone = true
                            } else { decoder.queueInputBuffer(ix, 0, n, vEx.sampleTime, 0); vEx.advance(); fed = true }
                        }
                        val ox = decoder.dequeueOutputBuffer(info, if (fed) 0 else 4_000)
                        if (ox >= 0) {
                            val eos = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                            val pts = info.presentationTimeUs
                            val baseUs = offsetUs + ((pts - seg.startUs) / speed).roundToLong()
                            var outUs = baseUs + freezeShiftUs
                            // drop excess source frames so a 60 fps clip still encodes at the configured 30 fps cadence
                            val keep = info.size > 0 && pts >= seg.startUs && pts <= seg.endUs && (lastOutUs < 0 || outUs - lastOutUs >= 33_000)
                            decoder.releaseOutputBuffer(ox, keep)
                            if (keep) {
                                synchronized(frameLock) {
                                    val t0 = System.currentTimeMillis()
                                    while (!frameAvailable) { frameLock.wait(500); if (System.currentTimeMillis() - t0 > 2500) throw IllegalStateException("decoder frame timeout") }
                                    frameAvailable = false
                                }
                                if (outUs <= lastOutUs) outUs = lastOutUs + 1
                                st.updateTexImage()
                                st.getTransformMatrix(st16)
                                val msInto = (pts - seg.startUs) / speed / 1000.0
                                val dip = if (transition == "dipToBlack") Wave2c.dipFactor(msInto, segOutMs, tMs, first, last) else 1.0
                                val prevMix = if (transition == "crossfade") Wave2c.crossfadePrev(msInto, tMs, first) else 0.0
                                val tlUs = outUs - freezeShiftUs
                                drawFrame(st16, srcW, srcH, rotation, outUs, tlUs, dip.toFloat(), prevMix.toFloat())
                                EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, (outUs + introUs) * 1000)
                                EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                                lastOutUs = outUs
                                frames++
                                // freeze-frame moments: hold this decoded frame (clip audio paused, music keeps playing)
                                while (nextFreeze < freezeList.size && freezeList[nextFreeze].atMs * 1000.0 / speed <= baseUs) {
                                    val fz = freezeList[nextFreeze++]
                                    val holdFrames = (fz.durationMs * 30 / 1000).toInt()
                                    val startUs = lastOutUs
                                    for (k in 1..holdFrames) {
                                        if (cancelled()) throw Cancelled()
                                        val hUs = startUs + k * 1_000_000L / 30
                                        drawHeld(hUs, tlUs, dip.toFloat(), prevMix.toFloat(), fz.callout)
                                        EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, (hUs + introUs) * 1000)
                                        EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                                        lastOutUs = hUs; frames++
                                        drain(false)
                                    }
                                    freezeShiftUs += fz.durationMs * 1000
                                }
                                progress(vBase + (1 - vBase) * (outUs.toDouble() / totalOutUs).coerceIn(0.0, 0.97))
                            }
                            if (eos) decodeDone = true
                        }
                        drain(false)
                    }
                } finally {
                    runCatching { decoder.stop() }; decoder.release(); vEx.release()
                }
                offsetUs += ((seg.endUs - seg.startUs) / speed).roundToLong()
            }
            // v2.1.2: a trim outside the clip (e.g. stale trim from a deleted clip) decoded nothing: fail clearly instead of
            // hanging on an encoder that never started / saving an empty MP4
            if (frames == 0) throw IllegalStateException("No video frames in the selected range. Re-link the video or reset the trim, then export.")
            // v2.2.3: outro stinger frames after the last frame of the edit
            stingerGl?.let { g ->
                val n = g.frames(false)
                val startUs = lastOutUs + introUs + 1_000_000L / 30
                for (k in 0 until n) {
                    if (cancelled()) throw Cancelled()
                    g.draw(false, if (n > 1) k / (n - 1f) else 1f)
                    EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, (startUs + k * 1_000_000L / 30) * 1000)
                    EGL14.eglSwapBuffers(eglDisplay, eglSurface)
                    drain(false)
                }
            }
            encoder.signalEndOfInputStream()
            drain(true)
            tVideo = android.os.SystemClock.elapsedRealtime() - tVideo0
            if (audioJob != null) {
                val r = audioJob!!.get()
                if (r != null) { audioFormat = r.format; packets = r.packets; waveBars = r.bars }
                audioJob = null
            }
            if (waveJob != null) { waveBars = waveJob!!.get(); waveJob = null }
            tAudio = audioElapsedMs.get()
            tryStartMux()
            if (!muxStarted) throw IllegalStateException("The video encoder produced no output on this phone")
            val tMux0 = android.os.SystemClock.elapsedRealtime()
            // audio: passthrough remux or the mixed AAC packets
            val pe = passEx
            if (pe != null && muxAudio >= 0) {
                val seg = segments[0]
                pe.seekTo(seg.startUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                val buf = ByteBuffer.allocateDirect(1 shl 20)
                val ai = MediaCodec.BufferInfo()
                while (true) {
                    if (cancelled()) throw Cancelled()
                    val n = pe.readSampleData(buf, 0)
                    if (n < 0) break
                    val t = pe.sampleTime
                    if (t > seg.endUs) break
                    if (t >= seg.startUs) {
                        ai.set(0, n, t - seg.startUs + introUs, if (pe.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                        muxer.writeSampleData(muxAudio, buf, ai)
                    }
                    pe.advance()
                }
            } else if (muxAudio >= 0) {
                val ai = MediaCodec.BufferInfo()
                for (p in packets) {
                    val b = ByteBuffer.wrap(p.data)
                    ai.set(0, p.data.size, p.ptsUs + introUs, p.flags)
                    muxer.writeSampleData(muxAudio, b, ai)
                }
            }
            muxer.stop(); muxStarted = false  // v2.1.2: a failed stop() means a corrupt MP4: report it instead of saving it
            tMux = android.os.SystemClock.elapsedRealtime() - tMux0
            progress(1.0)
        } finally {
            runCatching { encoder.stop() }; encoder.release()
            runCatching { if (muxStarted) muxer.stop() }; muxer.release()
            passEx?.release()
            decSurface.release(); st.release(); glThread.quitSafely()
            post?.release()
            stingerGl?.release()
            overlayCache?.release()
            if (overlayCache == null && overlayTex != 0) runCatching { GLES20.glDeleteTextures(1, intArrayOf(overlayTex), 0) }
            overlayRaster?.close()
            layerRaster?.close()
            NativeGl.release()
            releaseEgl(); encSurface.release()
            audioPool.shutdownNow()
        }
        val totalMs = android.os.SystemClock.elapsedRealtime() - t0
        Log.i("ChameleonExport", "frames=" + frames + " out=" + w + "x" + h + " segments=" + segments.size + " speed=" + speed + " audio=" + (muxAudio >= 0) + " passthrough=" + pass +
            " setup_ms=" + tSetup + " audio_ms=" + tAudio + " video_ms=" + tVideo + " mux_ms=" + tMux + " total_ms=" + totalMs)
        return mapOf("frames" to frames, "width" to w, "height" to h, "audio" to (muxAudio >= 0), "durationMs" to ((totalOutUs + introUs + (stinger?.outroUs ?: 0L)) / 1000))
    }

    private fun setupEgl(surface: Surface) {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val ver = IntArray(2); EGL14.eglInitialize(eglDisplay, ver, 0, ver, 1)
        val attrs = intArrayOf(EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, 0x3142 /* EGL_RECORDABLE_ANDROID */, 1, EGL14.EGL_NONE)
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

    private fun link(vs: String, fs: String): Int = GlUtil.link(vs, fs)

    private fun newTex2d(): Int {
        val t = IntArray(1); GLES20.glGenTextures(1, t, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, t[0])
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        return t[0]
    }

    private fun upload(bmp: Bitmap): Int { val t = newTex2d(); GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0); return t }

    private fun setupGl() {
        val vs = "attribute vec2 aPos; attribute vec2 aUv; uniform mat4 uSt; varying vec2 vUv; void main(){ gl_Position = vec4(aPos,0.0,1.0); vUv = (uSt * vec4(aUv,0.0,1.0)).xy; }"
        program = link(vs, "#extension GL_OES_EGL_image_external : require\nprecision mediump float; varying vec2 vUv; uniform samplerExternalOES uTex; void main(){ gl_FragColor = texture2D(uTex, vUv); }")
        blurProgram = link("attribute vec2 aPos; attribute vec2 aUv; varying vec2 vRaw; void main(){ gl_Position = vec4(aPos,0.0,1.0); vRaw = aUv; }",
            "#extension GL_OES_EGL_image_external : require\nprecision mediump float; varying vec2 vRaw; uniform mat4 uSt; uniform vec2 uR; uniform samplerExternalOES uTex;" +
            "vec4 tap(vec2 o){ vec2 p = clamp(vRaw + o, 0.0, 1.0); return texture2D(uTex, (uSt * vec4(p,0.0,1.0)).xy); }" +
            "void main(){ vec4 c = tap(vec2(0.0)); for (int i = 0; i < 12; i++) { float a = float(i) * 0.5235988; vec2 d = vec2(cos(a), sin(a)); c += tap(d * uR * 0.5); c += tap(d * uR); } gl_FragColor = vec4(c.rgb / 25.0 * 0.65, 1.0); }")
        overlayProgram = link("attribute vec2 aPos; attribute vec2 aUv; varying vec2 vUv; void main(){ gl_Position = vec4(aPos,0.0,1.0); vUv = aUv; }",
            "precision mediump float; varying vec2 vUv; uniform sampler2D uTex; uniform float uAlpha; void main(){ gl_FragColor = texture2D(uTex, vUv) * uAlpha; }")
        val t = IntArray(1); GLES20.glGenTextures(1, t, 0); oesTex = t[0]
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTex)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        if (usePost) post = PostFx(w, h).also { it.setup() }
        val ls = layers
        if (animation != "none" && ls != null && ls.size == 3 && layerW > 0 && layerH > 0 && ls.all { File(it).exists() }) {
            for (i in 0 until 3) {
                val bytes = File(ls[i]).readBytes()
                val bmp = Bitmap.createBitmap(layerW, layerH, Bitmap.Config.ARGB_8888)
                bmp.copyPixelsFromBuffer(ByteBuffer.wrap(bytes, 0, min(bytes.size, layerW * layerH * 4)))
                layerTex[i] = upload(bmp); bmp.recycle()
            }
        } else if (overlayRaster == null && layerRaster != null && animation != "none") {
            val packed = layerRaster.renderLayers(fitW, fitH)
            if (packed != null && packed.size == 3) {
                for (i in 0 until 3) {
                    layerTex[i] = NativeGl.newTex()
                    NativeGl.uploadRgba(layerTex[i], packed[i], fitW, fitH, true)
                }
            }
        } else if (overlayRaster == null) {
            val png = overlayPng
            if (png != null && File(png).exists()) {
                val bmp = BitmapFactory.decodeFile(png, BitmapFactory.Options().apply { inPremultiplied = true })
                if (bmp != null) { overlayTex = upload(bmp); bmp.recycle() }
            }
        }
        for ((i, tl) in timedLayers.withIndex()) {
            val bmp = BitmapFactory.decodeFile(tl.path, BitmapFactory.Options().apply { inPremultiplied = true })
            if (bmp != null) { timedTex[i] = upload(bmp); bmp.recycle() }
        }
    }

    private fun fillFb(buf: FloatBuffer, vararg v: Float): FloatBuffer { buf.clear(); buf.put(v); buf.position(0); return buf }
    private fun fb(buf: FloatBuffer, vararg v: Float): FloatBuffer = fillFb(buf, *v)

    private var locReady = false
    private var vPos = 0; private var vUv = 0; private var vTex = 0; private var vSt = 0
    private var oPos = 0; private var oUv = 0; private var oTex = 0; private var oAlpha = 0
    private var bPos = 0; private var bUv = 0; private var bTex = 0; private var bSt = 0; private var bR = 0
    private fun cacheLocs() {
        if (locReady) return
        vPos = GLES20.glGetAttribLocation(program, "aPos"); vUv = GLES20.glGetAttribLocation(program, "aUv")
        vTex = GLES20.glGetUniformLocation(program, "uTex"); vSt = GLES20.glGetUniformLocation(program, "uSt")
        oPos = GLES20.glGetAttribLocation(overlayProgram, "aPos"); oUv = GLES20.glGetAttribLocation(overlayProgram, "aUv")
        oTex = GLES20.glGetUniformLocation(overlayProgram, "uTex"); oAlpha = GLES20.glGetUniformLocation(overlayProgram, "uAlpha")
        bPos = GLES20.glGetAttribLocation(blurProgram, "aPos"); bUv = GLES20.glGetAttribLocation(blurProgram, "aUv")
        bTex = GLES20.glGetUniformLocation(blurProgram, "uTex"); bSt = GLES20.glGetUniformLocation(blurProgram, "uSt")
        bR = GLES20.glGetUniformLocation(blurProgram, "uR")
        locReady = true
    }

    private fun drawQuad(prog: Int, pos: FloatBuffer, uv: FloatBuffer) {
        cacheLocs()
        val aPos = if (prog == program) vPos else if (prog == overlayProgram) oPos else bPos
        val aUv = if (prog == program) vUv else if (prog == overlayProgram) oUv else bUv
        GLES20.glEnableVertexAttribArray(aPos); GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 0, pos)
        GLES20.glEnableVertexAttribArray(aUv); GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 0, uv)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    private fun buf8(buf: FloatBuffer): FloatArray {
        val a = FloatArray(8); buf.position(0); buf.get(a); buf.position(0); return a
    }

    /** Full-frame premultiplied texture with [alpha], shifted down by [dy] (fraction of the frame height). */
    private fun drawLayer(tex: Int, alpha: Float, dy: Float = 0f) {
        if (tex == 0 || alpha <= 0f) return
        val o = dy * 2f
        val pos = fb(quadPos, cx(-1f), cy(-1f - o), cx(1f), cy(-1f - o), cx(-1f), cy(1f - o), cx(1f), cy(1f - o))
        val uv = fb(quadUv, 0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f)
        if (NativeGl.ready) { NativeGl.drawLayer(tex, alpha, buf8(pos), buf8(uv)); return }
        cacheLocs()
        GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glUseProgram(overlayProgram)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex)
        GLES20.glUniform1i(oTex, 0)
        GLES20.glUniform1f(oAlpha, alpha)
        drawQuad(overlayProgram, pos, uv)
    }

    private fun updateSubtitle(outUs: Long) {
        if (cues.isEmpty()) { subVisible = false; return }
        val ms = (outUs / 1000.0 * speed).toLong()
        var hit: Cue? = null
        for (c in cues) { if (c.startMs > ms) break; if (ms < c.endMs) hit = c }
        if (hit == null || hit.text.isBlank()) { subVisible = false; return }
        subVisible = true
        val words = if (wordHighlight == "off") emptyList() else Wave2Graphics.wordsOf(hit)
        val active = if (words.isEmpty()) -1 else Wave2Graphics.activeWord(words, ms)
        if (hit == subCue && active == subWord && subTex != 0) return
        subCue = hit
        subWord = active
        val bmp = if (words.isEmpty()) renderSubtitle(hit.text, w, h, subStyle, subSize, subY)
            else Wave2Graphics.renderSubtitle(hit.text, words, active, wordHighlight, highlightColor, w, h, subStyle, subSize, subY)
        if (subTex == 0) {
            subTex = newTex2d()
            GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
        } else {
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, subTex)
            val band = (h * 0.22 * subSize).toInt().coerceAtLeast(24)
            val top = ((h - band) * subY).toInt().coerceIn(0, (h - band).coerceAtLeast(0))
            val slice = Bitmap.createBitmap(bmp, 0, top, w, band.coerceAtMost(h - top))
            GLUtils.texSubImage2D(GLES20.GL_TEXTURE_2D, 0, 0, top, slice)
            slice.recycle()
        }
        bmp.recycle()
    }

    /** v2.2.1: output quad corner (0 BL, 1 BR, 2 TL, 3 TR, y up) -> corner of the metadata-rotated clip after undoing the user's mirror + clockwise rotation. */
    private fun userCorner(i: Int): Int = bgCorner(i, bgRotation, bgFlipH, bgFlipV)

    /** One output frame: clip (+ blur fill) -> optional PostFx pass (privacy, transitions, grade) -> overlays. [tlUs] excludes freezes. */
    private fun drawFrame(st: FloatArray, srcW: Int, srcH: Int, rotation: Int, outUs: Long, tlUs: Long = outUs, dip: Float = 1f, prevMix: Float = 0f) {
        val p = post
        if (p != null) p.bindTarget()
        GLES20.glViewport(0, 0, w, h)
        GLES20.glClearColor(0f, 0f, 0f, 1f); GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        val rotated = rotation == 90 || rotation == 270
        val baseW = (if (rotated) srcH else srcW).toFloat(); val baseH = (if (rotated) srcW else srcH).toFloat()
        val userSwap = bgRotation == 90 || bgRotation == 270
        val dispW = if (userSwap) baseH else baseW; val dispH = if (userSwap) baseW else baseH
        val s = if (fitCover) max(fitW / dispW, fitH / dispH) else min(fitW / dispW, fitH / dispH)
        val dw = dispW * s; val dh = dispH * s
        val ox = (fitW - dw) * (if (fitCover) focusX else 0.5f); val oy = (fitH - dh) * (if (fitCover) focusY else 0.5f)
        val l = cx(ox / fitW * 2 - 1); val r = cx((ox + dw) / fitW * 2 - 1)
        val t = cy(1 - oy / fitH * 2); val b = cy(1 - (oy + dh) / fitH * 2)
        val pos = fb(videoPos, l, b, r, b, l, t, r, t)
        val corners = arrayOf(floatArrayOf(0f, 0f), floatArrayOf(1f, 0f), floatArrayOf(0f, 1f), floatArrayOf(1f, 1f))
        val order = when (rotation) { 90 -> intArrayOf(1, 3, 0, 2); 180 -> intArrayOf(3, 2, 1, 0); 270 -> intArrayOf(2, 0, 3, 1); else -> intArrayOf(0, 1, 2, 3) }
        val uv = fb(videoUv, *IntArray(4) { userCorner(it) }.map { order[it] }.flatMap { corners[it].toList() }.toFloatArray())
        cacheLocs()
        if (!fitCover && blurBg) {
            val cs = max(fitW / dispW, fitH / dispH); val cw = dispW * cs; val ch = dispH * cs
            val cl = cx((fitW - cw) / 2 / fitW * 2 - 1); val cr = cx(((fitW - cw) / 2 + cw) / fitW * 2 - 1)
            val ct = cy(1 - (fitH - ch) / 2 / fitH * 2); val cb = cy(1 - ((fitH - ch) / 2 + ch) / fitH * 2)
            val rad = (0.015f + 0.06f * blurRadius.toFloat().coerceIn(0f, 1f)) * min(w, h) / cs
            val bpos = fb(quadPos, cl, cb, cr, cb, cl, ct, cr, ct)
            if (NativeGl.ready) NativeGl.drawBlur(oesTex, st, buf8(bpos), buf8(uv), rad / srcW, rad / srcH)
            else {
                GLES20.glUseProgram(blurProgram)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTex)
                GLES20.glUniform1i(bTex, 0)
                GLES20.glUniformMatrix4fv(bSt, 1, false, st, 0)
                GLES20.glUniform2f(bR, rad / srcW, rad / srcH)
                drawQuad(blurProgram, bpos, uv)
            }
        }
        if (NativeGl.ready) NativeGl.drawOes(oesTex, st, buf8(pos), buf8(uv), false)
        else {
            GLES20.glUseProgram(program)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTex)
            GLES20.glUniform1i(vTex, 0)
            GLES20.glUniformMatrix4fv(vSt, 1, false, st, 0)
            GLES20.glDisable(GLES20.GL_BLEND)
            drawQuad(program, pos, uv)
        }
        if (p != null) { p.unbind(); p.compose(grade, PrivacyBoxParam.active(boxes, tlMs(tlUs)), dip, prevMix, false) }
        drawWaveform(outUs)
        drawOverlays(outUs, tlUs)
    }

    /** A held freeze frame: re-composes the last decoded frame from the PostFx buffer, overlays frozen at [tlUs], plus the callout. */
    private fun drawHeld(outUs: Long, tlUs: Long, dip: Float, prevMix: Float, callout: String) {
        val p = post ?: return
        GLES20.glViewport(0, 0, w, h)
        p.compose(grade, PrivacyBoxParam.active(boxes, tlMs(tlUs)), dip, prevMix, false)
        drawWaveform(outUs)
        drawOverlays(outUs, tlUs)
        if (callout.isNotBlank()) {
            if (calloutTex == 0 || callout != calloutText) {
                val bmp = Wave2c.renderCallout(callout, w, h)
                if (calloutTex == 0) calloutTex = newTex2d() else GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, calloutTex)
                GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0); bmp.recycle(); calloutText = callout
            }
            drawLayer(calloutTex, 1f)
        }
    }

    private fun refreshMotionOverlay(tlUs: Long) {
        val cache = overlayCache ?: return
        overlayTex = cache.sync(fitW, fitH, tlMs(tlUs))
    }

    private fun drawOverlays(outUs: Long, tlUs: Long) {
        refreshMotionOverlay(tlUs)
        if (overlayRaster == null && layerTex[1] != 0) {
            val (alpha, dy) = cardAnim(animation, tlUs / 1_000_000.0)
            drawLayer(layerTex[0], 1f)
            drawLayer(layerTex[1], alpha.toFloat(), dy.toFloat())
            drawLayer(layerTex[2], 1f)
        } else {
            val (alpha, dy) = cardAnim(animation, tlUs / 1_000_000.0)
            drawLayer(overlayTex, alpha.toFloat(), dy.toFloat())
        }
        if (timedLayers.isNotEmpty()) { val ms = tlMs(tlUs); for ((i, tl) in timedLayers.withIndex()) if (tl.activeAt(ms) && timedTex[i] != 0) drawLayer(timedTex[i], 1f) }
        updateSubtitle(tlUs)
        if (subVisible) drawLayer(subTex, 1f)
        drawLowerThirds(tlUs)
        drawTicker(outUs)
    }

    /** Animated soundwave bars (above the clip, beneath the caption card), bars of the mixed audio at this output frame. */
    private fun drawWaveform(outUs: Long) {
        val wp = waveform ?: return
        val sh = WaveformGraphics.stripH(wp, h)
        val frame = (outUs * AudioDsp.WAVE_FPS / 1_000_000).toInt()
        if (frame != waveFrame || waveTex == 0) {
            if (waveTex == 0) waveTex = NativeGl.newTex()
            val uploaded = NativeGl.uploadWaveform(waveTex, waveBars, AudioDsp.BARS, frame, w, sh, wp.style, wp.color, waveFrame < 0)
            if (!uploaded) {
                val bmp = WaveformGraphics.render(wp, waveBars, AudioDsp.BARS, frame, w, sh, waveBmp)
                waveBmp = bmp
                if (waveTex == 0) waveTex = newTex2d() else GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, waveTex)
                GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
            }
            waveFrame = frame
        }
        val top = 1f - WaveformGraphics.stripTop(wp, h) * 2f / h; val bot = top - sh * 2f / h
        if (NativeGl.ready) { NativeGl.drawWaveform(waveTex, bot, top); return }
        cacheLocs()
        GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glUseProgram(overlayProgram)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, waveTex)
        GLES20.glUniform1i(oTex, 0)
        GLES20.glUniform1f(oAlpha, 1f)
        drawQuad(overlayProgram, fb(quadPos, -1f, bot, 1f, bot, -1f, top, 1f, top), fb(quadUv, 0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
    }

    private val tickerLoop: Double by lazy { ticker?.let { Wave2Graphics.loopPx(it, w, h) } ?: 0.0 }

    private var tickH = 0
    private var tickLoopPx = 0.0
    private var tickLoopW = 0
    private var tickLabelTex = 0
    private var tickLabelW = 0
    private val tickUv = FloatArray(2)

    /** Ticker text is rasterized once at the full loop width; the label badge stays pinned on the left. */
    private fun drawTicker(outUs: Long) {
        val t = ticker ?: return
        if (tickTex == 0) {
            val loopOut = DoubleArray(1)
            val widthOut = IntArray(1)
            val barH = max(8, (h * Wave2Graphics.TICKER_H).toInt())
            val rgba = NativeGl.rasterTickerLoop(t.text, barH, t.bgColor, t.textColor, loopOut, widthOut)
            if (rgba != null && widthOut[0] > 1) {
                tickTex = NativeGl.newTex()
                NativeGl.uploadRgba(tickTex, rgba, widthOut[0], barH, true)
                tickH = barH
                tickLoopW = widthOut[0]
                tickLoopPx = if (loopOut[0] > 1) loopOut[0] else tickLoopW.toDouble()
            } else {
                val bmp = Wave2Graphics.renderTicker(t, w, h, 0.0, tickBmp)
                tickBmp = bmp
                tickTex = upload(bmp)
                tickH = bmp.height
                tickLoopW = bmp.width
                tickLoopPx = tickerLoop
            }
            if (t.label.isNotBlank() && tickLabelTex == 0) {
                val labW = IntArray(1)
                val badge = NativeGl.rasterTickerLabel(t.label, tickH, t.bgColor, t.textColor, labW)
                if (badge != null && labW[0] > 0) {
                    tickLabelTex = NativeGl.newTex()
                    NativeGl.uploadRgba(tickLabelTex, badge, labW[0], tickH, true)
                    tickLabelW = labW[0]
                }
            }
        }
        val loop = if (tickLoopPx > 1) tickLoopPx else tickerLoop
        val off = Wave2Graphics.tickerOffset(outUs / 1e6, Wave2Graphics.tickerSpeedPx(t.speed, w), loop)
        NativeGl.tickerUv(off, loop, w, tickUv)
        val top = -1f + tickH * 2f / h
        if (NativeGl.ready) NativeGl.drawTicker(tickTex, tickUv[0], tickUv[1], top)
        else {
            cacheLocs()
            GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            GLES20.glUseProgram(overlayProgram)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tickTex)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_REPEAT)
            GLES20.glUniform1i(oTex, 0)
            GLES20.glUniform1f(oAlpha, 1f)
            drawQuad(overlayProgram, fb(quadPos, -1f, -1f, 1f, -1f, -1f, top, 1f, top), fb(quadUv, tickUv[0], 1f, tickUv[1], 1f, tickUv[0], 0f, tickUv[1], 0f))
        }
        if (tickLabelTex != 0 && tickLabelW > 0) {
            val right = -1f + tickLabelW * 2f / w
            val pos = floatArrayOf(-1f, -1f, right, -1f, -1f, top, right, top)
            val uv = floatArrayOf(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f)
            if (NativeGl.ready) NativeGl.drawLayer(tickLabelTex, 1f, pos, uv)
            else {
                cacheLocs()
                GLES20.glEnable(GLES20.GL_BLEND); GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
                GLES20.glUseProgram(overlayProgram)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0); GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tickLabelTex)
                GLES20.glUniform1i(oTex, 0)
                GLES20.glUniform1f(oAlpha, 1f)
                drawQuad(overlayProgram, fb(quadPos, *pos), fb(quadUv, *uv))
            }
        }
    }

    private fun drawLowerThirds(outUs: Long) {
        if (lowerThirds.isEmpty()) return
        val ms = (outUs / 1000.0 * speed).toLong()
        val vis = lowerThirds.mapNotNull { lt -> Wave2Graphics.lowerThirdProgress(lt, ms).takeIf { it > 0.0 }?.let { lt to it } }
        if (vis.isEmpty()) return
        val key = vis.joinToString("|") { it.first.hashCode().toString() + ":" + (it.second * 100).toInt() }
        if (key != ltKey || ltTex == 0) {
            ltKey = key
            val shift = if (ticker != null) (h * Wave2Graphics.TICKER_H).toFloat() else 0f
            val bmp = Wave2Graphics.renderLowerThirds(vis, w, h, shift)
            if (ltTex == 0) ltTex = newTex2d() else GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ltTex)
            GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bmp, 0)
            bmp.recycle()
        }
        drawLayer(ltTex, 1f)
    }

    companion object {
        const val ANIM_SECONDS = 0.65
        const val SLIDE_FRACTION = 0.06

        fun configureFast(codec: MediaCodec, format: MediaFormat, surface: Surface?, flags: Int) {
            if (android.os.Build.VERSION.SDK_INT >= 23) {
                try {
                    format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                    format.setInteger(MediaFormat.KEY_OPERATING_RATE, 240)
                    codec.configure(format, surface, null, flags)
                    return
                } catch (_: Exception) {
                    format.setInteger(MediaFormat.KEY_OPERATING_RATE, 120)
                    try {
                        codec.configure(format, surface, null, flags)
                        return
                    } catch (_: Exception) {
                        // Device rejected realtime keys: configure with the original format values.
                    }
                }
            }
            codec.configure(format, surface, null, flags)
        }

        /** (alpha, downward offset fraction) of the caption card; mirrors cardAnimAt in phase3.dart. */
        fun cardAnim(kind: String, seconds: Double): Pair<Double, Double> {
            if (kind != "fadeIn" && kind != "slideUp") return 1.0 to 0.0
            val x = (seconds / ANIM_SECONDS).coerceIn(0.0, 1.0)
            val p = 1 - (1 - x).pow(3)
            return p to (if (kind == "slideUp") (1 - p) * SLIDE_FRACTION else 0.0)
        }

        /** Broadcast subtitle: StaticLayout centered, boxed dark pill or outlined white text; top = (h - block) * y. */
        fun renderSubtitle(text: String, w: Int, h: Int, style: String, size: Double, y: Double): Bitmap {
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val c = Canvas(bmp)
            val fs = (w * 0.045 * size).toFloat()
            val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = fs; color = Color.WHITE; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD) }
            val maxW = (w * 0.84).toInt()
            @Suppress("DEPRECATION")
            val layout = StaticLayout(text, paint, maxW, Layout.Alignment.ALIGN_CENTER, 1.08f, 0f, false)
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
            if (style != "boxed") {
                val stroke = TextPaint(paint).apply { this.style = Paint.Style.STROKE; strokeWidth = fs * 0.14f; color = Color.argb(230, 0, 0, 0); strokeJoin = Paint.Join.ROUND }
                @Suppress("DEPRECATION")
                StaticLayout(text, stroke, maxW, Layout.Alignment.ALIGN_CENTER, 1.08f, 0f, false).draw(c)
            }
            layout.draw(c)
            c.restore()
            return bmp
        }
    }
}

/** Voiceover track: WAV recorded in output time, starting at [startOutUs] of the exported video. */
data class VoiceoverParams(val path: String, val startOutUs: Long, val durationUs: Long, val volume: Double, val originalVolume: Double, val inUs: Long = 0, val outUs: Long = 0) {
    val playUs: Long get() = if (outUs > inUs) outUs - inUs else durationUs
}

/**
 * PCM mixer (Wave 2 Phase D): two passes at 44.1 kHz stereo.
 * Pass 1 builds the speech bus: each segment's clip audio stretched by the C++ WSOLA engine (pitch preserved), clip
 * gain (x originalVolume while the voiceover plays), plus the voiceover; with cleanup on it goes through the 80 Hz
 * high-pass + adaptive denoiser and the K-weighted loudness meter. The bus is spooled to a temp file.
 * Pass 2 normalizes the speech to -16 LUFS (soft-knee limiter at -1 dBFS), ducks the looping music under speech
 * (40 ms attack / 250 ms release), applies fades + the soft limiter, encodes AAC-LC and records the per-frame
 * waveform bars of the final mix. Every segment contributes exactly its video duration so picture and sound stay in sync.
 */
class AudioMixer(
    private val segments: List<Segment>,
    private val speed: Double,
    private val clipVolume: Double,
    private val fadeIn: Double,
    private val fadeOut: Double,
    private val bgPath: String?,
    private val bgVolume: Double,
    private val cancelled: () -> Boolean,
    /** Freeze points (output µs of the un-frozen edit, hold µs): the clip pauses (silence) while the music continues. */
    private val freezes: List<Pair<Long, Long>> = emptyList(),
    private val voiceover: VoiceoverParams? = null,
    private val voiceovers: List<VoiceoverParams> = emptyList(),
    private val autoDuck: Boolean = false,
    private val duckDb: Double = -12.0,
    private val cleanup: Boolean = false,
    private val waveform: Boolean = false,
    /** v2.2.2 Extract audio: write the final mix as 16-bit PCM WAV here instead of encoding AAC. */
    private val wavPath: String? = null,
    private val progress: (Double) -> Unit,
) {
    class Packet(val data: ByteArray, val ptsUs: Long, val flags: Int)
    class Result(val format: MediaFormat, val packets: List<Packet>, val bars: FloatArray?)

    fun run(): Result? {
        val clipFrames = segments.sumOf { ((it.endUs - it.startUs) / speed / 1e6 * RATE).roundToLong() }
        if (clipFrames <= 0) return null
        val freezePts = freezes.filter { it.first * RATE / 1_000_000 < clipFrames }.sortedBy { it.first }
            .map { (it.first * RATE / 1_000_000) to (it.second * RATE / 1_000_000) }
        val totalFrames = clipFrames + freezePts.sumOf { it.second }
        val chunk = 1024
        val spool = File.createTempFile("cc_speech", ".f32")
        val clipBuf = FloatArray(chunk * 2)
        val voBuf = FloatArray(chunk * 2)
        val speech = FloatArray(chunk * 2)
        val bytes = ByteBuffer.allocate(chunk * 8).order(ByteOrder.nativeOrder())
        val voList = (if (voiceovers.isNotEmpty()) voiceovers else listOfNotNull(voiceover)).filter { v -> MediaSources.present(v.path)?.let { File(it).isFile && File(it).length() > 0 } == true }
        val vo = voList.firstOrNull()
        var lufs = -100.0
        // ---------------- pass 1: speech bus
        try {
            val cleaner = if (cleanup) AudioDsp.cleanerCreate(2, RATE) else 0L
            val meter = if (cleanup) AudioDsp.loudnessCreate(2, RATE) else 0L
            data class VoPlay(val p: VoiceoverParams, val src: PcmSource, val start: Long, val end: Long)
            val plays = voList.mapNotNull { p ->
                runCatching {
                    val src = PcmSource.open(p.path, p.inUs, if (p.outUs > p.inUs) p.outUs else Long.MAX_VALUE, 1.0, false, "voiceover")
                    val start = p.startOutUs * RATE / 1_000_000
                    VoPlay(p, src, start, start + max(1L, p.playUs * RATE / 1_000_000))
                }.onFailure { e -> Log.w("ChameleonExport", "voiceover unreadable, skipped", e) }.getOrNull()
            }
            val voSrc = plays.firstOrNull()?.src
            val ch = java.io.FileOutputStream(spool).channel
            var written = 0L
            var clipWritten = 0L
            var nextFreeze = 0
            var segGain = 1.0
            fun emit(n: Int, clipLive: Boolean) {
                for (i in 0 until n * 2) voBuf[i] = 0f
                val tmp = FloatArray(n * 2)
                var anyVo = false
                var origGain = 1.0
                for (play in plays) {
                    if (written + n <= play.start || written >= play.end) continue
                    anyVo = true
                    origGain = play.p.originalVolume
                    for (i in tmp.indices) tmp[i] = 0f
                    val skip = max(0L, play.start - written).toInt()
                    val room = min(n - skip, max(0L, play.end - max(written, play.start)).toInt())
                    val got = if (room > 0) play.src.read(tmp, room) else 0
                    if (skip > 0) { System.arraycopy(tmp, 0, tmp, skip * 2, got * 2); for (i in 0 until skip * 2) tmp[i] = 0f }
                    for (i in (skip + got) * 2 until n * 2) tmp[i] = 0f
                    val vg = play.p.volume.toFloat()
                    for (i in 0 until n * 2) voBuf[i] += tmp[i] * vg
                }
                val clipGain = (clipVolume * segGain * (if (anyVo) origGain else 1.0)).toFloat()
                AudioDsp.nativeMixStereoF32(if (clipLive) clipBuf else null, voBuf, null, speech, n, clipGain, 1f, 0f)
                if (cleaner != 0L) { AudioDsp.cleanerProcess(cleaner, speech, 2, n); AudioDsp.loudnessAdd(meter, speech, 2, n) }
                bytes.clear(); bytes.asFloatBuffer().put(speech, 0, n * 2); bytes.limit(n * 8); bytes.position(0)
                while (bytes.hasRemaining()) ch.write(bytes)
                written += n
                progress((written.toDouble() / totalFrames).coerceIn(0.0, 1.0) * 0.5)
            }
            fun freezeHolds() {
                while (nextFreeze < freezePts.size && freezePts[nextFreeze].first <= clipWritten) {
                    var left = freezePts[nextFreeze++].second
                    while (left > 0) { if (cancelled()) throw VideoExporter.Cancelled(); val n = min(chunk.toLong(), left).toInt(); emit(n, false); left -= n }
                }
            }
            try {
                for (seg in segments) {
                    val segFrames = ((seg.endUs - seg.startUs) / speed / 1e6 * RATE).roundToLong()
                    // clips without a decodable audio track (or muted, e.g. a photo Reel) contribute silence
                    segGain = seg.volume.coerceIn(0.0, 2.0)
                    val src = if (clipVolume <= 0.0 || segGain <= 0.0) null else runCatching { StretchedPcm(PcmSource.open(seg.path, seg.startUs, seg.endUs, 1.0, false, "clip audio"), speed) }
                        .onFailure { e -> Log.i("ChameleonExport", "no clip audio for " + File(seg.path).name + ": " + e.message) }.getOrNull()
                    var done = 0L
                    try {
                        while (done < segFrames) {
                            if (cancelled()) throw VideoExporter.Cancelled()
                            freezeHolds()
                            var n = min(chunk.toLong(), segFrames - done).toInt()
                            if (nextFreeze < freezePts.size) n = min(n.toLong(), max(1L, freezePts[nextFreeze].first - clipWritten)).toInt()
                            val got = src?.read(clipBuf, n) ?: 0
                            for (i in got * 2 until n * 2) clipBuf[i] = 0f
                            emit(n, true)
                            done += n; clipWritten += n
                        }
                    } finally { src?.release() }
                }
                freezeHolds()
                if (meter != 0L) lufs = AudioDsp.loudnessLufs(meter)
            } finally {
                ch.close(); plays.forEach { runCatching { it.src.release() } }; if (plays.isEmpty()) voSrc?.release()
                if (cleaner != 0L) AudioDsp.free(cleaner)
                if (meter != 0L) AudioDsp.free(meter)
            }
            // ---------------- pass 2: normalize, duck, music, fades, AAC
            return encode(spool, totalFrames, lufs)
        } finally { spool.delete() }
    }

    private fun encode(spool: File, totalFrames: Long, lufs: Double): Result? {
        val fmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, RATE, 2).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 160_000)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
        }
        val encOrNull = if (wavPath == null) MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC).also { it.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE); it.start() } else null
        val wav = wavPath?.let { java.io.RandomAccessFile(it, "rw").apply { setLength(0); write(ByteArray(44)) } }
        val packets = ArrayList<Packet>()
        var outFormat: MediaFormat? = null
        val info = MediaCodec.BufferInfo()
        val bgP = MediaSources.present(bgPath)
        val bg = if (bgP != null && File(bgP).isFile && bgVolume > 0) runCatching { PcmSource.open(bgP, 0, Long.MAX_VALUE, 1.0, true, "background music") }
            .onFailure { e -> Log.w("ChameleonExport", "music unreadable, skipped", e) }.getOrNull() else null
        val totalSec = totalFrames.toDouble() / RATE
        val chunk = 1024
        val speech = FloatArray(chunk * 2)
        val bgBuf = FloatArray(chunk * 2)
        val gains = FloatArray(chunk)
        val pcm = ByteArray(chunk * 4)
        val bytes = ByteBuffer.allocate(chunk * 8).order(ByteOrder.nativeOrder())
        val norm = if (cleanup) AudioDsp.normalizeGain(lufs, AudioDsp.TARGET_LUFS).toFloat() else 1f
        val limiter = if (cleanup) AudioDsp.limiterCreate(2, RATE, AudioDsp.CEILING_DB) else 0L
        val ducker = if (autoDuck && bg != null) AudioDsp.duckerCreate(RATE, duckDb) else 0L
        val wave = if (waveform) AudioDsp.waveformCreate(RATE, AudioDsp.BARS) else 0L
        val win = if (wave != 0L) AudioDsp.waveformWindow(wave) else 0
        val ring = FloatArray(max(1, win)); var ringPos = 0
        val ordered = FloatArray(max(1, win)); val barTmp = FloatArray(AudioDsp.BARS)
        val frameCount = (totalFrames * AudioDsp.WAVE_FPS / RATE + 1).toInt()
        val bars = if (wave != 0L) FloatArray(frameCount * AudioDsp.BARS) else null
        var nextBarFrame = 0
        var written = 0L

        fun drain(eos: Boolean) {
            val enc = encOrNull ?: return
            var idle = 0  // v2.1.2: bounded EOS wait
            while (true) {
                val ix = enc.dequeueOutputBuffer(info, if (eos) 10_000 else 0)
                if (ix == MediaCodec.INFO_TRY_AGAIN_LATER) { if (eos && ++idle < 500) continue else return }
                if (ix == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) { outFormat = enc.outputFormat; continue }
                if (ix < 0) continue
                val ob = enc.getOutputBuffer(ix)!!
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 && info.size > 0) {
                    val d = ByteArray(info.size); ob.position(info.offset); ob.get(d, 0, info.size)
                    packets.add(Packet(d, info.presentationTimeUs, info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM.inv()))
                }
                enc.releaseOutputBuffer(ix, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            }
        }
        fun feed(data: ByteArray, len: Int, ptsUs: Long, eos: Boolean) {
            if (wav != null) { if (len > 0) wav.write(data, 0, len); return }
            val enc = encOrNull!!
            var off = 0
            while (off < len || (eos && off == len)) {
                val ix = enc.dequeueInputBuffer(10_000)
                if (ix < 0) { drain(false); continue }
                val ib = enc.getInputBuffer(ix)!!
                ib.clear()
                val n = min(ib.remaining(), len - off)
                ib.put(data, off, n)
                val last = eos && off + n >= len
                enc.queueInputBuffer(ix, 0, n, ptsUs + (off / 4) * 1_000_000L / RATE, if (last) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                off += n
                if (last) break
                drain(false)
            }
        }
        val ch = java.io.FileInputStream(spool).channel
        try {
            while (written < totalFrames) {
                if (cancelled()) throw VideoExporter.Cancelled()
                val n = min(chunk.toLong(), totalFrames - written).toInt()
                bytes.clear(); bytes.limit(n * 8)
                while (bytes.hasRemaining()) { if (ch.read(bytes) < 0) break }
                val have = bytes.position() / 8
                bytes.flip(); bytes.asFloatBuffer().get(speech, 0, have * 2)
                for (i in have * 2 until n * 2) speech[i] = 0f
                if (norm != 1f) for (i in 0 until n * 2) speech[i] *= norm
                if (limiter != 0L) AudioDsp.limiterProcess(limiter, speech, 2, n)
                if (ducker != 0L) AudioDsp.duckerProcess(ducker, speech, 2, n, gains) else java.util.Arrays.fill(gains, 0, n, 1f)
                val bgot = bg?.read(bgBuf, n) ?: 0
                for (i in bgot * 2 until n * 2) bgBuf[i] = 0f
                for (f in 0 until n) {
                    val duck = gains[f] * bgVolume.toFloat()
                    speech[f * 2] += bgBuf[f * 2] * duck
                    speech[f * 2 + 1] += bgBuf[f * 2 + 1] * duck
                }
                val mixedShorts = ShortArray(n * 2)
                AudioDsp.nativeProcessAudioBlock(speech, mixedShorts, n, 2, 1f, written.toDouble() / RATE, totalSec, fadeIn, fadeOut)
                for (f in 0 until n) {
                    val sl = mixedShorts[f * 2].toInt(); val sr = mixedShorts[f * 2 + 1].toInt()
                    pcm[f * 4] = (sl and 0xff).toByte(); pcm[f * 4 + 1] = (sl shr 8 and 0xff).toByte()
                    pcm[f * 4 + 2] = (sr and 0xff).toByte(); pcm[f * 4 + 3] = (sr shr 8 and 0xff).toByte()
                    if (bars != null) {
                        ring[ringPos] = ((sl + sr) / 2f) / 32767f; ringPos = (ringPos + 1) % ring.size
                        val pos = written + f
                        if (nextBarFrame < frameCount && pos >= nextBarFrame.toLong() * RATE / AudioDsp.WAVE_FPS) {
                            for (k in ring.indices) ordered[k] = ring[(ringPos + k) % ring.size]
                            AudioDsp.waveformFrame(wave, ordered, ordered.size, barTmp)
                            System.arraycopy(barTmp, 0, bars, nextBarFrame * AudioDsp.BARS, AudioDsp.BARS)
                            nextBarFrame++
                        }
                    }
                }
                feed(pcm, n * 4, written * 1_000_000L / RATE, false)
                written += n
                progress(0.5 + (written.toDouble() / totalFrames).coerceIn(0.0, 1.0) * 0.5)
            }
            feed(pcm, 0, written * 1_000_000L / RATE, true)
            drain(true)
        } finally {
            ch.close()
            encOrNull?.let { e -> runCatching { e.stop() }; e.release() }; bg?.release()
            if (wav != null) {
                val dataLen = (wav.length() - 44).coerceAtLeast(0)
                val hdr = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
                hdr.put("RIFF".toByteArray()); hdr.putInt((36 + dataLen).toInt()); hdr.put("WAVE".toByteArray())
                hdr.put("fmt ".toByteArray()); hdr.putInt(16); hdr.putShort(1); hdr.putShort(2); hdr.putInt(RATE); hdr.putInt(RATE * 4); hdr.putShort(4); hdr.putShort(16)
                hdr.put("data".toByteArray()); hdr.putInt(dataLen.toInt())
                wav.seek(0); wav.write(hdr.array()); wav.close()
            }
            if (limiter != 0L) AudioDsp.free(limiter)
            if (ducker != 0L) AudioDsp.free(ducker)
            if (wave != 0L) AudioDsp.free(wave)
        }
        if (wav != null) return Result(MediaFormat.createAudioFormat("audio/raw", RATE, 2), emptyList(), bars)
        val of = outFormat ?: return null
        return Result(of, packets, bars)
    }

    companion object {
        const val RATE = 44100
        fun fadeGain(t: Double, total: Double, fadeIn: Double, fadeOut: Double): Double {
            var g = 1.0
            if (fadeIn > 0 && t < fadeIn) g = min(g, (t / fadeIn).coerceIn(0.0, 1.0))
            if (fadeOut > 0 && t > total - fadeOut) g = min(g, ((total - t) / fadeOut).coerceIn(0.0, 1.0))
            return g
        }
        /** Linear to 0.8, then a tanh knee that never exceeds 1.0 (mirrors softLimit in phase3.dart). */
        fun softLimit(x: Double): Double {
            val a = abs(x)
            if (a <= 0.8) return x
            val e = exp(2 * (a - 0.8) / 0.2)
            val y = 0.8 + 0.2 * (e - 1) / (e + 1)
            return if (x < 0) -y else y
        }
    }
}

/** Decodes [startUs, endUs] of a file's first audio track to 44.1 kHz stereo floats, played at [speed] (optionally looping). */
class PcmStream(path: String, private val startUs: Long, private val endUs: Long, private val speed: Double, private val loop: Boolean, label: String = "audio") : PcmSource {
    private val ex = MediaSources.openExtractor(path, label)
    private val dec: MediaCodec
    private var srcRate = 44100
    private var srcCh = 2
    private var pcmFloat = false
    private var inDone = false
    private var outDone = false
    // decoded source frames (stereo float) not yet consumed by the resampler
    private var buf = ShortArray(1 shl 16)
    private var bufFrames = 0
    private var resampler = 0L
    private val info = MediaCodec.BufferInfo()
    private val nativeOut = FloatArray(4096 * 2)
    private val pushChunk = ShortArray(4096 * 2)

    init {
        val t = (0 until ex.trackCount).firstOrNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
            ?: run { ex.release(); throw IllegalStateException("no audio") }
        try {
            ex.selectTrack(t)
            val f = ex.getTrackFormat(t)
            srcRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE); srcCh = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            dec = MediaCodec.createDecoderByType(f.getString(MediaFormat.KEY_MIME)!!)
            try { dec.configure(f, null, null, 0); dec.start() } catch (e: Exception) { dec.release(); throw e }
            resampler = AudioDsp.resampleCreate(srcRate, 2, AudioMixer.RATE, 2, speed)
        } catch (e: Exception) { ex.release(); throw e }
        if (startUs > 0) ex.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
    }

    private fun push(l: Short, r: Short) {
        if ((bufFrames + 1) * 2 > buf.size) buf = buf.copyOf(buf.size * 2)
        buf[bufFrames * 2] = l; buf[bufFrames * 2 + 1] = r; bufFrames++
    }

    private fun flushPush() {
        if (bufFrames <= 0 || resampler == 0L) return
        var off = 0
        while (off < bufFrames) {
            val n = min(4096, bufFrames - off)
            System.arraycopy(buf, off * 2, pushChunk, 0, n * 2)
            AudioDsp.resamplePushI16(resampler, pushChunk, n, 2)
            off += n
        }
        bufFrames = 0
    }

    private fun pump(): Boolean {
        if (outDone) return false
        if (!inDone) {
            val ix = dec.dequeueInputBuffer(5_000)
            if (ix >= 0) {
                val ib = dec.getInputBuffer(ix)!!
                val n = ex.readSampleData(ib, 0)
                if (n < 0 || ex.sampleTime > endUs) {
                    if (loop && n < 0) { ex.seekTo(0, MediaExtractor.SEEK_TO_PREVIOUS_SYNC); dec.queueInputBuffer(ix, 0, 0, 0, 0) }
                    else { dec.queueInputBuffer(ix, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM); inDone = true }
                } else { dec.queueInputBuffer(ix, 0, n, ex.sampleTime, 0); ex.advance() }
            }
        }
        val ox = dec.dequeueOutputBuffer(info, 5_000)
        if (ox == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
            val f = dec.outputFormat
            srcRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE); srcCh = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            // v2.1.2: Codec2 decoders on Android 12+ may output float PCM; reading it as 16-bit gave loud noise
            pcmFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) && f.getInteger(MediaFormat.KEY_PCM_ENCODING) == android.media.AudioFormat.ENCODING_PCM_FLOAT
            if (resampler != 0L) AudioDsp.resampleFree(resampler)
            resampler = AudioDsp.resampleCreate(srcRate, 2, AudioMixer.RATE, 2, speed)
        } else if (ox >= 0) {
            if (info.size > 0) {
                val ob = dec.getOutputBuffer(ox)!!.order(ByteOrder.LITTLE_ENDIAN)
                ob.position(info.offset); ob.limit(info.offset + info.size)
                val sb = ob.asShortBuffer()
                val fbuf = ob.asFloatBuffer()
                val frames = (if (pcmFloat) fbuf.remaining() else sb.remaining()) / max(1, srcCh)
                val frameUs = 1_000_000.0 / max(1, srcRate)
                for (i in 0 until frames) {
                    val tUs = info.presentationTimeUs + (i * frameUs).toLong()
                    if (!loop && (tUs < startUs || tUs > endUs)) continue
                    val l = if (pcmFloat) (fbuf.get(i * srcCh) * 32767f).toInt().coerceIn(-32768, 32767).toShort() else sb.get(i * srcCh)
                    val r = if (srcCh > 1) (if (pcmFloat) (fbuf.get(i * srcCh + 1) * 32767f).toInt().coerceIn(-32768, 32767).toShort() else sb.get(i * srcCh + 1)) else l
                    push(l, r)
                }
            }
            dec.releaseOutputBuffer(ox, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outDone = true
        }
        return true
    }

    /** Fills [out] with up to [frames] stereo frames at 44.1 kHz; returns frames written (less at the end). */
    override fun read(out: FloatArray, frames: Int): Int {
        var n = 0
        var spins = 0
        while (n < frames) {
            val want = min(frames - n, nativeOut.size / 2)
            val got = if (resampler != 0L) AudioDsp.resamplePullF32(resampler, nativeOut, want) else 0
            if (got > 0) {
                System.arraycopy(nativeOut, 0, out, n * 2, got * 2)
                n += got
                continue
            }
            flushPush()
            val pulled = if (resampler != 0L) AudioDsp.resamplePullF32(resampler, nativeOut, want) else 0
            if (pulled > 0) {
                System.arraycopy(nativeOut, 0, out, n * 2, pulled * 2)
                n += pulled
                continue
            }
            if (!pump()) break
            if (++spins > 200000) break
        }
        return n
    }

    override fun release() {
        if (resampler != 0L) { AudioDsp.resampleFree(resampler); resampler = 0L }
        runCatching { dec.stop() }; dec.release(); ex.release()
    }
}


/** v2.2.1 Wave 3B (shared with the C++ bgTransformSource): output corner (0 BL, 1 BR, 2 TL, 3 TR, y up) -> source corner. */
fun bgCorner(i: Int, rotation: Int, flipH: Boolean, flipV: Boolean): Int {
    var x = i % 2; var y = i / 2
    if (flipH) x = 1 - x
    if (flipV) y = 1 - y
    val (sx, sy) = when (((rotation % 360) + 360) % 360) {
        90 -> Pair(1 - y, x)
        180 -> Pair(1 - x, 1 - y)
        270 -> Pair(y, 1 - x)
        else -> Pair(x, y)
    }
    return sx + 2 * sy
}

/** v2.2.1 Wave 3B: a rotated (clockwise) then mirrored copy of [src] (or [src] itself for the identity). */
fun bgTransformBitmap(src: Bitmap, rotation: Int, flipH: Boolean, flipV: Boolean): Bitmap {
    val r = ((rotation % 360) + 360) % 360
    if (r == 0 && !flipH && !flipV) return src
    val m = android.graphics.Matrix()
    m.postRotate(r.toFloat())
    m.postScale(if (flipH) -1f else 1f, if (flipV) -1f else 1f)
    return Bitmap.createBitmap(src, 0, 0, src.width, src.height, m, true)
}
