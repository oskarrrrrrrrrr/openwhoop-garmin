import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:openstrap_edge/compute/derivation_engine.dart' show kAlgoVersion;
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/screens/dashboard_layout.dart';
import 'package:openstrap_edge/ui2/screens/garmin_today_cards.dart';
import 'package:openstrap_edge/ui2/ui2.dart' show buildTheme;

Future<void> _pump(WidgetTester t, Widget child,
    {Brightness b = Brightness.light, double scale = 1}) async {
  await t.pumpWidget(MaterialApp(
    theme: buildTheme(b),
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  ));
  await t.pump();
}

const _full = GarminTodayData(
  garminDay: true,
  bodyBattery: BodyBatteryView(max: 88, min: 21, charged: 54, drained: 47,
      curve: [(0, 30), (3600, 60), (7200, 72)]),
  stress: StressView(avg: 31, restSec: 3600, lowSec: 1800, mediumSec: 900,
      highSec: 300),
  hrv: HrvStatusView(lastNight: 52, weeklyAvg: 55, balancedLow: 48,
      balancedUpper: 62, status: HrvStatus.balanced),
);

void main() {
  group('BodyBatteryCard', () {
    testWidgets('full: current from curve, charged/drained, curve', (t) async {
      var tapped = false;
      await _pump(t, BodyBatteryCard(
          data: _full.bodyBattery, onTap: () => tapped = true,
          now: DateTime.fromMillisecondsSinceEpoch(7200 * 1000 + 60000)));
      expect(find.text('72'), findsOneWidget);
      expect(find.text('Now'), findsOneWidget);
      expect(find.text('+54'), findsOneWidget);
      expect(find.text('−47'), findsOneWidget);
      expect(find.byKey(const ValueKey('body-battery-curve')), findsOneWidget);
      await t.tap(find.byType(BodyBatteryCard));
      expect(tapped, isTrue);
    });
    testWidgets('partial: only max/min → peak label, no curve', (t) async {
      await _pump(t, const BodyBatteryCard(
          data: BodyBatteryView(max: 80, min: 15)));
      expect(find.text('80'), findsOneWidget);
      expect(find.text('Peak today'), findsOneWidget);
      expect(find.text('Now'), findsNothing);
      expect(find.byKey(const ValueKey('body-battery-curve')), findsNothing);
    });
    testWidgets('empty and loading', (t) async {
      await _pump(t, const BodyBatteryCard(data: BodyBatteryView()));
      expect(find.text('No Garmin data for today yet'), findsOneWidget);
      await _pump(t, const BodyBatteryCard(data: null, loading: true));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });
  });

  group('StressCard', () {
    testWidgets('full: average and bucket bar', (t) async {
      await _pump(t, StressCard(data: _full.stress), b: Brightness.dark);
      expect(find.text('31'), findsOneWidget);
      expect(find.byKey(const ValueKey('stress-buckets')), findsOneWidget);
      expect(find.text('Rest '), findsOneWidget);
    });
    testWidgets('partial: average only, no bar', (t) async {
      await _pump(t, const StressCard(data: StressView(avg: 40)));
      expect(find.text('40'), findsOneWidget);
      expect(find.byKey(const ValueKey('stress-buckets')), findsNothing);
    });
    testWidgets('empty', (t) async {
      await _pump(t, const StressCard(data: StressView()));
      expect(find.text('No Garmin data for today yet'), findsOneWidget);
    });
  });

  group('HrvStatusCard', () {
    testWidgets('full: status, value, baseline band', (t) async {
      await _pump(t, HrvStatusCard(data: _full.hrv), scale: 2);
      expect(find.text('Balanced'), findsOneWidget);
      expect(find.text('52 ms'), findsOneWidget);
      expect(find.byKey(const ValueKey('hrv-band')), findsOneWidget);
      expect(t.takeException(), isNull);
    });
    testWidgets('partial: value only, no status, no band', (t) async {
      await _pump(t, const HrvStatusCard(data: HrvStatusView(lastNight: 47)));
      expect(find.text('47 ms'), findsOneWidget);
      expect(find.text('Balanced'), findsNothing);
      expect(find.byKey(const ValueKey('hrv-band')), findsNothing);
    });
    testWidgets('empty', (t) async {
      await _pump(t, const HrvStatusCard(data: HrvStatusView()));
      expect(find.text('No Garmin data for today yet'), findsOneWidget);
    });
  });

  test('fromMaps reads the persistence keys and abstains on absence', () {
    final d = GarminTodayData.fromMaps({
      'body_battery_max': 90,
      'stress': 25,
      'rmssd': 44,
      'hrv_status': 1,
    }, series: {
      'body_battery_curve': [
        {'t': 2, 'v': 50},
        {'t': 1, 'v': 40},
      ],
    }, garminDay: true);
    expect(d.bodyBattery.current, 50);
    expect(d.bodyBattery.charged, isNull);
    expect(d.stress.avg, 25);
    expect(d.stress.buckets, isNull);
    expect(d.hrv.lastNight, 44);
    expect(d.hrv.status, HrvStatus.low);
    expect(d.hrv.hasBand, isFalse);
  });

  test('a band day does not pass its own stress and RMSSD as Garmin values',
      () {
    final d = GarminTodayData.fromMaps({'stress': 25, 'rmssd': 44});
    expect(d.garminDay, isFalse);
    expect(d.stress.avg, isNull);
    expect(d.hrv.lastNight, isNull);
    expect(d.isEmpty, isTrue);
  });

  testWidgets('an old curve point says Latest with its time, not Now',
      (t) async {
    final at = DateTime(2026, 12, 14, 9, 0);
    final pts = [(at.millisecondsSinceEpoch ~/ 1000 - 600, 60.0),
      (at.millisecondsSinceEpoch ~/ 1000, 64.0)];
    await _pump(t, BodyBatteryCard(data: BodyBatteryView(curve: pts),
        now: at.add(const Duration(hours: 3))));
    expect(find.text('Latest'), findsOneWidget);
    expect(find.text('Now'), findsNothing);
    expect(find.textContaining('As of'), findsOneWidget);
    await _pump(t, BodyBatteryCard(data: BodyBatteryView(curve: pts),
        now: at.add(const Duration(minutes: 10))));
    expect(find.text('Now'), findsOneWidget);
  });

  testWidgets('another day never says "today"', (t) async {
    await _pump(t, const BodyBatteryCard(
        data: BodyBatteryView(max: 80), isToday: false));
    expect(find.text('Day peak'), findsOneWidget);
    expect(find.text('Peak today'), findsNothing);
    await _pump(t, const StressCard(data: StressView(), isToday: false));
    expect(find.text('No Garmin data for this day'), findsOneWidget);
  });

  group('GarminTodaySection', () {
    testWidgets('band-only user sees no block', (t) async {
      final bandDay = GarminTodayData.fromMaps({'stress': 25, 'rmssd': 44});
      await _pump(t, GarminTodaySection(
          data: bandDay, loaded: true, garminSignedIn: false));
      expect(find.byType(BodyBatteryCard), findsNothing);
      expect(find.byType(StressCard), findsNothing);
      expect(find.byType(HrvStatusCard), findsNothing);
    });
    testWidgets('signed-in Garmin user with no data sees no block', (t) async {
      await _pump(t, const GarminTodaySection(
          data: GarminTodayData(), loaded: true, garminSignedIn: true));
      expect(find.byType(BodyBatteryCard), findsNothing);
      expect(find.byType(HrvStatusCard), findsNothing);
    });
    testWidgets('nothing while loading or after a failed read', (t) async {
      await _pump(t, const GarminTodaySection(
          data: null, loaded: false, garminSignedIn: true));
      expect(find.byType(BodyBatteryCard), findsNothing);
      await _pump(t, GarminTodaySection(
          data: _full, loaded: true, failed: true, garminSignedIn: true));
      expect(find.byType(BodyBatteryCard), findsNothing);
    });
    testWidgets('a Garmin day shows all three cards and opens details',
        (t) async {
      final opened = <String>[];
      await _pump(t, GarminTodaySection(
          data: _full, loaded: true, garminSignedIn: false,
          onOpen: opened.add));
      expect(find.byType(BodyBatteryCard), findsOneWidget);
      expect(find.byType(StressCard), findsOneWidget);
      expect(find.byType(HrvStatusCard), findsOneWidget);
      await t.tap(find.byType(StressCard));
      expect(opened, ['stress']);
    });
  });

  group('GarminTodayData.load (ffi database)', () {
    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDb.dbName = 'openstrap_garmin_today_cards_test.db';
      final dir = await databaseFactory.getDatabasesPath();
      await databaseFactory.deleteDatabase(path.join(dir, LocalDb.dbName));
    });
    tearDownAll(() async {
      await LocalDb.close();
      final dir = await databaseFactory.getDatabasesPath();
      await databaseFactory.deleteDatabase(path.join(dir, LocalDb.dbName));
    });

    test('a Garmin day reads scalars and the curve', () async {
      const day = '2026-12-01';
      await LocalDb.putDayResult(
        dayId: day,
        algoVersion: kAlgoVersion,
        payloadJson: jsonEncode({
          'device_family': 'garmin',
          'series': {
            'body_battery_curve': [
              {'t': 1000, 'v': 40},
              {'t': 2000, 'v': 55},
            ],
          },
        }),
        windowJson: '{}',
        finalized: true,
        source: 'garmin',
      );
      for (final e in {
        'body_battery_max': 90.0,
        'body_battery_min': 20.0,
        'body_battery_charged': 50.0,
        'stress': 33.0,
        'stress_rest_sec': 100.0,
        'stress_low_sec': 50.0,
        'stress_medium_sec': 25.0,
        'stress_high_sec': 5.0,
        'rmssd': 41.0,
        'hrv_status': 3.0,
        'hrv_baseline_balanced_low': 38.0,
        'hrv_baseline_balanced_upper': 50.0,
      }.entries) {
        await LocalDb.putMetricSeriesValue(day, e.key, e.value);
      }
      final d = await GarminTodayData.load(day);
      expect(d.garminDay, isTrue);
      expect(d.bodyBattery.max, 90);
      expect(d.bodyBattery.charged, 50);
      expect(d.bodyBattery.drained, isNull);
      expect(d.bodyBattery.current, 55);
      expect(d.stress.avg, 33);
      expect(d.stress.buckets, [100, 50, 25, 5]);
      expect(d.hrv.lastNight, 41);
      expect(d.hrv.status, HrvStatus.balanced);
      expect(d.hrv.hasBand, isTrue);
    });

    test('a band day drops the band\'s stress and RMSSD', () async {
      const day = '2026-12-02';
      await LocalDb.putDayResult(
        dayId: day,
        algoVersion: kAlgoVersion,
        payloadJson: jsonEncode({'series': {}}),
        windowJson: '{}',
        finalized: true,
        source: 'band',
      );
      await LocalDb.putMetricSeriesValue(day, 'stress', 40);
      await LocalDb.putMetricSeriesValue(day, 'rmssd', 60);
      final d = await GarminTodayData.load(day);
      expect(d.garminDay, isFalse);
      expect(d.isEmpty, isTrue);
    });

    test('a day with no rows is empty', () async {
      final d = await GarminTodayData.load('2026-11-30');
      expect(d.isEmpty, isTrue);
      expect(d.garminDay, isFalse);
    });
  });

  group('saved Today layout', () {
    test('gets the new Garmin block once, after the rings', () async {
      SharedPreferences.setMockInitialValues(
          {'home.sections.v1': 'food,rings,habits'});
      await Prefs.reload();
      expect(todayLayout(), [
        TodayBlock.food, TodayBlock.rings, TodayBlock.garmin, TodayBlock.habits,
      ]);
      // The user removes it again: it stays removed.
      Prefs.setString('home.sections.v1', 'food,rings,habits');
      expect(todayLayout(), [
        TodayBlock.food, TodayBlock.rings, TodayBlock.habits,
      ]);
    });

    test('a layout without the rings gets it at the end', () async {
      SharedPreferences.setMockInitialValues({'home.sections.v1': 'food'});
      await Prefs.reload();
      expect(todayLayout(), [TodayBlock.food, TodayBlock.garmin]);
    });
  });
}
