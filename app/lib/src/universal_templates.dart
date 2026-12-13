import 'dart:convert';

import 'engine/engine.dart';

/// v2.1.9 universal templates: every template (built-in or saved) works for BOTH photos and videos.
/// How a project starts from a template.
enum TemplateStart {
  /// A photo graphic (picks a gallery photo); Export & Share still offers the 8 s Zoom In & Out MP4 or a lossless PNG.
  photo('photo-graphic', 'Use with Photo'),

  /// A real video project (picks a gallery clip) wearing the template's full design.
  video('video', 'Use with Video'),

  /// The template's own format with no media yet: edit the text first, add a photo or a video later in the editor.
  blank('', 'Start blank (card only)');

  const TemplateStart(this.kindId, this.label);
  final String kindId;
  final String label;
}

/// The one badge every template shows: nothing is locked to a single media type any more.
const universalBadge = 'Photo & Video';

/// Built-in starters: (name, subtitle, kind of the original design, video frame or null).
const starterSpecs = <(String, String, DesignKind, String?)>[
  ('Newsroom (Classic)', 'Your original caption card', DesignKind.captionCard, null),
  ('Newsroom Video', 'Date badge, frame, logo, socials', DesignKind.video, 'newsroom'),
  ('Minimal Video', 'Thin frame, pill date', DesignKind.video, 'minimal'),
  ('Photo Graphic', 'Photo behind the card', DesignKind.photoGraphic, null),
];

String starterId(String name) => 'starter-${name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}';

/// The built-in starters as real template documents (id `starter-…`), so they start and apply exactly like saved templates.
List<Map<String, dynamic>> starterTemplates(ChameleonEngine engine) {
  if (!engine.available) return const [];
  final out = <Map<String, dynamic>>[];
  for (final (name, _, kind, frame) in starterSpecs) {
    final s = engine.newDocument(kind);
    try {
      if (frame != null) s.set('/video/frame', frame);
      final t = jsonDecode(s.makeTemplate(name)) as Map<String, dynamic>;
      t['id'] = starterId(name);
      out.add(t);
    } finally {
      s.dispose();
    }
  }
  return out;
}

bool isBuiltInTemplate(Map<String, dynamic> t) => '${t['id']}'.startsWith('starter-');

/// Look label shown under a template name (frame / format of the design it was made from) - never a media lock.
String templateLook(Map<String, dynamic> t) {
  final frame = ((t['document'] as Map?)?['video'] as Map?)?['frame'] ?? ((t['document'] as Map?)?['card'] as Map?)?['style'];
  return frame is String && frame.isNotEmpty ? frame : 'newsroom'; // no explicit style = the default newsroom card
}

/// Search / category filter over templates: layout look (frame), name, All / Built-in / Mine.
bool templateMatches(Map<String, dynamic> t, String filter, {String query = ''}) {
  final look = templateLook(t);
  final ok = switch (filter) {
    'Built-in' => isBuiltInTemplate(t),
    'Mine' => !isBuiltInTemplate(t),
    'Newsroom' => look == 'newsroom',
    'Minimal' => look == 'minimal',
    _ => true,
  };
  return ok && (query.isEmpty || '${t['name']}'.toLowerCase().contains(query.toLowerCase()));
}
