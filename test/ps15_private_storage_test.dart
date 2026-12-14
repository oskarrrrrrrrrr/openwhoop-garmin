// PS-15: private health data leaves Documents (visible in the iOS Files app).
// The Garmin day cache moves to Application Support without a refetch, a
// reset during a running Garmin ingest leaves no cache or insights file, and
// the SQLite database moves on iOS with its -wal/-shm/-journal sidecars.
// Synthetic data only.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/coach/coach_engine.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/db_location.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/sync/reset_gate.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _profile = Profile(ageYears: 30, weightKg: 75, heightCm: 180, sex: 'm');
const _cacheName = 'garmin_day_history_cache.json';
const _insightsName = 'garmin_history_insights.json';

/// Documents and Application Support as two separate folders, as on iOS.
class _Paths extends PathProviderPlatform {
  _Paths(this.docs, this.support);
  final String docs;
  final String support;

  @override
  Future<String?> getApplicationDocumentsPath() async => docs;
  @override
  Future<String?> getApplicationSupportPath() async => support;
  @override
  Future<String?> getTemporaryPath() async => support;
}

/// [n] synthetic nights ending yesterday-ish, enough for the Körper-Check.
List<GarminDayInput> _days(int n) => [
  for (var i = 0; i < n; i++)
    () {
      final dt = DateTime.utc(2026, 9, 1).add(Duration(days: i));
      final date = '${dt.year}-${dt.month.toString().padLeft(2, '0')}-'
          '${dt.day.toString().padLeft(2, '0')}';
      final start = dt.millisecondsSinceEpoch;
      final wobble = (i % 3) - 1.0;
      return GarminDayInput(
        date: date,
        restingHr: 52 + 2 * wobble,
        hrvNightlyMs: 55 + 2 * wobble,
        respRate: 14 + 0.2 * wobble,
        skinTempDeltaC: 0.05 * wobble,
        spo2Avg: 96,
        steps: 9000,
        bodyBatteryMax: 80,
        hrSeries: [
          for (var m = 0; m < 420; m += 5)
            GarminTimedValue(start + m * 60000, 52 + wobble),
        ],
        sleep: GarminSleepInput(
          startMs: start,
          endMs: start + 7 * 3600 * 1000,
          totalSleepSec: 7 * 3600,
        ),
      );
    }(),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory docs;
  late Directory support;
  late String dbDir;
  late PathProviderPlatform originalPaths;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'ps15_private_storage_test.db';
    dbDir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
    root = await Directory.systemTemp.createTemp('ps15-');
    docs = await Directory(p.join(root.path, 'Documents')).create();
    support = await Directory(p.join(root.path, 'Application Support')).create();
    originalPaths = PathProviderPlatform.instance;
    addTearDown(() async {
      ResetGate.resetForTest();
      PathProviderPlatform.instance = originalPaths;
      debugUseIosDatabaseLocation = null;
      debugResetAppDatabasesDir();
      await LocalDb.close();
      await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
      await root.delete(recursive: true);
    });
  });

  test('local feedback replaces, clears and never moves to Documents', () async {
    PathProviderPlatform.instance = _Paths(docs.path, support.path);
    const date = '2026-04-04';
    await GarminIngest.recordCheckFeedback(date, true);
    expect(await GarminIngest.checkFeedback(date), isTrue);
    await GarminIngest.recordCheckFeedback(date, false, signals: {'hrv'});
    expect(await GarminIngest.checkFeedback(date), isFalse);
    expect(await docs.list().isEmpty, isTrue);
    await GarminIngest.clearHistory();
    expect(await GarminIngest.checkFeedback(date), isNull);
  });

  test('a corrupt feedback file is moved aside and read as empty', () async {
    PathProviderPlatform.instance = _Paths(docs.path, support.path);
    const date = '2026-04-04';
    final file = File(p.join(support.path, '$_insightsName.feedback'));
    for (final bad in ['{"2026-04-04": "si', '["not", "a", "map"]']) {
      await file.writeAsString(bad);
      expect(await GarminIngest.checkFeedback(date), isNull);
      expect(await file.exists(), isFalse, reason: bad);
    }
    final aside = support
        .listSync()
        .map((e) => p.basename(e.path))
        .where((n) => n.startsWith('$_insightsName.feedback.corrupt-'));
    expect(aside, isNotEmpty, reason: 'kept, never deleted');

    // Neither the sync nor the Today card is blocked by it.
    await file.writeAsString('{oops');
    final res = await GarminIngest.ingestDays(_days(20),
        profile: _profile, mergeWithLocalCache: true);
    expect(res.daysWritten, greaterThan(0));
    await file.writeAsString('{oops');
    await GarminIngest.loadKoerperCheckHistory();
    // And a new answer is stored over it.
    await file.writeAsString('{oops');
    await GarminIngest.recordCheckFeedback(date, true);
    expect(await GarminIngest.checkFeedback(date), isTrue);
  });

  test('a journal tag or a feedback answer re-runs the Körper-Check memo',
      () async {
    PathProviderPlatform.instance = _Paths(docs.path, support.path);
    final days = _days(30);
    await GarminIngest.ingestDays(days,
        profile: _profile, mergeWithLocalCache: true);
    final first = await GarminIngest.loadKoerperCheckHistory();
    expect(first, isNotNull);
    expect(await GarminIngest.loadKoerperCheckHistory(), same(first),
        reason: 'nothing changed: memo hit');

    // Marked sick in the journal; the cache file is untouched.
    await LocalDb.putJournal(days.last.date, '["sick"]', '');
    final afterTag = await GarminIngest.loadKoerperCheckHistory();
    expect(afterTag, isNot(same(first)));
    expect(await GarminIngest.loadKoerperCheckHistory(), same(afterTag));

    // An unrelated tag does not invalidate it.
    await LocalDb.putJournal(days.first.date, '["sauna"]', '');
    expect(await GarminIngest.loadKoerperCheckHistory(), same(afterTag));

    // A false-alarm answer does.
    await GarminIngest.recordCheckFeedback(days[10].date, false,
        signals: {'hrv'});
    expect(await GarminIngest.loadKoerperCheckHistory(), isNot(same(afterTag)));
  });

  test('journal tags explain the next night and exclude the sick day', () {
    final days = _days(2);
    final nights = GarminIngest.koerperNightsOf(days, tags: {
      days.first.date: {'alcohol', 'vaccination'},
      days.last.date: {'sick'},
    });
    expect(nights.first.alcohol, isFalse);
    expect(nights.last.alcohol, isTrue);
    expect(nights.last.vaccination, isTrue);
    expect(nights.last.markedSick, isTrue);
  });

  group('Garmin day cache', () {
    test('an old cache in Documents is moved, content kept, not refetched',
        () async {
      // An older build: Documents and the cache are the same place.
      PathProviderPlatform.instance = _Paths(docs.path, docs.path);
      final days = _days(70); // past the 60-day backfill span
      await GarminIngest.ingestDays(days,
          profile: _profile, mergeWithLocalCache: true);
      final old = File(p.join(docs.path, _cacheName));
      expect(await old.exists(), isTrue);
      final content = await old.readAsString();
      // A temp sibling an interrupted write left behind.
      await File('${old.path}.tmp').writeAsString('[]');

      // The update: the cache now belongs in Application Support.
      PathProviderPlatform.instance = _Paths(docs.path, support.path);
      // A short sync window, so the cached history covers the backfill
      // span: nothing has to be fetched again.
      final today = DateTime.parse(days.last.date).add(const Duration(days: 1));
      expect(await GarminIngest.effectiveSyncWindow(3, now: today), 3);

      final moved = File(p.join(support.path, _cacheName));
      expect(await moved.readAsString(), content);
      expect(await old.exists(), isFalse);
      expect(await File('${old.path}.tmp').exists(), isFalse);
      expect(docs.listSync().map((e) => p.basename(e.path)),
          isNot(contains(startsWith(_cacheName))));

      // The Körper-Check reads the moved file.
      expect(await GarminIngest.loadKoerperCheckHistory(), isNotNull);

      // The next merge writes in the new place, keeping every cached day.
      await GarminIngest.ingestDays([days.last],
          profile: _profile, mergeWithLocalCache: true);
      expect(await old.exists(), isFalse);
      final rows = await moved.readAsString();
      expect(rows, contains(days.first.date));
    });

    test('clearHistory deletes the new cache and any copy in Documents',
        () async {
      PathProviderPlatform.instance = _Paths(docs.path, support.path);
      await GarminIngest.ingestDays(_days(20),
          profile: _profile, mergeWithLocalCache: true);
      expect(await File(p.join(support.path, _cacheName)).exists(), isTrue);
      expect(await File(p.join(support.path, _insightsName)).exists(), isTrue);
      // A Documents copy that appeared after the move (restored by hand).
      await File(p.join(docs.path, _cacheName)).writeAsString('[]');
      await File(p.join(docs.path, '$_cacheName.tmp')).writeAsString('[]');

      await GarminIngest.clearHistory();
      for (final d in [docs, support]) {
        expect(
          d.listSync().map((e) => p.basename(e.path)),
          isNot(contains(startsWith('garmin_'))),
          reason: d.path,
        );
      }
      expect(await GarminIngest.loadKoerperCheckHistory(), isNull);
    });
  });

  group('reset during a running Garmin sync', () {
    test('a reset mid-ingest waits for it and leaves no file behind',
        () async {
      PathProviderPlatform.instance = _Paths(docs.path, support.path);
      Future<void>? reset;
      var waited = false;
      final res = await GarminIngest.ingestDays(
        _days(30),
        profile: _profile,
        mergeWithLocalCache: true,
        onProgress: (done, _) {
          if (done != 1 || reset != null) return;
          // "Alles zurücksetzen" pressed while the first day was written:
          // the same order as AppState.resetAllData.
          ResetGate.enter();
          expect(GarminIngest.ingestRunning, isTrue);
          reset = () async {
            waited = await GarminIngest.waitForIngestsToStop();
            await GarminIngest.clearHistory();
            await LocalDb.wipeAll();
          }();
        },
      );
      await reset;
      ResetGate.leave();

      expect(waited, isTrue);
      expect(res.cancelled, isTrue);
      expect(GarminIngest.ingestRunning, isFalse);
      expect(support.listSync(), isEmpty);
      expect(docs.listSync(), isEmpty);
      final db = await LocalDb.instance;
      final rows = await db.rawQuery(
          'SELECT COUNT(*) AS n FROM day_result');
      expect(rows.single['n'], 0, reason: 'no day written after the wipe');
    });

    test('a sync that fetched before the reset writes nothing after it',
        () async {
      PathProviderPlatform.instance = _Paths(docs.path, support.path);
      // The sync reads the generation, then waits on Garmin…
      final generation = ResetGate.generation;
      // …while the whole reset runs.
      ResetGate.enter();
      await GarminIngest.clearHistory();
      ResetGate.leave();
      final res = await GarminIngest.ingestDays(
        _days(20),
        profile: _profile,
        mergeWithLocalCache: true,
        resetGeneration: generation,
      );
      expect(res.daysWritten, 0);
      expect(res.cancelled, isTrue);
      expect(support.listSync(), isEmpty);
      expect(docs.listSync(), isEmpty);
    });
  });

  group('SQLite location on iOS', () {
    Future<void> put(String path, String text) =>
        File(path).writeAsString(text);

    test('the database and its wal/shm/journal move, content kept', () async {
      final from = docs.path;
      final to = p.join(support.path, 'databases');
      for (final s in ['', '-wal', '-shm', '-journal']) {
        await put(p.join(from, 'openstrap.db$s'), 'main$s');
      }
      // A quarantined copy from a rebuild is the user's data too.
      await put(p.join(from, 'openstrap.db.unopenable-17'), 'q');
      await put(p.join(from, 'openstrap.db.unopenable-17-wal'), 'qw');
      // User-facing files stay in Documents.
      await Directory(p.join(from, 'OpenStrap Backups')).create();
      await put(p.join(from, 'WHOOP-Import.zip'), 'zip');

      final r = await migrateDatabaseFiles(
          from: from, to: to, dbName: 'openstrap.db');
      expect(r.keptBecauseTargetExists, isEmpty);
      for (final s in ['', '-wal', '-shm', '-journal']) {
        expect(await File(p.join(to, 'openstrap.db$s')).readAsString(),
            'main$s');
        expect(await File(p.join(from, 'openstrap.db$s')).exists(), isFalse);
      }
      expect(await File(p.join(to, 'openstrap.db.unopenable-17-wal'))
          .readAsString(), 'qw');
      expect(docs.listSync().map((e) => p.basename(e.path)).toSet(),
          {'OpenStrap Backups', 'WHOOP-Import.zip'});

      // Idempotent: a second launch finds nothing to do and changes nothing.
      final again = await migrateDatabaseFiles(
          from: from, to: to, dbName: 'openstrap.db');
      expect(again.moved, isEmpty);
      expect(again.keptBecauseTargetExists, isEmpty);
      expect(await File(p.join(to, 'openstrap.db')).readAsString(), 'main');
    });

    test('an existing target is never overwritten; the source stays',
        () async {
      final from = docs.path;
      final to = p.join(support.path, 'databases');
      await Directory(to).create(recursive: true);
      await put(p.join(from, 'openstrap.db'), 'old');
      await put(p.join(from, 'openstrap.db-wal'), 'old-wal');
      await put(p.join(to, 'openstrap.db'), 'new');

      final r = await migrateDatabaseFiles(
          from: from, to: to, dbName: 'openstrap.db');
      expect(r.keptBecauseTargetExists, ['openstrap.db']);
      expect(r.log.join(), contains('kept openstrap.db'));
      expect(await File(p.join(to, 'openstrap.db')).readAsString(), 'new');
      expect(await File(p.join(to, 'openstrap.db-wal')).exists(), isFalse,
          reason: "the old wal must not join the new file");
      expect(await File(p.join(from, 'openstrap.db')).readAsString(), 'old');
      expect(await File(p.join(from, 'openstrap.db-wal')).readAsString(),
          'old-wal');
    });

    test('a move a crash interrupted is finished on the next launch',
        () async {
      final from = docs.path;
      final to = p.join(support.path, 'databases');
      await Directory(to).create(recursive: true);
      // The -wal reached the new folder; the main file and -shm did not.
      await put(p.join(to, 'openstrap.db-wal'), 'wal');
      await put(p.join(from, 'openstrap.db'), 'main');
      await put(p.join(from, 'openstrap.db-shm'), 'shm');

      await migrateDatabaseFiles(from: from, to: to, dbName: 'openstrap.db');
      expect(await File(p.join(to, 'openstrap.db')).readAsString(), 'main');
      expect(await File(p.join(to, 'openstrap.db-wal')).readAsString(), 'wal');
      expect(await File(p.join(to, 'openstrap.db-shm')).readAsString(), 'shm');
      expect(docs.listSync(), isEmpty);
    });

    test('LocalDb opens the moved database: the rows come along', () async {
      PathProviderPlatform.instance = _Paths(docs.path, support.path);
      // An older build: the database in sqflite's folder (Documents on iOS).
      await databaseFactory.setDatabasesPath(docs.path);
      addTearDown(() => databaseFactory.setDatabasesPath(dbDir));
      debugUseIosDatabaseLocation = false;
      var db = await LocalDb.instance;
      await db.execute('CREATE TABLE ps15_probe (v TEXT)');
      await db.insert('ps15_probe', {'v': 'synthetic'});
      await LocalDb.close();
      expect(await File(p.join(docs.path, LocalDb.dbName)).exists(), isTrue);

      // The update, on iOS.
      debugUseIosDatabaseLocation = true;
      debugResetAppDatabasesDir();
      final dir = await appDatabasesDir();
      expect(dir, p.join(support.path, 'databases'));
      db = await LocalDb.instance;
      expect(db.path, p.join(dir, LocalDb.dbName));
      expect(await db.query('ps15_probe'), [
        {'v': 'synthetic'},
      ]);
      expect(LocalDb.databaseFileBytes(), completion(greaterThan(0)));
      expect(
        docs.listSync().map((e) => p.basename(e.path)),
        isNot(contains(startsWith(LocalDb.dbName))),
      );
      await LocalDb.close();
      await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
    });

    test('a sidecar in both folders no longer blocks every launch: the '
        'orphan in the new folder is set aside, the group moves', () async {
      PathProviderPlatform.instance = _Paths(docs.path, support.path);
      await databaseFactory.setDatabasesPath(docs.path);
      addTearDown(() => databaseFactory.setDatabasesPath(dbDir));
      debugUseIosDatabaseLocation = true;
      debugResetAppDatabasesDir();
      final target = Directory(p.join(support.path, 'databases'));
      await target.create(recursive: true);
      final src = p.join(docs.path, LocalDb.dbName);
      final dst = p.join(target.path, LocalDb.dbName);
      await File(src).writeAsString('main');
      await File('$src-wal').writeAsString('wal');
      await File('$src-shm').writeAsString('shm');
      // Left by an earlier move whose main file never arrived.
      await File('$dst-shm').writeAsString('orphan');

      expect(await appDatabasesDir(), target.path);
      expect(await File(dst).readAsString(), 'main');
      expect(await File('$dst-wal').readAsString(), 'wal');
      expect(await File('$dst-shm').readAsString(), 'shm',
          reason: 'the sidecar that belongs to the main file');
      final aside = target
          .listSync()
          .map((e) => p.basename(e.path))
          .where((n) => n.startsWith('${LocalDb.dbName}-shm.orphan-'))
          .toList();
      expect(aside, hasLength(1), reason: 'renamed, never deleted');
      expect(await File(p.join(target.path, aside.single)).readAsString(),
          'orphan');
      expect(await File(src).exists(), isFalse);
      expect(
        docs.listSync().map((e) => p.basename(e.path)),
        isNot(contains(startsWith(LocalDb.dbName))),
      );
    });

    test('a sidecar in both folders with the main file already moved stays '
        'put', () async {
      final from = docs.path;
      final to = p.join(support.path, 'databases');
      await Directory(to).create(recursive: true);
      await put(p.join(to, 'openstrap.db'), 'new');
      await put(p.join(to, 'openstrap.db-wal'), 'new-wal');
      await put(p.join(from, 'openstrap.db-wal'), 'old-wal');

      final r = await migrateDatabaseFiles(
          from: from, to: to, dbName: 'openstrap.db');
      expect(r.moved, isEmpty);
      expect(await File(p.join(to, 'openstrap.db-wal')).readAsString(),
          'new-wal');
      expect(await File(p.join(from, 'openstrap.db-wal')).readAsString(),
          'old-wal');
    });

    test('Android keeps getDatabasesPath()', () async {
      debugUseIosDatabaseLocation = false;
      expect(await appDatabasesDir(), await databaseFactory.getDatabasesPath());
    });
  });

  group('coach chats', () {
    test('chats in Documents move to Application Support; reset sweeps both',
        () async {
      PathProviderPlatform.instance = _Paths(docs.path, support.path);
      await File(p.join(docs.path, 'coach_s_local_1.json')).writeAsString('{}');
      await File(p.join(docs.path, 'coach_idx_local.json')).writeAsString('[]');
      await File(p.join(docs.path, 'coach_s_local_2.json.tmp'))
          .writeAsString('{');
      await File(p.join(docs.path, 'keep.txt')).writeAsString('x');

      final dir = await CoachEngine.chatFilesDirectory();
      expect(dir.path, support.path);
      expect(
        support.listSync().map((e) => p.basename(e.path)).toSet(),
        {'coach_s_local_1.json', 'coach_idx_local.json'},
      );
      expect(docs.listSync().map((e) => p.basename(e.path)), ['keep.txt']);

      // A stray copy back in Documents is still deleted by the reset.
      await File(p.join(docs.path, 'coach_s_local_3.json')).writeAsString('{}');
      expect(await CoachEngine.deleteAllSavedSessions(), 0);
      expect(support.listSync(), isEmpty);
      expect(docs.listSync().map((e) => p.basename(e.path)), ['keep.txt']);
    });
  });
}
