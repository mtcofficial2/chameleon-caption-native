import 'dart:io';

import 'package:flutter/services.dart';

/// Zero-copy C++ preview into a Flutter SurfaceTexture. Falls back when the plugin is missing.
class NativePreview {
  static const _ch = MethodChannel('chameleon/texture');
  int? textureId;
  bool get active => textureId != null;

  Future<bool> ensure(int width, int height) async {
    if (!Platform.isAndroid) return false;
    if (textureId != null) return true;
    try {
      final id = await _ch.invokeMethod<int>('create', {'width': width, 'height': height});
      textureId = id;
      return id != null;
    } on Object {
      textureId = null;
      return false;
    }
  }

  Future<bool> render(int renderer, int document, int width, int height) async {
    final id = textureId;
    if (id == null) return false;
    try {
      final rc = await _ch.invokeMethod<int>('render', {
        'textureId': id,
        'renderer': renderer,
        'document': document,
        'width': width,
        'height': height,
      });
      return rc == 0;
    } on Object {
      return false;
    }
  }

  Future<void> dispose() async {
    final id = textureId;
    textureId = null;
    if (id == null) return;
    try {
      await _ch.invokeMethod<void>('dispose', {'textureId': id});
    } on Object {
      // Texture plugin is optional on tests / non-Android.
    }
  }
}
