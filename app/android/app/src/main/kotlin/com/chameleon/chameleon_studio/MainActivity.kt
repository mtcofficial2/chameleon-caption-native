package com.chameleon.chameleon_studio

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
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
    @Volatile private var exportCancel = false
    private var exportBusy = false
    private val exportIo = Executors.newSingleThreadExecutor()
    private var pendingKind = "image"
    private val io = Executors.newSingleThreadExecutor()
    private val savedUris = HashMap<String, Pair<Uri, String>>()
    private var mediaChannelRef: MethodChannel? = null
    private var pendingAuthUrl: String? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        captureAuth(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        captureAuth(intent)
    }

    /** chameleon://auth/callback#access_token=... from magic link or Google sign-in in the system browser. */
    private fun captureAuth(i: Intent?) {
        val d = i?.data ?: return
        if (d.scheme != "chameleon") return
        pendingAuthUrl = d.toString()
        mediaChannelRef?.invokeMethod("authCallback", d.toString())
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(ChameleonTexturePlugin())
        flutterEngine.plugins.add(VideoPlayerPlugin())
        val mediaChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "chameleon/media")
        mediaChannelRef = mediaChannel
        mediaChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickImage" -> pick("image", result)
                "pickVideo" -> pick("video", result)
                "pickLogo" -> pick("logo", result)
                "pickQuote" -> pick("quote", result)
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
                "videoFrame" -> io.execute {
                    val r = runCatching { posterFrame(call.argument<String>("path")!!, (call.argument<Number>("seconds") ?: 0).toDouble()) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("frame", it.message, null) }) }
                }
                "savePng" -> io.execute {
                    val r = runCatching { savePng(call.argument<String>("path")!!, call.argument<String>("name")!!) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("save", it.message, null) }) }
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
                        exportIo.execute {
                            val out = File(cacheDir, stamp("export", ".mp4"))
                            var last = -1
                            val r = runCatching {
                                val info = VideoExporter(
                                    src = a["src"] as String, overlayPng = a["overlay"] as String?, outPath = out.absolutePath,
                                    outW = (a["width"] as Number).toInt(), outH = (a["height"] as Number).toInt(),
                                    fitCover = a["fit"] != "contain", focusX = ((a["focusX"] as Number?) ?: 0.5).toFloat(), focusY = ((a["focusY"] as Number?) ?: 0.5).toFloat(),
                                    trimStart = (a["trimStart"] as Number).toDouble(), trimEnd = (a["trimEnd"] as Number).toDouble(), withAudio = a["audio"] != false,
                                    progress = { p -> val pc = (p * 100).toInt(); if (pc != last) { last = pc; runOnUiThread { mediaChannel.invokeMethod("exportProgress", p) } } },
                                    cancelled = { exportCancel },
                                ).run()
                                val name = "chameleon_" + System.currentTimeMillis() + ".mp4"
                                val saved = saveVideo(out, name)
                                info + mapOf("saved" to saved, "bytes" to out.length(), "cachePath" to out.absolutePath)
                            }
                            runOnUiThread {
                                exportBusy = false
                                r.fold({ result.success(it) }, { e ->
                                    out.delete()
                                    if (e is VideoExporter.Cancelled) result.error("cancelled", "Export cancelled", null) else result.error("export", e.message ?: e.toString(), null)
                                })
                            }
                        }
                    }
                }
                "saveJson" -> io.execute {
                    val r = runCatching { saveJson(call.argument<String>("json")!!, call.argument<String>("name")!!) }
                    runOnUiThread { r.fold({ result.success(it) }, { result.error("save", it.message, null) }) }
                }
                else -> result.notImplemented()
            }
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
        val mime = if (kind == "video") "video/*" else "image/*"
        // Single selection is the photo picker default; the clipData fallback below covers pickers that still return a ClipData.
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).apply { type = mime }
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply { addCategory(Intent.CATEGORY_OPENABLE); type = mime }
        }
        startActivityForResult(intent, REQ_PICK)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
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
            val r = runCatching { when (kind) { "image" -> importImage(uri); "logo" -> importLogo(uri); "quote" -> importQuote(uri); else -> importVideo(uri) } }
            runOnUiThread { r.fold({ result.success(it) }, { result.error("import", it.message, null) }) }
        }
    }

    /** Background photo: the original file is kept byte for byte (no recompression) up to a 4096 px long edge. */
    private fun importImage(uri: Uri): Map<String, Any> = importLossless(uri, "photos", "photo", 4096)

    /** Logo: original bytes (or lossless PNG) up to 1024 px; the C++ core area-averages it into the monogram. */
    private fun importLogo(uri: Uri): Map<String, Any> = importLossless(uri, "logos", "logo", 1024)

    /** Quote screenshot (e.g. an X post): original bytes up to 4096 px so small text stays crisp. */
    private fun importQuote(uri: Uri): Map<String, Any> = importLossless(uri, "quotes", "quote", 4096)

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
    private fun importLossless(uri: Uri, dirName: String, prefix: String, maxEdge: Int): Map<String, Any> {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IllegalStateException("Could not read that image")
        val dir = File(filesDir, dirName).apply { mkdirs() }
        val fmt = sniff(uri)
        val rotation = exifRotation(uri)
        val long = maxOf(bounds.outWidth, bounds.outHeight)
        if (fmt != null && rotation == 0f && long <= maxEdge) {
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

    /** Copies the clip into app storage (it never leaves the phone) and extracts a poster frame. */
    private fun importVideo(uri: Uri): Map<String, Any> {
        val dir = File(filesDir, "clips").apply { mkdirs() }
        val out = File(dir, stamp("clip", ".mp4"))
        contentResolver.openInputStream(uri)!!.use { input -> FileOutputStream(out).use { input.copyTo(it) } }
        val mmr = MediaMetadataRetriever()
        try {
            mmr.setDataSource(out.absolutePath)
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
            mmr.setDataSource(path)
            val us = (seconds * 1_000_000).toLong()
            val frame = (if (Build.VERSION.SDK_INT >= 27) mmr.getScaledFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 1080, 1920)
                else mmr.getFrameAtTime(us)) ?: throw IllegalStateException("No frame")
            val out = File(cacheDir, stamp("poster", ".jpg"))
            FileOutputStream(out).use { frame.compress(Bitmap.CompressFormat.JPEG, 90, it) }
            return out.absolutePath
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

    companion object { private const val REQ_PICK = 4107; private const val REQ_JSON = 4108 }
}
