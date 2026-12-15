// PS-18: missing Garmin nights are fetched again, a few per sync, with a
// backoff, and given up after a few attempts. Synthetic days only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/derivation_engine.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/local_repository.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/import/garmin_night_gaps.dart';
import 'package:openstrap_edge/integrations/garmin_connect.dart';
import 'package:openstrap_edge/sync/garmin_cloud_background.dart';
import 'package:openstrap_edge/sync/garmin_post_sync.dart';
import 'package:openstrap_edge/sync/reset_gate.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _profile = Profile(ageYears: 30, weightKg: 75, heightCm: 180, sex: 'm');
const _cacheName = 'garmin_day_history_cache.json';
const _gapName = 'garmin_night_gaps.json';

class _Repo extends LocalRepository {}

class _Paths extends PathProviderPlatform {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => p.join(dir, 'docs');
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

String _fmt(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// [age] days before [now]'s local date.
String _ago(int age, DateTime now) =>
    _fmt(DateTime(now.year, now.month, now.day - age));

/// A worn day without a night: steps, an HR series, stress, Body Battery.
GarminDayInput _dayOnly(String date, {int index = 0}) {
  final start = DateTime.parse(date).toUtc().millisecondsSinceEpoch;
  return GarminDayInput(
    date: date,
    steps: 8000 + index,
    stressAvg: 30,
    bodyBatteryMax: 70,
    hrSeries: [
      for (var m = 0; m < 600; m += 10)
        GarminTimedValue(start + (9 * 60 + m) * 60000, 70),
    ],
  );
}

/// A night only, as a refetch brings it back.
GarminDayInput _nightOnly(String date, {double hrv = 58}) {
  final start =
      DateTime.parse(date).toUtc().millisecondsSinceEpoch - 2 * 3600 * 1000;
  return GarminDayInput(
    date: date,
    restingHr: 51,
    hrvNightlyMs: hrv,
    respRate: 14.2,
    garminSleepScore: 80,
    sleep: GarminSleepInput(
      startMs: start,
      endMs: start + 7 * 3600 * 1000,
      totalSleepSec: 7 * 3600,
    ),
  );
}

/// A complete day: the worn day plus its night.
GarminDayInput _full(String date, int i) {
  final day = _dayOnly(date, index: i);
  final night = _nightOnly(date, hrv: 55 + (i % 3) * 2.0);
  return GarminDayInput(
    date: date,
    steps: day.steps,
    stressAvg: day.stressAvg,
    bodyBatteryMax: day.bodyBatteryMax,
    hrSeries: day.hrSeries,
    restingHr: night.restingHr,
    hrvNightlyMs: night.hrvNightlyMs,
    respRate: night.respRate,
    garminSleepScore: night.garminSleepScore,
    sleep: night.sleep,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('gap rule', () {
    test('a worn day without any night value is a gap', () {
      expect(isNightGap(_dayOnly('2026-11-01')), isTrue);
      // Resting HR alone is no night: Garmin reports it for any day.
      expect(
        isNightGap(
          GarminDayInput(date: '2026-11-01', steps: 5000, restingHr: 55),
        ),
        isTrue,
      );
    });

    test('any one night value closes it', () {
      for (final d in [
        GarminDayInput(date: 'd', steps: 1, hrvNightlyMs: 50),
        GarminDayInput(
          date: 'd',
          steps: 1,
          hrv5MinSeries: const [GarminTimedValue(1, 50)],
        ),
        GarminDayInput(date: 'd', steps: 1, respRate: 14),
        GarminDayInput(date: 'd', steps: 1, garminSleepScore: 70),
        GarminDayInput(
          date: 'd',
          steps: 1,
          sleep: const GarminSleepInput(totalSleepSec: 3600),
        ),
      ]) {
        expect(isNightGap(d), isFalse);
      }
    });

    test('a day without daytime data is no gap (watch not worn)', () {
      expect(isNightGap(GarminDayInput(date: 'd')), isFalse);
      expect(isNightGap(GarminDayInput(date: 'd', steps: 0)), isFalse);
      for (final d in [
        GarminDayInput(date: 'd', stressAvg: 20),
        GarminDayInput(date: 'd', bodyBatteryMin: 20),
        GarminDayInput(date: 'd', hrSeries: const [GarminTimedValue(1, 60)]),
      ]) {
        expect(isNightGap(d), isTrue);
      }
    });
  });

  group('plan', () {
    final now = DateTime(2026, 12, 15, 9);
    List<GarminDayInput> cache(List<int> gapAges) => [
      for (var age = 40; age >= 0; age--)
        gapAges.contains(age)
            ? _dayOnly(_ago(age, now))
            : _full(_ago(age, now), age),
    ];

    test('at most N, newest first, never today, nothing past 30 days', () {
      final plan = planNightGaps(
        cached: cache([0, 2, 5, 8, 11, 31, 35]),
        ledger: const {},
        now: now,
      );
      expect(plan.refetch, [_ago(2, now), _ago(5, now), _ago(8, now)]);
      // Today and the fourth gap are remembered (the UI says "retrying"),
      // the gaps past 30 days are not looked at.
      expect(plan.ledger.keys.toSet(), {
        _ago(0, now),
        _ago(2, now),
        _ago(5, now),
        _ago(8, now),
        _ago(11, now),
      });
      expect(plan.ledger.values.every((e) => e.tries == 0), isTrue);
      expect(
        planNightGaps(
          cached: cache([2, 5]),
          ledger: const {},
          now: now,
          limit: 1,
        ).refetch,
        [_ago(2, now)],
      );
    });

    test('a day of the sync window is not fetched twice; it counts as an '
        'attempt when its backoff ran out', () {
      final plan = planNightGaps(
        cached: cache([1, 2, 5]),
        ledger: const {},
        now: now,
        justFetched: {_ago(0, now), _ago(1, now), _ago(2, now)},
      );
      expect(plan.refetch, [_ago(5, now)]);
      expect(plan.ledger[_ago(1, now)]!.tries, 1);
      expect(plan.ledger[_ago(2, now)]!.tries, 1);
      // An hour later the window fetches them again: no attempt, backoff.
      final later = planNightGaps(
        cached: cache([1, 2, 5]),
        ledger: plan.ledger,
        now: now.add(const Duration(hours: 1)),
        justFetched: {_ago(0, now), _ago(1, now), _ago(2, now)},
      );
      expect(later.ledger[_ago(1, now)]!.tries, 1);
    });

    test('a filled day leaves the ledger; entries far back are dropped', () {
      final plan = planNightGaps(
        cached: cache([]),
        ledger: {
          _ago(3, now): const NightGapEntry(tries: 2, lastTriedMs: 1),
          _ago(45, now): const NightGapEntry(tries: 4, lastTriedMs: 1),
          _ago(90, now): const NightGapEntry(tries: 4, lastTriedMs: 1),
        },
        now: now,
      );
      expect(plan.ledger.keys, [_ago(45, now)]);
      expect(
        nightGapStateOf(_ago(45, now), plan.ledger[_ago(45, now)]!, now),
        NightGapState.exhausted,
      );
    });

    test('backoff 6 h after the first empty fetch, then 24 h', () {
      final once = const NightGapEntry().tried(now);
      expect(nightRetryDue(once, now.add(const Duration(hours: 5))), isFalse);
      expect(nightRetryDue(once, now.add(const Duration(hours: 6))), isTrue);
      final twice = once.tried(now);
      expect(nightRetryDue(twice, now.add(const Duration(hours: 23))), isFalse);
      expect(nightRetryDue(twice, now.add(const Duration(hours: 24))), isTrue);
      final thrice = twice.tried(now);
      expect(
        nightRetryDue(thrice, now.add(const Duration(hours: 23))),
        isFalse,
      );
    });

    test('given up after 4 attempts or past 30 days', () {
      final date = _ago(3, now);
      var e = const NightGapEntry();
      for (var i = 0; i < 3; i++) {
        e = e.tried(now);
        expect(nightGapStateOf(date, e, now), NightGapState.retrying);
      }
      e = e.tried(now);
      expect(nightGapStateOf(date, e, now), NightGapState.exhausted);
      expect(
        planNightGaps(
          cached: cache([3]),
          ledger: {date: e},
          now: now.add(const Duration(days: 3)),
        ).refetch,
        isEmpty,
      );
      expect(
        nightGapStateOf(_ago(31, now), const NightGapEntry(), now),
        NightGapState.exhausted,
      );
    });

    test('the record step: filled leaves, empty counts, untried stays', () {
      final a = _ago(2, now), b = _ago(5, now), c = _ago(8, now);
      final out = recordNightRefetch(
        {
          a: const NightGapEntry(),
          b: const NightGapEntry(tries: 1, lastTriedMs: 1),
          c: const NightGapEntry(),
        },
        tried: {a, b},
        filled: {a},
        now: now,
      );
      expect(out.containsKey(a), isFalse);
      expect(out[b]!.tries, 2);
      expect(out[b]!.lastTriedMs, now.millisecondsSinceEpoch);
      expect(out[c], const NightGapEntry());
    });
  });

  group('refetch pass', () {
    late Directory dir;
    late String dbDir;
    late PathProviderPlatform originalPaths;
    late DateTime now;
    late List<int> gapAges;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDb.dbName = 'garmin_night_gaps_test.db';
      dbDir = await databaseFactory.getDatabasesPath();
      await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
      dir = await Directory.systemTemp.createTemp('ps18-');
      originalPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(dir.path);
      GarminNightGaps.debugSet(const {});
      // The ingest stamps "today" from the wall clock, so the synthetic
      // history ends on the real today.
      now = DateTime.now();
      gapAges = [0, 2, 5, 8, 11];
      await GarminIngest.ingestDays(
        [
          for (var age = 24; age >= 0; age--)
            gapAges.contains(age)
                ? _dayOnly(_ago(age, now), index: age)
                : _full(_ago(age, now), age),
        ],
        profile: _profile,
        mergeWithLocalCache: true,
      );
      addTearDown(() async {
        while (GarminIngest.shouldStop) {
          GarminIngest.releaseStopForReset();
        }
        ResetGate.resetForTest();
        PathProviderPlatform.instance = originalPaths;
        GarminNightGaps.debugSet(const {});
        await LocalDb.close();
        await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
        await dir.delete(recursive: true);
      });
    });

    Map<String, Map<String, dynamic>> cacheRows() => {
      for (final r
          in jsonDecode(File(p.join(dir.path, _cacheName)).readAsStringSync())
              as List)
        (r as Map<String, dynamic>)['date'] as String: r,
    };

    Future<Map<String, double>> series(String date) async {
      final db = await LocalDb.instance;
      final rows = await db.rawQuery(
        'SELECT key, value FROM metric_series WHERE date = ?',
        [date],
      );
      return {
        for (final r in rows)
          r['key'] as String: (r['value'] as num).toDouble(),
      };
    }

    test(
      'fills up to 3 nights, newest first, through the same evaluation',
      () async {
        final asked = <List<String>>[];
        final gap = _ago(2, now);
        expect((await series(gap)).containsKey('rmssd'), isFalse);
        expect(cacheRows()[gap]!['hrv'], isNull);

        final out = await GarminIngest.closeNightGaps(
          fetch: (dates) async {
            asked.add(dates);
            return (
              days: [for (final d in dates) _nightOnly(d)],
              tried: dates.toSet(),
              interrupted: false,
            );
          },
          profile: _profile,
          justFetched: {_ago(0, now)},
          resetGeneration: ResetGate.generation,
          now: now,
        );

        expect(asked, [
          [_ago(2, now), _ago(5, now), _ago(8, now)],
        ]);
        expect(out.filled, asked.single.toSet());
        expect(out.daysWritten, 3);
        // Merged into the cache: the day keeps its steps, gains the night.
        final row = cacheRows()[gap]!;
        expect(row['hrv'], 58);
        expect(row['steps'], isNotNull);
        // Written like a fresh day: the nightly evaluation is in the store.
        final s = await series(gap);
        expect(s['rmssd'], isNotNull);
        expect(s['resp_rate'], closeTo(14.2, 1e-9));
        expect(s['tst_min'], greaterThan(0));
        // Filled days leave the retry memory; today and the 4th gap stay.
        final ledger = await GarminIngest.debugNightGapLedger();
        expect(ledger.keys.toSet(), {_ago(0, now), _ago(11, now)});
        expect(GarminNightGaps.stateFor(_ago(11, now)), NightGapState.retrying);
        expect(GarminNightGaps.stateFor(gap), isNull);
      },
    );

    test('an empty refetch sets the backoff; the day is retried only after '
        'it, and given up after 4 attempts', () async {
      final gap = _ago(2, now);
      // The dates one pass asked for (empty when nothing was due).
      Future<List<String>> run(DateTime at) async {
        var asked = <String>[];
        await GarminIngest.closeNightGaps(
          fetch: (dates) async {
            asked = dates;
            // Garmin answers, still without a night.
            return (
              days: [for (final d in dates) GarminDayInput(date: d)],
              tried: dates.toSet(),
              interrupted: false,
            );
          },
          profile: _profile,
          resetGeneration: ResetGate.generation,
          now: at,
          limit: 10,
        );
        return asked;
      }

      expect(await run(now), [gap, _ago(5, now), _ago(8, now), _ago(11, now)]);
      var ledger = await GarminIngest.debugNightGapLedger();
      expect(ledger[gap]!.tries, 1);
      expect(ledger[gap]!.lastTriedMs, now.millisecondsSinceEpoch);

      // Within the 6 h backoff: not asked again.
      expect(
        await run(now.add(const Duration(hours: 1))),
        isNot(contains(gap)),
      );
      expect((await GarminIngest.debugNightGapLedger())[gap]!.tries, 1);
      // After it: asked again.
      expect(await run(now.add(const Duration(hours: 7))), contains(gap));
      ledger = await GarminIngest.debugNightGapLedger();
      expect(ledger[gap]!.tries, 2);
      expect(GarminNightGaps.stateFor(gap), NightGapState.retrying);
      // Now 24 h.
      expect(
        await run(now.add(const Duration(hours: 20))),
        isNot(contains(gap)),
      );
      expect(await run(now.add(const Duration(hours: 32))), contains(gap));
      expect(await run(now.add(const Duration(hours: 57))), contains(gap));
      ledger = await GarminIngest.debugNightGapLedger();
      expect(ledger[gap]!.tries, 4);
      expect(GarminNightGaps.stateFor(gap), NightGapState.exhausted);

      // Given up: never asked for again.
      expect(await run(now.add(const Duration(days: 4))), isNot(contains(gap)));
      expect(GarminNightGaps.stateFor(gap), NightGapState.exhausted);
      // The cached day is unchanged: still the worn day without a night.
      expect(cacheRows()[gap]!['hrv'], isNull);
    });

    test('a rate limit stops the pass, keeps the sync, counts only what '
        'Garmin answered', () async {
      final out = await GarminIngest.closeNightGaps(
        fetch: (dates) async => (
          days: [_nightOnly(dates.first)],
          tried: {dates.first},
          interrupted: true,
        ),
        profile: _profile,
        resetGeneration: ResetGate.generation,
        now: now,
      );
      expect(out.interrupted, isTrue);
      expect(out.filled, {_ago(2, now)});
      final ledger = await GarminIngest.debugNightGapLedger();
      expect(ledger.containsKey(_ago(2, now)), isFalse);
      expect(
        ledger[_ago(5, now)],
        const NightGapEntry(),
        reason: 'not answered: no attempt counted',
      );

      // A fetch that throws (429 before anything) does not throw either.
      final thrown = await GarminIngest.closeNightGaps(
        fetch: (_) async => throw const GarminAuthException(
          'rate limit',
          statusCode: 429,
          isRateLimit: true,
        ),
        profile: _profile,
        resetGeneration: ResetGate.generation,
        now: now,
      );
      expect(thrown.interrupted, isTrue);
      expect(
        (await GarminIngest.debugNightGapLedger())[_ago(5, now)],
        const NightGapEntry(),
      );
    });

    test('a reset during the refetch writes nothing: no day, no cache, no '
        'ledger', () async {
      for (final reset in [
        () => ResetGate.enter(),
        () => GarminIngest.requestStopForReset(),
      ]) {
        final fetchStarted = Completer<void>();
        final release = Completer<void>();
        final cacheBefore = File(
          p.join(dir.path, _cacheName),
        ).readAsStringSync();
        final pass = GarminIngest.closeNightGaps(
          fetch: (dates) async {
            fetchStarted.complete();
            await release.future;
            return (
              days: [for (final d in dates) _nightOnly(d)],
              tried: dates.toSet(),
              interrupted: false,
            );
          },
          profile: _profile,
          resetGeneration: ResetGate.generation,
          now: now,
        );
        await fetchStarted.future;
        final ledgerBefore = File(
          p.join(dir.path, _gapName),
        ).readAsStringSync();
        reset();
        release.complete();
        final out = await pass;
        expect(out.cancelled, isTrue);
        expect(out.daysWritten, 0);
        expect(
          File(p.join(dir.path, _cacheName)).readAsStringSync(),
          cacheBefore,
        );
        expect(
          File(p.join(dir.path, _gapName)).readAsStringSync(),
          ledgerBefore,
        );
        expect((await series(_ago(2, now))).containsKey('rmssd'), isFalse);
        ResetGate.resetForTest();
        while (GarminIngest.shouldStop) {
          GarminIngest.releaseStopForReset();
        }
      }
      // Started after the reset: refused before anything.
      final gen = ResetGate.generation;
      ResetGate.enter();
      var fetched = false;
      final out = await GarminIngest.closeNightGaps(
        fetch: (_) async {
          fetched = true;
          return (
            days: <GarminDayInput>[],
            tried: <String>{},
            interrupted: false,
          );
        },
        profile: _profile,
        resetGeneration: gen,
        now: now,
      );
      expect(out.cancelled, isTrue);
      expect(fetched, isFalse);
    });

    test('clearHistory deletes the retry memory and the UI states', () async {
      await GarminIngest.closeNightGaps(
        fetch: (dates) async => (
          days: <GarminDayInput>[],
          tried: dates.toSet(),
          interrupted: false,
        ),
        profile: _profile,
        resetGeneration: ResetGate.generation,
        now: now,
      );
      final file = File(p.join(dir.path, _gapName));
      expect(file.existsSync(), isTrue);
      expect(GarminNightGaps.states.value, isNotEmpty);
      await File('${file.path}.tmp').writeAsString('{}');

      await GarminIngest.clearHistory();
      expect(file.existsSync(), isFalse);
      expect(File('${file.path}.tmp').existsSync(), isFalse);
      expect(GarminNightGaps.states.value, isEmpty);
      expect(await GarminIngest.debugNightGapLedger(), isEmpty);
    });

    test('the states are read back at start', () async {
      await GarminIngest.closeNightGaps(
        fetch: (dates) async => (
          days: <GarminDayInput>[],
          tried: dates.toSet(),
          interrupted: false,
        ),
        profile: _profile,
        resetGeneration: ResetGate.generation,
        now: now,
      );
      GarminNightGaps.debugSet(const {});
      await GarminIngest.loadNightGapStates(now: now);
      expect(GarminNightGaps.stateFor(_ago(2, now)), NightGapState.retrying);
      expect(GarminNightGaps.stateFor(_ago(0, now)), NightGapState.retrying);
    });
  });

  group('client night fetch', () {
    const tokens = GarminTokens(
      diToken: 'synthetic_access',
      diRefreshToken: 'synthetic_refresh',
      diClientId: 'SYNTHETIC_CID',
      displayName: 'synthetic',
    );
    const sleepJson = {
      'dailySleepDTO': {
        'sleepTimeSeconds': 25200,
        'sleepStartTimestampGMT': 1796000000000,
        'sleepEndTimestampGMT': 1796025200000,
        'averageRespirationValue': 14.0,
      },
    };

    test('only the night endpoints, the summary only with a night, and a '
        '429 ends the pass with what was answered', () async {
      final paths = <String>[];
      final client = GarminConnectClient.forTest(
        MockClient((req) async {
          final path = req.url.path;
          final date =
              req.url.queryParameters['date'] ??
              req.url.queryParameters['calendarDate'] ??
              path.split('/').last;
          paths.add('${path.split('/').take(3).join('/')}@$date');
          if (date == '2026-12-03') return http.Response('', 429);
          if (path.contains('dailySleepData')) {
            return date == '2026-12-05'
                ? http.Response(jsonEncode(sleepJson), 200)
                : http.Response('', 404);
          }
          if (path.contains('usersummary')) {
            return http.Response(jsonEncode({'restingHeartRate': 50}), 200);
          }
          return http.Response('', 404);
        }),
        initialTokens: tokens,
      );

      final res = await client.fetchNightDays(
        dates: ['2026-12-05', '2026-12-04', '2026-12-03', '2026-12-02'],
      );
      expect(res.interrupted, isTrue);
      expect(res.tried, {'2026-12-05', '2026-12-04'});
      final filled = res.days.firstWhere((d) => d.date == '2026-12-05');
      expect(hasNightValues(filled), isTrue);
      expect(filled.restingHr, 50);
      expect(
        hasNightValues(res.days.firstWhere((d) => d.date == '2026-12-04')),
        isFalse,
      );
      // No daily HR, no training readiness, no activities; the summary only
      // for the date with a night; nothing after the rate limit.
      expect(paths.any((x) => x.contains('dailyHeartRate')), isFalse);
      expect(paths.any((x) => x.contains('trainingreadiness')), isFalse);
      expect(paths.any((x) => x.contains('activit')), isFalse);
      expect(paths.where((x) => x.contains('usersummary')).toList(), [
        '/usersummary-service/usersummary@2026-12-05',
      ]);
      expect(paths.any((x) => x.endsWith('@2026-12-02')), isFalse);
    });

    test('a stop request (reset) throws instead of returning days', () async {
      final client = GarminConnectClient.forTest(
        MockClient((_) async => http.Response('', 404)),
        initialTokens: tokens,
      );
      var calls = 0;
      await expectLater(
        client.fetchNightDays(
          dates: ['2026-12-05', '2026-12-04'],
          shouldStop: () => ++calls > 2,
        ),
        throwsA(isA<GarminAuthException>()),
      );
    });
  });

  group('background wake', () {
    late int synced;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      synced = 0;
      GarminCloudSync.repoFor = (_) => _Repo();
      GarminPostSync.refreshWidget = (_) async {};
      GarminPostSync.notifyRecoveryReady = () async => false;
      GarminPostSync.notifyKoerperRed = () async => false;
      GarminCloudSync.debugDue = () async => true;
      GarminCloudSync.debugFetchDays = (_) async => const [];
      GarminCloudSync.debugIngest = (_) async => const GarminIngestResult(
        daysWritten: 1,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
      );
      GarminCloudSync.onBackgroundSynced = () => synced++;
    });
    tearDown(() {
      while (GarminIngest.shouldStop) {
        GarminIngest.releaseStopForReset();
      }
      GarminPostSync.resetForTest();
      GarminCloudSync.debugDue = null;
      GarminCloudSync.debugFetchDays = null;
      GarminCloudSync.debugIngest = null;
      GarminCloudSync.debugCloseNightGaps = null;
      GarminCloudSync.onBackgroundSynced = null;
      ResetGate.resetForTest();
    });

    Future<GarminIngestResult?> wake() => GarminCloudSync.backgroundIfDue(
      profile: const Profile(),
      engine: DerivationEngine(log: (_) {}, background: true),
      days: 2,
      budget: const Duration(seconds: 5),
    );

    test('runs the missing-night pass after a pull that wrote days, under '
        'the pull\'s reset generation', () async {
      final seen = <int>[];
      GarminCloudSync.debugCloseNightGaps = (gen) async => seen.add(gen);
      final gen = ResetGate.generation;
      expect(await wake(), isNotNull);
      expect(seen, [gen]);
      expect(synced, 1);
    });

    test('a reset during the pass ends the wake without a result', () async {
      GarminCloudSync.debugCloseNightGaps = (_) async =>
          GarminIngest.requestStopForReset();
      expect(await wake(), isNull);
      expect(synced, 0);
      expect(GarminIngest.ingestRunning, isFalse);
    });
  });
}
