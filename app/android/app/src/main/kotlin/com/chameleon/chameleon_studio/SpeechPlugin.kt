package com.chameleon.chameleon_studio

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/**
 * On-device speech capture for auto subtitles (Android SpeechRecognizer, offline where the phone supports it,
 * no bundled model). Listens continuously (restarting after each phrase) until stop(); reports
 * speechBegin / speechPartial / speechResult / speechError back to Flutter, which stamps cue times.
 */
class SpeechPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null
    private var ctx: Context? = null
    private var rec: SpeechRecognizer? = null
    private var active = false
    private var lang: String? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        ctx = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "chameleon/speech").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "available" -> result.success(ctx?.let { SpeechRecognizer.isRecognitionAvailable(it) } ?: false)
                    "start" -> { lang = call.argument<String>("lang"); active = true; listen(); result.success(true) }
                    "stop" -> { active = false; rec?.stopListening(); rec?.destroy(); rec = null; result.success(null) }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun send(m: String, a: Any?) = main.post { channel?.invokeMethod(m, a) }

    private fun listen() {
        val c = ctx ?: return
        if (!active) return
        if (rec == null) {
            rec = SpeechRecognizer.createSpeechRecognizer(c).apply {
                setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) {}
                    override fun onBeginningOfSpeech() { send("speechBegin", null) }
                    override fun onRmsChanged(rmsdB: Float) {}
                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {}
                    override fun onError(error: Int) {
                        send("speechError", error)
                        // no match / timeout just means silence: keep listening
                        if (active) main.postDelayed({ listen() }, 250)
                    }
                    override fun onResults(results: Bundle?) {
                        val t = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
                        if (!t.isNullOrBlank()) send("speechResult", t)
                        if (active) main.postDelayed({ listen() }, 100)
                    }
                    override fun onPartialResults(partialResults: Bundle?) {
                        val t = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
                        if (!t.isNullOrBlank()) send("speechPartial", t)
                    }
                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })
            }
        }
        val i = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            lang?.let { putExtra(RecognizerIntent.EXTRA_LANGUAGE, it) }
        }
        runCatching { rec?.startListening(i) }.onFailure { send("speechError", -1) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        active = false; rec?.destroy(); rec = null
        channel?.setMethodCallHandler(null)
    }
}
