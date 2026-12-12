import 'package:flutter/services.dart';

/// Native MediaPlayer rendering into a Flutter Texture (VideoPlayerPlugin.kt).
class NativeVideo {
  NativeVideo._(this.id, this.width, this.height, this.duration, this.rotation, this.handlesRotation);
  final int rotation;
  final bool handlesRotation;
  /// Quarter turns Flutter must apply (SurfaceProducer backed by ImageReader drops the transform).
  int get quarterTurns => handlesRotation ? 0 : (rotation ~/ 90) % 4;
  double get displayWidth => (quarterTurns.isOdd ? height : width).toDouble();
  double get displayHeight => (quarterTurns.isOdd ? width : height).toDouble();
  static const _ch = MethodChannel('chameleon/video');
  final int id;
  final int width;
  final int height;
  final double duration; // seconds

  static Future<NativeVideo> open(String path) async {
    final m = (await _ch.invokeMethod<Map>('create', {'path': path}))!.cast<String, dynamic>();
    return NativeVideo._((m['id'] as num).toInt(), (m['width'] as num).toInt(), (m['height'] as num).toInt(), (m['durationMs'] as num).toDouble() / 1000, (m['rotation'] as num?)?.toInt() ?? 0, m['handlesRotation'] == true);
  }

  static Future<List<String>> thumbs(String path, int count) async =>
      ((await _ch.invokeMethod<List>('thumbs', {'path': path, 'count': count})) ?? const []).cast<String>();

  Future<void> play() => _ch.invokeMethod('play', {'id': id});
  Future<void> pause() => _ch.invokeMethod('pause', {'id': id});
  Future<void> seek(double seconds) => _ch.invokeMethod('seek', {'id': id, 'ms': (seconds * 1000).round()});
  Future<void> setMuted(bool muted) => _ch.invokeMethod('volume', {'id': id, 'v': muted ? 0.0 : 1.0});
  Future<(double, bool)> state() async {
    final m = (await _ch.invokeMethod<Map>('state', {'id': id}))?.cast<String, dynamic>();
    if (m == null) return (0.0, false);
    return ((m['pos'] as num).toDouble() / 1000, m['playing'] == true);
  }

  /// Live preview speed (MediaPlayer.setPlaybackParams, applied on play).
  Future<void> setSpeed(double speed) => _ch.invokeMethod('speed', {'id': id, 'speed': speed});
  Future<void> setVolume(double v) => _ch.invokeMethod('volume', {'id': id, 'v': v.clamp(0.0, 1.0)});
  /// Looping background music preview (one shared player).
  static Future<bool> musicOpen(String? path) async => (await _ch.invokeMethod<bool>('musicOpen', {'path': path})) ?? false;
  static Future<void> musicVolume(double v) => _ch.invokeMethod('musicVolume', {'v': v});
  static Future<void> musicPlay(int ms) => _ch.invokeMethod('musicPlay', {'ms': ms});
  static Future<void> musicPause() => _ch.invokeMethod('musicPause');
  static Future<void> musicClose() => _ch.invokeMethod('musicClose');

  Future<void> dispose() => _ch.invokeMethod('dispose', {'id': id});
}
