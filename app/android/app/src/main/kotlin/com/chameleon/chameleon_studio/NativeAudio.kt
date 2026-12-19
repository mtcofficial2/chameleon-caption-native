package com.chameleon.chameleon_studio

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import java.nio.ByteBuffer

/** v2.6.0: native C++ decode / mix / AAC encode. Kotlin AudioMixer remains the fallback. */
object NativeAudio {
    init { System.loadLibrary("chameleon_jni") }

    fun mix(
        segments: List<Segment>,
        speed: Double,
        clipVolume: Double,
        fadeIn: Double,
        fadeOut: Double,
        bgPath: String?,
        bgVolume: Double,
        waveform: Boolean,
        cleanup: Boolean,
        autoDuck: Boolean,
        duckDb: Double,
        voices: List<VoiceoverParams>,
        freezes: List<Pair<Long, Long>> = emptyList(),
    ): AudioMixer.Result? {
        val raw = runCatching {
            nativeMix(
                segments.map { it.path }.toTypedArray(),
                segments.map { it.startUs }.toLongArray(),
                segments.map { it.endUs }.toLongArray(),
                segments.map { it.volume }.toDoubleArray(),
                speed, clipVolume, fadeIn, fadeOut, bgPath, bgVolume, waveform, cleanup, autoDuck, duckDb,
                voices.map { it.path }.toTypedArray(),
                voices.map { it.startOutUs }.toLongArray(),
                voices.map { it.playUs }.toLongArray(),
                voices.map { it.volume }.toDoubleArray(),
                voices.map { it.originalVolume }.toDoubleArray(),
                voices.map { it.inUs }.toLongArray(),
                voices.map { it.outUs }.toLongArray(),
                freezes.map { it.first }.toLongArray(),
                freezes.map { it.second }.toLongArray(),
            )
        }.getOrNull() ?: return null
        if (raw.size < 5) return null
        @Suppress("UNCHECKED_CAST")
        val packetBytes = raw[0] as? Array<ByteArray> ?: return null
        val pts = raw[1] as? LongArray ?: return null
        val flags = raw[2] as? IntArray ?: return null
        val bars = raw[3] as? FloatArray
        val csd = raw[4] as? ByteArray
        val packets = packetBytes.indices.map { i -> AudioMixer.Packet(packetBytes[i], pts.getOrElse(i) { 0L }, flags.getOrElse(i) { 0 }) }
        if (packets.isEmpty()) return null
        val fmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, AudioMixer.RATE, 2).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 160_000)
            if (csd != null && csd.isNotEmpty()) setByteBuffer("csd-0", ByteBuffer.wrap(csd))
        }
        return AudioMixer.Result(fmt, packets, bars?.takeIf { it.isNotEmpty() })
    }

    fun waveform(path: String, startUs: Long, endUs: Long, fps: Int = 30): FloatArray? =
        runCatching { nativeWaveform(path, startUs, endUs, fps) }.getOrNull()

    fun envelope(mono: FloatArray, frames: Int, rate: Int, fps: Int): FloatArray? =
        runCatching { nativeEnvelope(mono, frames, rate, fps) }.getOrNull()

    @JvmStatic external fun nativeMix(
        paths: Array<String>, starts: LongArray, ends: LongArray, volumes: DoubleArray,
        speed: Double, clipVolume: Double, fadeIn: Double, fadeOut: Double, bgPath: String?, bgVolume: Double,
        waveform: Boolean, cleanup: Boolean, autoDuck: Boolean, duckDb: Double,
        voPaths: Array<String>, voStarts: LongArray, voDurs: LongArray, voVols: DoubleArray, voOrig: DoubleArray,
        voIns: LongArray, voOuts: LongArray, freezeAt: LongArray, freezeHold: LongArray,
    ): Array<Any>?

    @JvmStatic external fun nativeWaveform(path: String, startUs: Long, endUs: Long, fps: Int): FloatArray?
    @JvmStatic external fun nativeEnvelope(mono: FloatArray, frames: Int, rate: Int, fps: Int): FloatArray?
}
