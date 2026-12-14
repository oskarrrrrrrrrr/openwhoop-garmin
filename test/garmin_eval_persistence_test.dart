// PS-01 (app half). The analytics compute illness, anomaly, temperature,
// percentile, sleep-need, sleep-performance and strain-target evaluations
// for every Garmin day, plus history-wide long-term sleep and trend breaks.
// Ingest used to drop them; the early warning, Today cards, trends and
// rollups read them from storage. Synthetic data only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_analytics/onehz.dart' show IllnessState;
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _profile = Profile(ageYears: 30, weightKg: 75, heightCm: 180, sex: 'm');

/// 42 nights: a stable month, then a week where resting HR, respiration and
/// skin temperature climb together, the shape a cold leaves behind.
List<GarminDayInput> _history() {
  final days = <GarminDayInput>[];
  for (var i = 0; i < 42; i++) {
    final dt = DateTime.utc(2026, 10, 1).add(Duration(days: i));
    final date =
        '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
    final sick = i >= 36;
    final wobble = (i % 3) - 1.0; // -1, 0, +1
    final rhr = sick ? 58.0 + 3.0 * (i - 35) : 52.0 + 2 * wobble;
    final startMs = dt.millisecondsSinceEpoch;
    final endMs = startMs + 7 * 3600 * 1000;
    days.add(
      GarminDayInput(
        date: date,
        restingHr: rhr,
        hrvNightlyMs: sick ? 38.0 - (i - 36) : 55.0 + 2 * wobble,
        respRate: sick ? 16.5 + 0.4 * (i - 36) : 14.0 + 0.2 * wobble,
        skinTempDeltaC: sick ? 0.6 + 0.1 * (i - 36) : 0.05 * wobble,
        spo2Avg: 96,
        hrSeries: [
          for (var m = 0; m < 420; m += 2)
            GarminTimedValue(startMs + m * 60000, rhr),
          for (var m = 0; m < 600; m += 2)
            GarminTimedValue(endMs + m * 60000, rhr + 30),
        ],
        steps: 9000,
        bodyBatteryMax: sick ? 40 : 85,
        sleep: GarminSleepInput(
          startMs: startMs,
          endMs: endMs,
          totalSleepSec: 7 * 3600,
        ),
      ),
    );
  }
  return days;
}

Future<Map<String, double>> _series(String date) async {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory docs;
  late String dbDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'garmin_eval_persistence_test.db';
    dbDir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
    docs = await Directory.systemTemp.createTemp('garmin-eval-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => docs.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await LocalDb.close();
      await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
      await docs.delete(recursive: true);
    });
  });

  test('every day keeps its evaluations, as series and in the payload',
      () async {
    final days = _history();
    final res = await GarminIngest.ingestDays(days, profile: _profile);
    expect(res.daysWritten, days.length);

    final last = await _series(days.last.date);
    for (final key in [
      'skin_temp_delta',
      'illness_state',
      'anomaly_flag',
      'temp_illness_flag',
      'koerper_light',
      'sleep_need_eval_min',
      'sleep_performance_pct',
      'resp_rate',
      'spo2',
      'rhr',
    ]) {
      expect(last, contains(key), reason: '$key is stored for the last day');
    }
    expect(last['skin_temp_delta'], closeTo(1.1, 1e-9));
    // The synthetic cold ends red; a night before any baseline exists is
    // not evaluated, so it carries no illness or anomaly row at all.
    expect(last['illness_state'], 2.0);
    expect(last['sleep_need_eval_min'], greaterThan(0));
    final first = await _series(days.first.date);
    expect(first, isNot(contains('illness_state')));
    expect(first, isNot(contains('anomaly_flag')));
    final calm = await _series(days[30].date);
    expect(calm['illness_state'], 0.0, reason: 'a calm night with a baseline');

    final db = await LocalDb.instance;
    final row = await db.rawQuery(
      'SELECT payload_json FROM day_result WHERE day_id = ?',
      [days.last.date],
    );
    final payload =
        jsonDecode(row.single['payload_json'] as String) as Map<String, dynamic>;
    final evalBlock = payload['garmin_eval'] as Map<String, dynamic>;
    expect(
      evalBlock.keys,
      containsAll([
        'illness',
        'anomaly',
        'temp_illness',
        'percentiles',
        'sleep_need',
        'sleep_performance',
        'strain_target',
        'koerper_check',
      ]),
    );
    expect((evalBlock['illness'] as Map)['date'], days.last.date);
  });

  test('the Körper-Check verdict is stored per day, as series and payload',
      () async {
    final days = _history();
    await GarminIngest.ingestDays(days, profile: _profile);
    final expected = {
      for (final d in koerperCheckSeries(GarminIngest.koerperNightsOf(days)))
        d.date: d,
    };

    final db = await LocalDb.instance;
    for (final day in days) {
      final verdict = expected[day.date]!;
      final series = await _series(day.date);
      expect(series['koerper_light'],
          GarminIngest.koerperLightValue(verdict.light),
          reason: 'koerper_light on ${day.date}');
      final row = await db.rawQuery(
        'SELECT payload_json FROM day_result WHERE day_id = ?',
        [day.date],
      );
      final payload = jsonDecode(row.single['payload_json'] as String)
          as Map<String, dynamic>;
      final kc = (payload['garmin_eval'] as Map)['koerper_check'] as Map;
      expect(kc['date'], day.date);
      expect(kc['light'], verdict.light.name);
      expect(kc['raw_light'], verdict.rawLight.name);
      expect(kc['damped'], verdict.damped);
      expect((kc['signals'] as List), hasLength(KoerperSignal.values.length));
    }
    // The first nights only learn; the synthetic cold ends red.
    expect((await _series(days.first.date))['koerper_light'], -2.0);
    expect((await _series(days[30].date))['koerper_light'], 0.0);
    expect((await _series(days.last.date))['koerper_light'], 2.0);
  });

  test('the briefing flag follows the stored Körper-Check light', () async {
    final days = _history();
    final res = await GarminIngest.ingestDays(days, profile: _profile);
    expect(res.briefingFacts?.date, days.last.date);
    expect(res.briefingFacts?.bodyCheckFlag, 'red');

    final calm = days.sublist(0, 31);
    final calmRes = await GarminIngest.ingestDays(calm, profile: _profile);
    expect(calmRes.briefingFacts?.bodyCheckFlag, isNull,
        reason: 'green never stands out');
  });

  test('Today reads the Körper-Check from the merged history cache', () async {
    expect(await GarminIngest.loadKoerperCheckHistory(), isNull);
    final days = _history();
    await GarminIngest.ingestDays(days, profile: _profile,
        mergeWithLocalCache: true);
    final h = await GarminIngest.loadKoerperCheckHistory();
    expect(h, isNotNull);
    expect(h!.latest!.date, days.last.date);
    expect(h.latest!.light, KoerperLight.red);
    expect((await _series(days.last.date))['koerper_light'],
        GarminIngest.koerperLightValue(h.latest!.light),
        reason: 'Today and storage agree');
    expect(h.trends[KoerperSignal.restingHr]!.points, hasLength(14));
  });

  test('history-wide sleep and trend breaks are kept, and a reset drops them',
      () async {
    expect(await GarminIngest.loadHistoryInsights(), isNull);
    final days = _history();
    await GarminIngest.ingestDays(days, profile: _profile);

    final insights = await GarminIngest.loadHistoryInsights();
    expect(insights, isNotNull);
    expect(insights!['latest_date'], days.last.date);
    expect(
      (insights['sleep_long_term'] as Map).keys,
      containsAll(['sri', 'sleep_debt', 'social_jetlag', 'chronotype']),
    );
    expect(
      (insights['change_points'] as Map).keys,
      containsAll(['hrv', 'rhr', 'sleep_hours', 'strain']),
    );

    await GarminIngest.clearHistory();
    expect(await GarminIngest.loadHistoryInsights(), isNull);
  });

  test('a repeated sync writes the same rows, not more', () async {
    final days = _history();
    await GarminIngest.ingestDays(days, profile: _profile);
    final db = await LocalDb.instance;
    Future<int> count() async => ((await db.rawQuery(
          "SELECT COUNT(*) AS c FROM metric_series "
          "WHERE key IN ('illness_state', 'anomaly_flag', 'skin_temp_delta')",
        )).single['c'] as num).toInt();
    final first = await count();
    final before = await _series(days.last.date);

    await GarminIngest.ingestDays(days, profile: _profile);
    expect(await count(), first);
    expect(await _series(days.last.date), before);
  });

  test('values that are no longer produced are cleared, other keys stay',
      () async {
    final days = _history();
    final db = await LocalDb.instance;
    // The cross-day pass owns sleep_need_min; ingest must not touch it.
    await db.insert('metric_series',
        {'date': days.last.date, 'key': 'sleep_need_min', 'value': 444.0});
    await GarminIngest.ingestDays(days, profile: _profile);
    // A stale warning on a night that has no baseline any more.
    await db.insert('metric_series',
        {'date': days.first.date, 'key': 'illness_state', 'value': 2.0});
    await GarminIngest.ingestDays(days, profile: _profile);

    expect(await _series(days.first.date), isNot(contains('illness_state')));
    expect((await _series(days.last.date))['sleep_need_min'], 444.0);
  });

  test('stored values have a fixed meaning', () {
    expect(GarminIngest.illnessStateValue(IllnessState.green), 0.0);
    expect(GarminIngest.illnessStateValue(IllnessState.yellow), 1.0);
    expect(GarminIngest.illnessStateValue(IllnessState.red), 2.0);
    expect(GarminIngest.tempFlagValue('normal'), 0.0);
    expect(GarminIngest.tempFlagValue('elevated'), 1.0);
    expect(GarminIngest.tempFlagValue('lutealConfound'), -1.0);
    expect(GarminIngest.koerperLightValue(KoerperLight.learning), -2.0);
    expect(GarminIngest.koerperLightValue(KoerperLight.noData), -1.0);
    expect(GarminIngest.koerperLightValue(KoerperLight.green), 0.0);
    expect(GarminIngest.koerperLightValue(KoerperLight.yellow), 1.0);
    expect(GarminIngest.koerperLightValue(KoerperLight.red), 2.0);
    expect(GarminIngest.garminEvalSeriesKeys, contains('koerper_light'));
  });

  test('rollups count red Körper-Check days and flagged anomalies per period',
      () async {
    final db = await LocalDb.instance;
    Future<void> put(String date, String key, double v) =>
        db.insert('metric_series', {'date': date, 'key': key, 'value': v});
    await put('2025-12-31', 'koerper_light', 2);
    await put('2026-01-05', 'koerper_light', 2);
    await put('2026-01-06', 'koerper_light', 1); // yellow is not red
    await put('2026-01-07', 'koerper_light', 0);
    await put('2026-01-08', 'koerper_light', -2); // learning
    await put('2026-01-09', 'koerper_light', -1); // no data
    // One source for the verdict: the old illness_state is only an input.
    await put('2026-01-10', 'illness_state', 2);
    await put('2026-02-03', 'anomaly_flag', 1);
    await put('2026-02-04', 'anomaly_flag', 0);
    await put('2026-02-05', 'rhr', 50); // no evaluation at all

    final r = await GarminIngest.loadPeriodRollups();
    final month = {for (final m in r.monthly) m.period: m};
    final year = {for (final y in r.yearly) y.period: y};
    expect(month['2025-12']!.illnessRedDays, 1);
    expect(month['2026-01']!.illnessRedDays, 1);
    expect(month['2026-01']!.anomalyFlaggedDays, 0);
    expect(month['2026-02']!.illnessRedDays, 0);
    expect(month['2026-02']!.anomalyFlaggedDays, 1);
    expect(year['2025']!.illnessRedDays, 1);
    expect(year['2026']!.illnessRedDays, 1);
    expect(year['2026']!.anomalyFlaggedDays, 1);
  });
}
