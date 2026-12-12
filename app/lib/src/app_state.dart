import 'package:flutter/foundation.dart';

import 'engine/engine.dart';

enum AppTab { home, studio, designs, account }

class AppState extends ChangeNotifier {
  AppState(this.engine);
  final ChameleonEngine engine;
  AppTab tab = AppTab.home;
  EditorSession? session;
  bool signedIn = false;
  /// Set when a Photo graphic / Video post is started so the editor opens the gallery picker.
  bool pendingPick = false;

  void selectTab(AppTab t) {
    if (t == AppTab.studio) {
      openStudio();
      return;
    }
    if (tab == AppTab.studio) saveCurrent();
    tab = t;
    notifyListeners();
  }

  /// Studio opens the last design, like the web app's Studio tab.
  void openStudio() {
    if (session != null) {
      tab = AppTab.studio;
      notifyListeners();
      return;
    }
    final last = engine.getPref('lastProjectId');
    final list = engine.listDesigns();
    final id = list.any((d) => d['id'] == last) ? last as String : (list.isEmpty ? null : list.first['id'] as String);
    if (id != null) openDesign(id);
  }

  void saveCurrent() {
    final s = session;
    if (s != null) engine.saveDesign(s.toJson());
  }

  void _remember(EditorSession s) => engine.setPref('lastProjectId', s.document['id']);

  void startDesign(DesignKind kind) {
    saveCurrent();
    session?.dispose();
    final s = engine.newDocument(kind);
    session = s;
    pendingPick = kind != DesignKind.captionCard;
    saveCurrent();
    _remember(s);
    tab = AppTab.studio;
    notifyListeners();
  }

  void startFromTemplate(String templateJson, DesignKind kind) {
    startDesign(kind);
    session!.applyTemplate(templateJson);
    pendingPick = kind != DesignKind.captionCard;
    saveCurrent();
    notifyListeners();
  }

  void openDesign(String id) {
    final json = engine.loadDesign(id);
    if (json == null) return;
    saveCurrent();
    session?.dispose();
    final s = engine.openDocument(json);
    session = s;
    pendingPick = false;
    _remember(s);
    tab = AppTab.studio;
    notifyListeners();
  }

  void deleteDesign(String id) {
    final s = session;
    if (s != null && s.document['id'] == id) {
      s.dispose();
      session = null;
    }
    engine.deleteDesign(id);
    notifyListeners();
  }

  void refresh() => notifyListeners();

  /// Validates a .chameleon.json in the C++ core, stores it locally and opens it. Returns an error message or null.
  String? importDesign(String json) {
    try {
      final probe = engine.openDocument(json);
      final id = probe.document['id'] as String;
      engine.saveDesign(probe.toJson());
      probe.dispose();
      openDesign(id);
      return null;
    } on Object catch (e) {
      return 'Not a valid Chameleon design: $e';
    }
  }
}
