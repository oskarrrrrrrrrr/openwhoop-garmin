import 'dart:io';
import 'package:flutter/services.dart';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/local_repository_impl.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/integrations/garmin_connect.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'openstrap_garmin_ingest_test.db';
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
  });

  tearDownAll(() async {
    await LocalDb.close();
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
  });

  test(
    'GarminTokens parses valid DI OAuth2 JSON and rejects incomplete input',
    () {
      final ok = GarminTokens.tryParse(
        '{"di_token":"tok1","di_refresh_token":"ref1","di_client_id":"cid1","display_name":"fixture_user"}',
      );
      expect(ok, isNotNull);
      expect(ok!.diToken, 'tok1');
      expect(ok.displayName, 'fixture_user');
      expect(GarminTokens.tryParse('{"di_token":"only"}'), isNull);
    },
  );

  test(
    'GarminIngest writes Coach SQL views (v_daily, v_metric, v_series, v_hypnogram, v_sessions)',
    () async {
      const profile = Profile(
        ageYears: 20,
        weightKg: 95,
        heightCm: 193,
        sex: 'm',
      );

      final startDate = DateTime.utc(2026, 11, 1);
      final days = <GarminDayInput>[];
      for (var i = 0; i < 20; i++) {
        final dt = startDate.add(Duration(days: i));
        final dateStr =
            '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
        final phase = math.sin(i * 0.5);
        final sleepStartMs = DateTime.utc(
          dt.year,
          dt.month,
          dt.day,
          0,
          0,
        ).millisecondsSinceEpoch;
        final sleepEndMs = sleepStartMs + 7 * 3600 * 1000;

        days.add(
          GarminDayInput(
            date: dateStr,
            restingHr: 57.0 + phase * 2.0,
            hrvNightlyMs: 46.0 - phase * 5.0,
            hrv5MinSeries: [
              for (var m = 0; m < 60; m += 5)
                GarminTimedValue(sleepStartMs + m * 60000, 46.0),
            ],
            hrSeries: [
              for (var m = 0; m < 420; m += 2)
                GarminTimedValue(sleepStartMs + m * 60000, 58.0),
              for (var m = 0; m < 480; m += 2)
                GarminTimedValue(sleepEndMs + m * 60000, 82.0 + (m % 5)),
            ],
            respRate: 13.5 + phase * 0.3,
            garminSleepScore: 76.0,
            garminTrainingReadiness: 78.0,
            bodyBatteryMax: 90.0,
            steps: 9000,
            sleep: GarminSleepInput(
              startMs: sleepStartMs,
              endMs: sleepEndMs,
              stages: [
                GarminSleepStage(
                  startMs: sleepStartMs,
                  endMs: sleepStartMs + 90 * 60000,
                  stage: 'deep',
                ),
                GarminSleepStage(
                  startMs: sleepStartMs + 90 * 60000,
                  endMs: sleepEndMs - 90 * 60000,
                  stage: 'light',
                ),
                GarminSleepStage(
                  startMs: sleepEndMs - 90 * 60000,
                  endMs: sleepEndMs,
                  stage: 'rem',
                ),
              ],
            ),
            workouts: i == 19
                ? [
                    GarminWorkoutInput(
                      id: 'act_99',
                      sport: 'running',
                      startMs: sleepEndMs + 3600 * 1000,
                      endMs: sleepEndMs + 3600 * 1000 + 30 * 60000,
                      hrSeries: [
                        for (var s = 0; s < 1800; s += 5)
                          GarminTimedValue(
                            sleepEndMs + 3600 * 1000 + s * 1000,
                            s >= 900 && s < 960 ? 175.0 : 158.0,
                          ),
                      ],
                      avgHr: 158,
                      maxHr: 175,
                    ),
                  ]
                : const [],
          ),
        );
      }

      final dir = await Directory.systemTemp.createTemp('garmin-cache-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await dir.delete(recursive: true);
      });
      final res = await GarminIngest.ingestDays(
        days,
        profile: profile,
        mergeWithLocalCache: true,
      );
      expect(res.daysWritten, 20);
      expect(res.workoutsWritten, 1);
      expect(res.latestDate, '2026-11-20');

      final db = await LocalDb.instance;
      // A summary-only update must retain the previous curves, workout and stages.
      expect(
        await File(p.join(dir.path, 'garmin_day_history_cache.json')).exists(),
        isTrue,
      );
      await GarminIngest.ingestDays(
        const [GarminDayInput(date: '2026-11-20', steps: 12000)],
        profile: profile,
        mergeWithLocalCache: true,
      );
      await GarminIngest.clearHistory();
      expect(
        await File(p.join(dir.path, 'garmin_day_history_cache.json')).exists(),
        isFalse,
      );
      final night = await LocalRepositoryImpl(
        getProfileMap: () => null,
      ).getDaySleepV2('2026-11-20');
      expect(night['sleep_source'], 'garmin');
      expect(night['garmin_sleep_score'], 76);
      expect(night['efficiency'], inInclusiveRange(0, 1));

      // 1. Coach `v_daily` view returns latest day's Readiness, HRV, RHR, Sleep.
      final dailyRows = await db.rawQuery(
        "SELECT date, resting_hr, hrv, readiness, strain, sleep_min FROM v_daily WHERE date = '2026-11-20'",
      );
      expect(dailyRows.length, 1);
      expect(dailyRows.first['readiness'], isNotNull);
      expect(dailyRows.first['hrv'], isNotNull);
      expect(dailyRows.first['resting_hr'], isNotNull);
      expect(
        (dailyRows.first['sleep_min'] as num).toDouble(),
        closeTo(420.0, 1.0),
      );

      // 2. Coach `v_metric` includes Garmin native scores alongside OpenStrap metrics.
      final gScore = await db.rawQuery(
        "SELECT key, value FROM v_metric WHERE date = '2026-11-20' AND key IN ('garmin_sleep_score', 'garmin_training_readiness', 'body_battery_max')",
      );
      expect(gScore.length, 3);

      // 3. Coach `v_series` returns intraday hr_curve, strain_curve, hrv_timeline.
      final seriesKinds = await db.rawQuery(
        "SELECT DISTINCT series FROM v_series WHERE date = '2026-11-20'",
      );
      expect(
        seriesKinds.map((r) => r['series']).toSet(),
        containsAll(['hr_curve', 'strain_curve', 'hrv_timeline']),
      );

      // 4. Coach `v_hypnogram` returns the 3 sleep stages.
      final hypRows = await db.rawQuery(
        "SELECT stage FROM v_hypnogram WHERE date = '2026-11-20' ORDER BY start_ts",
      );
      expect(hypRows.map((r) => r['stage']).toList(), ['deep', 'light', 'rem']);

      // 5. Coach `v_sessions` returns the Garmin run workout.
      final sessRows = await db.rawQuery(
        "SELECT type, source, max_hr, duration_min FROM v_sessions WHERE source = 'garmin'",
      );
      expect(sessRows.length, 1);
      expect(sessRows.first['type'], 'running');
      expect(sessRows.first['max_hr'], 175);

      // 6. Switching Readiness mode updates `readiness` while keeping `efficiency`
      // strictly as sleep efficiency % (never conflated with garmin_sleep_score)
      // and keeping both OpenStrap & Garmin scores intact in v_metric.
      await GarminIngest.ingestDays(
        days,
        profile: profile,
        readinessMode: GarminReadinessMode.garminTrainingReadiness,
      );
      final switched = await db.rawQuery(
        "SELECT readiness, sleep_efficiency FROM v_daily WHERE date = '2026-11-20'",
      );
      expect(
        (switched.first['readiness'] as num).toDouble(),
        closeTo(78.0, 1e-6),
      );
      expect(
        (switched.first['sleep_efficiency'] as num).toDouble(),
        closeTo(100.0, 1e-6),
      );
    },
  );

  test(
    'GarminIngest NEVER overwrites a measured 1-Hz WHOOP band day and skips empty days',
    () async {
      const profile = Profile(
        ageYears: 20,
        weightKg: 95,
        heightCm: 193,
        sex: 'm',
      );
      // Seed a real 1-Hz measured WHOOP day.
      await LocalDb.putDayResult(
        dayId: '2026-12-01',
        algoVersion: 1,
        payloadJson: '{"date":"2026-12-01","source":"band"}',
        windowJson: '{}',
        finalized: true,
        source: 'band',
        rhr: 49.0,
        rmssd: 88.0,
        readiness: 91.0,
        series: {'rhr': 49.0, 'rmssd': 88.0, 'readiness': 91.0},
      );

      final res = await GarminIngest.ingestDays(const [
        GarminDayInput(date: '2026-12-01', restingHr: 60, hrvNightlyMs: 40),
        GarminDayInput(date: '2026-12-02'), // completely empty day
      ], profile: profile);
      await expectLater(
        LocalDb.putDayResult(
          protectMeasuredDay: true,
          dayId: '2026-12-01',
          algoVersion: 1,
          payloadJson: '{"imported":true}',
          windowJson: '{}',
          series: {'rhr': 60},
        ),
        throwsA(isA<MeasuredDayConflict>()),
      );
      expect(res.daysSkippedMeasured, 1);
      expect(res.daysWritten, 0);

      final db = await LocalDb.instance;
      final row = await db.rawQuery(
        "SELECT rhr, rmssd, readiness FROM day_result WHERE day_id = '2026-12-01'",
      );
      expect((row.first['rhr'] as num).toDouble(), closeTo(49.0, 1e-6));
      expect((row.first['readiness'] as num).toDouble(), closeTo(91.0, 1e-6));
    },
  );
}
