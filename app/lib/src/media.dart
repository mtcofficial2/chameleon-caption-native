import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native Android media access (MainActivity.kt): pickers, poster frames, gallery saves,
/// .chameleon.json import, and the hardware MP4 exporter (VideoExporter.kt).
class MediaService {
  static const _ch = MethodChannel('chameleon/media');
  static final exportProgress = ValueNotifier<double>(0);
  static bool _wired = false;

  static void _wire() {
    if (_wired) return;
    _wired = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'exportProgress') exportProgress.value = (call.arguments as num).toDouble();
      return null;
    });
  }

  static Future<Map<String, dynamic>?> pickImage() async => (await _ch.invokeMethod<Map>('pickImage'))?.cast<String, dynamic>();
  static Future<Map<String, dynamic>?> pickVideo() async => (await _ch.invokeMethod<Map>('pickVideo'))?.cast<String, dynamic>();
  static Future<String?> videoFrame(String path, double seconds) => _ch.invokeMethod<String>('videoFrame', {'path': path, 'seconds': seconds});
  static Future<String?> savePng(String path, String name) => _ch.invokeMethod<String>('savePng', {'path': path, 'name': name});
  static Future<String?> saveJson(String json, String name) => _ch.invokeMethod<String>('saveJson', {'json': json, 'name': name});
  static Future<String?> pickJson() => _ch.invokeMethod<String>('pickJson');

  static Future<Map<String, dynamic>> exportVideo(Map<String, Object?> args) async {
    _wire();
    exportProgress.value = 0;
    return (await _ch.invokeMethod<Map>('exportVideo', args))!.cast<String, dynamic>();
  }

  static Future<void> cancelExport() => _ch.invokeMethod('cancelExport');
}
