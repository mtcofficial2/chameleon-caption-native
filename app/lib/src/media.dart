import 'package:flutter/services.dart';

/// Native Android media access (MainActivity.kt): system photo/video picker, poster frames,
/// and saving exports to Pictures/Chameleon or Download/Chameleon.
class MediaService {
  static const _ch = MethodChannel('chameleon/media');

  static Future<Map<String, dynamic>?> pickImage() async => (await _ch.invokeMethod<Map>('pickImage'))?.cast<String, dynamic>();
  static Future<Map<String, dynamic>?> pickVideo() async => (await _ch.invokeMethod<Map>('pickVideo'))?.cast<String, dynamic>();
  static Future<String?> videoFrame(String path, double seconds) => _ch.invokeMethod<String>('videoFrame', {'path': path, 'seconds': seconds});
  static Future<String?> savePng(String path, String name) => _ch.invokeMethod<String>('savePng', {'path': path, 'name': name});
  static Future<String?> saveJson(String json, String name) => _ch.invokeMethod<String>('saveJson', {'json': json, 'name': name});
}
