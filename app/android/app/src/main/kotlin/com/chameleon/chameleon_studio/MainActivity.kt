package com.chameleon.chameleon_studio

import io.flutter.plugin.common.EventChannel
import kotlin.math.max
import kotlin.math.min
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.content.ContentValues
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaCodec
import android.media.MediaMuxer
import android.media.MediaMetadataRetriever
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/** Native media access: system photo picker (no storage permission on Android 13+), video picker,
 *  poster frames, and saving PNG exports into Pictures/Chameleon via MediaStore. */
class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private var pendingJson: MethodChannel.Result? = null
    private var pendingFont: MethodChannel.Result? = null
    @Volatile private var exportCancel = false
    private var exportBusy = false
    private val exportIo = Executors.newSingleThreadExecutor()
    private var pendingKind = "image"
    private val io = Executors.newSingleThreadExecutor()
    private val savedUris = HashMap<String, Pair<Uri, String>>()
    private var mediaChannelRef: MethodChannel? = null
    private var pendingAuthUrl: String? = null

    private var pendingShared: Map<String, Any>? = null
    private var pendingOpenSaved: String? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        captureAuth(intent)
        captureShare(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureAuth(intent)
        captureShare(intent)
    }

    /** "Share to Chameleon" (ACTION_SEND of images or videos) and taps on the "Export complete" notification. */
    private fun captureShare(i: Intent?) {
        if (i == null) return
        i.getStringExtra(EXTRA_OPEN_SAVED)?.let { saved ->
            i.removeExtra(EXTRA_OPEN_SAVED)
            val hit = savedUris[saved]
            if (hit != null) {
                val send = Intent(Intent.ACTION_SEND).apply { type = hit.second; putExtra(Intent.EXTRA_STREAM, hit.first); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                runCatching { startActivity(Intent.createChooser(send, "Share")) }
            }
            return
        }
        if (i.action != Intent.ACTION_SEND) return
        if ((i.type ?: "").startsWith("text/")) {  // v2.1: a shared link / "Post Title https://..." from any browser, blog or social app
            val text = listOfNotNull(i.getStringExtra(Intent.EXTRA_SUBJECT), i.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString(),
                i.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString()).map { it.trim() }.filter { it.isNotEmpty() }.distinct().joinToString(" ")
            if (text.isEmpty()) return
            i.action = Intent.ACTION_MAIN
            val payload = mapOf<String, Any>("type" to "link", "text" to text.take(4000))
            pendingShared = payload
            mediaChannelRef?.invokeMethod("sharedMedia", payload)
            return
        }
        @Suppress("DEPRECATION")
        val uri = (if (Build.VERSION.SDK_INT >= 33) i.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java) else i.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
            ?: i.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri ?: return
        val mime = i.type ?: contentResolver.getType(uri) ?: ""
        val kind = if (mime.startsWith("video/")) "video" else if (mime.startsWith("image/")) "image" else return
        i.action = Intent.ACTION_MAIN  // consume once (config changes re-deliver the same intent)
        io.execute {
            val r = runCatching { if (kind == "video") importVideo(uri) else importImage(uri) }
            runOnUiThread {
                r.onSuccess { m ->
                    val payload = m + mapOf("type" to kind)
                    android.util.Log.i("ChameleonMedia", "shared " + kind + " -> " + m["path"])
                    pendingShared = payload
                    mediaChannelRef?.invokeMethod("sharedMedia", payload)
                }.onFailure { android.util.Log.w("ChameleonMedia", "share import failed", it) }
            }
        }
    }

    private fun notifier(): NotificationManager {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(EXPORT_CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(EXPORT_CHANNEL, "Exports", NotificationManager.IMPORTANCE_LOW).apply { description = "MP4 export progress" })
        }
        return nm
    }

    @Suppress("DEPRECATION")
    private fun builder(): Notification.Builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, EXPORT_CHANNEL) else Notification.Builder(this)

    private fun notifyProgress(title: String, p: Double) = runCatching {
        notifier().notify(NOTIF_PROGRESS, builder().setSmallIcon(android.R.drawable.stat_sys_upload).setContentTitle(title)
            .setContentText("Exporting " + (p * 100).toInt() + "%").setOnlyAlertOnce(true).setOngoing(true)
            .setProgress(100, (p * 100).toInt(), false).build())
    }

    private fun notifyDone(title: String, saved: String?, error: String?) = runCatching {
        val nm = notifier()
        nm.cancel(NOTIF_PROGRESS)
        val open = Intent(this, MainActivity::class.java).apply { addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP); if (saved != null) putExtra(EXTRA_OPEN_SAVED, saved) }
        val pi = PendingIntent.getActivity(this, (System.currentTimeMillis() % 100000).toInt(), open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        nm.notify(NOTIF_DONE + (System.currentTimeMillis() % 1000).toInt(), builder().setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentTitle(if (error == null) "Export complete — Tap to open/share" else "Export failed")
            .setContentText(if (error == null) title + " · " + (saved ?: "") else error).setAutoCancel(true).setContentIntent(pi).build())
    }

    /** Cover frame: the exact frame at [seconds] (OPTION_CLOSEST, full resolution) fitted like the export,
     *  with the C++ caption/chrome overlay PNG composited on top, saved as a lossless PNG. */
    /** v2.2.1 Wave 3B: the photo rotated / mirrored by the project's bgTransform as a lossless PNG in the cache (or the photo itself). */
    private fun bgTransformedPhoto(photo: String, a: Map<*, *>): String {
        val rot = ((a["bgRotation"] as Number?) ?: 0).toInt(); val fh = a["bgFlipH"] == true; val fv = a["bgFlipV"] == true
        if (rot % 360 == 0 && !fh && !fv) return photo
        val src = BitmapFactory.decodeFile(photo) ?: return photo
        val t = bgTransformBitmap(src, rot, fh, fv)
        val f = File(cacheDir, stamp("bgxf", ".png"))
        FileOutputStream(f).use { t.compress(Bitmap.CompressFormat.PNG, 100, it) }
        if (t !== src) t.recycle()
        src.recycle()
        return f.absolutePath
    }

    private fun coverFrame(a: Map<*, *>): String {
        val path = a["path"] as String
        val seconds = (a["seconds"] as Number).toDouble()
        val outW = (a["width"] as Number).toInt(); val outH = (a["height"] as Number).toInt()
        val crop = FrameCrop.of(a)
        val orig = FrameCrop.origSize(a, outW, outH)
        val canvasW = if (crop.active) orig.first else outW
        val canvasH = if (crop.active) orig.second else outH
        val mmr = MediaMetadataRetriever()
        val frame = try {
            MediaSources.attach(mmr, path, "video clip")
            mmr.getFrameAtTime((seconds * 1_000_000).toLong(), MediaMetadataRetriever.OPTION_CLOSEST) ?: throw IllegalStateException("No frame at that time")
        } finally { mmr.release() }.let { bgTransformBitmap(it, ((a["bgRotation"] as Number?) ?: 0).toInt(), a["bgFlipH"] == true, a["bgFlipV"] == true) }
        val composed = Bitmap.createBitmap(canvasW, canvasH, Bitmap.Config.ARGB_8888)
        val c = Canvas(composed)
        c.drawColor(android.graphics.Color.BLACK)
        val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
        val cover = a["fit"] != "contain"
        val fx = ((a["focusX"] as Number?) ?: 0.5).toFloat(); val fy = ((a["focusY"] as Number?) ?: 0.5).toFloat()
        val s = if (cover) maxOf(canvasW.toFloat() / frame.width, canvasH.toFloat() / frame.height) else minOf(canvasW.toFloat() / frame.width, canvasH.toFloat() / frame.height)
        val dw = frame.width * s; val dh = frame.height * s
        val dx = if (cover) (canvasW - dw) * fx else (canvasW - dw) / 2; val dy = if (cover) (canvasH - dh) * fy else (canvasH - dh) / 2
        c.drawBitmap(frame, null, RectF(dx, dy, dx + dw, dy + dh), paint)
        (a["overlay"] as String?)?.let { op -> BitmapFactory.decodeFile(op)?.let { ov -> c.drawBitmap(ov, null, RectF(0f, 0f, canvasW.toFloat(), canvasH.toFloat()), paint) } }
        val out = if (!crop.active) composed else {
            val x = (crop.left * canvasW).toInt().coerceIn(0, canvasW - 1)
            val y = (crop.top * canvasH).toInt().coerceIn(0, canvasH - 1)
            val cw = ((crop.right * canvasW).toInt() - x).coerceIn(1, canvasW - x)
            val ch = ((crop.bottom * canvasH).toInt() - y).coerceIn(1, canvasH - y)
            val cut = Bitmap.createBitmap(composed, x, y, cw, ch)
            if (cut.width == outW && cut.height == outH) cut else Bitmap.createScaledBitmap(cut, outW, outH, true)
        }
        val tmp = File(cacheDir, stamp("cover", ".png"))
        FileOutputStream(tmp).use { out.compress(Bitmap.CompressFormat.PNG, 100, it) }
        return savePng(tmp.absolutePath, a["name"] as String)
    }

    /** chameleon://auth/callback#access_token=... from magic link or Google sign-in in the system browser. */
    private fun captureAuth(i: Intent?) {
        val d = i?.data ?: return
        if (d.scheme != "chameleon") return
        pendingAuthUrl = d.toString()
        mediaChannelRef?.invokeMethod("authCallback", d.toString())
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        MediaSources.init(this)
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(ChameleonTexturePlugin())
        flutterEngine.plugins.add(VideoPlayerPlugin())
        flutterEngine.plugins.add(WhisperPlugin())  // on-device whisper.cpp Auto-caption (no microphone)
        setupVoiceover(flutterEngine)
        val mediaChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "chameleon/media")
        mediaChannelRef = mediaChannel
        mediaChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickImage" -> pick("image", result)
                "pickVideo" -> pick("video", result)
                "pickLogo" -> pick("logo", result)
                "pickQuote" -> pick("quote", result)
                "pickAudio" -> pick("audio", result)
                "pickText" -> {
                    if (pendingJson != null) { result.error("busy", "picker already open", null) } else {
                        pendingJson = result
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply { addCategory(Intent.CATEGORY_OPENABLE); type = "*/*"
                            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/x-subrip", "text/plain", "text/*", "application/octet-stream")) }, REQ_JSON)
                    }
                }
                "share" -> {
                    val key = call.argument<String>("saved") ?: ""
                    val hit = savedUris[key]
                    if (hit == null) { result.error("share", "Nothing to share yet", null) } else {
                        val send = Intent(Intent.ACTION_SEND).apply { type = hit.second; putExtra(Intent.EXTRA_STREAM, hit.first); addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                        startActivity(Intent.createChooser(send, "Share"))
                        result.success(true)
                    }
                }
                "openUrl" -> {
                    runCatching { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")!!)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                        .fold({ result.success(true) }, { result.error("open", it.message, null) })
                }
                "consumeAuthUrl" -> { result.success(pendingAuthUrl); pendingAuthUrl = null }
                "consumeShared" -> { result.success(pendingShared); pendingShared = null }
                "requestNotifications" -> {
                    if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIF)
                        result.success(false)
                    } else result.success(true)
                }
                "shareMany" -> {
                    val keys = call.argument<List<String>>("saved") ?: emptyList()
                    val hits = keys.mapNotNull { savedUris[it] }
                    if (hits.isEmpty()) { result.error("share", "Nothing to share yet", null) } else {
                        val send = if (hits.size == 1) Intent(Intent.ACTION_SEND).apply { type = hits[0].second; putExtra(Intent.EXTRA_STREAM, hits[0].first) }
                            else Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                                type = if (hits.all { it.second == hits[0].second }) hits[0].second else "*/*"
                                putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(hits.map { it.first }))
                            }
                        send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        startActivity(Intent.createChooser(send, "Share"))
                        result.success(true)
                    }
                }
                "coverFrame" -> io.execute {
                    val r = runCatching { coverFrame(call.arguments as Map<*, *>) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("cover", it.message, null) }) }
                }
                "videoFrame" -> io.execute {
                    val r = runCatching { posterFrame(call.argument<String>("path")!!, (call.argument<Number>("seconds") ?: 0).toDouble()) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("frame", it.message, null) }) }
                }
                "savePng" -> io.execute {
                    val r = runCatching { savePng(call.argument<String>("path")!!, call.argument<String>("name")!!) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("save", it.message, null) }) }
                }
                "saveJpeg" -> io.execute {
                    val r = runCatching { saveJpeg(call.argument<String>("path")!!, call.argument<String>("name")!!, (call.argument<Number>("quality") ?: 92).toInt(), (call.argument<Number>("background") ?: 0xFFFFFFFF).toLong().toInt()) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("save", it.message, null) }) }
                }
                "probeVideo" -> io.execute {
                    val r = runCatching { probeVideo(call.argument<String>("path")!!) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("probe", it.message, null) }) }
                }
                "exportSlideshow" -> {
                    if (exportBusy) { result.error("busy", "an export is already running", null) } else {
                        exportBusy = true; exportCancel = false
                        val a = call.arguments as Map<*, *>
                        exportIo.execute {
                            val nameHint = (a["name"] as String?)?.takeIf { it.isNotBlank() } ?: ("chameleon_carousel_" + System.currentTimeMillis() + ".mp4")
                            val sink = openVideoSink(nameHint)
                            val out = sink.file ?: File(cacheDir, stamp("slideshow", ".mp4"))
                            var last = -1
                            val r = runCatching {
                                fun d(k: String, def: Double) = ((a[k] as Number?) ?: def).toDouble()
                                val info = SlideshowExporter(
                                    slides = (a["slides"] as List<*>).map { it as String }, outPath = out.absolutePath,
                                    outW = (a["width"] as Number).toInt(), outH = (a["height"] as Number).toInt(),
                                    secondsPerSlide = d("secondsPerSlide", 3.0), transition = (a["transition"] as String?) ?: "crossfade",
                                    transitionMs = ((a["transitionMs"] as Number?) ?: 500).toInt(),
                                    progress = { p -> val pc = (p * 100).toInt(); if (pc != last) { last = pc; runOnUiThread { mediaChannel.invokeMethod("exportProgress", p) } } },
                                    cancelled = { exportCancel },
                                    bitrate = ((a["bitrate"] as Number?) ?: 0).toInt(),
                                    bgAudio = MediaSources.present(a["bgAudio"] as String?), bgVolume = d("bgVolume", 0.6),
                                    fadeInSec = d("fadeIn", 0.0), fadeOutSec = d("fadeOut", 0.0),
                                    overlayRasters = OverlayRaster.list(a),
                                    outFd = sink.pfd?.fileDescriptor,
                                ).run()
                                val bytes = videoSinkBytes(sink, out)
                                val saved = finishVideoSink(sink, out, nameHint)
                                info + mapOf("saved" to saved, "bytes" to bytes, "cachePath" to out.absolutePath)
                            }
                            runOnUiThread {
                                exportBusy = false
                                r.fold({ result.success(it) }, { e ->
                                    abortVideoSink(sink, out)
                                    if (e is VideoExporter.Cancelled) result.error("cancelled", "Export cancelled", null) else result.error("export", e.message ?: e.toString(), null)
                                })
                            }
                        }
                    }
                }
                "pickJson" -> {
                    if (pendingJson != null) { result.error("busy", "picker already open", null) } else {
                        pendingJson = result
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply { addCategory(Intent.CATEGORY_OPENABLE); type = "*/*"
                            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "application/octet-stream", "text/plain")) }, REQ_JSON)
                    }
                }
                "cancelExport" -> { exportCancel = true; result.success(null) }
                "exportVideo" -> {
                    if (exportBusy) { result.error("busy", "an export is already running", null) } else {
                        exportBusy = true; exportCancel = false
                        val a = call.arguments as Map<*, *>
                        val notify = a["notify"] == true
                        val notifyTitle = (a["title"] as String?) ?: "Chameleon export"
                        exportIo.execute {
                            val nameHint = (a["name"] as String?)?.takeIf { it.isNotBlank() } ?: ("chameleon_" + System.currentTimeMillis() + ".mp4")
                            val sink = openVideoSink(nameHint)
                            val out = sink.file ?: File(cacheDir, stamp("export", ".mp4"))
                            var last = -1
                            val r = runCatching {
                                fun d(k: String, def: Double) = ((a[k] as Number?) ?: def).toDouble()
                                val segs = (a["segments"] as List<*>?)?.mapNotNull { m -> (m as? Map<*, *>)?.let { Segment((it["path"] as String?) ?: "", ((it["startMs"] as Number).toLong()) * 1000, ((it["endMs"] as Number).toLong()) * 1000, ((it["volume"] as Number?) ?: 1.0).toDouble().coerceIn(0.0, 2.0)) } }
                                    ?.takeIf { it.isNotEmpty() }
                                    ?: listOf(Segment((a["src"] as String?) ?: "", (d("trimStart", 0.0) * 1_000_000).toLong(), (d("trimEnd", 0.0) * 1_000_000).toLong()))
                                val cues = (a["subtitles"] as List<*>?)?.mapNotNull { m -> (m as? Map<*, *>)?.let {
                                    val words = (it["words"] as List<*>?)?.mapNotNull { x -> (x as? Map<*, *>)?.let { wd -> Word((wd["text"] as String?) ?: "", (wd["startMs"] as Number).toLong(), (wd["endMs"] as Number).toLong()) } } ?: emptyList()
                                    Cue((it["startMs"] as Number).toLong(), (it["endMs"] as Number).toLong(), (it["text"] as String?) ?: "", words) } } ?: emptyList()
                                val tk = (a["ticker"] as Map<*, *>?)?.let { t ->
                                    val items = (t["items"] as List<*>?)?.mapNotNull { it as? String }?.filter { it.isNotBlank() } ?: emptyList()
                                    if (items.isEmpty() && ((t["label"] as String?) ?: "").isBlank()) null
                                    else Ticker(items, (t["speed"] as String?) ?: "normal", Wave2Graphics.parseColor(t["bgColor"] as String?, Color.rgb(217, 45, 32)),
                                        Wave2Graphics.parseColor(t["textColor"] as String?, Color.WHITE), (t["label"] as String?) ?: "")
                                }
                                val lts = (a["lowerThirds"] as List<*>?)?.mapNotNull { m -> (m as? Map<*, *>)?.let {
                                    LowerThird((it["name"] as String?) ?: "", (it["role"] as String?) ?: "", (it["startMs"] as Number).toLong(), (it["endMs"] as Number).toLong(),
                                        Wave2Graphics.parseColor(it["accentColor"] as String?, Color.rgb(217, 45, 32)), it["position"] == "right") } } ?: emptyList()
                                val info = VideoExporter(
                                    segments = segs, overlayPng = a["overlay"] as String?, outPath = out.absolutePath,
                                    outW = (a["width"] as Number).toInt(), outH = (a["height"] as Number).toInt(),
                                    fitCover = a["fit"] != "contain", focusX = d("focusX", 0.5).toFloat(), focusY = d("focusY", 0.5).toFloat(),
                                    withAudio = a["audio"] != false,
                                    progress = { p -> val pc = (p * 100).toInt(); if (pc != last) { last = pc; if (notify) notifyProgress(notifyTitle, p); runOnUiThread { mediaChannel.invokeMethod("exportProgress", p) } } },
                                    cancelled = { exportCancel },
                                    bitrate = ((a["bitrate"] as Number?) ?: 0).toInt(),
                                    speed = d("speed", 1.0), clipVolume = d("clipVolume", 1.0), fadeInSec = d("fadeIn", 0.0), fadeOutSec = d("fadeOut", 0.0),
                                    bgAudio = MediaSources.present(a["bgAudio"] as String?), bgVolume = d("bgVolume", 0.25),
                                    layers = (a["layers"] as List<*>?)?.map { it as String }, layerW = ((a["layerW"] as Number?) ?: 0).toInt(), layerH = ((a["layerH"] as Number?) ?: 0).toInt(),
                                    animation = (a["animation"] as String?) ?: "none",
                                    cues = cues, subStyle = (a["subStyle"] as String?) ?: "boxed", subSize = d("subSize", 1.0), subY = d("subY", 0.82),
                                    wordHighlight = (a["wordHighlight"] as String?) ?: "off",
                                    highlightColor = Wave2Graphics.parseColor(a["wordHighlightColor"] as String?, Color.rgb(255, 214, 10)),
                                    ticker = tk, lowerThirds = lts,
                                    blurBg = a["blurBg"] == true, blurRadius = d("blurRadius", 0.5),
                                    grade = GradeParams.of(a["grade"] as Map<*, *>?), boxes = PrivacyBoxParam.list(a["privacyBoxes"] as List<*>?),
                                    transition = (a["transition"] as String?) ?: "none", transitionMs = ((a["transitionMs"] as Number?) ?: 400).toInt(),
                                    voiceover = parseVoiceovers(a).firstOrNull(),
                                    voiceovers = parseVoiceovers(a),
                                    autoDuck = a["autoDuck"] == true, duckDb = d("duckDb", -12.0).coerceIn(-24.0, 0.0),
                                    audioCleanup = a["audioCleanup"] == true,
                                    waveform = WaveformParams.of(a["waveform"] as Map<*, *>?),
                                    bgRotation = ((a["bgRotation"] as Number?) ?: 0).toInt(), bgFlipH = a["bgFlipH"] == true, bgFlipV = a["bgFlipV"] == true,
                                    timedLayers = TimedLayer.list(a["timedLayers"] as List<*>?),
                                    stinger = StingerParams.from(a),
                                    freezes = (a["freezeFrames"] as List<*>?)?.mapNotNull { f -> (f as? Map<*, *>)?.let { Freeze(((it["atMs"] as Number?) ?: 0).toLong(), ((it["durationMs"] as Number?) ?: 2500).toLong().coerceIn(1000, 5000), (it["callout"] as String?) ?: "") } } ?: emptyList(),
                                    crop = FrameCrop.of(a),
                                    origW = FrameCrop.origSize(a, (a["width"] as Number).toInt(), (a["height"] as Number).toInt()).first,
                                    origH = FrameCrop.origSize(a, (a["width"] as Number).toInt(), (a["height"] as Number).toInt()).second,
                                    overlayRaster = OverlayRaster.of(a),
                                    outFd = sink.pfd?.fileDescriptor,
                                    layerRaster = OverlayRaster.layersOf(a),
                                ).run()
                                val bytes = videoSinkBytes(sink, out)
                                val saved = finishVideoSink(sink, out, nameHint)
                                info + mapOf("saved" to saved, "bytes" to bytes, "cachePath" to out.absolutePath)
                            }
                            if (notify) notifyDone(notifyTitle, r.getOrNull()?.get("saved") as String?, r.exceptionOrNull()?.let { if (it is VideoExporter.Cancelled) "Export cancelled" else (it.message ?: it.toString()) })
                            runOnUiThread {
                                exportBusy = false
                                r.fold({ result.success(it) }, { e ->
                                    abortVideoSink(sink, out)
                                    if (e is VideoExporter.Cancelled) result.error("cancelled", "Export cancelled", null) else result.error("export", e.message ?: e.toString(), null)
                                })
                            }
                        }
                    }
                }
                "exportPhotoVideo" -> {
                    if (exportBusy) { result.error("busy", "an export is already running", null) } else {
                        exportBusy = true; exportCancel = false
                        val a = call.arguments as Map<*, *>
                        exportIo.execute {
                            val nameHint = (a["name"] as String?)?.takeIf { it.isNotBlank() } ?: ("chameleon_reel_" + System.currentTimeMillis() + ".mp4")
                            val sink = openVideoSink(nameHint)
                            val out = sink.file ?: File(cacheDir, stamp("reel", ".mp4"))
                            var last = -1
                            val r = runCatching {
                                fun d(k: String, def: Double) = ((a[k] as Number?) ?: def).toDouble()
                                val info = PhotoVideoExporter(
                                    photo = bgTransformedPhoto(a["photo"] as String, a), overlayPng = a["overlay"] as String?, outPath = out.absolutePath,
                                    outW = (a["width"] as Number).toInt(), outH = (a["height"] as Number).toInt(),
                                    fitCover = a["fit"] != "contain", focusX = d("focusX", 0.5).toFloat(), focusY = d("focusY", 0.5).toFloat(),
                                    style = (a["style"] as String?) ?: "zoomInOut", durationSec = d("durationSec", 8.0),
                                    progress = { p -> val pc = (p * 100).toInt(); if (pc != last) { last = pc; runOnUiThread { mediaChannel.invokeMethod("exportProgress", p) } } },
                                    cancelled = { exportCancel },
                                    bitrate = ((a["bitrate"] as Number?) ?: 0).toInt(),
                                    bgAudio = MediaSources.present(a["bgAudio"] as String?), bgVolume = d("bgVolume", 0.25), fadeOutSec = d("fadeOut", 0.0),
                                    grade = GradeParams.of(a["grade"] as Map<*, *>?), boxes = PrivacyBoxParam.list(a["privacyBoxes"] as List<*>?), scrim = a["scrim"] == true,
                                    layers = (a["layers"] as List<*>?)?.map { it as String }, layerW = ((a["layerW"] as Number?) ?: 0).toInt(), layerH = ((a["layerH"] as Number?) ?: 0).toInt(),
                                    animation = (a["animation"] as String?) ?: "none",
                                    waveform = WaveformParams.of(a["waveform"] as Map<*, *>?),
                                    timedLayers = TimedLayer.list(a["timedLayers"] as List<*>?),
                                    stinger = StingerParams.from(a),
                                    crop = FrameCrop.of(a),
                                    origW = FrameCrop.origSize(a, (a["width"] as Number).toInt(), (a["height"] as Number).toInt()).first,
                                    origH = FrameCrop.origSize(a, (a["width"] as Number).toInt(), (a["height"] as Number).toInt()).second,
                                    overlayRaster = OverlayRaster.of(a),
                                    outFd = sink.pfd?.fileDescriptor,
                                ).run()
                                val bytes = videoSinkBytes(sink, out)
                                val saved = finishVideoSink(sink, out, nameHint)
                                info + mapOf("saved" to saved, "bytes" to bytes, "cachePath" to out.absolutePath)
                            }
                            runOnUiThread {
                                exportBusy = false
                                r.fold({ result.success(it) }, { e ->
                                    abortVideoSink(sink, out)
                                    if (e is VideoExporter.Cancelled) result.error("cancelled", "Export cancelled", null) else result.error("export", e.message ?: e.toString(), null)
                                })
                            }
                        }
                    }
                }
                "analyzeLoudness" -> {
                    // v2.2.2 Wave 3C: per-segment RMS dBFS envelope for auto silence removal
                    val a = call.arguments as Map<*, *>
                    exportIo.execute {
                        val r = runCatching {
                            val win = ((a["windowMs"] as Number?) ?: 20).toInt()
                            (a["segments"] as List<*>).map { m -> val g = m as Map<*, *>
                                SilenceDetector.levels((g["path"] as String?) ?: "", (g["startMs"] as Number).toLong(), (g["endMs"] as Number).toLong(), win).toList() }
                        }
                        runOnUiThread { r.fold({ result.success(mapOf("levels" to it)) }, { e -> result.error("analyze", e.message ?: e.toString(), null) }) }
                    }
                }
                "extractAudio" -> {
                    if (exportBusy) { result.error("busy", "an export is already running", null) } else {
                        exportBusy = true; exportCancel = false
                        val a = call.arguments as Map<*, *>
                        exportIo.execute {
                            val wavFmt = a["format"] == "wav"
                            val out = File(cacheDir, stamp("audio", if (wavFmt) ".wav" else ".m4a"))
                            val r = runCatching {
                                fun d(k: String, def: Double) = ((a[k] as Number?) ?: def).toDouble()
                                val segs = (a["segments"] as List<*>?)?.mapNotNull { m -> (m as? Map<*, *>)?.let { Segment((it["path"] as String?) ?: "", ((it["startMs"] as Number).toLong()) * 1000, ((it["endMs"] as Number).toLong()) * 1000, ((it["volume"] as Number?) ?: 1.0).toDouble().coerceIn(0.0, 2.0)) } }
                                    ?.takeIf { it.isNotEmpty() } ?: throw IllegalStateException("Choose a video first")
                                for (sg in segs) MediaSources.requireReadable(sg.path, "video clip")
                                val speed = d("speed", 1.0)
                                val freezes = (a["freezeFrames"] as List<*>?)?.mapNotNull { f -> (f as? Map<*, *>)?.let { ((((it["atMs"] as Number?) ?: 0).toDouble() * 1000.0 / speed).toLong()) to (((it["durationMs"] as Number?) ?: 2500).toLong().coerceIn(1000, 5000) * 1000) } } ?: emptyList()
                                val vos = parseVoiceovers(a)
                                val mix = AudioMixer(segs, speed, d("clipVolume", 1.0), d("fadeIn", 0.0), d("fadeOut", 0.0), MediaSources.present(a["bgAudio"] as String?), d("bgVolume", 0.25), { exportCancel },
                                    freezes, voiceover = vos.firstOrNull(), voiceovers = vos, autoDuck = a["autoDuck"] == true, duckDb = d("duckDb", -12.0).coerceIn(-24.0, 0.0), cleanup = a["audioCleanup"] == true,
                                    wavPath = if (wavFmt) out.absolutePath else null) { p -> runOnUiThread { mediaChannel.invokeMethod("exportProgress", p) } }.run()
                                    ?: throw IllegalStateException("This clip has no audio to extract")
                                if (!wavFmt) {
                                    val mux = MediaMuxer(out.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                                    try {
                                        val t = mux.addTrack(mix.format); mux.start()
                                        val info = MediaCodec.BufferInfo()
                                        for (pk in mix.packets) { info.set(0, pk.data.size, pk.ptsUs, pk.flags); mux.writeSampleData(t, java.nio.ByteBuffer.wrap(pk.data), info) }
                                        mux.stop()
                                    } finally { mux.release() }
                                }
                                val base = (a["name"] as String?)?.takeIf { it.isNotBlank() } ?: ("chameleon_audio_" + System.currentTimeMillis())
                                val saved = saveAudio(out, base + if (wavFmt) ".wav" else ".m4a", if (wavFmt) "audio/wav" else "audio/mp4")
                                val durMs = (segs.sumOf { (it.endUs - it.startUs) / speed } / 1000 + freezes.sumOf { it.second } / 1000).toLong()
                                mapOf("saved" to saved, "bytes" to out.length(), "durationMs" to durMs, "format" to (if (wavFmt) "wav" else "m4a"))
                            }
                            runOnUiThread {
                                exportBusy = false
                                out.delete()
                                r.fold({ result.success(it) }, { e -> if (e is VideoExporter.Cancelled) result.error("cancelled", "Export cancelled", null) else result.error("export", e.message ?: e.toString(), null) })
                            }
                        }
                    }
                }
                "pickFont" -> {
                    if (pendingFont != null) { result.error("busy", "picker already open", null) } else {
                        pendingFont = result
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply { addCategory(Intent.CATEGORY_OPENABLE); type = "*/*"
                            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("font/ttf", "font/otf", "font/sfnt", "application/x-font-ttf", "application/x-font-otf", "application/font-sfnt", "application/vnd.ms-opentype", "application/octet-stream")) }, REQ_FONT)
                    }
                }
                "deleteFont" -> {
                    val path = call.argument<String>("path") ?: ""
                    val dir = File(filesDir, "custom-fonts").canonicalPath
                    val f = File(path)
                    result.success(f.canonicalPath.startsWith(dir + File.separator) && f.delete())
                }
                "saveText" -> io.execute {
                    val r = runCatching { saveText(call.argument<String>("text")!!, call.argument<String>("name")!!, call.argument<String>("mime") ?: "application/x-subrip") }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("save", it.message, null) }) }
                }
                "saveJson" -> io.execute {
                    val r = runCatching { saveJson(call.argument<String>("json")!!, call.argument<String>("name")!!) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("save", it.message, null) }) }
                }
                else -> result.notImplemented()
            }
        }
    }

    // ---------------------------------------------------------------- Wave 2 Phase D: voiceover + waveform preview
    private var voRecorder: VoiceoverRecorder? = null
    private var voSink: EventChannel.EventSink? = null
    private var voPermResult: MethodChannel.Result? = null
    private var voPreview: android.media.MediaPlayer? = null
    private val voSync = VoiceoverPreview()

    private fun parseVoiceover(vo: Map<*, *>?): VoiceoverParams? {
        val path = MediaSources.present(vo?.get("path") as String?)?.takeIf { File(it).isFile && File(it).length() > 0 } ?: return null
        val inMs = ((vo?.get("inMs") as Number?) ?: 0).toLong()
        val outMs = ((vo?.get("outMs") as Number?) ?: 0).toLong()
        return VoiceoverParams(
            path,
            ((vo?.get("startOutMs") as Number?) ?: 0).toLong() * 1000,
            ((vo?.get("durationMs") as Number?) ?: 0).toLong() * 1000,
            ((vo?.get("volume") as Number?) ?: 1.0).toDouble().coerceIn(0.0, 2.0),
            ((vo?.get("originalVolume") as Number?) ?: 1.0).toDouble().coerceIn(0.0, 1.0),
            inMs * 1000,
            if (outMs > inMs) outMs * 1000 else 0,
        )
    }

    private fun parseVoiceovers(a: Map<*, *>): List<VoiceoverParams> {
        val many = (a["voiceovers"] as List<*>?)?.mapNotNull { parseVoiceover(it as? Map<*, *>) } ?: emptyList()
        if (many.isNotEmpty()) return many
        return listOfNotNull(parseVoiceover(a["voiceover"] as Map<*, *>?))
    }

    private fun setupVoiceover(engine: FlutterEngine) {
        EventChannel(engine.dartExecutor.binaryMessenger, "chameleon/voiceover/levels").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { voSink = events }
            override fun onCancel(arguments: Any?) { voSink = null }
        })
        MethodChannel(engine.dartExecutor.binaryMessenger, "chameleon/voiceover").setMethodCallHandler { call, result ->
            when (call.method) {
                // RECORD_AUDIO is asked for here, only when the user taps Record Voiceover (never on launch)
                "requestPermission" -> {
                    if (checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == android.content.pm.PackageManager.PERMISSION_GRANTED) result.success(true)
                    else if (voPermResult != null) result.error("busy", "permission prompt already open", null)
                    else { voPermResult = result; requestPermissions(arrayOf(android.Manifest.permission.RECORD_AUDIO), REQ_MIC) }
                }
                "start" -> runCatching {
                    val rec = VoiceoverRecorder(File(filesDir, "voiceovers")) { level, ms -> voSink?.success(mapOf("level" to level, "ms" to ms)) }
                    voRecorder = rec; rec.start()
                }.fold({ result.success(it) }, { result.error("record", it.message, null) })
                "stop" -> { val r = runCatching { voRecorder?.stop() }; voRecorder = null; r.fold({ result.success(it) }, { result.error("record", it.message, null) }) }
                "cancel" -> { runCatching { voRecorder?.cancel() }; voRecorder = null; result.success(null) }
                "delete" -> {
                    val f = File(call.argument<String>("path") ?: "")
                    val dir = File(filesDir, "voiceovers").canonicalPath
                    result.success(f.canonicalPath.startsWith(dir + File.separator) && f.delete())
                }
                "preview" -> runCatching {
                    voPreview?.release()
                    voPreview = android.media.MediaPlayer().apply { setDataSource(call.argument<String>("path")!!); prepare(); start(); setOnCompletionListener { it.release(); if (voPreview === it) voPreview = null } }
                }.fold({ result.success(true) }, { result.error("preview", it.message, null) })
                "stopPreview" -> { runCatching { voPreview?.release() }; voPreview = null; voSync.stop(); result.success(null) }
                "syncPreview" -> runCatching {
                    val clips = VoiceoverPreview.parse(call.argument<List<*>>("clips"))
                    voSync.sync(
                        clips,
                        (call.argument<Number>("timelineMs") ?: 0).toInt(),
                        call.argument<Boolean>("playing") == true,
                        (call.argument<Number>("speed") ?: 1).toDouble(),
                        call.argument<Boolean>("muted") == true,
                    )
                }.fold({ result.success(null) }, { result.error("preview", it.message, null) })
                "stopSync" -> { voSync.stop(); result.success(null) }
                "waveformEnvelope" -> io.execute {
                    val r = runCatching { waveformEnvelope(call.arguments as Map<*, *>) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("envelope", it.message, null) }) }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Preview levels: clip audio of the edit (timeline order, 1x) at 15 fps x 28 bars, via the C++ analyzer. */
    private fun waveformEnvelope(a: Map<*, *>): FloatArray {
        val segs = (a["segments"] as List<*>?)?.mapNotNull { (it as? Map<*, *>)?.let { s -> Segment(s["path"] as String, (s["startMs"] as Number).toLong() * 1000, (s["endMs"] as Number).toLong() * 1000) } } ?: emptyList()
        val fps = ((a["fps"] as Number?) ?: 15).toInt().coerceIn(5, 30)
        val rate = 11025
        val total = segs.sumOf { (it.endUs - it.startUs) * rate / 1_000_000 }.coerceAtMost(rate * 600L).toInt()
        val mono = FloatArray(max(1, total))
        var off = 0
        val buf = FloatArray(4096 * 2)
        for (s in segs) {
            val want = ((s.endUs - s.startUs) * rate / 1_000_000).toInt()
            val src = runCatching { PcmSource.open(s.path, s.startUs, s.endUs, AudioMixer.RATE.toDouble() / rate, false, "clip audio") }.getOrNull()
            var done = 0
            try {
                while (src != null && done < want && off < total) {
                    val n = src.read(buf, min(4096, want - done))
                    if (n <= 0) break
                    for (i in 0 until n) if (off + i < total) mono[off + i] = (buf[i * 2] + buf[i * 2 + 1]) * 0.5f
                    done += n; off += n
                }
            } finally { src?.release() }
            off = min(total, off + (want - done)).coerceAtLeast(off)
        }
        return NativeAudio.envelope(mono, total, rate, fps) ?: AudioDsp.envelope(mono, total, rate, fps)
    }

    private class VideoSink(val uri: Uri?, val pfd: android.os.ParcelFileDescriptor?, val file: File?, val key: String)

    private fun openVideoSink(name: String): VideoSink {
        if (Build.VERSION.SDK_INT < 26) return VideoSink(null, null, File(cacheDir, stamp("export", ".mp4")), "")
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, name)
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/Chameleon")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values) ?: return VideoSink(null, null, File(cacheDir, stamp("export", ".mp4")), "")
        val pfd = contentResolver.openFileDescriptor(uri, "rw")
        if (pfd == null) {
            runCatching { contentResolver.delete(uri, null, null) }
            return VideoSink(null, null, File(cacheDir, stamp("export", ".mp4")), "")
        }
        return VideoSink(uri, pfd, null, "Movies/Chameleon/" + name)
    }

    private fun videoSinkBytes(sink: VideoSink, fallback: File): Long {
        val fromFd = sink.pfd?.statSize ?: -1L
        if (fromFd > 0) return fromFd
        sink.uri?.let { uri ->
            contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val n = c.getLong(0)
                    if (n > 0) return n
                }
            }
        }
        return sink.file?.length() ?: fallback.length()
    }

    private fun finishVideoSink(sink: VideoSink, fallback: File, name: String): String {
        sink.pfd?.close()
        if (sink.uri != null) {
            if (Build.VERSION.SDK_INT >= 29) {
                val values = ContentValues(); values.put(MediaStore.Video.Media.IS_PENDING, 0)
                contentResolver.update(sink.uri, values, null, null)
            }
            savedUris[sink.key] = sink.uri to "video/mp4"
            return sink.key
        }
        return saveVideo(fallback, name)
    }

    private fun abortVideoSink(sink: VideoSink, fallback: File) {
        runCatching { sink.pfd?.close() }
        sink.uri?.let { runCatching { contentResolver.delete(it, null, null) } }
        fallback.delete()
        sink.file?.delete()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_MIC) {
            val ok = grantResults.isNotEmpty() && grantResults[0] == android.content.pm.PackageManager.PERMISSION_GRANTED
            voPermResult?.success(ok); voPermResult = null
        }
    }

    private fun saveVideo(file: File, name: String): String {
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, name)
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/Chameleon")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values) ?: throw IllegalStateException("MediaStore refused the video")
        contentResolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out) } }
        if (Build.VERSION.SDK_INT >= 29) { values.clear(); values.put(MediaStore.Video.Media.IS_PENDING, 0); contentResolver.update(uri, values, null, null) }
        savedUris["Movies/Chameleon/" + name] = uri to "video/mp4"
        return "Movies/Chameleon/" + name
    }

    /** v2.2.2 Extract audio: M4A / WAV into Music/Chameleon, registered for one-tap share. */
    private fun saveAudio(file: File, name: String, mime: String): String {
        val values = ContentValues().apply {
            put(MediaStore.Audio.Media.DISPLAY_NAME, name)
            put(MediaStore.Audio.Media.MIME_TYPE, mime)
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Audio.Media.RELATIVE_PATH, Environment.DIRECTORY_MUSIC + "/Chameleon")
                put(MediaStore.Audio.Media.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values) ?: throw IllegalStateException("MediaStore refused the audio")
        contentResolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out) } }
        if (Build.VERSION.SDK_INT >= 29) { values.clear(); values.put(MediaStore.Audio.Media.IS_PENDING, 0); contentResolver.update(uri, values, null, null) }
        savedUris["Music/Chameleon/" + name] = uri to mime
        return "Music/Chameleon/" + name
    }

    /** Text export (.srt subtitles) into Download/Chameleon, registered for one-tap share. */
    private fun saveText(text: String, name: String, mime: String): String {
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            if (Build.VERSION.SDK_INT >= 29) put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Chameleon")
        }
        val uri = contentResolver.insert(if (Build.VERSION.SDK_INT >= 29) MediaStore.Downloads.EXTERNAL_CONTENT_URI else MediaStore.Files.getContentUri("external"), values) ?: throw IllegalStateException("MediaStore refused the file")
        contentResolver.openOutputStream(uri)!!.use { it.write(text.toByteArray(Charsets.UTF_8)) }
        val key = "Download/Chameleon/" + name
        savedUris[key] = uri to "text/plain"
        return key
    }

    /** Copies a picked .ttf/.otf into filesDir/custom-fonts after checking its sfnt signature. */
    private fun importFont(uri: Uri): Map<String, Any> {
        var name = "font.ttf"
        runCatching { contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) name = c.getString(0) ?: name } }
        val bytes = contentResolver.openInputStream(uri)!!.use { it.readBytes() }
        if (bytes.size < 12 || bytes.size > 30 * 1024 * 1024) throw IllegalStateException("That file is not a font")
        val sig = ((bytes[0].toInt() and 0xff) shl 24) or ((bytes[1].toInt() and 0xff) shl 16) or ((bytes[2].toInt() and 0xff) shl 8) or (bytes[3].toInt() and 0xff)
        val ok = sig == 0x00010000 || sig == 0x4F54544F || sig == 0x74727565 || sig == 0x74746366  // TrueType, OTTO, true, ttcf
        if (!ok) throw IllegalStateException("Choose a TrueType (.ttf) or OpenType (.otf) font")
        val dir = File(filesDir, "custom-fonts").apply { mkdirs() }
        val out = File(dir, stamp("font", if (sig == 0x4F54544F) ".otf" else ".ttf"))
        FileOutputStream(out).use { it.write(bytes) }
        return mapOf("path" to out.absolutePath, "name" to name.substringBeforeLast('.'), "bytes" to bytes.size)
    }

    private fun saveJson(json: String, name: String): String {
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, "application/json")
            if (Build.VERSION.SDK_INT >= 29) put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Chameleon")
        }
        val uri = contentResolver.insert(if (Build.VERSION.SDK_INT >= 29) MediaStore.Downloads.EXTERNAL_CONTENT_URI else MediaStore.Files.getContentUri("external"), values) ?: throw IllegalStateException("MediaStore refused the file")
        contentResolver.openOutputStream(uri)!!.use { it.write(json.toByteArray()) }
        return "Download/Chameleon/" + name
    }

    private fun stamp(prefix: String, ext: String) = prefix + "_" + System.currentTimeMillis() + ext

    private fun pick(kind: String, result: MethodChannel.Result) {
        if (pending != null) { result.error("busy", "picker already open", null); return }
        pending = result
        pendingKind = kind
        val mime = if (kind == "video") "video/*" else if (kind == "audio") "audio/*" else "image/*"
        // Single selection is the photo picker default; the clipData fallback below covers pickers that still return a ClipData.
        val intent = if (kind == "audio") {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply { addCategory(Intent.CATEGORY_OPENABLE); type = "audio/*" }
        } else if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).apply { type = mime }
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply { addCategory(Intent.CATEGORY_OPENABLE); type = mime }
        }
        startActivityForResult(intent, REQ_PICK)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_FONT) {
            val res = pendingFont ?: return
            pendingFont = null
            val u = data?.data
            if (resultCode != Activity.RESULT_OK || u == null) { res.success(null); return }
            io.execute {
                val r = runCatching { importFont(u) }
                runOnUiThread { r.fold({ res.success(it) }, { res.error("font", it.message, null) }) }
            }
            return
        }
        if (requestCode == REQ_JSON) {
            val res = pendingJson ?: return
            pendingJson = null
            val u = data?.data
            if (resultCode != Activity.RESULT_OK || u == null) { res.success(null); return }
            io.execute {
                val r = runCatching { contentResolver.openInputStream(u)!!.use { it.readBytes().toString(Charsets.UTF_8) } }
                runOnUiThread { r.fold({ res.success(it) }, { res.error("import", it.message, null) }) }
            }
            return
        }
        if (requestCode != REQ_PICK) return
        val result = pending ?: return
        pending = null
        // Some Android 13 photo pickers (e.g. AQUOS R7) return the choice in clipData, not data.
        val uri = data?.data ?: data?.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
        android.util.Log.i("ChameleonMedia", "pick result=$resultCode uri=$uri clip=${data?.clipData?.itemCount}")
        if (resultCode != Activity.RESULT_OK || uri == null) { result.success(null); return }
        val kind = pendingKind
        io.execute {
            val r = runCatching { when (kind) { "image" -> importImage(uri); "logo" -> importLogo(uri); "quote" -> importQuote(uri); "audio" -> importAudio(uri); else -> importVideo(uri) } }
            runOnUiThread { r.fold({ result.success(it) }, { result.error("import", it.message, null) }) }
        }
    }

    /** Background photo: the original file is kept byte for byte (no recompression, no downscaling) up to a 16384 px long edge; only HEIC/WebP/rotated photos are decoded (lossless PNG, up to 8192 px). */
    private fun importImage(uri: Uri): Map<String, Any> = importLossless(uri, "photos", "photo", 8192, copyEdge = 16384)

    /** Logo: original bytes (or lossless PNG) up to 1024 px; the C++ core area-averages it into the monogram. */
    private fun importLogo(uri: Uri): Map<String, Any> = importLossless(uri, "logos", "logo", 1024)

    /** Quote screenshot (e.g. an X post): original bytes (up to 16384 px) so small text stays crisp. */
    private fun importQuote(uri: Uri): Map<String, Any> = importLossless(uri, "quotes", "quote", 8192, copyEdge = 16384)

    /** "jpg" / "png" when the file is one the C++ core decodes natively, else null (HEIC, WebP, GIF...). */
    private fun sniff(uri: Uri): String? {
        val b = ByteArray(8)
        val n = contentResolver.openInputStream(uri)!!.use { it.read(b) }
        if (n >= 3 && b[0] == 0xFF.toByte() && b[1] == 0xD8.toByte() && b[2] == 0xFF.toByte()) return "jpg"
        if (n >= 8 && b[0] == 0x89.toByte() && b[1] == 'P'.code.toByte() && b[2] == 'N'.code.toByte() && b[3] == 'G'.code.toByte()) return "png"
        return null
    }

    private fun exifRotation(uri: Uri): Float = runCatching {
        contentResolver.openInputStream(uri)!!.use {
            when (ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        }
    }.getOrDefault(0f)

    /**
     * Imports a picked image without losing quality. A JPEG/PNG that is upright and no larger than [maxEdge]
     * is copied verbatim (zero recompression). Anything else (rotated by EXIF, HEIC/WebP, or bigger than
     * [maxEdge]) is decoded at full quality, rotated / filter-scaled only as much as needed, and saved as a
     * lossless PNG. Never JPEG re-encoding, never power-of-two subsampling below [maxEdge].
     */
    private fun importLossless(uri: Uri, dirName: String, prefix: String, maxEdge: Int, copyEdge: Int = maxEdge): Map<String, Any> {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IllegalStateException("Could not read that image")
        val dir = File(filesDir, dirName).apply { mkdirs() }
        val fmt = sniff(uri)
        val rotation = exifRotation(uri)
        val long = maxOf(bounds.outWidth, bounds.outHeight)
        if (fmt != null && rotation == 0f && long <= copyEdge) {
            val out = File(dir, stamp(prefix, "." + fmt))
            contentResolver.openInputStream(uri)!!.use { input -> FileOutputStream(out).use { input.copyTo(it) } }
            android.util.Log.i("ChameleonMedia", "import " + prefix + " lossless copy " + bounds.outWidth + "x" + bounds.outHeight + " " + fmt + " " + out.length() + "B")
            return mapOf("path" to out.absolutePath, "width" to bounds.outWidth, "height" to bounds.outHeight,
                "contentType" to (if (fmt == "png") "image/png" else "image/jpeg"), "lossless" to true)
        }
        var sample = 1
        while (long / (sample * 2) >= maxEdge) sample *= 2  // only skips pixels the final size can't show anyway
        var bmp = contentResolver.openInputStream(uri)!!.use {
            BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 })
        } ?: throw IllegalStateException("Could not read that image")
        if (rotation != 0f) bmp = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, Matrix().apply { postRotate(rotation) }, true)
        val l2 = maxOf(bmp.width, bmp.height)
        if (l2 > maxEdge) { val sc = maxEdge.toFloat() / l2; bmp = Bitmap.createScaledBitmap(bmp, maxOf(1, Math.round(bmp.width * sc)), maxOf(1, Math.round(bmp.height * sc)), true) }
        val out = File(dir, stamp(prefix, ".png"))
        FileOutputStream(out).use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
        android.util.Log.i("ChameleonMedia", "import " + prefix + " lossless png " + bmp.width + "x" + bmp.height + " from " + bounds.outWidth + "x" + bounds.outHeight + " rot=" + rotation)
        return mapOf("path" to out.absolutePath, "width" to bmp.width, "height" to bmp.height, "contentType" to "image/png", "lossless" to true)
    }

    /** Background music: copied byte for byte into app storage (MP3 / M4A / WAV / OGG). */
    private fun importAudio(uri: Uri): Map<String, Any> {
        val dir = File(filesDir, "audio").apply { mkdirs() }
        var name = "music"
        runCatching { contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) name = c.getString(0) ?: name } }
        val ext = name.substringAfterLast('.', "m4a").take(5)
        val out = File(dir, stamp("music", "." + ext))
        contentResolver.openInputStream(uri)!!.use { input -> FileOutputStream(out).use { input.copyTo(it) } }
        val mmr = MediaMetadataRetriever()
        val dur = try { MediaSources.attach(mmr, out.absolutePath, "music"); (mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) / 1000.0 } catch (e: Exception) { 0.0 } finally { mmr.release() }
        return mapOf("path" to out.absolutePath, "name" to name, "duration" to dur)
    }

    /** Copies the clip into app storage (it never leaves the phone) and extracts a poster frame. */
    private fun importVideo(uri: Uri): Map<String, Any> {
        val dir = File(filesDir, "clips").apply { mkdirs() }
        val out = File(dir, stamp("clip", ".mp4"))
        contentResolver.openInputStream(uri)!!.use { input -> FileOutputStream(out).use { input.copyTo(it) } }
        val mmr = MediaMetadataRetriever()
        try {
            MediaSources.attach(mmr, out.absolutePath, "video")
            val dur = (mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) / 1000.0
            val w = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val h = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            return mapOf("path" to out.absolutePath, "duration" to dur, "width" to w, "height" to h, "contentType" to "video/mp4",
                "poster" to posterFrame(out.absolutePath, 0.0))
        } finally { mmr.release() }
    }

    private fun posterFrame(path: String, seconds: Double): String {
        val mmr = MediaMetadataRetriever()
        try {
            MediaSources.attach(mmr, path, "video clip")
            val us = (seconds * 1_000_000).toLong()
            val frame = (if (Build.VERSION.SDK_INT >= 27) mmr.getScaledFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 1080, 1920)
                else mmr.getFrameAtTime(us)) ?: throw IllegalStateException("No frame")
            val out = File(cacheDir, stamp("poster", ".png"))  // v2.1.7: lossless poster frame (was JPEG 90)
            FileOutputStream(out).use { frame.compress(Bitmap.CompressFormat.PNG, 100, it) }
            return out.absolutePath
        } finally { mmr.release() }
    }

    /** v2.2.0: the exported PNG re-encoded natively as JPEG into Pictures/Chameleon (image/jpeg). */
    private fun saveJpeg(path: String, name: String, quality: Int, background: Int): String {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Chameleon")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: throw IllegalStateException("MediaStore refused the file")
        try {
            contentResolver.openOutputStream(uri)!!.use { out -> StillEncoder.pngToJpeg(path, out, quality, background) }
        } catch (e: Exception) {
            runCatching { contentResolver.delete(uri, null, null) }
            throw e
        }
        if (Build.VERSION.SDK_INT >= 29) {
            values.clear(); values.put(MediaStore.Images.Media.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
        }
        savedUris["Pictures/Chameleon/" + name] = uri to "image/jpeg"
        return "Pictures/Chameleon/" + name
    }

    /** v2.2.0: duration / size / poster of a video already in app storage (a downloaded tweet video), like importVideo. */
    private fun probeVideo(path: String): Map<String, Any> {
        val mmr = MediaMetadataRetriever()
        try {
            MediaSources.attach(mmr, path, "video")
            val dur = (mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) / 1000.0
            val w = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val h = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            return mapOf("path" to path, "duration" to dur, "width" to w, "height" to h, "contentType" to "video/mp4", "poster" to posterFrame(path, 0.0))
        } finally { mmr.release() }
    }

    private fun savePng(path: String, name: String): String {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Chameleon")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: throw IllegalStateException("MediaStore refused the file")
        contentResolver.openOutputStream(uri)!!.use { out -> File(path).inputStream().use { it.copyTo(out) } }
        if (Build.VERSION.SDK_INT >= 29) {
            values.clear(); values.put(MediaStore.Images.Media.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
        }
        savedUris["Pictures/Chameleon/" + name] = uri to "image/png"
        return "Pictures/Chameleon/" + name
    }

    companion object {
        private const val REQ_PICK = 4107; private const val REQ_JSON = 4108; private const val REQ_FONT = 4110; private const val REQ_NOTIF = 4109; private const val REQ_MIC = 4111
        private const val EXPORT_CHANNEL = "chameleon_exports"
        private const val NOTIF_PROGRESS = 7101; private const val NOTIF_DONE = 7200
        private const val EXTRA_OPEN_SAVED = "chameleon_open_saved"
    }
}
