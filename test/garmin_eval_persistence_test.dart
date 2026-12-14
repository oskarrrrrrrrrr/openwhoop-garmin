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
    final rhr = sick ? 58.0 + 3.0 * (i - 35) : 52.0 + wobble;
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
      'sleep_need_min',
      'sleep_performance_pct',
      'resp_rate',
      'spo2',
      'rhr',
    ]) {
      expect(last, contains(key), reason: '$key is stored for the last day');
    }
    expect(last['skin_temp_delta'], closeTo(1.1, 1e-9));
    expect(last['illness_state'], inInclusiveRange(0, 2));
    expect(last['sleep_need_min'], greaterThan(0));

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
      ]),
    );
    expect((evalBlock['illness'] as Map)['date'], days.last.date);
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

  test('rollups count red illness days and flagged anomalies from storage',
      () async {
    final days = _history();
    await GarminIngest.ingestDays(days, profile: _profile);
    final db = await LocalDb.instance;
    Future<int> stored(String sql) async =>
        ((await db.rawQuery(sql)).single['c'] as num).toInt();
    final red = await stored(
      "SELECT COUNT(*) AS c FROM metric_series "
      "WHERE key = 'illness_state' AND value >= 2",
    );
    final flagged = await stored(
      "SELECT COUNT(*) AS c FROM metric_series "
      "WHERE key = 'anomaly_flag' AND value >= 1",
    );
    expect(red + flagged, greaterThan(0),
        reason: 'the synthetic cold must register somewhere');

    final rollups = await GarminIngest.loadPeriodRollups();
    expect(
      rollups.monthly.fold<int>(0, (s, m) => s + m.illnessRedDays),
      red,
    );
    expect(
      rollups.monthly.fold<int>(0, (s, m) => s + m.anomalyFlaggedDays),
      flagged,
    );
    expect(
      rollups.yearly.fold<int>(0, (s, y) => s + y.illnessRedDays),
      red,
    );
  });
}
