import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'src/app_state.dart';
import 'src/engine/engine.dart';
import 'src/ui/app_shell.dart';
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
];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final engine = ChameleonEngine.open();
  if (engine.available) {
    final sw = Stopwatch()..start();
    for (final (token, weight, file) in bundledFonts) {
      final data = await rootBundle.load('assets/fonts/$file');
      engine.registerFont(token, weight, data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    }
    debugPrint('[chameleon] fonts loaded in ${sw.elapsedMilliseconds} ms, text backend=${engine.textBackend}');
    try {
      final dir = await getApplicationDocumentsDirectory();
      engine.openStore('${dir.path}/chameleon.db');
    } on Object catch (e) {
      debugPrint('[chameleon] store unavailable: $e');
    }
  }
  runApp(ChameleonApp(state: AppState(engine)));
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
