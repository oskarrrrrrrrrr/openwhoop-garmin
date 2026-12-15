// Körper-Check: engine mapping (hand-built and real engine output), the
// red-push fire-once rule, and the damped state.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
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
      expect(
          koerperCheckViewDataFromEngine(
              const KoerperCheckHistory(days: [], trends: {})),
          isNull);
      expect(koerperCheckViewDataFromEngine(koerperCheckHistory(const [])),
          isNull);
    });

    test('real engine output: a calm history maps to green with 14 nights', () {
      final h = koerperCheckHistory(_nights(40));
      final day = h.latest!;
      final v = koerperCheckViewDataFromEngine(h)!;
      expect(v.date, day.date);
      expect(v.light.name, day.light.name);
      expect(v.light, KoerperLightView.green);
      expect(v.damped, day.damped);
      expect(v.confounders, isEmpty);
      expect(v.signals.map((s) => s.signal), KoerperSignalKind.values);
      for (final s in v.signals) {
        final r = day.signals.firstWhere((x) => x.signal.name == s.signal.name);
        expect(s.state.name, r.state.name, reason: s.signal.name);
        expect(s.value, r.value);
        expect(s.baseline, r.baselineMedian);
        expect(s.rangeLow, r.rangeLow);
        expect(s.rangeHigh, r.rangeHigh);
        expect(s.deviation, r.z);
        expect(s.outside, r.outside);
        // 14 calendar nights, tonight last, straight from the engine trend.
        expect(s.series, hasLength(14));
        expect(s.series.last, r.value);
        final points = h.trends[r.signal]!.points;
        expect(points, hasLength(14));
        expect(s.series, [for (final p in points) p.value]);
      }
      final counts = [
        for (final r in day.signals)
          if (KoerperSignalKind.values.any((k) => k.name == r.signal.name))
            r.baselineNights,
      ]..sort((a, b) => b.compareTo(a));
      expect(v.learningNights, counts[1]);
    });

    test('real engine output: a climbing cold maps to red with reasons', () {
      final h = koerperCheckHistory(_nights(40, sickFrom: 36));
      final v = koerperCheckViewDataFromEngine(h)!;
      expect(h.latest!.light, KoerperLight.red);
      expect(v.light, KoerperLightView.red);
      expect(v.reasons, isNotEmpty);
      expect(v.reasons.map((r) => r.signal),
          contains(KoerperSignalKind.restingHr));
      expect(v.signal(KoerperSignalKind.restingHr)!.outside, isTrue);
    });

    test('real engine output: too little history maps to learning', () {
      final h = koerperCheckHistory(_nights(6));
      final v = koerperCheckViewDataFromEngine(h)!;
      expect(v.light, KoerperLightView.learning);
      expect(v.learningNights, lessThan(KoerperCheckViewData.learningTarget));
    });

    test('a watch without skin temperature maps that signal as missing', () {
      final h = koerperCheckHistory(_nights(40, withTemp: false));
      final v = koerperCheckViewDataFromEngine(h)!;
      expect(v.signal(KoerperSignalKind.skinTemp)!.state,
          KoerperSignalStateView.missing);
      expect(v.signal(KoerperSignalKind.skinTemp)!.series.every((x) => x == null),
          isTrue);
    });

    test('an abstained signal keeps its state (not evaluated, never outside)',
        () {
      const h = KoerperCheckHistory(days: [
        KoerperCheckDay(
          date: '2026-12-14',
          light: KoerperLight.noData,
          rawLight: KoerperLight.noData,
          signals: [
            KoerperSignalReading(
                signal: KoerperSignal.spo2,
                state: KoerperSignalState.abstained,
                value: 96,
                baselineMedian: 96,
                baselineNights: 20,
                note: koerperBelowQuantumNote),
          ],
          reasons: [],
          confounders: [],
          likelyCause: null,
          damped: false,
          signalsAvailable: 0,
          signalsTotal: 5,
          coverage: 0,
          confidence: KoerperConfidence.none,
          score: 0,
        ),
      ], trends: {});
      final v = koerperCheckViewDataFromEngine(h)!;
      expect(v.light, KoerperLightView.noData);
      final spo2 = v.signal(KoerperSignalKind.spo2)!;
      expect(spo2.state, KoerperSignalStateView.abstained);
      expect(spo2.outside, isFalse);
      expect(spo2.value, 96);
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
      // Collapsed: the damped cause is on the second line, the dot is dimmed.
      await t.pumpWidget(host(KoerperCheckCard(data: d, initiallyExpanded: false)));
      expect(find.textContaining('gedämpft: Zeitzonenwechsel'), findsOneWidget);
      expect(find.byKey(const ValueKey('koerper-dot-yellow-damped')), findsOneWidget);
      // Expanded: the short disclaimer under the signals.
      await t.pumpWidget(host(KoerperCheckCard(key: const ValueKey('open'), data: d, initiallyExpanded: true)));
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
      await t.pumpWidget(host(const KoerperCheckCard(data: d, initiallyExpanded: false)));
      expect(find.textContaining('gedämpft'), findsNothing);
      expect(find.textContaining('wahrscheinlich wegen: Alkohol'), findsOneWidget);
      expect(find.byKey(const ValueKey('koerper-dot-yellow')), findsOneWidget);
    });
  });
}

// A hand-built engine history (real engine types), so every mapped field is
// pinned to a known value.
KoerperCheckHistory _fakeHistory() => const KoerperCheckHistory(days: [
      KoerperCheckDay(
        date: '2026-12-14',
        light: KoerperLight.yellow,
        rawLight: KoerperLight.red,
        signals: [
          KoerperSignalReading(
              signal: KoerperSignal.respRate,
              state: KoerperSignalState.evaluated,
              value: 14.4,
              baselineMedian: 14.3,
              rangeLow: 13.6,
              rangeHigh: 15.1,
              z: .1,
              baselineNights: 20),
          KoerperSignalReading(
              signal: KoerperSignal.restingHr,
              state: KoerperSignalState.evaluated,
              value: 61,
              baselineMedian: 52,
              rangeLow: 48,
              rangeHigh: 56,
              z: 3.5,
              outside: true,
              baselineNights: 14),
          KoerperSignalReading(
              signal: KoerperSignal.skinTemp,
              state: KoerperSignalState.learning,
              value: .1,
              baselineNights: 6),
          KoerperSignalReading(
              signal: KoerperSignal.hrv,
              state: KoerperSignalState.evaluated,
              value: 50,
              baselineMedian: 55,
              rangeLow: 42,
              rangeHigh: 68,
              z: .8,
              baselineNights: 9),
          KoerperSignalReading(
              signal: KoerperSignal.bodyBatteryCharge,
              state: KoerperSignalState.evaluated,
              value: 30,
              baselineNights: 30),
        ],
        reasons: [
          KoerperReason(
              signal: KoerperSignal.restingHr,
              kind: KoerperReasonKind.outside,
              delta: 9,
              deltaPct: 17.3,
              nights: 2,
              z: 3.5),
          KoerperReason(
              signal: KoerperSignal.bodyBatteryCharge,
              kind: KoerperReasonKind.supporting,
              delta: -20,
              deltaPct: -40,
              nights: 1,
              z: 2.6),
        ],
        confounders: [KoerperCause.timeZoneChange],
        likelyCause: KoerperCause.timeZoneChange,
        damped: true,
        signalsAvailable: 3,
        signalsTotal: 5,
        coverage: .7,
        confidence: KoerperConfidence.medium,
        score: 6.1,
      ),
    ], trends: {
      KoerperSignal.restingHr: KoerperTrend(
        signal: KoerperSignal.restingHr,
        points: [
          KoerperTrendPoint(date: '2026-12-11', value: 51),
          KoerperTrendPoint(date: '2026-12-12', value: 52),
          KoerperTrendPoint(date: '2026-12-14', value: 61),
        ],
        slopePerNight: null,
        illnessSlopePerNight: null,
      ),
    });

String _label(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// [n] synthetic nights from 2026-10-01: a calm stretch, then (when [sickFrom]
/// is set) resting HR, respiration and skin temperature climbing together.
List<KoerperNight> _nights(int n, {int? sickFrom, bool withTemp = true}) => [
      for (var i = 0; i < n; i++)
        () {
          final sick = sickFrom != null && i >= sickFrom;
          final k = sick ? i - sickFrom + 1 : 0;
          final wobble = (i % 3) - 1.0;
          return KoerperNight(
            date: _label(DateTime.utc(2026, 10, 1).add(Duration(days: i))),
            restingHr: sick ? 54.0 + 4.0 * k : 52.0 + 1.5 * wobble,
            respRate: sick ? 15.0 + 0.6 * k : 14.0 + 0.3 * wobble,
            skinTempDev: withTemp ? (sick ? 0.3 + 0.2 * k : 0.08 * wobble) : null,
            hrvMs: sick ? 45.0 - 3.0 * k : 55.0 + 3 * wobble,
            spo2: 96.0 + 0.5 * wobble,
          );
        }(),
    ];
