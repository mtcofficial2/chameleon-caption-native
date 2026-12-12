package com.chameleon.chameleon_studio

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/** Native clip playback into a Flutter Texture (MediaPlayer -> SurfaceTexture), with sound,
 *  plus filmstrip thumbnails for the trim bar. The C++ caption overlay is drawn above it. */
class VideoPlayerPlugin : FlutterPlugin {
    private class Player(val entry: TextureRegistry.SurfaceTextureEntry, val surface: Surface, val mp: MediaPlayer)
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
                when (call.method) {
                    "create" -> create(call.argument<String>("path")!!, result)
                    "play" -> { p?.mp?.start(); result.success(null) }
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
            }
        }
    }

    private fun create(path: String, result: MethodChannel.Result) {
        val reg = registry ?: return result.error("video", "no texture registry", null)
        val entry = reg.createSurfaceTexture()
        val surface = Surface(entry.surfaceTexture())
        val mp = MediaPlayer()
        try {
            mp.setDataSource(path)
            mp.setSurface(surface)
            mp.isLooping = false
            mp.setOnPreparedListener {
                entry.surfaceTexture().setDefaultBufferSize(it.videoWidth.coerceAtLeast(1), it.videoHeight.coerceAtLeast(1))
                players[entry.id()] = Player(entry, surface, mp)
                it.seekTo(1)
                result.success(mapOf("id" to entry.id(), "width" to it.videoWidth, "height" to it.videoHeight, "durationMs" to it.duration))
            }
            mp.setOnErrorListener { _, what, extra -> main.post { runCatching { result.error("video", "player error $what/$extra", null) } }; true }
            mp.prepareAsync()
        } catch (e: Exception) {
            mp.release(); surface.release(); entry.release()
            result.error("video", e.message, null)
        }
    }

    private fun thumbs(path: String, count: Int, result: MethodChannel.Result) {
        io.execute {
            val out = ArrayList<String>()
            val mmr = MediaMetadataRetriever()
            try {
                mmr.setDataSource(path)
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
            } catch (_: Exception) {
            } finally { mmr.release() }
            main.post { result.success(out) }
        }
    }

    private fun dispose(id: Long) {
        players.remove(id)?.let { runCatching { it.mp.stop() }; it.mp.release(); it.surface.release(); it.entry.release() }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        players.keys.toList().forEach { dispose(it) }
        channel?.setMethodCallHandler(null)
    }
}
