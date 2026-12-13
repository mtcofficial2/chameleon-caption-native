import 'dart:convert';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'engine/engine.dart';
import 'media.dart';
import 'phase2.dart';
import 'wave2.dart';
import 'wave2c.dart';
import 'sync/account_service.dart';
import 'universal_templates.dart';
import 'ui/quote_edit.dart';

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
  /// v2.1: a shared blog / post link waiting for the Import from Link / Blog sheet (opened by AppShell).
  final pendingLink = ValueNotifier<String?>(null);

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

  /// v2.1: writes an imported post title + source credit (and optionally its featured image) into [ss] as one undo step.
  /// v2.1.6: [quote] (a rendered tweet header + traffic bar PNG) is attached to the card in the same undo step; the headline is then
  /// cleared ([clearHeadline]) so the tweet text is not shown twice.
  void applyPostImport(EditorSession ss, {required String title, required Map<String, Object> credit, String? imagePath, ({String path, int width, int height})? quote, bool clearHeadline = false}) {
    ss.beginGroup();
    final i = (ss.document['blocks'] as List).indexWhere((b) => b['role'] == 'headline');
    if (i >= 0 && title.trim().isNotEmpty) ss.set('/blocks/$i/text', title.trim());
    if (i >= 0 && clearHeadline && title.trim().isEmpty) ss.set('/blocks/$i/text', '');
    ss.set('/credit', credit);
    if (imagePath != null && ss.document['kind'] == 'photo-graphic') {
      final id = 'ast_post_${DateTime.now().millisecondsSinceEpoch}';
      final png = imagePath.toLowerCase().endsWith('.png');
      engine.registerAsset(id, png ? 'image/png' : 'image/jpeg', imagePath);
      engine.setPref('asset:$id', imagePath);
      ss.setAsset(id, imagePath);
      ss.set('/canvas/background/assetId', id);
    }
    if (quote != null) attachQuoteImage(ss, quote.path, quote.width.toDouble(), quote.height.toDouble(), save: false);
    ss.endGroup();
    saveCurrent();
    notifyListeners();
  }

  /// Registers [path] as a quote asset and puts it on the headline card. Returns null on success or a short reason.
  String? attachQuoteImage(EditorSession ss, String path, double w, double h, {String contentType = 'image/png', bool save = true}) {
    final id = 'ast_quote_${DateTime.now().microsecondsSinceEpoch}';
    engine.registerAsset(id, contentType, path);
    engine.setPref('asset:$id', path);
    ss.setAsset(id, path);
    final err = QuoteEdit.apply(ss, id: id, width: w, height: h);
    if (save) {
      saveCurrent();
      notifyListeners();
    }
    return err;
  }

  /// v2.1: a new Photo card from an imported post (opens the gallery picker only when there is no featured image).
  void startFromPostImport({required String title, required Map<String, Object> credit, String? imagePath, ({String path, int width, int height})? quote, bool clearHeadline = false}) {
    startDesign(DesignKind.photoGraphic);
    pendingPick = imagePath == null;
    applyPostImport(session!, title: title, credit: credit, imagePath: imagePath, quote: quote, clearHeadline: clearHeadline);
  }

  void startFromTemplate(String templateJson, DesignKind kind) {
    startDesign(kind);
    session!.applyTemplate(templateJson);
    pendingPick = kind != DesignKind.captionCard;
    saveCurrent();
    notifyListeners();
  }

  /// v2.1.9 universal templates: starts a project from ANY template (built-in or saved) as a photo, a video or a blank card.
  /// Photo / Video open the gallery picker (the template's full design is applied first, the media is the project's own);
  /// blank keeps the template's own format and does not ask for media (add a photo or a video later inside the editor).
  void startFromTemplateAs(Map<String, dynamic> template, TemplateStart mode) {
    final own = DesignKind.fromId('${template['kind']}');
    final kind = mode == TemplateStart.blank ? own : DesignKind.fromId(mode.kindId);
    startDesign(kind);
    session!.applyTemplate(jsonEncode(template));
    pendingPick = mode != TemplateStart.blank && kind != DesignKind.captionCard;
    saveCurrent();
    notifyListeners();
  }

  /// Switches the open project's media type in place (photo <-> video <-> text card): the design, headline, credit, tags and
  /// stickers move over; the old photo / clip stays out of the project. One undo step. Returns false when nothing changed.
  bool convertSessionKind(DesignKind target) {
    final s = session;
    if (s == null || s.document['kind'] == target.id) return false;
    final ok = s.applyTemplate(jsonEncode({'convertKind': target.id}));
    if (!ok) return false;
    pendingPick = false;
    saveCurrent();
    notifyListeners();
    return true;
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
    final all = carousels;
    final c = carouselOf(all, id);
    if (c != null) {
      c.slides.remove(id);
      if (c.slides.length < 2) all.remove(c.id);
      _saveCarousels(all);
    }
    notifyListeners();
  }

  /// Bulk delete from Recents: the same per-project flow (local store + cloud-sync tombstones).
  void deleteDesigns(Iterable<String> ids) {
    for (final id in ids.toList()) {
      deleteDesign(id);
    }
  }

  void refresh() => notifyListeners();

  // ---------------------------------------------------------------- Wave 2: duplicate + carousel
  /// One-tap Duplicate: clones project [id] (look, brand, socials, tags, folder, media, stickers) under a
  /// fresh id and "<Title> (Copy)", saves it at the top of Recents and returns the new id.
  String? duplicateDesign(String id) {
    if (session != null && session!.document['id'] == id) saveCurrent();
    final json = engine.loadDesign(id);
    if (json == null) return null;
    final src = Map<String, dynamic>.from(jsonDecode(json) as Map);
    final copy = duplicateDocument(src, takenNames: [for (final d in engine.listDesigns()) '${d['name']}']);
    try {
      final probe = engine.openDocument(jsonEncode(copy));
      engine.saveDesign(probe.toJson());
      probe.dispose();
    } on Object {
      return null;
    }
    for (final k in projectPrefKeys) {
      final v = engine.getPref('$k:$id');
      if (v != null) engine.setPref('$k:${copy['id']}', v);
    }
    notifyListeners();
    return copy['id'] as String;
  }

  Map<String, Carousel> get carousels => carouselsFrom(engine.getPref('carousels'));
  void _saveCarousels(Map<String, Carousel> m) => engine.setPref('carousels', carouselsToPref(m));
  Carousel? carouselFor(String projectId) => carouselOf(carousels, projectId);

  /// New Carousel (Projects Home): two linked photo slides sharing one look; opens slide 1.
  void startCarousel() {
    startDesign(DesignKind.photoGraphic);
    final first = session!.document['id'] as String;
    session!.set('/name', 'Carousel · slide 1');
    saveCurrent();
    makeCarousel(first);
  }

  /// Turns photo project [projectId] into a carousel (it becomes slide 1, plus a fresh slide 2).
  Carousel? makeCarousel(String projectId) {
    final all = carousels;
    final have = carouselOf(all, projectId);
    if (have != null) return have;
    final c = Carousel('car_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}', [projectId]);
    all[c.id] = c;
    _saveCarousels(all);
    addSlide(projectId, open: false);
    notifyListeners();
    return carouselFor(projectId);
  }

  /// Ends the carousel (the slides stay as normal photo projects).
  void dissolveCarousel(String projectId) {
    final all = carousels;
    final c = carouselOf(all, projectId);
    if (c == null) return;
    all.remove(c.id);
    _saveCarousels(all);
    notifyListeners();
  }

  /// Applies the open slide's look to every other slide (brand kit, card style, colors, fonts, socials).
  void syncCarouselLook() {
    final s = session;
    if (s == null) return;
    final c = carouselFor(s.document['id'] as String);
    if (c == null) return;
    saveCurrent();
    for (final id in c.slides) {
      if (id == s.document['id']) continue;
      final json = engine.loadDesign(id);
      if (json == null) continue;
      try {
        final next = syncLook(s.document, Map<String, dynamic>.from(jsonDecode(json) as Map));
        final probe = engine.openDocument(jsonEncode(next));
        engine.saveDesign(probe.toJson());
        probe.dispose();
      } on Object {
        // a slide that cannot take the look keeps its own
      }
    }
  }

  /// Adds a slide after [afterId] with the same look (blank headline, no photo). [duplicate] copies the
  /// whole slide instead (its photo, headline, quote and stickers too).
  String? addSlide(String afterId, {bool duplicate = false, bool open = true}) {
    final all = carousels;
    final c = carouselOf(all, afterId);
    if (c == null || !c.canAdd) return null;
    if (session != null && session!.document['id'] == afterId) saveCurrent();
    final json = engine.loadDesign(afterId);
    if (json == null) return null;
    final src = Map<String, dynamic>.from(jsonDecode(json) as Map);
    final copy = duplicateDocument(src);
    copy['name'] = 'Carousel · slide ${c.slides.length + 1}';
    if (!duplicate) {
      for (final b in (copy['blocks'] as List)) {
        if (b['role'] == 'headline') b['text'] = '';
      }
      (copy['canvas']['background'] as Map)['assetId'] = null;
      copy.remove('overlays');
      copy.remove('compare');
      final card = copy['card'];
      if (card is Map) {
        card['quoteAssetId'] = null;
        card['quoteAspect'] = null;
      }
    }
    try {
      final probe = engine.openDocument(jsonEncode(copy));
      engine.saveDesign(probe.toJson());
      probe.dispose();
    } on Object {
      return null;
    }
    c.add(copy['id'] as String, after: afterId);
    _saveCarousels(all);
    if (open) switchSlide(copy['id'] as String);
    notifyListeners();
    return copy['id'] as String;
  }

  void switchSlide(String id) {
    syncCarouselLook();
    openDesign(id);
  }

  void moveSlide(String id, int dir) {
    final all = carousels;
    final c = carouselOf(all, id);
    if (c != null && c.move(id, dir)) {
      _saveCarousels(all);
      notifyListeners();
    }
  }

  /// Deletes slide [id] (a carousel keeps at least 2 slides) and opens its neighbour.
  bool deleteSlide(String id) {
    final all = carousels;
    final c = carouselOf(all, id);
    if (c == null || !c.canRemove) return false;
    final i = c.indexOf(id);
    c.remove(id);
    _saveCarousels(all);
    deleteDesign(id);
    openDesign(c.slides[i.clamp(0, c.slides.length - 1)]);
    return true;
  }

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
      case ShareRoute.link:
        pendingLink.value = null;
        pendingLink.value = '${m['text']}';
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

  /// v2.1.4: saves a video-motion copy of a photo / card template ("name · Video"): same look plus the photo -> video
  /// motion (its own, else the default 8 s Zoom In & Out). Returns the new template id (null for unknown / video templates).
  String? convertTemplateToVideo(String id, {MotionSettings? motion}) {
    final t = _template(id);
    if (t == null || t['kind'] == 'video') return null;
    final c = templateAsVideo(t, motion: motion);
    final now = DateTime.now().toUtc().toIso8601String();
    c['id'] = 'tpl_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    c['name'] = '${t['name']} · Video'.substring(0, math.min('${t['name']} · Video'.length, 40));
    c['createdAt'] = now;
    c['updatedAt'] = now;
    engine.saveTemplate(jsonEncode(c));
    notifyListeners();
    return c['id'] as String;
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
