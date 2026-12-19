package com.chameleon.chameleon_studio

import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

/** Zero-copy preview: the C++ core renders into a Flutter SurfaceTexture shown by a Texture widget. */
class ChameleonTexturePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var textures: TextureRegistry
    private val surfaces = HashMap<Long, Pair<TextureRegistry.SurfaceTextureEntry, Surface>>()
    private val worker = HandlerThread("cc-preview").apply { start() }
    private val workerHandler = Handler(worker.looper)
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        textures = binding.textureRegistry
        channel = MethodChannel(binding.binaryMessenger, "chameleon/texture")
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "create" -> {
                val entry = textures.createSurfaceTexture()
                entry.surfaceTexture().setDefaultBufferSize(call.argument<Int>("width") ?: 540, call.argument<Int>("height") ?: 960)
                surfaces[entry.id()] = entry to Surface(entry.surfaceTexture())
                result.success(entry.id())
            }
            "render" -> {
                val id = (call.argument<Number>("textureId") ?: -1).toLong()
                val s = surfaces[id] ?: return result.error("no_texture", "unknown texture", null)
                val renderer = (call.argument<Number>("renderer") ?: 0).toLong()
                val document = (call.argument<Number>("document") ?: 0).toLong()
                val width = call.argument<Int>("width") ?: 540
                val height = call.argument<Int>("height") ?: 960
                workerHandler.post {
                    val rc = nativeRender(s.second, renderer, document, width, height)
                    mainHandler.post { result.success(rc) }
                }
            }
            "dispose" -> {
                surfaces.remove((call.argument<Number>("textureId") ?: -1).toLong())?.let { it.second.release(); it.first.release() }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        surfaces.values.forEach { it.second.release(); it.first.release() }
        surfaces.clear()
        worker.quitSafely()
    }

    companion object {
        init { System.loadLibrary("chameleon_jni") }
        @JvmStatic external fun nativeRender(surface: Surface, renderer: Long, document: Long, width: Int, height: Int): Int
    }
}
