import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'bindings.dart';

enum DesignKind {
  captionCard('caption-card', 'Text card'),
  photoGraphic('photo-graphic', 'Photo graphic'),
  video('video', 'Video post');

  const DesignKind(this.id, this.label);
  final String id;
  final String label;
  static DesignKind fromId(String id) => values.firstWhere((k) => k.id == id, orElse: () => captionCard);
}

class PreviewFrame {
  PreviewFrame(this.width, this.height, this.rgba, this.renderMs);
  final int width;
  final int height;
  final Uint8List rgba; // premultiplied RGBA8
  final double renderMs;
}

/// The design split for zero-lag dragging (cc_render_layers_rgba): compositing [base], [card] and
/// [top] in that order is the full preview; only [card] moves while the caption is dragged.
class CaptionLayers {
  CaptionLayers(this.width, this.height, this.base, this.card, this.top);
  final int width;
  final int height;
  final Uint8List base, card, top; // premultiplied RGBA8, tightly packed
}

DynamicLibrary openCoreLibrary() {
  final override = Platform.environment['CHAMELEON_CORE_LIB'];
  if (override != null && override.isNotEmpty) return DynamicLibrary.open(override);
  if (Platform.isIOS || Platform.isMacOS) return DynamicLibrary.process();
  if (Platform.isAndroid || Platform.isLinux) return DynamicLibrary.open('libchameleon_core.so');
  if (Platform.isWindows) return DynamicLibrary.open('chameleon_core.dll');
  throw UnsupportedError('Unsupported platform');
}

/// Everything the UI needs from the engine. Document mutation, layout, rendering and export run
/// in the C++ core on the phone; Flutter only presents state.
abstract class ChameleonEngine {
  static ChameleonEngine open() {
    try {
      return FfiEngine(CoreBindings(openCoreLibrary()));
    } on Object {
      return UnavailableEngine();
    }
  }

  bool get available;
  int get textBackend;
  bool registerFont(String token, int weight, Uint8List bytes);
  EditorSession newDocument(DesignKind kind);
  EditorSession openDocument(String json);
  void openStore(String path);
  List<Map<String, dynamic>> listDesigns();
  String? loadDesign(String id);
  void saveDesign(String json);
  void deleteDesign(String id);
  List<Map<String, dynamic>> listTemplates({DesignKind? kind});
  void saveTemplate(String json);
  void deleteTemplate(String id);
  void registerAsset(String id, String contentType, String path);
  void setPref(String key, Object? value);
  Object? getPref(String key);
}

abstract class EditorSession {
  Map<String, dynamic> get document;
  int get revision;
  bool set(String pointer, Object? value);
  void beginGroup();
  void endGroup();
  bool get canUndo;
  bool get canRedo;
  void undo();
  void redo();
  bool applyTemplate(String templateJson);
  String makeTemplate(String name);
  Map<String, dynamic> layout();
  Map<String, dynamic> snap(double x, double y, double cardW, double cardH);
  void requestPreview(int maxW, int maxH);
  /// Synchronous small render (thumbnails).
  PreviewFrame? renderNow(int maxW, int maxH);
  PreviewFrame? takePreview();
  /// Renders the base / caption card / top layers once, off the UI thread (for dragging).
  Future<CaptionLayers?> renderLayers(int maxW, int maxH);
  void setAsset(String id, String path);
  Future<String?> exportPng(String path);
  String toJson();
  String? get lastError;
  void dispose();
}

class FfiEngine implements ChameleonEngine {
  FfiEngine(this.b);
  final CoreBindings b;
  Pointer<Void> _store = nullptr;

  String? take(Pointer<Utf8> p) {
    if (p == nullptr) return null;
    final s = p.toDartString();
    b.stringFree(p);
    return s;
  }

  T withStr<T>(String s, T Function(Pointer<Utf8>) f) {
    final p = s.toNativeUtf8();
    try {
      return f(p);
    } finally {
      malloc.free(p);
    }
  }

  @override
  bool get available => true;
  @override
  int get textBackend => b.textBackend();
  @override
  bool registerFont(String token, int weight, Uint8List bytes) {
    final p = malloc<Uint8>(bytes.length);
    try {
      p.asTypedList(bytes.length).setAll(0, bytes);
      return withStr(token, (t) => b.fontsRegisterBytes(t, weight, p, bytes.length)) == 0;
    } finally {
      malloc.free(p);
    }
  }

  @override
  EditorSession newDocument(DesignKind kind) => FfiSession(this, b.documentNew(kind.index));
  @override
  EditorSession openDocument(String json) {
    final h = withStr(json, b.documentFromJson);
    if (h == nullptr) throw FormatException(take(b.lastError()) ?? 'invalid design');
    return FfiSession(this, h);
  }

  @override
  void openStore(String path) => _store = withStr(path, b.storeOpen);
  @override
  List<Map<String, dynamic>> listDesigns() =>
      _store == nullptr ? [] : (jsonDecode(take(b.storeListDesigns(_store))!) as List).cast<Map<String, dynamic>>();
  @override
  String? loadDesign(String id) => _store == nullptr ? null : withStr(id, (p) => take(b.storeGetDesign(_store, p)));
  @override
  void saveDesign(String json) {
    if (_store != nullptr) withStr(json, (p) => b.storePutDesign(_store, p));
  }

  @override
  void deleteDesign(String id) {
    if (_store != nullptr) withStr(id, (p) => b.storeDeleteDesign(_store, p));
  }

  @override
  List<Map<String, dynamic>> listTemplates({DesignKind? kind}) {
    if (_store == nullptr) return [];
    final s = kind == null ? take(b.storeListTemplates(_store, nullptr)) : withStr(kind.id, (p) => take(b.storeListTemplates(_store, p)));
    return (jsonDecode(s!) as List).cast<Map<String, dynamic>>();
  }

  @override
  void deleteTemplate(String id) {
    if (_store != nullptr) withStr(id, (p) => b.storeDeleteTemplate(_store, p));
  }

  @override
  void saveTemplate(String json) {
    if (_store != nullptr) withStr(json, (p) => b.storePutTemplate(_store, p));
  }

  @override
  void registerAsset(String id, String contentType, String path) {
    if (_store == nullptr) return;
    withStr(id, (a) => withStr(contentType, (c) => withStr(path, (p) => b.storeRegisterAsset(_store, a, c, p))));
  }

  @override
  void setPref(String key, Object? value) {
    if (_store != nullptr) withStr(key, (k) => withStr(jsonEncode(value), (v) => b.storeSetPref(_store, k, v)));
  }

  @override
  Object? getPref(String key) {
    if (_store == nullptr) return null;
    final s = withStr(key, (k) => take(b.storeGetPref(_store, k)));
    return s == null ? null : jsonDecode(s);
  }
}

int _renderBackgroundPngInIsolate(int renderer, int doc, String path) {
  final l = openCoreLibrary();
  final f = l.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>)>('cc_render_background_png');
  final p = path.toNativeUtf8();
  try {
    return f(Pointer.fromAddress(renderer), Pointer.fromAddress(doc), p);
  } finally {
    malloc.free(p);
  }
}

int _renderPngInIsolate(int renderer, int doc, String path) {
  final l = openCoreLibrary();
  final f = l.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>, Pointer<Void>, Pointer<Void>),
      int Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>, Pointer<Void>, Pointer<Void>)>('cc_render_png');
  final p = path.toNativeUtf8();
  try {
    return f(Pointer.fromAddress(renderer), Pointer.fromAddress(doc), p, nullptr, nullptr);
  } finally {
    malloc.free(p);
  }
}

int _renderStickersInIsolate(int renderer, int doc, String ids, String path) {
  final l = openCoreLibrary();
  final f = l.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>('cc_render_stickers_png');
  final a = ids.toNativeUtf8(), p = path.toNativeUtf8();
  try {
    return f(Pointer.fromAddress(renderer), Pointer.fromAddress(doc), a, p);
  } finally {
    malloc.free(a);
    malloc.free(p);
  }
}

CaptionLayers? _renderLayersInIsolate(int renderer, int doc, int maxW, int maxH) {
  final b = CoreBindings(openCoreLibrary());
  final stride = maxW * 4, bytes = stride * (maxH + 1);
  final base = malloc<Uint8>(bytes), card = malloc<Uint8>(bytes), top = malloc<Uint8>(bytes);
  final w = malloc<Uint32>(), h = malloc<Uint32>();
  try {
    final rc = b.renderLayersRgba(Pointer.fromAddress(renderer), Pointer.fromAddress(doc), maxW, maxH, base, card, top, stride, w, h);
    if (rc != 0) return null;
    final ow = w.value, oh = h.value;
    Uint8List pack(Pointer<Uint8> p) {
      final src = p.asTypedList(bytes), out = Uint8List(ow * oh * 4);
      for (var y = 0; y < oh; y++) {
        out.setRange(y * ow * 4, (y + 1) * ow * 4, src, y * stride);
      }
      return out;
    }

    return CaptionLayers(ow, oh, pack(base), pack(card), pack(top));
  } finally {
    malloc.free(base);
    malloc.free(card);
    malloc.free(top);
    malloc.free(w);
    malloc.free(h);
  }
}

class FfiSession implements EditorSession {
  FfiSession(this.e, this.h) : _renderer = e.b.rendererNew(2);
  /// v2.1.7: the live editor preview renders up to 1440 x 2560 (was 720 x 1280, which looked soft next to the sharp export).
  static const maxPreviewW = 1440, maxPreviewH = 2560;
  static const maxPreviewBytes = maxPreviewW * maxPreviewH * 4;
  final FfiEngine e;
  final Pointer<Void> h;
  final Pointer<Void> _renderer;
  int get rendererAddress => _renderer.address;
  int get documentAddress => h.address;
  final Pointer<Uint8> _buf = malloc<Uint8>(maxPreviewBytes);
  final Pointer<Uint32> _w = malloc<Uint32>(), _h = malloc<Uint32>();
  final Pointer<Uint64> _seq = malloc<Uint64>();
  final Pointer<Double> _ms = malloc<Double>();
  int _lastSeq = 0;
  String? _lastError;
  Map<String, dynamic>? _doc;
  int _docRev = -1;
  Map<String, dynamic>? _layout;
  int _layoutRev = -1;

  @override
  String? get lastError => _lastError;
  @override
  int get revision => e.b.documentRevision(h);
  @override
  Map<String, dynamic> get document {
    final r = revision;
    if (_doc == null || r != _docRev) {
      _doc = jsonDecode(e.take(e.b.documentToJson(h))!) as Map<String, dynamic>;
      _docRev = r;
    }
    return _doc!;
  }

  @override
  bool set(String pointer, Object? value) {
    final rc = e.withStr(pointer, (p) => e.withStr(jsonEncode(value), (v) => e.b.documentSet(h, p, v)));
    _lastError = rc == 0 ? null : e.take(e.b.lastError());
    return rc == 0;
  }

  @override
  void beginGroup() => e.b.documentBeginGroup(h);
  @override
  void endGroup() => e.b.documentEndGroup(h);
  @override
  bool get canUndo => e.b.documentCanUndo(h) != 0;
  @override
  bool get canRedo => e.b.documentCanRedo(h) != 0;
  @override
  void undo() => e.b.documentUndo(h);
  @override
  void redo() => e.b.documentRedo(h);
  @override
  bool applyTemplate(String t) => e.withStr(t, (p) => e.b.documentApplyTemplate(h, p)) == 0;
  @override
  String makeTemplate(String name) => e.withStr(name, (p) => e.take(e.b.documentMakeTemplate(h, p))!);
  @override
  Map<String, dynamic> layout() {
    final r = revision;
    if (_layout == null || r != _layoutRev) {
      _layout = jsonDecode(e.take(e.b.layoutJson(h))!) as Map<String, dynamic>;
      _layoutRev = r;
    }
    return _layout!;
  }

  @override
  Map<String, dynamic> snap(double x, double y, double w, double hh) =>
      jsonDecode(e.take(e.b.snapCaptionJson(h, x, y, w, hh))!) as Map<String, dynamic>;

  @override
  void requestPreview(int maxW, int maxH) => e.b.previewRequest(_renderer, h, maxW.clamp(16, maxPreviewW), maxH.clamp(16, maxPreviewH));

  @override
  PreviewFrame? renderNow(int maxW, int maxH) {
    final stride = maxW * 4; // cc_render_preview_rgba takes a row stride, not a capacity
    if (stride * maxH > maxPreviewBytes) return null;
    final rc = e.b.renderPreviewRgba(_renderer, h, maxW, maxH, _buf, stride, _w, _h);
    if (rc != 0) return null;
    final w = _w.value, hh = _h.value;
    final src = _buf.asTypedList(stride * hh);
    final out = Uint8List(w * hh * 4);
    for (var y = 0; y < hh; y++) {
      out.setRange(y * w * 4, (y + 1) * w * 4, src, y * stride);
    }
    return PreviewFrame(w, hh, out, 0);
  }

  @override
  PreviewFrame? takePreview() {
    if (e.b.previewCopy(_renderer, _lastSeq, _buf, maxPreviewBytes, _w, _h, _seq, _ms) == 0) return null;
    _lastSeq = _seq.value;
    final n = _w.value * _h.value * 4;
    return PreviewFrame(_w.value, _h.value, Uint8List.fromList(_buf.asTypedList(n)), _ms.value);
  }

  @override
  Future<CaptionLayers?> renderLayers(int maxW, int maxH) {
    final r = _renderer.address, d = h.address, w = maxW.clamp(16, maxPreviewW), hh = maxH.clamp(16, maxPreviewH);
    return Isolate.run(() => _renderLayersInIsolate(r, d, w, hh));
  }

  static final void Function(Pointer<Void>, double) _setTimeMs =
      openCoreLibrary().lookupFunction<Void Function(Pointer<Void>, Double), void Function(Pointer<Void>, double)>('cc_document_set_time_ms');
  static final void Function(Pointer<Void>, double) _setAnimMs =
      openCoreLibrary().lookupFunction<Void Function(Pointer<Void>, Double), void Function(Pointer<Void>, double)>('cc_document_set_anim_ms');
  static final int Function(Pointer<Void>, double) _animStateKey =
      openCoreLibrary().lookupFunction<Uint64 Function(Pointer<Void>, Double), int Function(Pointer<Void>, double)>('cc_overlay_anim_state_key');

  /// v2.2.2: live-preview playhead (edit-timeline ms) for timed stickers; null shows every sticker.
  void setPlayheadMs(int? ms) {
    _setTimeMs(h, ms == null ? -1.0 : ms.toDouble());
  }

  /// v2.5.2: caption-card animation clock (ms) for the BREAKING pill blink and publisher typing. Null uses the sticker playhead / poster frame.
  void setAnimMs(int? ms) {
    _setAnimMs(h, ms == null ? -1.0 : ms.toDouble());
  }

  /// Packed discrete caption-motion state (pill blink + typed chars + caret) at [ms].
  int overlayAnimStateKey(int ms) => _animStateKey(h, ms.toDouble());

  /// v2.2.2: transparent full-frame PNG with only the stickers [ids] (a timed MP4 layer).
  Future<String?> exportStickersPng(List<String> ids, String path) async {
    final r = _renderer.address, d = h.address, j = jsonEncode(ids);
    final rc = await Isolate.run(() => _renderStickersInIsolate(r, d, j, path));
    return rc == 0 ? null : 'Sticker layer failed (code $rc)';
  }

  /// Every asset registered on this session's renderer (copied onto multi-ratio clones).
  final Map<String, String> assets = {};

  @override
  void setAsset(String id, String path) {
    assets[id] = path;
    e.withStr(id, (a) => e.withStr(path, (p) => e.b.rendererSetAsset(_renderer, a, p)));
  }

  /// Phase 2 multi-ratio export: validated JSON of this design at [aspect], caption clamped by the C++ core.
  String? retargetJson(String aspect) => e.withStr(aspect, (a) => e.take(e.b.retargetJson(h, a)));

  @override
  Future<String?> exportPng(String path) async {
    final r = _renderer.address, d = h.address;
    final rc = await Isolate.run(() => _renderPngInIsolate(r, d, path));
    return rc == 0 ? null : 'Export failed (code $rc)';
  }

  /// Photo / background only, so slideshow MP4s can re-raster animated captions on top.
  Future<String?> exportBackgroundPng(String path) async {
    final r = _renderer.address, d = h.address;
    final rc = await Isolate.run(() => _renderBackgroundPngInIsolate(r, d, path));
    return rc == 0 ? null : 'Export failed (code $rc)';
  }

  @override
  String toJson() => e.take(e.b.documentToJson(h))!;
  @override
  void dispose() {
    e.b.rendererFree(_renderer);
    e.b.documentFree(h);
    malloc.free(_buf);
    malloc.free(_w);
    malloc.free(_h);
    malloc.free(_seq);
    malloc.free(_ms);
  }
}

/// Used when the native core cannot be loaded (host-side widget tests without the library).
class UnavailableEngine implements ChameleonEngine {
  @override
  bool get available => false;
  @override
  int get textBackend => -1;
  @override
  bool registerFont(String token, int weight, Uint8List bytes) => false;
  @override
  EditorSession newDocument(DesignKind kind) => throw StateError('Native core not loaded');
  @override
  EditorSession openDocument(String json) => throw StateError('Native core not loaded');
  @override
  void openStore(String path) {}
  @override
  List<Map<String, dynamic>> listDesigns() => const [];
  @override
  String? loadDesign(String id) => null;
  @override
  void saveDesign(String json) {}
  @override
  void deleteDesign(String id) {}
  @override
  List<Map<String, dynamic>> listTemplates({DesignKind? kind}) => const [];
  @override
  void saveTemplate(String json) {}
  @override
  void deleteTemplate(String id) {}
  @override
  void registerAsset(String id, String contentType, String path) {}
  @override
  void setPref(String key, Object? value) {}
  @override
  Object? getPref(String key) => null;
}
