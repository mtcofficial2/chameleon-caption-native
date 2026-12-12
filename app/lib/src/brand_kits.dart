import 'dart:convert';

import 'engine/engine.dart';

/// A named brand identity that can be applied to any project in one tap.
class BrandKit {
  BrandKit({
    required this.id,
    required this.name,
    this.logoAssetId,
    this.brandName = 'Chameleon',
    this.footerText = 'Chameleon',
    this.accent = '#0750ad',
    this.dateStrip = '#0750ad',
    this.dateInk = '#141820',
    Map<String, bool>? socials,
    this.fontFamily,
    this.showBrand = true,
  }) : socials = socials ?? const {};

  final String id;
  String name;
  final String? logoAssetId;
  final String brandName, footerText, accent, dateStrip, dateInk;
  final Map<String, bool> socials;
  final String? fontFamily; // headline font token
  final bool showBrand;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'logoAssetId': logoAssetId,
        'brandName': brandName,
        'footerText': footerText,
        'accent': accent,
        'dateStrip': dateStrip,
        'dateInk': dateInk,
        'socials': socials,
        'fontFamily': fontFamily,
        'showBrand': showBrand,
      };

  static final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');
  static String _color(Object? v, String fb) => v is String && _hex.hasMatch(v) ? v.toLowerCase() : fb;

  static BrandKit? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['name'] is! String) return null;
    final s = j['socials'];
    return BrandKit(
      id: j['id'] as String,
      name: j['name'] as String,
      logoAssetId: j['logoAssetId'] is String ? j['logoAssetId'] as String : null,
      brandName: j['brandName'] is String ? j['brandName'] as String : 'Chameleon',
      footerText: j['footerText'] is String ? j['footerText'] as String : 'Chameleon',
      accent: _color(j['accent'], '#0750ad'),
      dateStrip: _color(j['dateStrip'], '#0750ad'),
      dateInk: _color(j['dateInk'], '#141820'),
      socials: s is Map ? {for (final e in s.entries) if (e.value is bool) '${e.key}': e.value as bool} : const {},
      fontFamily: j['fontFamily'] is String ? j['fontFamily'] as String : null,
      showBrand: j['showBrand'] != false,
    );
  }

  /// Captures the brand identity of [doc] (video settings + accent fills + headline font).
  static BrandKit capture(Map<String, dynamic> doc, {required String name, String? id}) {
    final v = doc['video'] is Map ? Map<String, dynamic>.from(doc['video'] as Map) : const <String, dynamic>{};
    String? fill, font;
    for (final b in (doc['blocks'] as List? ?? const [])) {
      if (b is! Map) continue;
      if (b['role'] == 'masthead' && b['fill'] is String) fill = b['fill'] as String;
      if (b['role'] == 'headline') font = (b['font'] as Map?)?['family'] as String?;
    }
    final s = v['socials'];
    return BrandKit(
      id: id ?? 'kit_${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      logoAssetId: v['logoAssetId'] is String ? v['logoAssetId'] as String : null,
      brandName: '${v['brandName'] ?? 'Chameleon'}',
      footerText: '${v['footerText'] ?? 'Chameleon'}',
      accent: _color(fill, '#0750ad'),
      dateStrip: _color(v['dateStrip'], '#0750ad'),
      dateInk: _color(v['dateInk'], '#141820'),
      socials: s is Map ? {for (final e in s.entries) if (e.value is bool) '${e.key}': e.value as bool} : const {},
      fontFamily: font,
      showBrand: v['showBrand'] != false,
    );
  }

  /// Applies this kit to [s] as ONE undo step. Video posts get the full identity (logo, brand,
  /// footer mark, date badge, socials); every design gets the accent divider and headline font.
  void apply(EditorSession s) {
    final doc = s.document;
    s.beginGroup();
    final blocks = (doc['blocks'] as List?) ?? const [];
    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i] as Map;
      if (b['role'] == 'masthead' || b['role'] == 'footer') s.set('/blocks/$i/fill', accent);
      if (b['role'] == 'headline' && fontFamily != null) s.set('/blocks/$i/font/family', fontFamily);
    }
    if (doc['video'] is Map) {
      final v = Map<String, dynamic>.from(doc['video'] as Map);
      v['logoAssetId'] = logoAssetId;
      v['brandName'] = brandName;
      v['footerText'] = footerText;
      v['dateStrip'] = dateStrip;
      v['dateInk'] = dateInk;
      v['showBrand'] = showBrand;
      if (socials.isNotEmpty) v['socials'] = {...Map<String, dynamic>.from(v['socials'] as Map? ?? const {}), ...socials};
      s.set('/video', v);
    }
    s.endGroup();
  }
}

/// Brand kits persisted locally as JSON in the core's preference store (SQLite).
class BrandKitStore {
  BrandKitStore(this.engine);
  final ChameleonEngine engine;
  static const prefKey = 'brandKits';

  List<BrandKit> load() {
    var raw = engine.getPref(prefKey);
    if (raw is String) {
      try {
        raw = jsonDecode(raw);
      } on FormatException {
        raw = null;
      }
    }
    if (raw is! List) return [];
    return raw.map(BrandKit.fromJson).whereType<BrandKit>().toList();
  }

  void _save(List<BrandKit> kits) => engine.setPref(prefKey, [for (final k in kits) k.toJson()]);

  BrandKit saveCurrent(Map<String, dynamic> doc, String name) {
    final kits = load();
    final kit = BrandKit.capture(doc, name: name.trim().isEmpty ? 'Brand kit ${kits.length + 1}' : name.trim());
    _save([...kits, kit]);
    return kit;
  }

  void rename(String id, String name) {
    final kits = load();
    for (final k in kits) {
      if (k.id == id) k.name = name.trim().isEmpty ? k.name : name.trim();
    }
    _save(kits);
  }

  void delete(String id) => _save(load()..removeWhere((k) => k.id == id));
}
