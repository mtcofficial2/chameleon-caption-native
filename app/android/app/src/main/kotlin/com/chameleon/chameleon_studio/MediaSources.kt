package com.chameleon.chameleon_studio

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.util.Log
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** A missing / empty / unreadable media file, with a message the Export sheet can show as-is. */
class MediaSourceException(message: String, cause: Throwable? = null) : IOException(message, cause)

/**
 * v2.1.1: the one way the app opens media for MediaExtractor / MediaMetadataRetriever.
 *
 * MediaExtractor.setDataSource(String) treats its argument as a URI: a missing file, a "file://" or "content://"
 * string, or a name with '#', '?', '%' or other characters the URI sniffer mangles all end in the cryptic
 * "IOException: Failed to instantiate extractor." This helper
 *  - rejects blank paths and missing / zero-byte files up front with a clear message,
 *  - opens content:// through the ContentResolver (Uri, then a raw file descriptor),
 *  - resolves file:// to a plain path,
 *  - opens local files through a raw POSIX file descriptor (immune to URI parsing), falling back to the path,
 *  - wraps whatever is left with the file name and size so the failure is diagnosable.
 */
object MediaSources {
    private const val TAG = "ChameleonMedia"
    @Volatile var appContext: Context? = null
        private set

    fun init(context: Context) { appContext = context.applicationContext }

    /** "" / "   " / "null" are treated as absent (never handed to a decoder). */
    fun present(path: String?): String? = path?.trim()?.takeIf { it.isNotEmpty() && it != "null" }

    /** The local file behind [path] (plain path or file:// URI), or null for content:// URIs. */
    fun localFile(path: String): File? = when {
        path.startsWith("content://") -> null
        path.startsWith("file://") -> Uri.parse(path).path?.let { File(it) } ?: File(path.removePrefix("file://"))
        else -> File(path)
    }

    /** Throws a readable [MediaSourceException] unless [path] names an existing, non-empty local file (content:// passes). */
    fun requireReadable(path: String?, label: String): String {
        val p = present(path) ?: throw MediaSourceException(cap(label) + " path is empty - choose the " + label + " again in Media.")
        val f = localFile(p) ?: return p
        if (!f.exists()) throw MediaSourceException(cap(label) + " is missing from this phone (" + f.name + "). It may have been deleted or the app was reinstalled - choose the " + label + " again in Media, then export.")
        if (f.isDirectory) throw MediaSourceException(cap(label) + " path is a folder, not a media file (" + f.name + ").")
        if (f.length() <= 0L) throw MediaSourceException(cap(label) + " file is empty (" + f.name + ", 0 bytes) - choose the " + label + " again in Media.")
        if (!f.canRead()) throw MediaSourceException(cap(label) + " file can't be read (" + f.name + ").")
        return p
    }

    fun openExtractor(path: String?, label: String): MediaExtractor = openExtractor(appContext, path, label)

    fun openExtractor(context: Context?, path: String?, label: String): MediaExtractor {
        val p = requireReadable(path, label)
        val ex = MediaExtractor()
        try {
            if (p.startsWith("content://")) {
                val ctx = context ?: throw MediaSourceException("Can't open " + label + " (no app context)")
                val uri = Uri.parse(p)
                try { ex.setDataSource(ctx, uri, null) } catch (e: Exception) {
                    Log.w(TAG, "extractor uri failed for " + label + ", trying fd", e)
                    val pfd = ctx.contentResolver.openFileDescriptor(uri, "r") ?: throw MediaSourceException("Could not open " + label + " (" + uri + ")", e)
                    pfd.use { ex.setDataSource(it.fileDescriptor) }
                }
                return ex
            }
            val f = localFile(p)!!
            try {
                FileInputStream(f).use { ex.setDataSource(it.fd) }
            } catch (e: Exception) {
                Log.w(TAG, "extractor fd failed for " + label + " (" + f.name + "), trying path", e)
                try { ex.setDataSource(f.absolutePath) } catch (e2: Exception) {
                    throw MediaSourceException("Could not read " + label + " (" + f.name + ", " + f.length() + " bytes): " + (e.message ?: e2.message ?: "unsupported format") +
                        ". The file may be damaged or in a format this phone can't decode - try re-saving it as MP4 (H.264/AAC).", e)
                }
            }
            return ex
        } catch (e: Throwable) {
            ex.release()
            throw e
        }
    }

    fun openRetriever(path: String?, label: String): MediaMetadataRetriever = openRetriever(appContext, path, label)

    fun openRetriever(context: Context?, path: String?, label: String): MediaMetadataRetriever {
        val mmr = MediaMetadataRetriever()
        try { attach(mmr, context, path, label) } catch (e: Throwable) { mmr.release(); throw e }
        return mmr
    }

    /** Points an existing [mmr] at [path] (same rules as [openExtractor]); the caller keeps ownership. */
    fun attach(mmr: MediaMetadataRetriever, path: String?, label: String) = attach(mmr, appContext, path, label)

    fun attach(mmr: MediaMetadataRetriever, context: Context?, path: String?, label: String) {
        val p = requireReadable(path, label)
        run {
            if (p.startsWith("content://")) {
                val ctx = context ?: throw MediaSourceException("Can't open " + label + " (no app context)")
                val uri = Uri.parse(p)
                try { mmr.setDataSource(ctx, uri) } catch (e: Exception) {
                    val pfd = ctx.contentResolver.openFileDescriptor(uri, "r") ?: throw MediaSourceException("Could not open " + label + " (" + uri + ")", e)
                    pfd.use { mmr.setDataSource(it.fileDescriptor) }
                }
                return
            }
            val f = localFile(p)!!
            try {
                FileInputStream(f).use { mmr.setDataSource(it.fd) }
            } catch (e: Exception) {
                try { mmr.setDataSource(f.absolutePath) } catch (e2: Exception) {
                    throw MediaSourceException("Could not read " + label + " (" + f.name + ", " + f.length() + " bytes): " + (e.message ?: e2.message ?: "unsupported format"), e)
                }
            }
        }
    }

    private fun cap(s: String) = s.replaceFirstChar { it.uppercaseChar() }
}

/** Anything that yields 44.1 kHz stereo float frames for the mixer. */
interface PcmSource {
    /** Fills [out] with up to [frames] stereo frames at 44.1 kHz; returns frames written (less at the end). */
    fun read(out: FloatArray, frames: Int): Int
    fun release()

    companion object {
        /** Standard 16-bit PCM WAV (e.g. the voiceover recorder) is parsed directly; everything else goes through MediaExtractor. */
        fun open(path: String, startUs: Long, endUs: Long, speed: Double, loop: Boolean, label: String = "audio"): PcmSource {
            val p = MediaSources.requireReadable(path, label)
            val f = MediaSources.localFile(p)
            if (f != null) {
                val wav = runCatching { WavInfo.parse(f) }.getOrNull()
                if (wav != null) return WavPcmStream(f, wav, startUs, endUs, speed, loop)
            }
            return PcmStream(p, startUs, endUs, speed, loop, label)
        }
    }
}

/** Header of a RIFF/WAVE file with 16-bit integer PCM (format 1 or WAVE_FORMAT_EXTENSIBLE). */
data class WavInfo(val rate: Int, val channels: Int, val dataOffset: Long, val dataBytes: Long) {
    companion object {
        /** Returns null when [f] is not a 16-bit PCM WAV this parser handles. A data size of 0 / too large (a recording
         *  interrupted before its header was patched) is replaced by the bytes actually in the file. */
        fun parse(f: File): WavInfo? {
            if (f.length() < 44) return null
            RandomAccessFile(f, "r").use { raf ->
                val head = ByteArray(12); raf.readFully(head)
                if (String(head, 0, 4, Charsets.US_ASCII) != "RIFF" || String(head, 8, 4, Charsets.US_ASCII) != "WAVE") return null
                var rate = 0; var ch = 0; var bits = 0; var fmtOk = false
                val hdr = ByteArray(8)
                while (raf.filePointer + 8 <= raf.length()) {
                    raf.readFully(hdr)
                    val id = String(hdr, 0, 4, Charsets.US_ASCII)
                    val size = ByteBuffer.wrap(hdr, 4, 4).order(ByteOrder.LITTLE_ENDIAN).int.toLong() and 0xffffffffL
                    if (id == "fmt ") {
                        if (size < 16) return null
                        val b = ByteArray(size.toInt().coerceAtMost(64)); raf.readFully(b)
                        val bb = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
                        val format = bb.getShort(0).toInt() and 0xffff
                        ch = bb.getShort(2).toInt() and 0xffff
                        rate = bb.getInt(4)
                        bits = bb.getShort(14).toInt() and 0xffff
                        fmtOk = (format == 1 || format == 0xFFFE) && bits == 16 && ch in 1..8 && rate in 4000..192000
                        raf.seek(raf.filePointer - b.size + size + (size and 1))
                    } else if (id == "data") {
                        if (!fmtOk) return null
                        val off = raf.filePointer
                        val avail = raf.length() - off
                        val bytes = if (size == 0L || size > avail) avail else size
                        return WavInfo(rate, ch, off, bytes - bytes % (2L * ch))
                    } else {
                        raf.seek(raf.filePointer + size + (size and 1))
                    }
                }
                return null
            }
        }
    }
}

/** Streams [startUs, endUs] of a 16-bit PCM WAV as 44.1 kHz stereo floats at [speed] (optionally looping), no MediaExtractor. */
class WavPcmStream(file: File, private val wav: WavInfo, startUs: Long, endUs: Long, private val speed: Double, private val loop: Boolean) : PcmSource {
    private val raf = RandomAccessFile(file, "r")
    private val frameBytes = 2 * wav.channels
    private val totalFrames = wav.dataBytes / frameBytes
    private val firstFrame = (startUs.coerceAtLeast(0) * wav.rate / 1_000_000).coerceIn(0, totalFrames)
    private val lastFrame = if (endUs == Long.MAX_VALUE || endUs <= 0) totalFrames else (endUs * wav.rate / 1_000_000).coerceIn(firstFrame, totalFrames)
    private var next = firstFrame  // next source frame to read from the file
    private var buf = ShortArray(1 shl 14)
    private var bufFrames = 0
    private val resampler = AudioDsp.resampleCreate(wav.rate, 2, 44100, 2, speed)
    private val nativeOut = FloatArray(4096 * 2)
    private val pushChunk = ShortArray(4096 * 2)
    private val io = ByteArray(4096 * frameBytes)

    private fun pump(): Boolean {
        if (next >= lastFrame) {
            if (!loop || lastFrame <= firstFrame) return false
            next = firstFrame
        }
        val want = minOf(4096L, lastFrame - next).toInt()
        raf.seek(wav.dataOffset + next * frameBytes)
        var got = 0
        while (got < want * frameBytes) { val n = raf.read(io, got, want * frameBytes - got); if (n <= 0) break; got += n }
        val frames = got / frameBytes
        if (frames <= 0) { next = lastFrame; return loop && lastFrame > firstFrame }
        if ((bufFrames + frames) * 2 > buf.size) buf = buf.copyOf(maxOf(buf.size * 2, (bufFrames + frames) * 2))
        val bb = ByteBuffer.wrap(io, 0, frames * frameBytes).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until frames) {
            val l = bb.getShort(i * frameBytes)
            val r = if (wav.channels > 1) bb.getShort(i * frameBytes + 2) else l
            buf[bufFrames * 2] = l; buf[bufFrames * 2 + 1] = r; bufFrames++
        }
        next += frames
        return true
    }

    private fun flushPush() {
        if (bufFrames <= 0) return
        var off = 0
        while (off < bufFrames) {
            val n = minOf(4096, bufFrames - off)
            System.arraycopy(buf, off * 2, pushChunk, 0, n * 2)
            AudioDsp.resamplePushI16(resampler, pushChunk, n, 2)
            off += n
        }
        bufFrames = 0
    }

    override fun read(out: FloatArray, frames: Int): Int {
        var n = 0
        while (n < frames) {
            val want = minOf(frames - n, nativeOut.size / 2)
            var got = AudioDsp.resamplePullF32(resampler, nativeOut, want)
            if (got > 0) {
                System.arraycopy(nativeOut, 0, out, n * 2, got * 2)
                n += got
                continue
            }
            flushPush()
            got = AudioDsp.resamplePullF32(resampler, nativeOut, want)
            if (got > 0) {
                System.arraycopy(nativeOut, 0, out, n * 2, got * 2)
                n += got
                continue
            }
            if (!pump()) {
                if (bufFrames == 1) {
                    AudioDsp.resamplePushI16(resampler, shortArrayOf(buf[0], buf[1], buf[0], buf[1]), 2, 2)
                    bufFrames = 0
                    got = AudioDsp.resamplePullF32(resampler, nativeOut, want)
                    if (got > 0) { System.arraycopy(nativeOut, 0, out, n * 2, got * 2); n += got }
                }
                break
            }
        }
        return n
    }

    override fun release() { AudioDsp.resampleFree(resampler); runCatching { raf.close() } }
}
