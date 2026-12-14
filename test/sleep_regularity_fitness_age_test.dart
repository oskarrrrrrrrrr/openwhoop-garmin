import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/screens/fitness_age_card.dart';
import 'package:openstrap_edge/ui2/screens/sleep_regularity.dart';

Widget _host(Widget child,
        {Brightness b = Brightness.light, double scale = 1.0}) =>
    MaterialApp(
      theme: ThemeData(brightness: b),
      locale: const Locale('de'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );

Map<String, dynamic> _insights() => {
      'sleep_long_term': {
        'sri': {
          'value': {'sri': 78.4, 'days': 20, 'cases': 100, 'pairs': []},
        },
        'sleep_debt': {'value': '—'},
        'social_jetlag': {
          'value': {'sjl_hours': -1.25, 'abs_hours': 1.25},
        },
        'chronotype': {
          'value': {'type_label': 'moderate evening type'},
        },
      },
    };

const now = 1800000000;
final runs = [
  (t: now - 30 * 86400, v: 50.0),
  (t: now - 20 * 86400, v: 52.0),
  (t: now - 10 * 86400, v: 54.0),
];

void main() {
  group('sleep regularity mapping', () {
    test('chronotype labels fold to three bands', () {
      expect(chronotypeBandOf('early type'), ChronotypeBand.early);
      expect(chronotypeBandOf('moderate early type'), ChronotypeBand.early);
      expect(chronotypeBandOf('intermediate type'), ChronotypeBand.middle);
      expect(chronotypeBandOf('moderate evening type'), ChronotypeBand.late);
      expect(chronotypeBandOf(null), isNull);
      expect(chronotypeBandOf('?'), isNull);
    });

    test('parses stored insights; absent metrics stay null', () {
      final d = SleepRegularity.fromInsights(_insights());
      expect(d.sri, closeTo(78.4, 1e-9));
      expect(d.jetlagHours, -1.25);
      expect(d.chronotype, ChronotypeBand.late);
      expect(d.debt7Min, isNull);
      expect(SleepRegularity.fromInsights(null).isEmpty, isTrue);
      expect(SleepRegularity.fromInsights({'sleep_long_term': {
        'sri': {'value': '—'},
      }}).isEmpty, isTrue);
    });

    test('negative SRI is shown as 0', () {
      final d = SleepRegularity.fromInsights({'sleep_long_term': {
        'sri': {'value': {'sri': -12.0}},
      }});
      expect(d.sri, 0);
    });

    test('7-day debt sums shortfalls and abstains on thin data', () {
      final need = {
        '2026-12-14': 480.0, '2026-12-13': 480.0, '2026-12-12': 480.0,
        '2026-12-01': 480.0,
      };
      final slept = {
        '2026-12-14': 420.0, // 60 short
        '2026-12-13': 500.0, // surplus does not repay
        '2026-12-12': 450.0, // 30 short
        '2026-12-01': 0.0, // outside the window
      };
      expect(sevenDayDebtMin(need, slept, today: '2026-12-14'), 90);
      expect(
          sevenDayDebtMin({'2026-12-14': 480.0}, {'2026-12-14': 400.0},
              today: '2026-12-14'),
          isNull);
    });
  });

  group('fitness age mapping', () {
    test('reference mean follows HUNT 3 by decade midpoints', () {
      expect(vo2ReferenceMean(20, 'm'), 54.4);
      expect(vo2ReferenceMean(80, 'f'), 28.3);
      expect(vo2ReferenceMean(40, 'm'), closeTo(48.055, 1e-3));
      expect(vo2ReferenceMean(40, null), isNull);
    });

    test('categories around the age/sex mean', () {
      // Men 34.5: mean 49.1, cuts 37.1 / 45.1 / 53.1 / 61.1.
      expect(vo2CategoryOf(30, 34, 'm'), isNotNull);
      expect(vo2CategoryOf(36, 35, 'm'), Vo2Category.veryPoor);
      expect(vo2CategoryOf(44, 35, 'm'), Vo2Category.poor);
      expect(vo2CategoryOf(49, 35, 'm'), Vo2Category.fair);
      expect(vo2CategoryOf(55, 35, 'm'), Vo2Category.good);
      expect(vo2CategoryOf(62, 35, 'm'), Vo2Category.excellent);
      expect(vo2CategoryOf(50, 35, 'x'), isNull);
    });

    test('standing VO2max is the median and fitness age is computed', () {
      final d = FitnessAgeData.compute(runs,
          nowSec: now, ageYears: 35, sex: 'm');
      expect(d.vo2max, 52.0);
      expect(d.fitnessAge, isNotNull);
      expect(d.fitnessAge!, lessThan(35)); // above the mean => younger
      expect(d.category, Vo2Category.fair);
    });

    test('abstains with fewer than three runs or no profile', () {
      expect(
          FitnessAgeData.compute(runs.take(2).toList(),
                  nowSec: now, ageYears: 35, sex: 'm')
              .vo2max,
          isNull);
      final noProfile = FitnessAgeData.compute(runs, nowSec: now);
      expect(noProfile.vo2max, 52.0);
      expect(noProfile.fitnessAge, isNull);
      expect(noProfile.category, isNull);
    });
  });

  group('widgets', () {
    testWidgets('sleep regularity full, dark, large text', (t) async {
      await t.pumpWidget(_host(
          SleepRegularityCard(
              data: SleepRegularity.fromInsights(_insights(), debt7Min: 95)),
          b: Brightness.dark,
          scale: 2.0));
      expect(find.text('Schlafregelmäßigkeitsindex'), findsOneWidget);
      expect(find.text('78'), findsOneWidget);
      expect(find.text('1 h 35 min'), findsOneWidget);
      expect(find.text('1 h 15 min'), findsOneWidget);
      expect(find.text('Spät'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('sleep regularity empty', (t) async {
      await t.pumpWidget(
          _host(const SleepRegularityCard(data: SleepRegularity())));
      expect(find.textContaining('Noch zu wenige Nächte'), findsOneWidget);
      expect(find.text('Schlafregelmäßigkeitsindex'), findsNothing);
    });

    testWidgets('fitness age full, dark, large text', (t) async {
      await t.pumpWidget(_host(
          FitnessAgeCard(
              data: FitnessAgeData.compute(runs,
                  nowSec: now, ageYears: 35, sex: 'm')),
          b: Brightness.dark,
          scale: 2.0));
      expect(find.text('Fitnessalter'), findsOneWidget);
      expect(find.text('52.0 ml/kg/min'), findsOneWidget);
      expect(find.byType(Vo2CategoryBar), findsOneWidget);
      expect(find.text('Durchschnitt'), findsOneWidget);
      expect(find.text('Verlauf der Laufschätzungen'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('fitness age empty', (t) async {
      await t.pumpWidget(
          _host(const FitnessAgeCard(data: FitnessAgeData())));
      expect(find.textContaining('Noch zu wenige Läufe'), findsOneWidget);
      expect(find.byType(Vo2CategoryBar), findsNothing);
    });
  });
}
