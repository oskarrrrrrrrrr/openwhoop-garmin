// Körper-Check: engine mapping (fake data shaped like the engine's types on
// ps/koerper-check-engine), the red-push fire-once rule, and the damped state.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_card.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_view_data.dart';

void main() {
  group('push', () {
    test('a second sync of the same night does not fire again', () {
      final fired = <String>{};
      String? sync() => koerperPushDecision(
          date: '2026-12-14',
          previous: KoerperLightView.green,
          current: KoerperLightView.red,
          fired: fired);
      final first = sync();
      expect(first, 'koerper_check_red:2026-12-14');
      fired.add(first!);
      expect(sync(), isNull);
      expect(sync(), isNull);
    });

    test('red, yellow, red on different days fires twice, never for yellow', () {
      final fired = <String>{};
      final nights = [
        ('2026-12-10', KoerperLightView.green),
        ('2026-12-11', KoerperLightView.red),
        ('2026-12-12', KoerperLightView.yellow),
        ('2026-12-13', KoerperLightView.red),
        ('2026-12-14', KoerperLightView.red),
      ];
      KoerperLightView? previous;
      final pushed = <String>[];
      for (final (date, light) in nights) {
        // Every night is synced twice, as a re-derivation would.
        for (var i = 0; i < 2; i++) {
          final key = koerperPushDecision(
              date: date, previous: previous, current: light, fired: fired);
          if (key != null) {
            fired.add(key);
            pushed.add(date);
          }
        }
        previous = light;
      }
      expect(pushed, ['2026-12-11', '2026-12-13']);
    });
  });

  group('mapping', () {
    test('learning nights is the second-highest baseline count', () {
      expect(koerperLearningNights([20, 3, 9, 0, 1]), 9);
      expect(koerperLearningNights([14, 14]), 14);
      expect(koerperLearningNights([20]), 0);
      expect(koerperLearningNights([]), 0);
    });

    test('series is aligned to calendar nights, gaps stay null', () {
      final s = koerperSeriesFromPoints([
        ('2026-12-01', 1),
        ('2026-12-13', 13),
        ('2026-12-14', 14),
        ('2026-11-30', 99),
        ('2026-12-10', null),
      ], '2026-12-14');
      expect(s, hasLength(14));
      expect(s.first, 1); // 13 nights back
      expect(s[12], 13);
      expect(s.last, 14);
      expect(s.where((v) => v != null), hasLength(3)); // 2026-11-30 is outside
    });

    test('engine history maps to view data', () {
      final v = koerperCheckViewDataFromEngine(_fakeHistory())!;
      expect(v.date, '2026-12-14');
      expect(v.light, KoerperLightView.yellow);
      expect(v.damped, isTrue);
      expect(v.confounders, [KoerperCauseView.timeZoneChange]);
      expect(v.likelyCause, KoerperCauseView.timeZoneChange);
      expect(v.dampedBy, KoerperCauseView.timeZoneChange);
      expect(v.confidence, KoerperConfidenceView.medium);
      // Baselines 20, 14, 6, 9 (core) and 30 (support, ignored) → 14.
      expect(v.learningNights, 14);
      expect(v.signals.map((s) => s.signal), KoerperSignalKind.values);
      final rhr = v.signal(KoerperSignalKind.restingHr)!;
      expect(rhr.state, KoerperSignalStateView.evaluated);
      expect(rhr.value, 61);
      expect(rhr.baseline, 52);
      expect(rhr.rangeLow, 48);
      expect(rhr.rangeHigh, 56);
      expect(rhr.deviation, 3.5);
      expect(rhr.outside, isTrue);
      expect(rhr.series.last, 61);
      expect(rhr.series[12], isNull); // no point on 2026-12-13
      expect(rhr.series[11], 52);
      expect(v.signal(KoerperSignalKind.skinTemp)!.state, KoerperSignalStateView.learning);
      // No trend for a signal → an all-null series, never a made-up line.
      expect(v.signal(KoerperSignalKind.hrv)!.series.every((x) => x == null), isTrue);
      // An absent core signal is missing; support signals never reach the view.
      expect(v.signal(KoerperSignalKind.spo2)!.state, KoerperSignalStateView.missing);
      expect(v.signal(KoerperSignalKind.spo2)!.value, isNull);
      expect(v.reasons.map((r) => r.signal), [KoerperSignalKind.restingHr]);
      expect(v.reasons.single.nights, 2);
      expect(v.reasons.single.delta, 9);
    });

    test('nothing to map gives null', () {
      expect(koerperCheckViewDataFromEngine(null), isNull);
      expect(koerperCheckViewDataFromEngine(const _History(days: [], trends: {})), isNull);
    });
  });

  group('damped', () {
    Widget host(Widget child) => MaterialApp(
          locale: const Locale('de'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SingleChildScrollView(child: child)),
        );

    testWidgets('damped yellow names the cause and dims the lamp', (t) async {
      final d = koerperCheckViewDataFromEngine(_fakeHistory())!;
      await t.pumpWidget(host(KoerperCheckCard(data: d)));
      expect(find.text('gedämpft: Zeitzonenwechsel'), findsOneWidget);
      expect(find.byKey(const ValueKey('koerper-light-yellow-damped')), findsOneWidget);
      expect(find.text('Frühwarnsignal, keine Diagnose'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('undamped light shows no damped line', (t) async {
      const d = KoerperCheckViewData(
        date: '2026-12-14',
        light: KoerperLightView.yellow,
        signals: [],
        likelyCause: KoerperCauseView.alcohol,
      );
      await t.pumpWidget(host(const KoerperCheckCard(data: d)));
      expect(find.byKey(const ValueKey('koerper-damped')), findsNothing);
      expect(find.byKey(const ValueKey('koerper-light-yellow')), findsOneWidget);
    });
  });
}

// Fakes shaped like the engine's types on ps/koerper-check-engine.
enum _Signal { respRate, restingHr, skinTemp, hrv, spo2, bodyBatteryCharge, sleepStress }

enum _State { missing, learning, evaluated }

enum _Light { learning, noData, green, yellow, red }

enum _Confidence { none, low, medium, high }

enum _Cause { trainingLoad, alcohol, vaccination, timeZoneChange, lateBedtime }

enum _ReasonKind { outside, strongSingle, slowRise, supporting }

class _Reading {
  final _Signal signal;
  final _State state;
  final double? value, baselineMedian, rangeLow, rangeHigh, z;
  final bool outside;
  final int baselineNights;
  const _Reading(this.signal, this.state,
      {this.value,
      this.baselineMedian,
      this.rangeLow,
      this.rangeHigh,
      this.z,
      this.outside = false,
      this.baselineNights = 0});
}

class _Reason {
  final _Signal signal;
  final _ReasonKind kind;
  final double delta;
  final int nights;
  const _Reason(this.signal, this.kind, this.delta, this.nights);
}

class _Day {
  final String date;
  final _Light light;
  final List<_Reading> signals;
  final List<_Reason> reasons;
  final List<_Cause> confounders;
  final _Cause? likelyCause;
  final bool damped;
  final _Confidence confidence;
  const _Day(this.date, this.light, this.signals, this.reasons, this.confounders,
      this.likelyCause, this.damped, this.confidence);
}

class _Point {
  final String date;
  final double? value;
  const _Point(this.date, this.value);
}

class _Trend {
  final List<_Point> points;
  const _Trend(this.points);
}

class _History {
  final List<_Day> days;
  final Map<_Signal, _Trend> trends;
  const _History({required this.days, required this.trends});
  _Day? get latest => days.isEmpty ? null : days.last;
}

_History _fakeHistory() => const _History(days: [
      _Day(
        '2026-12-14',
        _Light.yellow,
        [
          _Reading(_Signal.respRate, _State.evaluated,
              value: 14.4,
              baselineMedian: 14.3,
              rangeLow: 13.6,
              rangeHigh: 15.1,
              z: .1,
              baselineNights: 20),
          _Reading(_Signal.restingHr, _State.evaluated,
              value: 61,
              baselineMedian: 52,
              rangeLow: 48,
              rangeHigh: 56,
              z: 3.5,
              outside: true,
              baselineNights: 14),
          _Reading(_Signal.skinTemp, _State.learning, value: .1, baselineNights: 6),
          _Reading(_Signal.hrv, _State.evaluated,
              value: 50, baselineMedian: 55, rangeLow: 42, rangeHigh: 68, z: .8, baselineNights: 9),
          _Reading(_Signal.bodyBatteryCharge, _State.evaluated, value: 30, baselineNights: 30),
        ],
        [
          _Reason(_Signal.restingHr, _ReasonKind.outside, 9, 2),
          _Reason(_Signal.bodyBatteryCharge, _ReasonKind.supporting, -20, 1),
        ],
        [_Cause.timeZoneChange],
        _Cause.timeZoneChange,
        true,
        _Confidence.medium,
      ),
    ], trends: {
      _Signal.restingHr: _Trend([
        _Point('2026-12-11', 51),
        _Point('2026-12-12', 52),
        _Point('2026-12-14', 61),
      ]),
    });
