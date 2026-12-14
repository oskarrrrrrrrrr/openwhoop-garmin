import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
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
          data: _full.bodyBattery, onTap: () => tapped = true));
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
    });
    expect(d.bodyBattery.current, 50);
    expect(d.bodyBattery.charged, isNull);
    expect(d.stress.buckets, isNull);
    expect(d.hrv.lastNight, 44);
    expect(d.hrv.status, HrvStatus.low);
    expect(d.hrv.hasBand, isFalse);
  });
}
