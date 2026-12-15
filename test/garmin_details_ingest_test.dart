// PS-01 / PS-05 / PS-07 / PS-12 (app half). Garmin's detail groups (HRV
// status, sleep vitals, daily Body Battery and stress) and the activity
// extras survive an incremental sync over the local day cache, reach the
// Today keys, the `sessions` columns behind `v_sessions`, and the Trends HRV
// band. The activity name never leaves memory. Synthetic data only.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/ui2/screens/garmin_today_cards.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_source.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _profile = Profile(ageYears: 30, weightKg: 75, heightCm: 180, sex: 'm');
const _name = 'Synthetic Loop Name';
const _activityId = '900001';

String _date(int i) {
  final dt = DateTime.utc(2026, 11, 1).add(Duration(days: i));
  return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-'
      '${dt.day.toString().padLeft(2, '0')}';
}

const _hrv = GarminHrvDetails(
  status: 'balanced',
  weeklyAvgMs: 52,
  lastNight5MinHighMs: 71,
  baselineLowUpperMs: 41,
  baselineBalancedLowMs: 45,
  baselineBalancedUpperMs: 60,
);
const _daily = GarminDailyDetails(
  bodyBatteryCharged: 64,
  bodyBatteryDrained: 70,
  bodyBatteryAtWake: 88,
  stressRestSec: 30000,
  stressLowSec: 12000,
  stressMediumSec: 4200,
  stressHighSec: 900,
);
const _sleep = GarminSleepDetails(avgSleepStress: 17.5, bodyBatteryChange: 50);

GarminWorkoutInput _workout(int startMs, {bool extras = true}) =>
    GarminWorkoutInput(
      id: _activityId,
      sport: 'running',
      startMs: startMs,
      endMs: startMs + 40 * 60000,
      hrSeries: [
        for (var m = 0; m < 40; m++)
          GarminTimedValue(startMs + m * 60000, 140.0 + m % 5),
      ],
      avgHr: 142,
      maxHr: 160,
      distanceMeters: 8000,
      activityName: extras ? _name : null,
      elevationGainM: extras ? 85 : null,
      averageSpeedMps: extras ? 3.3 : null,
      aerobicTrainingEffect: extras ? 3.4 : null,
      anaerobicTrainingEffect: extras ? 1.2 : null,
      vo2MaxValue: extras ? 54 : null,
    );

GarminDayInput _day(
  int i, {
  bool details = true,
  GarminHrvDetails? hrv,
  bool workout = false,
  bool workoutExtras = true,
}) {
  final start = DateTime.utc(2026, 11, 1).add(Duration(days: i));
  final startMs = start.millisecondsSinceEpoch;
  return GarminDayInput(
    date: _date(i),
    restingHr: 52.0 + i % 3,
    hrvNightlyMs: 55.0 + i % 4,
    respRate: 14.0,
    spo2Avg: 96,
    steps: 9000,
    bodyBatteryMax: 85,
    hrSeries: [
      for (var m = 0; m < 420; m += 5)
        GarminTimedValue(startMs + m * 60000, 52.0),
    ],
    hrvDetails: hrv ?? (details ? _hrv : null),
    sleepDetails: details ? _sleep : null,
    dailyDetails: details ? _daily : null,
    sleep: GarminSleepInput(
      startMs: startMs,
      endMs: startMs + 7 * 3600 * 1000,
      totalSleepSec: 7 * 3600,
    ),
    workouts: [
      if (workout)
        _workout(startMs + 10 * 3600 * 1000, extras: workoutExtras),
    ],
  );
}

Future<Map<String, double>> _series(String date) async {
  final db = await LocalDb.instance;
  final rows = await db.rawQuery(
    'SELECT key, value FROM metric_series WHERE date = ?',
    [date],
  );
  return {
    for (final r in rows) r['key'] as String: (r['value'] as num).toDouble(),
  };
}

Future<Map<String, Object?>> _vSession() async {
  final db = await LocalDb.instance;
  final rows = await db.rawQuery(
    'SELECT elevation_gain_m, average_speed_mps, aerobic_te, anaerobic_te, '
    "vo2max FROM v_sessions WHERE id = 'garmin_$_activityId'",
  );
  return rows.single;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory docs;
  late String dbDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'garmin_details_ingest_test.db';
    dbDir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
    docs = await Directory.systemTemp.createTemp('garmin-details-');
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

  test('an incremental sync over a cached day keeps the details', () async {
    final last = _date(2);
    await GarminIngest.ingestDays(
      [_day(0), _day(1), _day(2, workout: true)],
      profile: _profile,
      mergeWithLocalCache: true,
    );
    // The next sync brings the same day without sleep/daily details, a newer
    // weekly HRV average only, and the workout without its extras.
    await GarminIngest.ingestDays(
      [
        _day(2,
            details: false,
            hrv: const GarminHrvDetails(weeklyAvgMs: 53),
            workout: true,
            workoutExtras: false),
      ],
      profile: _profile,
      mergeWithLocalCache: true,
    );

    // Wipe what storage holds for the day, then rebuild it from the cache
    // alone: only what the merge kept and the cache wrote can come back.
    final db = await LocalDb.instance;
    await db.delete('metric_series', where: 'date = ?', whereArgs: [last]);
    await db.update(
      'sessions',
      {
        for (final c in [
          'elevation_gain_m',
          'average_speed_mps',
          'aerobic_te',
          'anaerobic_te',
          'garmin_vo2max',
        ])
          c: null,
      },
      where: 'id = ?',
      whereArgs: ['garmin_$_activityId'],
    );
    await GarminIngest.reprojectCachedDays(profile: _profile);

    final s = await _series(last);
    expect(s['hrv_weekly_avg'], 53.0, reason: 'the newer value wins');
    expect(s['hrv_status'], 3.0, reason: 'a gap is filled from the cache');
    expect(s['hrv_baseline_balanced_low'], 45.0);
    expect(s['body_battery_charged'], 64.0);
    expect(s['stress_high_sec'], 900.0);

    final row = await _vSession();
    expect(row['elevation_gain_m'], 85.0);
    expect(row['average_speed_mps'], 3.3);
    expect(row['aerobic_te'], 3.4);
    expect(row['anaerobic_te'], 1.2);
    expect(row['vo2max'], 54.0);

    // The activity name stays in memory: not in the cache, not in storage.
    final cacheText = await File(
      p.join(docs.path, 'garmin_day_history_cache.json'),
    ).readAsString();
    expect(cacheText, contains('hrv_details'));
    expect(cacheText, contains('sleep_details'));
    expect(cacheText, isNot(contains(_name)));
    final session = await db.query('sessions',
        where: 'id = ?', whereArgs: ['garmin_$_activityId']);
    expect(session.single.values.whereType<String>().join(' '),
        isNot(contains(_name)));
  });

  test('Today reads exactly what ingest writes', () async {
    final last = _date(2);
    await GarminIngest.ingestDays(
      [_day(0), _day(1), _day(2)],
      profile: _profile,
    );
    final t = await GarminTodayData.load(last);
    expect(t.garminDay, isTrue);
    expect(t.bodyBattery.charged, 64.0);
    expect(t.bodyBattery.drained, 70.0);
    expect(t.bodyBattery.atWake, 88.0);
    expect(t.bodyBattery.max, 85.0);
    // These days carry no dailyStress payload, so no intraday curve.
    expect(t.bodyBattery.curve, isEmpty);
    expect(t.stress.buckets, [30000, 12000, 4200, 900]);
    expect(t.hrv.lastNight, 55.0 + 2 % 4);
    expect(t.hrv.weeklyAvg, 52.0);
    expect(t.hrv.status, HrvStatus.balanced);
    expect(t.hrv.lowUpper, 41.0);
    expect(t.hrv.balancedLow, 45.0);
    expect(t.hrv.balancedUpper, 60.0);
    expect(t.hrv.hasBand, isTrue);

    // A later sync whose payload lacks the details never erases them.
    await GarminIngest.ingestDays(
      [_day(0), _day(1), _day(2, details: false)],
      profile: _profile,
    );
    final again = await GarminTodayData.load(last);
    expect(again.bodyBattery.charged, 64.0);
    expect(again.hrv.status, HrvStatus.balanced);
    expect(again.stress.buckets, [30000, 12000, 4200, 900]);
  });

  test('detail keys are raw readings, not cleared evaluations', () {
    expect(
      GarminIngest.garminDetailSeriesKeys
          .intersection(GarminIngest.garminEvalSeriesKeys),
      isEmpty,
    );
    // Every Today key the cards read is written by ingest.
    const writtenElsewhere = {'body_battery_max', 'body_battery_min',
        'stress', 'rmssd'};
    expect(
      GarminTodayKeys.scalars.toSet().difference(writtenElsewhere),
      GarminIngest.garminDetailSeriesKeys,
    );
  });

  test('the Trends band source reads the stored Garmin balanced range',
      () async {
    await GarminIngest.ingestDays(
      [_day(0, details: false), _day(1), _day(2)],
      profile: _profile,
    );
    final bands =
        await const StoredHrvStatusBands().bands(_date(0), _date(2));
    expect(bands.keys, unorderedEquals([_date(1), _date(2)]));
    expect(bands[_date(2)]!.lo, 45.0);
    expect(bands[_date(2)]!.hi, 60.0);
  });
}
