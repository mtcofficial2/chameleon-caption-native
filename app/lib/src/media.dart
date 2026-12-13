import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native Android media access (MainActivity.kt): pickers, poster frames, gallery saves,
/// .chameleon.json import, and the hardware MP4 exporter (VideoExporter.kt).
class MediaService {
  static const _ch = MethodChannel('chameleon/media');
  static final exportProgress = ValueNotifier<double>(0);
  static bool _wired = false;
  /// Deep links (chameleon://auth/callback...) delivered while the app is running.
  static final authLinks = ValueNotifier<String?>(null);
  /// "Share to Chameleon" media imported by MainActivity while the app is running ({type, path, ...}).
  static final sharedMedia = ValueNotifier<Map<String, dynamic>?>(null);

  static void _wire() {
    if (_wired) return;
    _wired = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'exportProgress') exportProgress.value = (call.arguments as num).toDouble();
      if (call.method == 'sharedMedia') {
        sharedMedia.value = null;
        sharedMedia.value = (call.arguments as Map?)?.cast<String, dynamic>();
      }
      if (call.method == 'authCallback') {
        authLinks.value = null; // re-fires even if the same link arrives twice
        authLinks.value = call.arguments as String?;
      }
      return null;
    });
  }

  static Future<Map<String, dynamic>?> pickImage() async => (await _ch.invokeMethod<Map>('pickImage'))?.cast<String, dynamic>();
  static Future<Map<String, dynamic>?> pickVideo() async => (await _ch.invokeMethod<Map>('pickVideo'))?.cast<String, dynamic>();
  static Future<String?> videoFrame(String path, double seconds) => _ch.invokeMethod<String>('videoFrame', {'path': path, 'seconds': seconds});
  static Future<String?> savePng(String path, String name) => _ch.invokeMethod<String>('savePng', {'path': path, 'name': name});
  static Future<String?> saveJson(String json, String name) => _ch.invokeMethod<String>('saveJson', {'json': json, 'name': name});
  static Future<String?> pickJson() => _ch.invokeMethod<String>('pickJson');
  /// Quote screenshot for the video headline card (lossless PNG in app storage; returns path, width, height).
  static Future<Map<String, dynamic>?> pickQuote() async => (await _ch.invokeMethod<Map>('pickQuote'))?.cast<String, dynamic>();
  /// Background music (MP3 / M4A / WAV) copied into app storage: {path, name, duration}.
  static Future<Map<String, dynamic>?> pickAudio() async => (await _ch.invokeMethod<Map>('pickAudio'))?.cast<String, dynamic>();
  /// Text file contents (.srt subtitles), or null when cancelled.
  static Future<String?> pickText() => _ch.invokeMethod<String>('pickText');
  /// Custom font (.ttf / .otf) copied into filesDir/custom-fonts after an sfnt check: {path, name, bytes}.
  static Future<Map<String, dynamic>?> pickFont() async => (await _ch.invokeMethod<Map>('pickFont'))?.cast<String, dynamic>();
  static Future<bool> deleteFont(String path) async => (await _ch.invokeMethod<bool>('deleteFont', {'path': path})) ?? false;
  /// Saves text (e.g. an .srt) into Download/Chameleon; the returned key works with [share].
  static Future<String?> saveText(String text, String name, {String mime = 'application/x-subrip'}) => _ch.invokeMethod<String>('saveText', {'text': text, 'name': name, 'mime': mime});
  static Future<Map<String, dynamic>?> pickLogo() async => (await _ch.invokeMethod<Map>('pickLogo'))?.cast<String, dynamic>();
  /// Opens the Android share sheet for a file saved by savePng / exportVideo (MediaStore content URI).
  static Future<void> share(String saved) => _ch.invokeMethod('share', {'saved': saved});
  static Future<void> openUrl(String url) => _ch.invokeMethod('openUrl', {'url': url});
  static Future<String?> consumeAuthUrl() async {
    _wire();
    return _ch.invokeMethod<String>('consumeAuthUrl');
  }
  static void wire() => _wire();
  static Future<Map<String, dynamic>?> consumeShared() async {
    _wire();
    return (await _ch.invokeMethod<Map>('consumeShared'))?.cast<String, dynamic>();
  }
  /// Android 13+: asks for POST_NOTIFICATIONS once (background export progress). True when allowed.
  static Future<bool> requestNotifications() async => (await _ch.invokeMethod<bool>('requestNotifications')) ?? false;
  /// Shares several exported files together (ACTION_SEND_MULTIPLE).
  static Future<void> shareMany(List<String> saved) => _ch.invokeMethod('shareMany', {'saved': saved});
  /// Exact video frame (OPTION_CLOSEST) + C++ overlay composited natively, saved as a lossless PNG.
  /// Wave 2 Phase C: photo -> Ken Burns MP4 (PhotoVideoExporter.kt).
  static Future<Map<String, dynamic>> exportPhotoVideo(Map<String, Object?> args) async => ((await _ch.invokeMethod<Map>('exportPhotoVideo', args)) ?? const {}).cast<String, dynamic>();
  static Future<String?> coverFrame(Map<String, Object?> args) => _ch.invokeMethod<String>('coverFrame', args);

  /// v2.2.2 Extract audio (M4A / WAV) of a video edit into Music/Chameleon.
  static Future<Map<String, dynamic>> extractAudio(Map<String, Object?> args) async => (await _ch.invokeMethod<Map>('extractAudio', args))!.cast<String, dynamic>();
  /// v2.2.2 RMS dBFS envelope (20 ms windows) of each segment, for auto silence removal.
  static Future<List<List<double>>> analyzeLoudness(List<Map<String, Object>> segments, {int windowMs = 20}) async {
    final r = (await _ch.invokeMethod<Map>('analyzeLoudness', {'segments': segments, 'windowMs': windowMs}))!;
    return [for (final l in (r['levels'] as List)) [for (final x in l as List) (x as num).toDouble()]];
  }
  static Future<Map<String, dynamic>> exportVideo(Map<String, Object?> args) async {
    _wire();
    exportProgress.value = 0;
    return (await _ch.invokeMethod<Map>('exportVideo', args))!.cast<String, dynamic>();
  }

  static Future<void> cancelExport() => _ch.invokeMethod('cancelExport');

  /// v2.2.0: re-encodes an exported PNG as JPEG natively (Android Bitmap / libjpeg-turbo) and saves it to Pictures/Chameleon.
  /// [args] come from jpegSaveArgs (path, name .jpg, quality, background). Returns the saved key (works with [share]).
  static Future<String?> saveJpeg(Map<String, Object?> args) => _ch.invokeMethod<String>('saveJpeg', args);

  /// v2.2.0: carousel slides -> one MP4 (SlideshowExporter.kt: MediaCodec + OpenGL ES, cut / crossfade / dip to black, optional music).
  static Future<Map<String, dynamic>> exportSlideshow(Map<String, Object?> args) async {
    _wire();
    exportProgress.value = 0;
    return ((await _ch.invokeMethod<Map>('exportSlideshow', args)) ?? const {}).cast<String, dynamic>();
  }

  /// v2.2.0: duration / size / poster frame of a video file already in app storage (a downloaded tweet video): the same map pickVideo returns.
  static Future<Map<String, dynamic>?> probeVideo(String path) async => (await _ch.invokeMethod<Map>('probeVideo', {'path': path}))?.cast<String, dynamic>();
}
