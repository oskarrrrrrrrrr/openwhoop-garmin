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
/// [overnight]: the HR series also has samples from 01:00 to 05:00 local
/// (the watch was worn that night, Garmin just has no night for it).
GarminDayInput _dayOnly(String date, {int index = 0, bool overnight = true}) {
  final start = DateTime.parse(date).toUtc().millisecondsSinceEpoch;
  return GarminDayInput(
    date: date,
    steps: 8000 + index,
    stressAvg: 30,
    bodyBatteryMax: 70,
    hrSeries: [
      if (overnight)
        for (var m = 0; m < 240; m += 10)
          GarminTimedValue(start + (60 + m) * 60000, 52),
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

  group('overnight wear rule', () {
    test('no HR sample between 00:00 and 06:00 local means the watch was off '
        'overnight; no HR series decides nothing', () {
      const date = '2026-11-03';
      final midnight = DateTime(2026, 11, 3).millisecondsSinceEpoch;
      GarminDayInput withSamples(List<int> minutes) => GarminDayInput(
        date: date,
        steps: 4000,
        hrSeries: [
          for (final m in minutes) GarminTimedValue(midnight + m * 60000, 60),
        ],
      );
      expect(watchOffOvernight(_dayOnly(date, overnight: false)), isTrue);
      expect(watchOffOvernight(_dayOnly(date)), isFalse);
      expect(watchOffOvernight(withSamples([0])), isFalse);
      expect(watchOffOvernight(withSamples([359])), isFalse);
      // 06:00 is past the window; the evening before is another day.
      expect(watchOffOvernight(withSamples([360, 600])), isTrue);
      expect(watchOffOvernight(withSamples([-30, 600])), isTrue);
      expect(watchOffOvernight(GarminDayInput(date: date, steps: 4000)), isFalse);
      expect(
        watchOffOvernight(
          GarminDayInput(
            date: 'bad',
            hrSeries: const [GarminTimedValue(1, 60)],
          ),
        ),
        isFalse,
      );
    });

    test('a past day the watch was off overnight is given up at once, with no '
        'request; overnight samples later bring it back', () {
      final now = DateTime(2026, 12, 15, 9);
      final unworn = _ago(2, now);
      final worn = _ago(5, now);
      final today = _ago(0, now);
      final plan = planNightGaps(
        cached: [
          _dayOnly(unworn, overnight: false),
          _dayOnly(worn),
          _dayOnly(today, overnight: false),
        ],
        ledger: const {},
        now: now,
        justFetched: {today},
      );
      expect(plan.refetch, [worn]);
      expect(plan.ledger[unworn], const NightGapEntry(unworn: true));
      expect(
        nightGapStateOf(unworn, plan.ledger[unworn]!, now),
        NightGapState.exhausted,
      );
      expect(nightGapStates(plan.ledger, now)[unworn], NightGapState.exhausted);
      // Today's night is still open: never marked, never shown.
      expect(plan.ledger[today]!.unworn, isFalse);
      expect(nightGapStates(plan.ledger, now).containsKey(today), isFalse);

      // The window fetched the day again with its overnight samples: retried.
      final again = planNightGaps(
        cached: [_dayOnly(unworn)],
        ledger: plan.ledger,
        now: now,
      );
      expect(again.refetch, [unworn]);
      expect(again.ledger[unworn]!.unworn, isFalse);
    });
  });

  group('ledger fixes', () {
    final now = DateTime(2026, 12, 15, 9);

    test('a last attempt in the future (clock was ahead) is due', () {
      final ahead = const NightGapEntry().tried(
        now.add(const Duration(days: 2)),
      );
      expect(nightRetryDue(ahead, now), isTrue);
      final erred = const NightGapEntry().erred(
        now.add(const Duration(hours: 3)),
        partial: false,
      );
      expect(nightRetryDue(erred, now), isTrue);
    });

    test('an entry 31 to 60 days old leaves once its day has a night; a gap '
        'that old stays remembered but is not fetched', () {
      final filled = _ago(35, now);
      final gap = _ago(40, now);
      final plan = planNightGaps(
        cached: [_full(filled, 1), _dayOnly(gap)],
        ledger: {
          filled: const NightGapEntry(tries: 4, lastTriedMs: 1),
          gap: const NightGapEntry(tries: 1, lastTriedMs: 1),
        },
        now: now,
      );
      expect(plan.ledger.containsKey(filled), isFalse);
      expect(plan.ledger[gap], const NightGapEntry(tries: 1, lastTriedMs: 1));
      expect(plan.refetch, isEmpty);
    });

    test('an endpoint error sets the backoff but never counts toward giving '
        'up, even when every request failed', () {
      final date = _ago(3, now);
      var ledger = <String, NightGapEntry>{date: const NightGapEntry()};
      for (var i = 0; i < 10; i++) {
        ledger = recordNightRefetch(
          ledger,
          tried: const {},
          filled: const {},
          errored: {date},
          now: now,
        );
      }
      final e = ledger[date]!;
      expect(e.tries, 0);
      expect(e.errors, 10);
      expect(e.partial, isFalse);
      expect(e.lastTriedMs, now.millisecondsSinceEpoch);
      expect(nightGapStateOf(date, e, now), NightGapState.retrying);
      final once = const NightGapEntry().erred(now, partial: false);
      expect(nightRetryDue(once, now.add(const Duration(hours: 5))), isFalse);
      expect(nightRetryDue(once, now.add(const Duration(hours: 6))), isTrue);
      // The JSON keeps both counters and the flags.
      final round = NightGapEntry.fromJson(
        jsonDecode(
          jsonEncode(
            const NightGapEntry(
              tries: 1,
              errors: 2,
              lastTriedMs: 5,
              partial: true,
              unworn: true,
            ).toJson(),
          ),
        ),
      );
      expect(
        round,
        const NightGapEntry(
          tries: 1,
          errors: 2,
          lastTriedMs: 5,
          partial: true,
          unworn: true,
        ),
      );
      expect(
        NightGapEntry.fromJson({'tries': 2, 'last_ms': 9}),
        const NightGapEntry(tries: 2, lastTriedMs: 9),
      );
    });

    test('a night that came back with an endpoint error stays, as partial: '
        'not a gap for the UI, fetched again when due, done once every '
        'endpoint answered', () {
      final date = _ago(3, now);
      var ledger = recordNightRefetch(
        {date: const NightGapEntry()},
        tried: {date},
        filled: {date},
        errored: {date},
        now: now,
      );
      expect(ledger[date]!.partial, isTrue);
      expect(ledger[date]!.tries, 0);
      expect(nightGapStates(ledger, now), isEmpty);

      // The cache has the night now: no gap, but the partial entry stays.
      final soon = planNightGaps(
        cached: [_full(date, 1)],
        ledger: ledger,
        now: now.add(const Duration(hours: 1)),
      );
      expect(soon.refetch, isEmpty);
      expect(soon.ledger[date]!.partial, isTrue);
      final later = planNightGaps(
        cached: [_full(date, 1)],
        ledger: ledger,
        now: now.add(const Duration(hours: 7)),
      );
      expect(later.refetch, [date]);
      // In the sync window it is fetched in full there; kept, not counted.
      final inWindow = planNightGaps(
        cached: [_full(date, 1)],
        ledger: ledger,
        now: now.add(const Duration(hours: 7)),
        justFetched: {date},
      );
      expect(inWindow.refetch, isEmpty);
      expect(inWindow.ledger[date], ledger[date]);

      // Every endpoint answered: done.
      ledger = recordNightRefetch(
        later.ledger,
        tried: {date},
        filled: {date},
        now: now.add(const Duration(hours: 7)),
      );
      expect(ledger.containsKey(date), isFalse);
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
              errored: const <String>{},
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
              errored: const <String>{},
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
          errored: const <String>{},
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

    test('a partial fill is kept and retried: the night is ingested, the '
        'entry stays with backoff until every endpoint answered', () async {
      final gap = _ago(2, now);
      Future<List<String>> run(DateTime at, {required bool hrvFails}) async {
        var asked = <String>[];
        await GarminIngest.closeNightGaps(
          fetch: (dates) async {
            asked = dates;
            return (
              days: [
                for (final d in dates)
                  d == gap && hrvFails
                      // Sleep came back, HRV got a 5xx.
                      ? GarminDayInput(
                          date: d,
                          garminSleepScore: 77,
                          sleep: _nightOnly(d).sleep,
                        )
                      : d == gap
                      ? _nightOnly(d)
                      : GarminDayInput(date: d),
              ],
              tried: dates.toSet(),
              errored: hrvFails ? {gap} : const <String>{},
              interrupted: false,
            );
          },
          profile: _profile,
          resetGeneration: ResetGate.generation,
          now: at,
        );
        return asked;
      }

      expect(await run(now, hrvFails: true), contains(gap));
      // The night is in the cache (sleep), HRV still missing.
      expect(cacheRows()[gap]!['hrv'], isNull);
      expect(cacheRows()[gap]!['sleep'], isNotNull);
      var entry = (await GarminIngest.debugNightGapLedger())[gap]!;
      expect(entry.partial, isTrue);
      expect(entry.errors, 1);
      expect(entry.tries, 0);
      // The day has a night: no missing-night card.
      expect(GarminNightGaps.stateFor(gap), isNull);

      // Within the backoff: not asked; after it: asked again.
      expect(
        await run(now.add(const Duration(hours: 1)), hrvFails: true),
        isNot(contains(gap)),
      );
      expect(
        await run(now.add(const Duration(hours: 7)), hrvFails: false),
        contains(gap),
      );
      expect(cacheRows()[gap]!['hrv'], 58);
      expect(
        (await GarminIngest.debugNightGapLedger()).containsKey(gap),
        isFalse,
      );
    });

    test('a date where every request failed gets the backoff, not an attempt',
        () async {
      final gap = _ago(2, now);
      Future<List<String>> run(DateTime at) async {
        var asked = <String>[];
        await GarminIngest.closeNightGaps(
          fetch: (dates) async {
            asked = dates;
            return (
              days: <GarminDayInput>[],
              tried: <String>{},
              errored: dates.toSet(),
              interrupted: false,
            );
          },
          profile: _profile,
          resetGeneration: ResetGate.generation,
          now: at,
        );
        return asked;
      }

      expect(await run(now), contains(gap));
      final e = (await GarminIngest.debugNightGapLedger())[gap]!;
      expect(e.tries, 0);
      expect(e.errors, 1);
      expect(e.lastTriedMs, now.millisecondsSinceEpoch);
      expect(
        await run(now.add(const Duration(hours: 1))),
        isNot(contains(gap)),
      );
      expect(await run(now.add(const Duration(hours: 7))), contains(gap));
      expect(GarminNightGaps.stateFor(gap), NightGapState.retrying);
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
              errored: const <String>{},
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
            errored: const <String>{},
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
          errored: const <String>{},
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
          errored: const <String>{},
          interrupted: false,
        ),
        profile: _profile,
        resetGeneration: ResetGate.generation,
        now: now,
      );
      GarminNightGaps.debugSet(const {});
      await GarminIngest.loadNightGapStates(now: now);
      expect(GarminNightGaps.stateFor(_ago(2, now)), NightGapState.retrying);
      // Today's night is still open: no gap state, the usual copy.
      expect(GarminNightGaps.stateFor(_ago(0, now)), isNull);
      expect(
        (await GarminIngest.debugNightGapLedger()).containsKey(_ago(0, now)),
        isTrue,
      );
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

    // The endpoint of a request and the date it asks for.
    String endpointOf(http.BaseRequest req) {
      final path = req.url.path;
      final date =
          req.url.queryParameters['date'] ??
          req.url.queryParameters['calendarDate'] ??
          path.split('/').last;
      final name = path.contains('dailySleepData')
          ? 'sleep'
          : path.contains('hrv-service')
          ? 'hrv'
          : path.contains('respiration')
          ? 'respiration'
          : path.contains('usersummary')
          ? 'summary'
          : path.contains('dailyHeartRate')
          ? 'hr'
          : path.contains('trainingreadiness')
          ? 'readiness'
          : path;
      return '$name@$date';
    }

    final nightMs = DateTime(2026, 12, 5, 2).millisecondsSinceEpoch;
    final hrJson = {
      'heartRateValues': [
        for (var m = 0; m < 120; m += 10) [nightMs + m * 60000, 50],
      ],
    };

    test('a night that came back also brings the daily HR series and '
        'training readiness; a date without one fetches only the night; a '
        '429 ends the pass with what was answered', () async {
      final asked = <String>[];
      final client = GarminConnectClient.forTest(
        MockClient((req) async {
          final e = endpointOf(req);
          asked.add(e);
          if (e.endsWith('@2026-12-03')) return http.Response('', 429);
          switch (e) {
            case 'sleep@2026-12-05':
              return http.Response(jsonEncode(sleepJson), 200);
            case 'summary@2026-12-05':
              return http.Response(jsonEncode({'restingHeartRate': 50}), 200);
            case 'hr@2026-12-05':
              return http.Response(jsonEncode(hrJson), 200);
            case 'readiness@2026-12-05':
              return http.Response(
                jsonEncode([
                  {'inputContext': 'AFTER_WAKEUP_RESET', 'score': 71},
                ]),
                200,
              );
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
      expect(res.errored, isEmpty);
      final filled = res.days.firstWhere((d) => d.date == '2026-12-05');
      expect(hasNightValues(filled), isTrue);
      expect(filled.restingHr, 50);
      expect(filled.hrSeries, hasLength(12));
      expect(filled.hrSeries.first.tsMs, nightMs);
      expect(filled.garminTrainingReadiness, 71);
      expect(
        hasNightValues(res.days.firstWhere((d) => d.date == '2026-12-04')),
        isFalse,
      );
      expect(asked.where((e) => e.endsWith('@2026-12-05')).toList(), [
        'sleep@2026-12-05',
        'hrv@2026-12-05',
        'respiration@2026-12-05',
        'summary@2026-12-05',
        'hr@2026-12-05',
        'readiness@2026-12-05',
      ]);
      expect(asked.where((e) => e.endsWith('@2026-12-04')).toList(), [
        'sleep@2026-12-04',
        'hrv@2026-12-04',
        'respiration@2026-12-04',
      ]);
      expect(asked.any((e) => e.contains('activit')), isFalse);
      expect(asked.any((e) => e.endsWith('@2026-12-02')), isFalse);
    });

    test('an endpoint error marks the date errored: a partial night is still '
        'returned; a date where everything failed is errored, not tried',
        () async {
      final client = GarminConnectClient.forTest(
        MockClient((req) async {
          final e = endpointOf(req);
          if (e.endsWith('@2026-12-04')) return http.Response('', 501);
          if (e == 'hrv@2026-12-05') return http.Response('', 501);
          if (e == 'sleep@2026-12-05') {
            return http.Response(jsonEncode(sleepJson), 200);
          }
          return http.Response('', 404);
        }),
        initialTokens: tokens,
      );
      final res = await client.fetchNightDays(
        dates: ['2026-12-05', '2026-12-04', '2026-12-03'],
      );
      expect(res.interrupted, isFalse);
      expect(res.tried, {'2026-12-05', '2026-12-03'});
      expect(res.errored, {'2026-12-05', '2026-12-04'});
      final partial = res.days.firstWhere((d) => d.date == '2026-12-05');
      expect(hasNightValues(partial), isTrue);
      expect(partial.hrvNightlyMs, isNull);
      expect(res.days.map((d) => d.date), isNot(contains('2026-12-04')));
    });

    test('the time budget stops the pass between requests: no throw, the '
        'dates done so far, nothing after', () async {
      var requests = 0;
      final client = GarminConnectClient.forTest(
        MockClient((_) async {
          requests++;
          return http.Response('', 404);
        }),
        initialTokens: tokens,
      );
      final res = await client.fetchNightDays(
        dates: ['2026-12-05', '2026-12-04', '2026-12-03'],
        // Out of time after the first date and one request of the second.
        outOfTime: () => requests >= 4,
      );
      expect(res.interrupted, isTrue);
      expect(res.tried, {'2026-12-05'});
      expect(res.errored, isEmpty);
      expect(res.days.map((d) => d.date), ['2026-12-05']);
      expect(requests, 4);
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
      GarminCloudSync.clock = DateTime.now;
      ResetGate.resetForTest();
    });

    Future<GarminIngestResult?> wake({
      Duration budget = const Duration(seconds: 90),
    }) => GarminCloudSync.backgroundIfDue(
      profile: const Profile(),
      engine: DerivationEngine(log: (_) {}, background: true),
      days: 2,
      budget: budget,
    );

    test('runs the missing-night pass after a pull that wrote days, under '
        'the pull\'s reset generation and the wake\'s one deadline, with '
        'the work counter held', () async {
      final start = DateTime(2026, 12, 15, 4);
      GarminCloudSync.clock = () => start;
      final seen = <(int, DateTime, bool)>[];
      GarminCloudSync.debugCloseNightGaps = (gen, deadline) async =>
          seen.add((gen, deadline, GarminIngest.ingestRunning));
      final gen = ResetGate.generation;
      expect(await wake(), isNotNull);
      expect(seen, [
        (
          gen,
          start
              .add(const Duration(seconds: 90))
              .subtract(kGarminNightGapIngestReserve),
          true,
        ),
      ]);
      expect(synced, 1);
      expect(GarminIngest.ingestRunning, isFalse);
    });

    test('skipped when the main pull left too little of the wake, or in a '
        'short wake', () async {
      var now = DateTime(2026, 12, 15, 4);
      GarminCloudSync.clock = () => now;
      GarminCloudSync.debugIngest = (_) async {
        // The pull and ingest used 65 of the 90 s.
        now = now.add(const Duration(seconds: 65));
        return const GarminIngestResult(
          daysWritten: 1,
          workoutsWritten: 0,
          monthsCovered: 0,
          yearsCovered: 0,
        );
      };
      var passes = 0;
      GarminCloudSync.debugCloseNightGaps = (_, _) async => passes++;
      expect(await wake(), isNotNull);
      expect(passes, 0);
      expect(synced, 1);

      GarminCloudSync.debugIngest = (_) async => const GarminIngestResult(
        daysWritten: 1,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
      );
      expect(await wake(budget: const Duration(seconds: 30)), isNotNull);
      expect(passes, 0);
      expect(await wake(), isNotNull);
      expect(passes, 1);
    });

    test('the backstop drops a late fetch but holds on until it really '
        'stopped', () async {
      final release = Completer<int>();
      var done = false;
      final held = GarminCloudSync.holdUntilStopped(
        release.future,
        const Duration(milliseconds: 10),
      ).whenComplete(() => done = true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(done, isFalse, reason: 'still waiting for the fetch to end');
      release.complete(1);
      await expectLater(held, throwsA(isA<TimeoutException>()));
      expect(done, isTrue);
      // In time: the result passes through.
      expect(
        await GarminCloudSync.holdUntilStopped(
          Future.value(2),
          const Duration(seconds: 1),
        ),
        2,
      );
    });

    test('a reset during the pass ends the wake without a result', () async {
      GarminCloudSync.debugCloseNightGaps = (_, _) async =>
          GarminIngest.requestStopForReset();
      expect(await wake(), isNull);
      expect(synced, 0);
      expect(GarminIngest.ingestRunning, isFalse);
    });
  });
}
