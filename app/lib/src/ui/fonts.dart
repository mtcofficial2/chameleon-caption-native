/// Font catalog mirrored from the web app's catalog/fonts.ts. Bundled faces render exactly;
/// the rest fall back to the closest bundled serif/sans in the C++ text engine.
class FontOption {
  const FontOption(this.token, this.label, this.group);
  final String token;
  final String label;
  final String group;
}

/// Quick headline pills from Inspector.svelte (Figtree / Newsreader / Oxygen).
/// The web pill wrote 'sans' under a Figtree label; here the Figtree pill really sets Figtree.
const quickFonts = <FontOption>[
  FontOption('figtree', 'Figtree', 'Sans'),
  FontOption('newsreader', 'Newsreader', 'Serif'),
  FontOption('oxygen', 'Oxygen', 'Sans'),
];

const allFonts = <FontOption>[
  FontOption('sans', 'System Sans', 'System'),
  FontOption('serif', 'System Serif', 'System'),
  FontOption('newsreader', 'Newsreader', 'Serif'),
  FontOption('fraunces', 'Fraunces', 'Serif'),
  FontOption('source-serif', 'Source Serif', 'Serif'),
  FontOption('playfair', 'Playfair Display', 'Serif'),
  FontOption('literata', 'Literata', 'Serif'),
  FontOption('garamond', 'EB Garamond', 'Serif'),
  FontOption('bodoni', 'Bodoni Moda', 'Serif'),
  FontOption('cormorant', 'Cormorant', 'Serif'),
  FontOption('lora', 'Lora', 'Serif'),
  FontOption('crimson', 'Crimson Pro', 'Serif'),
  FontOption('outfit', 'Outfit', 'Sans'),
  FontOption('manrope', 'Manrope', 'Sans'),
  FontOption('sora', 'Sora', 'Sans'),
  FontOption('figtree', 'Figtree', 'Sans'),
  FontOption('oxygen', 'Oxygen', 'Sans'),
  FontOption('space', 'Space Grotesk', 'Sans'),
  FontOption('archivo', 'Archivo', 'Sans'),
  FontOption('oswald', 'Oswald', 'Sans'),
  FontOption('syne', 'Syne', 'Sans'),
  FontOption('dm', 'DM Sans', 'Sans'),
  FontOption('shoulders', 'Big Shoulders', 'Sans'),
];

/// presets.ts
const palettes = <(String, String)>[
  ('Chameleon blue', '#0750ad'),
  ('Ink', '#10233f'),
  ('Crimson', '#8d1d2c'),
  ('Forest', '#0f6a4c'),
  ('Black', '#1a1a1a'),
];
const cardWidths = <(String, int)>[('Compact', 760), ('Wide', 1000)];
const photoAspects = <(String, String, int, int)>[
  ('9/16', 'Vertical 9:16', 9, 16),
  ('4/5', 'Portrait 4:5', 4, 5),
  ('3/4', 'Portrait 3:4', 3, 4),
  ('1/1', 'Square 1:1', 1, 1),
  ('16/9', 'Landscape 16:9', 16, 9),
];
const videoAspects = <(String, String, int, int)>[('9/16', '9/16', 9, 16), ('4/5', '4/5', 4, 5), ('1/1', '1/1', 1, 1)];
const socials = <(String, String)>[('facebook', 'Facebook'), ('tiktok', 'TikTok'), ('instagram', 'Instagram'), ('x', 'X'), ('youtube', 'YouTube'), ('whatsapp', 'WhatsApp')];
const maxExportSeconds = 180.0;
int heightForAspect(String aspect, [int width = 1080]) {
  final a = [...photoAspects].firstWhere((x) => x.$1 == aspect, orElse: () => photoAspects.first);
  return (width * a.$4 / a.$3).round();
}

/// Frame / card styles the C++ renderer draws. "newsroom" is the user's original classic newsroom card
/// (3-line date badge with binder rings, inset white caption card, open bottom-left frame, logo/monogram,
/// red footer divider, six social marks) and stays the default.
const frameStyles = <(String, String, String)>[
  ('newsroom', 'Newsroom', 'Classic · original card'),
  ('minimal', 'Minimal', 'Thin frame, pill date'),
  ('fullBleed', 'Full-Bleed', 'Breaking · dark scrim'),
  ('splitScreen', 'Split-Screen', 'Photo over brand panel'),
  ('pullQuote', 'Pull-Quote', 'Editorial quote card'),
  ('magazine', 'Magazine', 'Masthead cover'),
];
const accentColors = <String>['#e5484d', '#0750ad', '#10233f', '#8d1d2c', '#0f6a4c', '#1a1a1a'];
const badgeColors = <String>['#0750ad', '#e5484d', '#141820', '#ffffff', '#0f6a4c'];
