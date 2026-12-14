import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/local_repository_impl.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/models/metric.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:flutter/material.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart'
    show garminReadinessSourceLine, readinessIsGarmin;
import 'package:openstrap_edge/ui2/screens/readiness_detail.dart'
    show recoveryRingReading;
import 'package:openstrap_edge/ui2/ui2.dart' show buildTheme;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'ingest: fallback recovery for fresh history, stale Garmin TR dropped',
    () async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDb.dbName = 'garmin_readiness_fallback_test.db';
      final dbDir = await databaseFactory.getDatabasesPath();
      await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
      final dir = await Directory.systemTemp.createTemp('garmin-fallback-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await LocalDb.close();
        await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
        await dir.delete(recursive: true);
      });

      final days = <GarminDayInput>[];
      for (var i = 0; i < 6; i++) {
        final dt = DateTime.utc(2026, 12, 1 + i);
        final date = '2026-12-${(1 + i).toString().padLeft(2, '0')}';
        final startMs = dt.millisecondsSinceEpoch;
        final endMs = startMs + 7 * 3600 * 1000;
        final worn = i != 4; // night 5: watch not worn, Garmin TR stale 94
        days.add(
          GarminDayInput(
            date: date,
            restingHr: worn ? 57 : 66,
            hrvNightlyMs: worn ? 46 : null,
            hrSeries: [
              if (worn)
                for (var m = 0; m < 420; m += 2)
                  GarminTimedValue(startMs + m * 60000, 57),
              for (var m = 0; m < 480; m += 2)
                GarminTimedValue(endMs + m * 60000, 85),
            ],
            garminTrainingReadiness: worn ? 60 + i.toDouble() : 94,
            garminSleepNeedMin: 480,
            bodyBatteryMax: 80,
            steps: 8000,
            sleep: worn
                ? GarminSleepInput(
                    startMs: startMs,
                    endMs: endMs,
                    totalSleepSec: 7 * 3600,
                  )
                : null,
          ),
        );
      }
      const profile = Profile(
        ageYears: 20,
        weightKg: 95,
        heightCm: 193,
        sex: 'm',
      );
      final res = await GarminIngest.ingestDays(days, profile: profile);
      expect(res.daysWritten, 6);

      final repo = LocalRepositoryImpl(getProfileMap: () => null);
      final night1 = await repo.getDayOverview('2026-12-04');
      final r1 = Metric.parse(night1['readiness']);
      expect(r1.value, 63, reason: 'Garmin TR stands in while baseline builds');
      expect(r1.inputsUsed, contains('garmin_training_readiness'));
      expect(
        r1.inputsUsed.any((s) => s.startsWith('baseline:')),
        isTrue,
        reason: 'baseline progress travels with the fallback',
      );

      final db0 = await LocalDb.instance;
      final row = await db0.rawQuery(
        "SELECT payload_json FROM day_result WHERE day_id='2026-12-04'",
      );
      final edge = RegExp(
        r'"data_edge_sec":(\d+)',
      ).firstMatch(row.first['payload_json'] as String);
      final wakeSec =
          DateTime.utc(2026, 12, 4, 7).millisecondsSinceEpoch ~/ 1000;
      expect(
        int.parse(edge!.group(1)!),
        greaterThanOrEqualTo(wakeSec + 12 * 3600),
        reason: 'a delivered Garmin night is settled at once',
      );

      final unworn = await repo.getDayOverview('2026-12-05');
      expect(
        Metric.parse(unworn['readiness']).value,
        isNull,
        reason: 'stale Garmin TR after an unworn night must not show',
      );
      final db = await LocalDb.instance;
      final tr = await db.rawQuery(
        "SELECT value FROM v_metric WHERE date='2026-12-05' "
        "AND key='garmin_training_readiness'",
      );
      expect(tr, isEmpty);

      final need = await db.rawQuery(
        "SELECT value FROM v_metric WHERE date='2026-12-04' "
        "AND key='garmin_sleep_need_min'",
      );
      expect(need.single['value'], 480,
          reason: "Garmin's own sleep need is kept for Home");
    },
  );

  group('pickGarminReadiness', () {
    test('OpenStrap score wins when present', () {
      final r = pickGarminReadiness(
        mode: GarminReadinessMode.openstrap,
        openstrap: 62,
        garminTrainingReadiness: 80,
        bodyBatteryMax: 90,
      );
      expect(r.score, 62);
      expect(r.source, 'openstrap');
      expect(r.isFallback, isFalse);
    });

    test('falls back to Garmin Training Readiness while baseline builds', () {
      final r = pickGarminReadiness(
        mode: GarminReadinessMode.openstrap,
        openstrap: null,
        garminTrainingReadiness: 51,
        bodyBatteryMax: 89,
      );
      expect(r.score, 51);
      expect(r.source, 'garmin_training_readiness');
      expect(r.isFallback, isTrue);
    });

    test('no value when neither OpenStrap nor Garmin TR exists', () {
      final r = pickGarminReadiness(
        mode: GarminReadinessMode.openstrap,
        openstrap: null,
        garminTrainingReadiness: null,
        bodyBatteryMax: 40,
      );
      expect(r.score, isNull);
      expect(r.source, isNull);
    });

    test('explicit Garmin modes never use OpenStrap', () {
      expect(
        pickGarminReadiness(
          mode: GarminReadinessMode.garminTrainingReadiness,
          openstrap: 70,
          garminTrainingReadiness: null,
          bodyBatteryMax: 90,
        ).score,
        isNull,
      );
      final bb = pickGarminReadiness(
        mode: GarminReadinessMode.garminBodyBattery,
        openstrap: 70,
        garminTrainingReadiness: 50,
        bodyBatteryMax: 88,
      );
      expect(bb.score, 88);
      expect(bb.source, 'garmin_body_battery');
    });

    test('NaN is never used as a score', () {
      final r = pickGarminReadiness(
        mode: GarminReadinessMode.openstrap,
        openstrap: double.nan,
        garminTrainingReadiness: double.infinity,
        bodyBatteryMax: null,
      );
      expect(r.score, isNull);
    });
  });

  test('parseNeedBaselineNote reads have/need and ignores other notes', () {
    final n = parseNeedBaselineNote('need_baseline:have=7,need=14 (garmin)');
    expect(n?.have, 7);
    expect(n?.need, 14);
    expect(parseNeedBaselineNote('need_inputs:have=1,need=2'), isNull);
    expect(parseNeedBaselineNote(null), isNull);
  });

  group('garminReadinessSourceLine', () {
    test('names Garmin TR with baseline progress', () {
      const m = Metric(
        value: 51,
        inputsUsed: ['garmin_training_readiness', 'baseline:7/14'],
      );
      expect(readinessIsGarmin(m), isTrue);
      expect(garminReadinessSourceLine(m, null), contains('(7/14)'));
    });

    testWidgets('the recovery ring names Garmin, not "your nights"', (t) async {
      Future<void> pump(Metric m) => t.pumpWidget(MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(
              body: Builder(builder: (c) => recoveryRingReading(c, m)),
            ),
          ));
      await pump(const Metric(
        value: 51,
        inputsUsed: ['garmin_training_readiness', 'baseline:7/14'],
      ));
      expect(find.textContaining('Garmin Training Readiness'), findsOneWidget);
      expect(find.textContaining('Based on your nights'), findsNothing);
      await pump(const Metric(value: 60));
      expect(find.textContaining('Based on your nights'), findsOneWidget);
    });

    test('null for OpenStrap own score', () {
      const m = Metric(value: 60);
      expect(readinessIsGarmin(m), isFalse);
      expect(garminReadinessSourceLine(m, null), isNull);
    });
  });
}
