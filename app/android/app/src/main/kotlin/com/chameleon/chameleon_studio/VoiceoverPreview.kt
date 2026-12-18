package com.chameleon.chameleon_studio

import android.media.MediaPlayer
import android.os.Build
import java.io.File
import kotlin.math.abs
import kotlin.math.max

/** One recorded take on the editor timeline, played back in sync with the video preview. */
data class VoiceoverPreviewClip(
    val id: String,
    val path: String,
    val startMs: Int,
    val inMs: Int,
    val outMs: Int,
    val volume: Float,
) {
    val playMs: Int get() = (outMs - inMs).coerceAtLeast(0)
    fun endTimelineMs(speed: Double): Int = startMs + (playMs * (if (speed <= 0) 1.0 else speed)).toInt()
    fun covers(timelineMs: Int, speed: Double) = playMs >= 80 && timelineMs >= startMs && timelineMs < endTimelineMs(speed)
    fun wavOffsetMs(timelineMs: Int, speed: Double): Int {
        val sp = if (speed <= 0) 1.0 else speed
        return (inMs + ((timelineMs - startMs) / sp)).toInt().coerceIn(inMs, max(inMs, outMs - 1))
    }
}

/** Keeps one MediaPlayer per take and follows the editor playhead. */
class VoiceoverPreview {
    private val players = HashMap<String, MediaPlayer>()
    private val paths = HashMap<String, String>()

    fun sync(clips: List<VoiceoverPreviewClip>, timelineMs: Int, playing: Boolean, speed: Double, muted: Boolean) {
        val keep = HashSet<String>()
        for (c in clips) {
            if (!c.covers(timelineMs, speed)) continue
            val file = File(c.path)
            if (!file.isFile || file.length() <= 0) continue
            keep.add(c.id)
            val mp = player(c) ?: continue
            val vol = if (muted) 0f else c.volume.coerceIn(0f, 1f)
            runCatching { mp.setVolume(vol, vol) }
            val want = c.wavOffsetMs(timelineMs, speed)
            val drift = abs(mp.currentPosition - want) > 140
            if (drift) runCatching {
                if (Build.VERSION.SDK_INT >= 26) mp.seekTo(want.toLong(), MediaPlayer.SEEK_CLOSEST) else mp.seekTo(want)
            }
            if (playing) {
                if (Build.VERSION.SDK_INT >= 23) {
                    runCatching { mp.playbackParams = mp.playbackParams.setSpeed(speed.toFloat().coerceIn(0.5f, 2f)) }
                }
                if (!mp.isPlaying) runCatching { mp.start() }
            } else if (mp.isPlaying) {
                runCatching { mp.pause() }
            }
        }
        for (id in players.keys.toList()) if (id !in keep) {
            players[id]?.let { runCatching { if (it.isPlaying) it.pause() } }
        }
    }

    fun stop() {
        players.values.forEach { runCatching { it.stop() }; it.release() }
        players.clear()
        paths.clear()
    }

    private fun player(c: VoiceoverPreviewClip): MediaPlayer? {
        val existing = players[c.id]
        if (existing != null && paths[c.id] == c.path) return existing
        existing?.let { runCatching { it.release() } }
        return runCatching {
            MediaPlayer().apply {
                setDataSource(c.path)
                prepare()
                players[c.id] = this
                paths[c.id] = c.path
            }
        }.getOrNull()
    }

    companion object {
        fun parse(raw: List<*>?): List<VoiceoverPreviewClip> = raw?.mapNotNull { e ->
            val m = e as? Map<*, *> ?: return@mapNotNull null
            val path = (m["path"] as? String)?.takeIf { it.isNotBlank() } ?: return@mapNotNull null
            val duration = ((m["durationMs"] as? Number) ?: 0).toInt()
            val inn = ((m["inMs"] as? Number) ?: 0).toInt().coerceAtLeast(0)
            val out = ((m["outMs"] as? Number) ?: duration).toInt().let { if (it <= inn) duration else it }
            VoiceoverPreviewClip(
                id = (m["id"] as? String)?.ifBlank { path } ?: path,
                path = path,
                startMs = ((m["startMs"] as? Number) ?: 0).toInt().coerceAtLeast(0),
                inMs = inn,
                outMs = out.coerceAtLeast(inn),
                volume = ((m["volume"] as? Number) ?: 1).toFloat(),
            )
        } ?: emptyList()
    }
}
