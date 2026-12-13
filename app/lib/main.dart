import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'src/app_state.dart';
import 'src/engine/engine.dart';
import 'src/ui/app_shell.dart';
import 'src/ui/wave2b_widgets.dart';
import 'src/ui/theme.dart';

/// Bundled OFL fonts -> C++ text engine (stb_truetype), loaded once at startup.
const bundledFonts = <(String, int, String)>[
  ('sans', 400, 'Roboto-400.ttf'),
  ('sans', 600, 'Roboto-600.ttf'),
  ('sans', 700, 'Roboto-700.ttf'),
  ('serif', 400, 'PlayfairDisplay-400.ttf'),
  ('serif', 700, 'PlayfairDisplay-700.ttf'),
  ('playfair', 400, 'PlayfairDisplay-400.ttf'),
  ('playfair', 700, 'PlayfairDisplay-700.ttf'),
  ('figtree', 400, 'Figtree-400.ttf'),
  ('figtree', 700, 'Figtree-700.ttf'),
  ('figtree', 800, 'Figtree-800.ttf'),
  ('oswald', 600, 'Oswald-600.ttf'),
  ('newsreader', 700, 'Newsreader-700.ttf'),
  ('oxygen', 400, 'Oxygen-Regular.ttf'),
  ('oxygen', 700, 'Oxygen-Bold.ttf'),
  // Emoji fallback (Noto Emoji, OFL) so emoji never render as tofu boxes.
  ('emoji', 500, 'emoji-500.ttf'),
  // All 23 web font tokens (static OFL instances from Google Fonts, regular + bold).
  ('newsreader', 400, 'newsreader-400.ttf'),
  ('fraunces', 400, 'fraunces-400.ttf'),
  ('fraunces', 700, 'fraunces-700.ttf'),
  ('source-serif', 400, 'source-serif-400.ttf'),
  ('source-serif', 700, 'source-serif-700.ttf'),
  ('literata', 400, 'literata-400.ttf'),
  ('literata', 700, 'literata-700.ttf'),
  ('garamond', 400, 'garamond-400.ttf'),
  ('garamond', 700, 'garamond-700.ttf'),
  ('bodoni', 400, 'bodoni-400.ttf'),
  ('bodoni', 700, 'bodoni-700.ttf'),
  ('cormorant', 400, 'cormorant-400.ttf'),
  ('cormorant', 700, 'cormorant-700.ttf'),
  ('lora', 400, 'lora-400.ttf'),
  ('lora', 700, 'lora-700.ttf'),
  ('crimson', 400, 'crimson-400.ttf'),
  ('crimson', 700, 'crimson-700.ttf'),
  ('outfit', 400, 'outfit-400.ttf'),
  ('outfit', 700, 'outfit-700.ttf'),
  ('manrope', 400, 'manrope-400.ttf'),
  ('manrope', 700, 'manrope-700.ttf'),
  ('sora', 400, 'sora-400.ttf'),
  ('sora', 700, 'sora-700.ttf'),
  ('space', 400, 'space-400.ttf'),
  ('space', 700, 'space-700.ttf'),
  ('archivo', 400, 'archivo-400.ttf'),
  ('archivo', 700, 'archivo-700.ttf'),
  ('oswald', 400, 'oswald-400.ttf'),
  ('oswald', 700, 'oswald-700.ttf'),
  ('syne', 400, 'syne-400.ttf'),
  ('syne', 700, 'syne-700.ttf'),
  ('dm', 400, 'dm-400.ttf'),
  ('dm', 700, 'dm-700.ttf'),
  ('shoulders', 400, 'shoulders-400.ttf'),
  ('shoulders', 700, 'shoulders-700.ttf'),
  ('oxygen', 300, 'oxygen-300.ttf'),
];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final engine = ChameleonEngine.open();
  if (engine.available) {
    final sw = Stopwatch()..start();
    final blobs = await Future.wait([for (final f in bundledFonts) rootBundle.load('assets/fonts/${f.$3}')]);
    for (var i = 0; i < bundledFonts.length; i++) {
      final (token, weight, _) = bundledFonts[i];
      final data = blobs[i];
      engine.registerFont(token, weight, data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    }
    debugPrint('[chameleon] fonts loaded in ${sw.elapsedMilliseconds} ms, text backend=${engine.textBackend}');
    try {
      final dir = await getApplicationDocumentsDirectory();
      engine.openStore('${dir.path}/chameleon.db');
      final n = await loadCustomFonts(engine);  // imported .ttf/.otf (custom:<slug>) from app storage
      if (n > 0) debugPrint('[chameleon] custom fonts loaded: $n');
    } on Object catch (e) {
      debugPrint('[chameleon] store unavailable: $e');
    }
  }
  final state = AppState(engine);
  runApp(ChameleonApp(state: state));
  if (engine.available) state.listenForAuth();
}

class ChameleonApp extends StatelessWidget {
  const ChameleonApp({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Chameleon Caption Studio',
      debugShowCheckedModeBanner: false,
      theme: studioTheme(),
      home: AppShell(state: state),
    );
  }
}
