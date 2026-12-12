import 'dart:convert';

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'engine/engine.dart';
import 'media.dart';
import 'phase2.dart';
import 'sync/account_service.dart';

enum AppTab { home, studio, designs, account }

class AppState extends ChangeNotifier {
  AppState(this.engine);
  final ChameleonEngine engine;
  AppTab tab = AppTab.home;
  EditorSession? session;
  late final AccountService account = AccountService(engine)..onPulled = notifyListeners;
  bool get signedIn => account.signedIn;
  /// Background MP4 exports (one at a time, Android progress notification); shown as a pill in the top bars.
  final ExportQueue exports = ExportQueue();
  /// Shared media waiting for the user's choice ("New Photo Post" vs "Use as Quote Screenshot").
  final pendingShare = ValueNotifier<Map<String, dynamic>?>(null);
  /// Media to load into the next opened editor (Share to Chameleon), consumed by EditorScreen.
  Map<String, dynamic>? sharedForEditor;

  /// chameleon://auth/callback deep links (cold start and while running) finish magic-link / Google sign-in.
  Future<void> listenForAuth() async {
    MediaService.wire();
    MediaService.authLinks.addListener(() {
      final l = MediaService.authLinks.value;
      if (l != null) account.handleAuthUrl(l).then((_) => notifyListeners());
    });
    MediaService.sharedMedia.addListener(() {
      final m = MediaService.sharedMedia.value;
      if (m != null) handleShared(m);
    });
    try {
      final shared = await MediaService.consumeShared();
      if (shared != null) handleShared(shared);
    } on Object {
      // No platform channel in tests.
    }
    try {
      final first = await MediaService.consumeAuthUrl();
      if (first != null) await account.handleAuthUrl(first);
    } on Object {
      // No platform channel in tests.
    }
    if (account.signedIn && syncEnabled) unawaited(account.sync());
  }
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
    account.recordDeletion('project', id);
    notifyListeners();
  }

  /// Bulk delete from Recents: the same per-project flow (local store + cloud-sync tombstones).
  void deleteDesigns(Iterable<String> ids) {
    for (final id in ids.toList()) {
      deleteDesign(id);
    }
  }

  void refresh() => notifyListeners();

  /// Share to Chameleon: videos open a new Video post; images open a Photo post, or ask when a project is open.
  ShareRoute handleShared(Map<String, dynamic> m) {
    final route = routeShared(m, hasOpenProject: session != null && tab == AppTab.studio);
    switch (route) {
      case ShareRoute.videoPost:
        openShared(m, DesignKind.video);
      case ShareRoute.photoPost:
        openShared(m, DesignKind.photoGraphic);
      case ShareRoute.askImage:
        pendingShare.value = m;
        notifyListeners();
      case ShareRoute.ignore:
        break;
    }
    return route;
  }

  /// Creates a project of [kind] pre-loaded with shared media (the editor attaches it on open).
  void openShared(Map<String, dynamic> m, DesignKind kind) {
    pendingShare.value = null;
    startDesign(kind);
    pendingPick = false;
    sharedForEditor = {...m, 'as': kind == DesignKind.video ? 'video' : 'photo'};
    notifyListeners();
  }

  /// Uses a shared image as the open project's quote screenshot.
  void useSharedAsQuote(Map<String, dynamic> m) {
    pendingShare.value = null;
    sharedForEditor = {...m, 'as': 'quote'};
    tab = AppTab.studio;
    notifyListeners();
  }

  /// Cloud Sync switch on the Account screen (automatic sync at launch). Defaults to on.
  bool get syncEnabled => engine.getPref('sync:enabled') != false;
  set syncEnabled(bool v) {
    engine.setPref('sync:enabled', v);
    if (v && account.signedIn) unawaited(account.sync());
    notifyListeners();
  }

  /// Deletes every local design and template (Account › Reset app data).
  void resetLocalData() {
    session?.dispose();
    session = null;
    for (final d in engine.listDesigns()) {
      engine.deleteDesign('${d['id']}');
    }
    for (final t in engine.listTemplates()) {
      engine.deleteTemplate('${t['id']}');
    }
    tab = AppTab.home;
    notifyListeners();
  }

  Map<String, dynamic>? _template(String id) {
    for (final t in engine.listTemplates()) {
      if (t['id'] == id) return Map<String, dynamic>.from(t);
    }
    return null;
  }

  void renameTemplate(String id, String name) {
    final t = _template(id);
    if (t == null) return;
    t['name'] = name;
    t['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    engine.saveTemplate(jsonEncode(t));
    notifyListeners();
  }

  void duplicateTemplate(String id) {
    final t = _template(id);
    if (t == null) return;
    final now = DateTime.now().toUtc().toIso8601String();
    t['id'] = 'tpl_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    t['name'] = '${t['name']} copy';
    t['createdAt'] = now;
    t['updatedAt'] = now;
    engine.saveTemplate(jsonEncode(t));
    notifyListeners();
  }

  void deleteTemplate(String id) {
    engine.deleteTemplate(id);
    account.recordDeletion('template', id);
    notifyListeners();
  }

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
