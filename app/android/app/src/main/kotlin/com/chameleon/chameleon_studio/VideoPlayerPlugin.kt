package com.chameleon.chameleon_studio

import android.graphics.Bitmap
import android.media.AudioAttributes
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/** Native clip playback into a Flutter texture with sound. Uses SurfaceProducer, which works with
 *  Impeller (the old SurfaceTexture entry shows nothing under Impeller/Vulkan). */
class VideoPlayerPlugin : FlutterPlugin {
    private class Player(val producer: TextureRegistry.SurfaceProducer, val mp: MediaPlayer) { var speed = 1f }
    private var music: MediaPlayer? = null
    private var registry: TextureRegistry? = null
    private var channel: MethodChannel? = null
    private val players = HashMap<Long, Player>()
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var cacheDir: File? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        registry = binding.textureRegistry
        cacheDir = binding.applicationContext.cacheDir
        channel = MethodChannel(binding.binaryMessenger, "chameleon/video").also { ch ->
            ch.setMethodCallHandler { call, result ->
                val id = (call.argument<Number>("id") ?: -1).toLong()
                val p = players[id]
                try {
                    when (call.method) {
                        "create" -> create(call.argument<String>("path")!!, result)
                        "play" -> { if (p != null) { if (p.speed != 1f && Build.VERSION.SDK_INT >= 23) p.mp.playbackParams = p.mp.playbackParams.setSpeed(p.speed) else p.mp.start() }; result.success(null) }
                        "speed" -> {
                            val sp = (call.argument<Number>("speed") ?: 1).toFloat().coerceIn(0.5f, 2f)
                            if (p != null) {
                                p.speed = sp
                                // setPlaybackParams starts a paused player, so apply only while playing (play() applies it otherwise)
                                if (p.mp.isPlaying && Build.VERSION.SDK_INT >= 23) p.mp.playbackParams = p.mp.playbackParams.setSpeed(sp)
                            }
                            result.success(null)
                        }
                        "musicOpen" -> {
                            music?.release(); music = null
                            val path = call.argument<String>("path")
                            if (path != null && File(path).exists()) music = MediaPlayer().apply { setDataSource(path); isLooping = true; prepare() }
                            result.success(music != null)
                        }
                        "musicVolume" -> { val v = (call.argument<Number>("v") ?: 0.25).toFloat(); music?.setVolume(v, v); result.success(null) }
                        "musicPlay" -> {
                            val m = music
                            if (m != null) { val ms = (call.argument<Number>("ms") ?: 0).toLong(); if (m.duration > 0) m.seekTo((ms % m.duration).toInt()); m.start() }
                            result.success(null)
                        }
                        "musicPause" -> { if (music?.isPlaying == true) music?.pause(); result.success(null) }
                        "musicClose" -> { music?.release(); music = null; result.success(null) }
                        "pause" -> { if (p?.mp?.isPlaying == true) p.mp.pause(); result.success(null) }
                        "seek" -> {
                            val ms = (call.argument<Number>("ms") ?: 0).toLong()
                            if (p != null) { if (Build.VERSION.SDK_INT >= 26) p.mp.seekTo(ms, MediaPlayer.SEEK_CLOSEST) else p.mp.seekTo(ms.toInt()) }
                            result.success(null)
                        }
                        "volume" -> { val v = (call.argument<Number>("v") ?: 1).toFloat(); p?.mp?.setVolume(v, v); result.success(null) }
                        "state" -> result.success(if (p == null) null else mapOf("pos" to p.mp.currentPosition, "playing" to p.mp.isPlaying))
                        "dispose" -> { dispose(id); result.success(null) }
                        "thumbs" -> thumbs(call.argument<String>("path")!!, (call.argument<Number>("count") ?: 8).toInt(), result)
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    Log.e(TAG, "video call " + call.method + " failed", e)
                    result.error("video", e.message, null)
                }
            }
        }
    }

    private fun create(path: String, result: MethodChannel.Result) {
        val reg = registry ?: return result.error("video", "no texture registry", null)
        var rotation = 0
        runCatching {
            val mmr = MediaSources.openRetriever(path, "video clip")
            try { rotation = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0 } finally { mmr.release() }
        }
        val producer = reg.createSurfaceProducer()
        val mp = MediaPlayer()
        var answered = false
        try {
            mp.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build())
            mp.setDataSource(path)
            producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() { runCatching { mp.setSurface(producer.surface) } }
                override fun onSurfaceCleanup() { runCatching { mp.setSurface(null) } }
            })
            mp.setOnVideoSizeChangedListener { _, w, h -> if (w > 0 && h > 0) producer.setSize(w, h) }
            mp.setOnPreparedListener {
                val w = it.videoWidth.coerceAtLeast(1); val h = it.videoHeight.coerceAtLeast(1)
                producer.setSize(w, h)
                mp.setSurface(producer.surface)
                players[producer.id()] = Player(producer, mp)
                it.seekTo(1)
                Log.i(TAG, "prepared " + w + "x" + h + " rot=" + rotation + " dur=" + it.duration + " cropRot=" + producer.handlesCropAndRotation())
                answered = true
                result.success(mapOf("id" to producer.id(), "width" to w, "height" to h, "durationMs" to it.duration,
                    "rotation" to rotation, "handlesRotation" to producer.handlesCropAndRotation()))
            }
            mp.setOnErrorListener { _, what, extra ->
                Log.e(TAG, "MediaPlayer error " + what + "/" + extra + " for " + path)
                if (!answered) { answered = true; main.post { runCatching { result.error("video", "player error $what/$extra", null) } } }
                true
            }
            mp.prepareAsync()
        } catch (e: Exception) {
            Log.e(TAG, "create failed", e)
            mp.release(); producer.release()
            result.error("video", e.message, null)
        }
    }

    private fun thumbs(path: String, count: Int, result: MethodChannel.Result) {
        io.execute {
            val out = ArrayList<String>()
            val mmr = MediaMetadataRetriever()
            try {
                MediaSources.attach(mmr, path, "video clip")
                val durUs = (mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) * 1000
                for (i in 0 until count) {
                    val t = if (count <= 1) 0 else durUs * i / (count - 1).coerceAtLeast(1) * 98 / 100
                    val bmp: Bitmap? = if (Build.VERSION.SDK_INT >= 27) mmr.getScaledFrameAtTime(t, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 160, 160) else mmr.getFrameAtTime(t)
                    if (bmp != null) {
                        val f = File(cacheDir, "thumb_" + System.currentTimeMillis() + "_" + i + ".jpg")
                        FileOutputStream(f).use { bmp.compress(Bitmap.CompressFormat.JPEG, 75, it) }
                        out.add(f.absolutePath)
                    }
                }
            } catch (e: Exception) { Log.w(TAG, "thumbs failed", e)
            } finally { mmr.release() }
            main.post { result.success(out) }
        }
    }

    private fun dispose(id: Long) {
        players.remove(id)?.let { runCatching { it.mp.stop() }; it.mp.release(); it.producer.release() }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        players.keys.toList().forEach { dispose(it) }
        music?.release(); music = null
        channel?.setMethodCallHandler(null)
    }

    companion object { private const val TAG = "ChameleonVideo" }
}
