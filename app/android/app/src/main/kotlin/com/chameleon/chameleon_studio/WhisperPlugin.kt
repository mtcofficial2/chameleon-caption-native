package com.chameleon.chameleon_studio

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** JNI entry points in libchameleon_whisper.so (whisper.cpp, CPU/NEON, fully on-device). */
object WhisperNative {
    interface Progress { fun onProgress(percent: Int) }

    @Volatile private var loaded = false
    fun ensureLoaded() {
        if (!loaded) { System.loadLibrary("chameleon_whisper"); loaded = true }
    }
    fun isLoaded() = loaded

    /** JSON array of {startMs,endMs,text}; "" when cancelled; "ERROR:<message>" on failure. */
    @JvmStatic external fun nativeTranscribePcm(modelPath: String, pcm16kMono: FloatArray, language: String, progressCallback: Any?): String
    @JvmStatic external fun nativeCancel()
}

private class CancelledException : Exception("cancelled")
private class UserError(msg: String) : Exception(msg)

/**
 * Auto-caption straight from the video file: MediaExtractor + MediaCodec decode the clip's own audio
 * (each timeline segment in order, trimmed exactly), resampled to 16 kHz mono float PCM, then
 * whisper.cpp transcribes it on the phone. No microphone, no playback, no cloud. The speech model is
 * downloaded once into filesDir/whisper-models/.
 */
class WhisperPlugin : FlutterPlugin {
    companion object {
        const val SR = 16000
        val MODELS = mapOf(
            "tiny" to Triple("ggml-tiny-q5_1.bin", "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny-q5_1.bin", 25_000_000L),
            "base" to Triple("ggml-base-q5_1.bin", "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base-q5_1.bin", 50_000_000L),
        )
    }

    private var ctx: Context? = null
    private var channel: MethodChannel? = null
    private var events: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val cancelled = AtomicBoolean(false)
    private val running = AtomicBoolean(false)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        ctx = binding.applicationContext
        events = EventChannel(binding.binaryMessenger, "chameleon/whisper/progress").also {
            it.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, s: EventChannel.EventSink?) { sink = s }
                override fun onCancel(arguments: Any?) { sink = null }
            })
        }
        channel = MethodChannel(binding.binaryMessenger, "chameleon/whisper").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "models" -> result.success(MODELS.map { (id, m) ->
                        val f = modelFile(m.first)
                        mapOf("id" to id, "downloaded" to (f.exists() && f.length() >= m.third), "bytes" to f.length())
                    })
                    "deleteModel" -> {
                        val m = MODELS[call.argument<String>("model") ?: "tiny"]
                        result.success(m?.let { modelFile(it.first).delete() } ?: false)
                    }
                    "cancel" -> {
                        cancelled.set(true)
                        if (WhisperNative.isLoaded()) runCatching { WhisperNative.nativeCancel() }
                        result.success(null)
                    }
                    "transcribe" -> {
                        if (!running.compareAndSet(false, true)) { result.error("busy", "Auto-caption is already running.", null); return@setMethodCallHandler }
                        cancelled.set(false)
                        val segs = (call.argument<List<Map<String, Any?>>>("segments") ?: emptyList()).mapNotNull { m ->
                            val p = m["path"] as? String ?: return@mapNotNull null
                            val a = (m["startMs"] as? Number)?.toLong() ?: return@mapNotNull null
                            val b = (m["endMs"] as? Number)?.toLong() ?: return@mapNotNull null
                            if (b > a) Triple(p, a, b) else null
                        }
                        val model = call.argument<String>("model") ?: "tiny"
                        val lang = call.argument<String>("language") ?: "auto"
                        worker.execute {
                            try {
                                val json = transcribe(segs, model, lang)
                                if (json == null) {
                                    emit("cancelled", 0.0, "Auto-caption cancelled")
                                    main.post { result.success(mapOf("status" to "cancelled")) }
                                } else {
                                    emit("done", 1.0, "Done")
                                    main.post { result.success(mapOf("status" to "done", "cues" to json)) }
                                }
                            } catch (e: CancelledException) {
                                emit("cancelled", 0.0, "Auto-caption cancelled")
                                main.post { result.success(mapOf("status" to "cancelled")) }
                            } catch (e: UserError) {
                                emit("error", 0.0, e.message ?: "Auto-caption failed")
                                main.post { result.error("whisper", e.message, null) }
                            } catch (e: Throwable) {
                                val msg = when (e) {
                                    is UnsatisfiedLinkError -> "The on-device speech engine is missing from this build."
                                    is IOException -> e.message ?: "Network error while downloading the speech model."
                                    is OutOfMemoryError -> "Not enough memory to transcribe this clip. Try a shorter clip or the Fast model."
                                    else -> "Auto-caption failed: ${e.message ?: e.javaClass.simpleName}"
                                }
                                emit("error", 0.0, msg)
                                main.post { result.error("whisper", msg, null) }
                            } finally {
                                running.set(false)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        cancelled.set(true)
        if (WhisperNative.isLoaded()) runCatching { WhisperNative.nativeCancel() }
        channel?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        worker.shutdown()
    }

    private fun emit(stage: String, progress: Double, message: String) {
        main.post { sink?.success(mapOf("stage" to stage, "progress" to progress.coerceIn(0.0, 1.0), "message" to message)) }
    }

    private fun checkCancel() { if (cancelled.get()) throw CancelledException() }

    private fun modelFile(name: String): File = File(File(ctx!!.filesDir, "whisper-models").apply { mkdirs() }, name)

    /** Returns cue JSON, or null when cancelled inside whisper. */
    private fun transcribe(segs: List<Triple<String, Long, Long>>, modelId: String, lang: String): String? {
        if (segs.isEmpty()) throw UserError("Add a video clip first.")
        val m = MODELS[modelId] ?: MODELS.getValue("tiny")
        val model = modelFile(m.first)
        if (!model.exists() || model.length() < m.third) download(m.second, model, m.third)
        checkCancel()

        emit("extracting_audio", 0.0, "Reading the clip's audio…")
        val pcm = extractPcm(segs)
        checkCancel()
        var peak = 0f
        for (x in pcm) { val a = abs(x); if (a > peak) peak = a }
        if (pcm.isEmpty() || peak < 1e-4f) throw UserError("This clip's audio is silent, so there is nothing to transcribe.")

        emit("loading_model", 0.0, "Loading the speech model…")
        WhisperNative.ensureLoaded()
        checkCancel()
        emit("transcribing", 0.0, "Transcribing on this phone…")
        val out = WhisperNative.nativeTranscribePcm(model.absolutePath, pcm, lang, object : WhisperNative.Progress {
            override fun onProgress(percent: Int) { emit("transcribing", percent / 100.0, "Transcribing on this phone…") }
        })
        if (cancelled.get() || out.isEmpty()) return null
        if (out.startsWith("ERROR:")) throw UserError(out.removePrefix("ERROR:"))
        return out
    }

    // ---------------------------------------------------------------- model download
    private fun download(url: String, dest: File, minBytes: Long) {
        emit("downloading_model", 0.0, "Downloading speech model (one time)…")
        var u = URL(url)
        var conn: HttpURLConnection
        var hops = 0
        while (true) {
            conn = (u.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false   // Hugging Face redirects across hosts; follow by hand
                connectTimeout = 20_000
                readTimeout = 30_000
                setRequestProperty("User-Agent", "ChameleonStudio/1.1 (Android)")
            }
            val code = conn.responseCode
            if (code in 300..399) {
                val loc = conn.getHeaderField("Location")
                conn.disconnect()
                if (loc == null || ++hops > 8) throw IOException("Model download failed (bad redirect).")
                u = URL(u, loc)
                continue
            }
            if (code != HttpURLConnection.HTTP_OK) { conn.disconnect(); throw IOException("Model download failed (HTTP $code). Check your connection and try again.") }
            break
        }
        val total = conn.contentLengthLong
        val tmp = File(dest.path + ".tmp")
        try {
            conn.inputStream.use { inp ->
                FileOutputStream(tmp).use { out ->
                    val buf = ByteArray(256 * 1024)
                    var done = 0L
                    var lastPct = -1
                    while (true) {
                        if (cancelled.get()) throw CancelledException()
                        val n = inp.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        done += n
                        val pct = if (total > 0) (done * 100 / total).toInt() else -1
                        if (pct != lastPct) {
                            lastPct = pct
                            val mb = done / 1_000_000
                            emit("downloading_model", if (total > 0) done.toDouble() / total else 0.0,
                                if (total > 0) "Downloading speech model… $mb of ${total / 1_000_000} MB" else "Downloading speech model… $mb MB")
                        }
                    }
                    out.fd.sync()
                }
            }
        } catch (e: Throwable) {
            tmp.delete()
            throw e
        } finally {
            conn.disconnect()
        }
        if (tmp.length() < minBytes || (total > 0 && tmp.length() != total)) {
            tmp.delete()
            throw IOException("The speech model download was incomplete. Check your connection and try again.")
        }
        if (!tmp.renameTo(dest)) {
            dest.delete()
            if (!tmp.renameTo(dest)) { tmp.delete(); throw IOException("Could not save the speech model.") }
        }
    }

    // ---------------------------------------------------------------- audio extraction
    private class FloatSink(cap: Int) {
        var a = FloatArray(max(cap, 16_000)); var n = 0
        fun add(x: Float) { if (n == a.size) a = a.copyOf(a.size * 2); a[n++] = x }
        fun padTo(len: Int) { while (n < len) add(0f) }
        fun toArray(): FloatArray = a.copyOf(n)
    }

    /** Streaming linear resampler with a light box low-pass for downsampling (e.g. 48k/44.1k -> 16k). */
    private class Resampler(srcRate: Int, private val out: FloatSink) {
        private val step = srcRate.toDouble() / SR
        private var pos = 0.0
        private var base = 0L
        private var last = 0f
        private val k = max(1, floor(step).toInt())
        private val hist = FloatArray(k); private var hi = 0; private var sum = 0f
        fun push(x: FloatArray, n: Int) {
            if (n <= 0) return
            if (k > 1) for (i in 0 until n) { sum += x[i] - hist[hi]; hist[hi] = x[i]; hi = (hi + 1) % k; x[i] = sum / k }
            while (true) {
                val i0 = floor(pos).toLong()
                if (i0 + 1 > base + n - 1) break
                val a = if (i0 < base) last else x[(i0 - base).toInt()]
                val b = x[(i0 + 1 - base).toInt()]
                val f = (pos - i0).toFloat()
                out.add(a + (b - a) * f)
                pos += step
            }
            last = x[n - 1]
            base += n
        }
    }

    private fun openExtractor(path: String): MediaExtractor {
        val ex = MediaExtractor()
        if (path.startsWith("content://") || path.startsWith("file://")) ex.setDataSource(ctx!!, Uri.parse(path), null) else ex.setDataSource(path)
        return ex
    }

    private fun extractPcm(segs: List<Triple<String, Long, Long>>): FloatArray {
        val totalMs = segs.sumOf { it.third - it.second }.coerceAtLeast(1)
        val all = FloatSink((totalMs * SR / 1000).toInt() + SR)
        var anyAudio = false
        var doneMs = 0L
        for ((path, startMs, endMs) in segs) {
            checkCancel()
            val want = all.n + ((endMs - startMs) * SR / 1000).toInt()
            val had = decodeSegment(path, startMs * 1000, endMs * 1000, all) { frac ->
                emit("extracting_audio", (doneMs + frac * (endMs - startMs)) / totalMs.toDouble(), "Reading the clip's audio…")
            }
            anyAudio = anyAudio || had
            // Exact timeline length per segment so cues line up 1:1 with the edited video.
            if (all.n > want) all.n = want else all.padTo(want)
            doneMs += endMs - startMs
        }
        if (!anyAudio) throw UserError("This video has no audio track to transcribe.")
        return all.toArray()
    }

    /** Decodes [startUs, endUs) of the first audio track into [out] at 16 kHz mono. False when there is no audio track. */
    private fun decodeSegment(path: String, startUs: Long, endUs: Long, out: FloatSink, progress: (Double) -> Unit): Boolean {
        val ex = openExtractor(path)
        var codec: MediaCodec? = null
        try {
            var track = -1
            var fmt: MediaFormat? = null
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) { track = i; fmt = f; break }
            }
            if (track < 0 || fmt == null) return false
            ex.selectTrack(track)
            ex.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val mime = fmt.getString(MediaFormat.KEY_MIME)!!
            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(fmt, null, null, 0)
            codec.start()
            var rate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var ch = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var isFloat = false
            var rs = Resampler(rate, out)
            val info = MediaCodec.BufferInfo()
            var inEos = false
            var outEos = false
            var mono = FloatArray(8192)
            val span = (endUs - startUs).coerceAtLeast(1)
            var lastP = -1
            var idle = 0
            while (!outEos) {
                checkCancel()
                if (!inEos) {
                    val ii = codec.dequeueInputBuffer(10_000)
                    if (ii >= 0) {
                        val buf = codec.getInputBuffer(ii)!!
                        val n = ex.readSampleData(buf, 0)
                        val t = ex.sampleTime
                        if (n < 0 || t > endUs + 200_000) {
                            codec.queueInputBuffer(ii, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM); inEos = true
                        } else {
                            codec.queueInputBuffer(ii, 0, n, t, 0); ex.advance()
                        }
                    }
                }
                val oi = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val of = codec.outputFormat
                        rate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        ch = max(1, of.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
                        isFloat = of.containsKey(MediaFormat.KEY_PCM_ENCODING) && of.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                        rs = Resampler(rate, out)
                    }
                    oi >= 0 -> {
                        idle = 0
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outEos = true
                        val ob = codec.getOutputBuffer(oi)
                        if (ob != null && info.size > 0) {
                            ob.position(info.offset); ob.limit(info.offset + info.size)
                            ob.order(ByteOrder.nativeOrder())
                            val bytesPer = if (isFloat) 4 else 2
                            val frames = info.size / (bytesPer * ch)
                            // Trim to the segment's exact window using this buffer's timestamp.
                            val t0 = info.presentationTimeUs
                            var skip = 0
                            if (t0 < startUs) skip = min(frames.toLong(), (startUs - t0) * rate / 1_000_000).toInt()
                            var take = frames
                            val endFrame = (endUs - t0) * rate / 1_000_000
                            if (endFrame < take) take = max(0L, endFrame).toInt()
                            val n = take - skip
                            if (n > 0) {
                                if (mono.size < n) mono = FloatArray(n)
                                if (isFloat) {
                                    val fb = ob.asFloatBuffer()
                                    for (i in 0 until n) { var s = 0f; val o = (skip + i) * ch; for (c in 0 until ch) s += fb.get(o + c); mono[i] = s / ch }
                                } else {
                                    val sb = ob.asShortBuffer()
                                    for (i in 0 until n) { var s = 0f; val o = (skip + i) * ch; for (c in 0 until ch) s += sb.get(o + c); mono[i] = s / (ch * 32768f) }
                                }
                                rs.push(mono, n)
                            }
                            if (t0 >= endUs) outEos = true
                            val p = (((t0 - startUs).coerceIn(0, span)) * 100 / span).toInt()
                            if (p != lastP) { lastP = p; progress(p / 100.0) }
                        }
                        codec.releaseOutputBuffer(oi, false)
                    }
                    else -> { if (inEos && ++idle > 300) outEos = true }   // decoder stalled after EOS (~3 s)
                }
            }
            return true
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            ex.release()
        }
    }
}
