// PS-12: the fitness-age card prefers Garmin's own VO2max (stored per
// activity in `sessions.garmin_vo2max`) and falls back to the app's run
// estimates. A short line names the source. Synthetic values only.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/screens/fitness_age_card.dart';

const _now = 1800000000;
const _day = 86400;

final _runs = [
  for (var i = 0; i < 4; i++) (t: _now - (i + 1) * 5 * _day, v: 52.0),
];

Widget _host(Widget child) => MaterialApp(
      locale: const Locale('de'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  group('source choice', () {
    test("this morning's Garmin VO2max (stored at local noon) counts before noon (review P2-15)",
        () {
      final morning = DateTime(2026, 12, 15, 8);
      final noon = DateTime(2026, 12, 15, 12);
      final d = FitnessAgeData.compute(
        _runs,
        garmin: [(t: noon.millisecondsSinceEpoch ~/ 1000, v: 51.0)],
        nowSec: morning.millisecondsSinceEpoch ~/ 1000,
      );
      expect(d.source, Vo2Source.garmin);
      expect(d.vo2max, 51.0);
    });

    test("tomorrow's point still does not count", () {
      final morning = DateTime(2026, 12, 15, 8);
      final tomorrow = DateTime(2026, 12, 16, 12);
      final d = FitnessAgeData.compute(
        _runs,
        garmin: [(t: tomorrow.millisecondsSinceEpoch ~/ 1000, v: 51.0)],
        nowSec: morning.millisecondsSinceEpoch ~/ 1000,
      );
      expect(d.source, isNot(Vo2Source.garmin));
    });

    test("Garmin's latest value wins over the run median", () {
      final d = FitnessAgeData.compute(
        _runs,
        garmin: [
          (t: _now - 20 * _day, v: 47.0),
          (t: _now - 2 * _day, v: 49.0),
        ],
        nowSec: _now,
        ageYears: 35,
        sex: 'm',
      );
      expect(d.source, Vo2Source.garmin);
      expect(d.vo2max, 49.0, reason: 'latest, never a median of Garmin');
      expect(d.fitnessAge, isNotNull);
      expect(d.category, Vo2Category.fair);
    });

    test('one Garmin value is enough; the run minimum does not apply', () {
      final d = FitnessAgeData.compute(
        const [],
        garmin: [(t: _now - _day, v: 50.0)],
        nowSec: _now,
      );
      expect(d.source, Vo2Source.garmin);
      expect(d.vo2max, 50.0);
    });

    test('a Garmin value older than 90 days falls back to the runs', () {
      final d = FitnessAgeData.compute(
        _runs,
        garmin: [(t: _now - 120 * _day, v: 40.0)],
        nowSec: _now,
      );
      expect(d.source, Vo2Source.ownRuns);
      expect(d.vo2max, 52.0);
    });

    test('no Garmin value: the run median, as before', () {
      final d = FitnessAgeData.compute(_runs, nowSec: _now);
      expect(d.source, Vo2Source.ownRuns);
      expect(d.vo2max, 52.0);
    });

    test('nothing usable abstains without a source', () {
      final d = FitnessAgeData.compute(
        _runs.take(2).toList(),
        garmin: [(t: _now - _day, v: double.nan)],
        nowSec: _now,
      );
      expect(d.vo2max, isNull);
      expect(d.source, isNull);
    });
  });

  group('source line', () {
    testWidgets('names Garmin and hides the run-estimate trend', (t) async {
      await t.pumpWidget(_host(FitnessAgeCard(
        data: FitnessAgeData.compute(
          _runs,
          garmin: [
            (t: _now - 9 * _day, v: 48.0),
            (t: _now - 2 * _day, v: 49.0),
          ],
          nowSec: _now,
          ageYears: 35,
          sex: 'm',
        ),
      )));
      final line = t.widget<Text>(find.byKey(const ValueKey('fitness-age-source')));
      expect(line.data, 'Quelle: Garmin, letzte Aktivität');
      expect(find.text('49,0 ml/kg/min'), findsOneWidget);
      expect(find.textContaining('Garmins letzter Wert'), findsOneWidget);
      expect(find.text('Verlauf der Laufschätzungen'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('names the own run estimate on the fallback', (t) async {
      await t.pumpWidget(_host(FitnessAgeCard(
        data: FitnessAgeData.compute(_runs,
            nowSec: _now, ageYears: 35, sex: 'm'),
      )));
      final line = t.widget<Text>(find.byKey(const ValueKey('fitness-age-source')));
      expect(line.data, 'Quelle: Schätzung aus deinen Läufen');
      expect(find.textContaining('Median deiner letzten Laufschätzungen'),
          findsOneWidget);
      expect(find.text('Verlauf der Laufschätzungen'), findsOneWidget);
    });
  });
}
