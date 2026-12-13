import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/wave3d_widgets.dart';
import 'package:chameleon_studio/src/wave3d.dart';
import 'package:chameleon_studio/src/x_edit_prefs.dart';
import 'package:chameleon_studio/src/x_project_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// v2.2.3 Wave 3D: Trash, version history, pin / sort, storage manager, intro / outro stingers.
class _MemPrefs implements ChameleonEngine {
  final prefs = <String, Object?>{};
  @override
  void setPref(String key, Object? value) => value == null ? prefs.remove(key) : prefs[key] = jsonDecode(jsonEncode(value));
  @override
  Object? getPref(String key) => prefs[key];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cc_w3d');
    XEditPrefsStore.debugDirectory = tmp;
    Wave3dDirs.debugRoot = tmp;
  });
  tearDown(() {
    XEditPrefsStore.debugDirectory = null;
    Wave3dDirs.debugRoot = null;
    try {
      tmp.deleteSync(recursive: true);
    } on Object {
      // ignore
    }
  });

  group('trash store', () {
    test('put -> list -> take, newest first, 30-day purge', () {
      final t = TrashStore(directory: Directory('${tmp.path}/trash'));
      const day = Duration.millisecondsPerDay;
      final now = DateTime(2026, 12, 13).millisecondsSinceEpoch;
      t.put(TrashItem(kind: 'project', id: 'p1', name: 'Old', deletedAtMs: now - 31 * day, data: {'id': 'p1'}));
      t.put(TrashItem(kind: 'project', id: 'p2', name: 'Two', deletedAtMs: now - 2 * day, data: {'id': 'p2', 'name': 'Two'}, prefs: {'clip': '/c.mp4'}, tweet: {'text': 'hi'}));
      t.put(TrashItem(kind: 'template', id: 't1', name: 'Look', deletedAtMs: now - day, data: {'id': 't1'}));
      final l = TrashStore(directory: Directory('${tmp.path}/trash')).list(nowMs: now); // fresh instance (app restart)
      expect([for (final i in l) i.id], ['t1', 'p2']); // p1 auto-purged, newest first
      expect(File('${tmp.path}/trash/project_p1.json').existsSync(), isFalse);
      expect(l[1].daysLeft(now), 28);
      expect(l[1].prefs['clip'], '/c.mp4');
      final back = t.take(l[1].key)!;
      expect((back.tweet as Map)['text'], 'hi');
      expect(t.list(nowMs: now).length, 1);
      t.empty();
      expect(t.list(nowMs: now), isEmpty);
    });
  });

  group('version history', () {
    test('save -> survives a fresh store -> delete; default labels', () {
      final v = VersionHistoryStore(directory: Directory('${tmp.path}/versions'));
      expect(v.nextLabel('prj_a'), 'Draft 1');
      v.save('prj_a', {'id': 'prj_a', 'name': 'A1'}, nowMs: 1000);
      final s2 = v.save('prj_a', {'id': 'prj_a', 'name': 'A2'}, label: '  Before trim ', tweet: {'text': 't'}, nowMs: 2000);
      v.save('prj_b', {'id': 'prj_b'}, nowMs: 1500);
      final again = VersionHistoryStore(directory: Directory('${tmp.path}/versions'));
      final l = again.list('prj_a');
      expect([for (final s in l) s.label], ['Before trim', 'Draft 1']);
      expect(l.first.document['name'], 'A2');
      expect((l.first.tweet as Map)['text'], 't');
      again.delete('prj_a', s2.id);
      expect(v.list('prj_a').single.label, 'Draft 1');
      expect(v.list('prj_b').length, 1);
      v.deleteAll('prj_a');
      expect(v.list('prj_a'), isEmpty);
    });
  });

  group('pin & sort', () {
    final items = [
      {'id': 'a', 'name': 'zebra', 'kind': 'video', 'updatedAt': '2026-12-10T00:00:00Z'},
      {'id': 'b', 'name': 'Apple', 'kind': 'caption-card', 'updatedAt': '2026-12-12T00:00:00Z'},
      {'id': 'c', 'name': 'mango', 'kind': 'photo-graphic', 'updatedAt': '2026-12-11T00:00:00Z'},
      {'id': 'd', 'name': 'Kiwi', 'document': {'kind': 'video'}, 'updatedAt': '2026-12-13T00:00:00Z'},
    ];
    List<String> ids(List<Map<String, dynamic>> l) => [for (final m in l) '${m['id']}'];
    test('newest / name / type, pinned always first', () {
      expect(ids(sortItems(items, ItemSort.newest, {})), ['d', 'b', 'c', 'a']);
      expect(ids(sortItems(items, ItemSort.name, {})), ['b', 'd', 'c', 'a']);
      expect(ids(sortItems(items, ItemSort.type, {})), ['c', 'd', 'a', 'b']);
      expect(ids(sortItems(items, ItemSort.name, {'a'})), ['a', 'b', 'd', 'c']);
      expect(ids(sortItems(items, ItemSort.newest, {'c', 'a'})), ['c', 'a', 'd', 'b']);
    });
    test('pins + sort choice persist in prefs for projects and templates', () {
      final e = _MemPrefs();
      final p = PinPrefs(e);
      expect(p.toggle('project', 'x'), isTrue);
      expect(p.toggle('template', 't'), isTrue);
      expect(PinPrefs(e).isPinned('project', 'x'), isTrue);
      expect(PinPrefs(e).isPinned('project', 't'), isFalse);
      expect(p.toggle('project', 'x'), isFalse);
      expect(p.pinned('project'), isEmpty);
      expect(p.sort('template'), ItemSort.newest);
      p.setSort('template', ItemSort.type);
      expect(PinPrefs(e).sort('template'), ItemSort.type);
      expect(PinPrefs(e).sort('project'), ItemSort.newest);
    });
  });

  group('storage manager', () {
    StorageRoots roots() => StorageRoots(docs: Directory('${tmp.path}/docs'), support: Directory('${tmp.path}/files'), temp: Directory('${tmp.path}/cache'));
    void put(String rel, int n, {DateTime? at}) {
      final f = File('${tmp.path}/$rel')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(n, 7));
      f.setLastModifiedSync(at ?? DateTime(2026, 1, 1));
    }

    test('category breakdown + safe cache and orphan cleanup', () {
      put('docs/chameleon.db', 1000);
      put('docs/trash/project_a.json', 200);
      put('docs/versions/a.json', 300);
      put('docs/assets/used.png', 4000);
      put('docs/assets/orphan.png', 5000);
      put('docs/x_videos/clip_used.mp4', 6000);
      put('docs/assets/fresh.png', 700, at: DateTime.now());
      put('files/clips/c.mp4', 900);
      put('files/whisper-models/ggml-base.bin', 8000);
      put('cache/export_1.mp4', 3000);
      put('cache/overlay.png', 100, at: DateTime.now());
      final m = StorageManager(roots());
      final r = m.scan();
      expect(r.bytes[StorageCategory.projects], 1500);
      expect(r.bytes[StorageCategory.media], 4000 + 5000 + 6000 + 700 + 900);
      expect(r.bytes[StorageCategory.caches], 3100);
      expect(r.bytes[StorageCategory.whisper], 8000);
      expect(r.total, 1500 + 16600 + 3100 + 8000);
      expect(m.clearCaches(), 3000); // the fresh (in-progress) temp file stays
      expect(File('${tmp.path}/cache/overlay.png').existsSync(), isTrue);
      final refs = '{"assetId":"ast_1"}\n${tmp.path}/docs/assets/used.png\nclip_used.mp4';
      expect(m.cleanOrphans(refs), 5000); // fresh and referenced files are kept
      expect(File('${tmp.path}/docs/assets/orphan.png').existsSync(), isFalse);
      expect(File('${tmp.path}/docs/assets/used.png').existsSync(), isTrue);
      expect(File('${tmp.path}/files/clips/c.mp4').existsSync(), isTrue); // native folders are never cleaned
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
    });

    testWidgets('storage manager screen shows categories and reclaims', (tester) async {
      put('cache/a.tmp', 2048);
      final e = _MemPrefs();
      await tester.pumpWidget(MaterialApp(home: StorageManagerScreen(state: _FakeState.of(e), roots: roots())));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('storage-caches')), findsOneWidget);
      expect(find.text('2.0 KB'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('clear-caches')));
      await tester.pump();
      expect(find.textContaining('reclaimed 2.0 KB'), findsOneWidget);
    });
  });

  group('stingers', () {
    test('config defaults OFF, persists per project, clamps', () {
      final e = _MemPrefs();
      expect(StingerConfig.of(e, 'p').enabled, isFalse);
      const StingerConfig(intro: true, seconds: 2.0, tagline: 'Follow @news').save(e, 'p');
      final c = StingerConfig.of(e, 'p');
      expect(c.intro, isTrue);
      expect(c.outro, isFalse);
      expect(c.seconds, 2.0);
      expect(StingerConfig.fromJson({'seconds': 99}).seconds, 3.0);
      expect(StingerConfig.of(e, 'other').enabled, isFalse);
    });
    test('brand comes from the masthead, socials and logo', () {
      final doc = {
        'blocks': [
          {'role': 'masthead', 'text': 'KAMPALA DAILY', 'fill': '#e5484d'},
        ],
        'video': {
          'logoAssetId': 'ast_logo',
          'socials': [
            {'platform': 'x', 'handle': 'kampaladaily'},
          ],
        },
      };
      final b = stingerBrand(doc, const StingerConfig(outro: true));
      expect(b.title, 'KAMPALA DAILY');
      expect(b.subtitle, 'Follow @kampaladaily');
      expect(b.accent, '#e5484d');
      expect(b.logoAssetId, 'ast_logo');
      expect(stingerBrand(doc, const StingerConfig(title: 'Mine', tagline: 'Subscribe')).subtitle, 'Subscribe');
      expect(stingerBrand(const {}, const StingerConfig()).title, 'Chameleon');
    });
  });

  // ---- real C++ core
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;
  AppState newState() {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    engine.openStore('${tmp.path}/t.db');
    return AppState(engine,
        xTweets: XProjectStore(directory: Directory('${tmp.path}/x')..createSync()),
        trash: TrashStore(directory: Directory('${tmp.path}/trash')),
        versions: VersionHistoryStore(directory: Directory('${tmp.path}/versions')));
  }

  group('core', () {
    test('delete -> Trash -> restore -> permanent delete (projects and templates)', () {
      final s = newState();
      s.startDesign(DesignKind.photoGraphic);
      final id = '${s.session!.document['id']}';
      s.session!.set('/name', 'Budget story');
      s.saveCurrent();
      s.engine.setPref('clip:$id', '/clip.mp4');
      s.pins.toggle('project', id);
      s.deleteDesign(id);
      expect(s.engine.listDesigns().where((d) => d['id'] == id), isEmpty);
      final t = s.trash.list();
      expect(t.single.name, 'Budget story');
      expect(s.pins.isPinned('project', id), isFalse);
      expect(s.restoreFromTrash(t.single.key), isNull);
      expect(s.engine.listDesigns().where((d) => d['id'] == id).single['name'], 'Budget story');
      expect(s.engine.getPref('clip:$id'), '/clip.mp4');
      expect(s.trash.list(), isEmpty);
      s.deleteDesign(id);
      s.deleteFromTrash(s.trash.list().single.key);
      expect(s.trash.list(), isEmpty);
      expect(s.engine.listDesigns().where((d) => d['id'] == id), isEmpty);
      // templates
      s.startDesign(DesignKind.video);
      s.engine.saveTemplate(s.session!.makeTemplate('My look'));
      final tid = '${s.engine.listTemplates().single['id']}';
      s.deleteTemplate(tid);
      expect(s.engine.listTemplates(), isEmpty);
      expect(s.restoreFromTrash(s.trash.list().single.key), isNull);
      expect(s.engine.listTemplates().single['name'], 'My look');
      s.deleteTemplate(tid);
      s.emptyTrash();
      expect(s.trash.list(), isEmpty);
    }, skip: skip);

    test('version history: snapshot, fresh store, restore is one undo step', () {
      final s = newState();
      s.startDesign(DesignKind.photoGraphic);
      final ss = s.session!;
      final id = '${ss.document['id']}';
      final hi = (ss.document['blocks'] as List).indexWhere((b) => b['role'] == 'headline');
      ss.set('/blocks/$hi/text', 'First version');
      s.versions.save(id, ss.document, label: 'v1');
      ss.set('/blocks/$hi/text', 'Second version');
      ss.set('/name', 'Renamed');
      final snap = VersionHistoryStore(directory: Directory('${tmp.path}/versions')).list(id).single;
      expect(restoreSnapshotInto(ss, snap), isTrue);
      expect((ss.document['blocks'] as List)[hi]['text'], 'First version');
      expect(ss.document['id'], id);
      ss.undo();
      expect((ss.document['blocks'] as List)[hi]['text'], 'Second version');
      expect(ss.document['name'], 'Renamed');
    }, skip: skip);

    test('stinger PNG renders natively and the export payload is built', () async {
      final doc = {'blocks': [{'role': 'masthead', 'text': 'NEWS', 'fill': '#0750ad'}]};
      final a = await stingerExportArgs(const StingerConfig(intro: true, outro: true, seconds: 2.0), doc, width: 360, height: 640, dir: tmp.path);
      expect(a['introMs'], 2000);
      expect(a['outroMs'], 2000);
      for (final k in ['introPath', 'outroPath']) {
        final f = File(a[k]! as String);
        expect(f.existsSync(), isTrue);
        final b = f.readAsBytesSync();
        expect(b.sublist(1, 4), 'PNG'.codeUnits);
        expect((b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19], 360);
      }
      expect(await stingerExportArgs(const StingerConfig(), doc, width: 360, height: 640, dir: tmp.path), isEmpty);
    }, skip: skip);

    testWidgets('trash screen restores and empties', (tester) async {
      final s = newState();
      s.startDesign(DesignKind.photoGraphic);
      final id = '${s.session!.document['id']}';
      s.deleteDesign(id);
      final key = s.trash.list().single.key;
      await tester.pumpWidget(MaterialApp(home: TrashScreen(state: s)));
      expect(find.textContaining('30 days left'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('restore-$key')));
      await tester.pump();
      expect(s.engine.listDesigns().where((d) => d['id'] == id).length, 1);
      expect(find.textContaining('stay here for 30 days'), findsOneWidget);
    }, skip: skip != null);
  });
}

/// Minimal AppState for screens that only need prefs / trash.
class _FakeState {
  static AppState of(ChameleonEngine e) => AppState(e, xTweets: XProjectStore(directory: Directory.systemTemp), trash: TrashStore(directory: Directory.systemTemp.createTempSync('t')), versions: VersionHistoryStore());
}
