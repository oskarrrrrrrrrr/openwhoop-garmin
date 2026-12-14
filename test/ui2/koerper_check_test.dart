import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_card.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_detail.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_view_data.dart';

List<double?> _series(double base) => [
      for (var i = 0; i < 14; i++) i == 5 ? null : base + (i % 3) * .5,
    ];

KoerperSignalView _sig(KoerperSignalKind k, double v, double lo, double hi,
        {bool outside = false}) =>
    KoerperSignalView(
      signal: k,
      state: KoerperSignalStateView.evaluated,
      value: v,
      baseline: (lo + hi) / 2,
      rangeLow: lo,
      rangeHigh: hi,
      deviation: outside ? 3.8 : .2,
      outside: outside,
      series: _series(v),
    );

KoerperCheckViewData _data(KoerperLightView light,
    {List<KoerperReasonView> reasons = const [],
    KoerperCauseView? cause,
    bool allMissing = false}) {
  final out = light == KoerperLightView.red;
  return KoerperCheckViewData(
    date: '2026-12-14',
    light: light,
    learningNights: 9,
    confidence: KoerperConfidenceView.medium,
    likelyCause: cause,
    reasons: reasons,
    signals: allMissing
        ? [
            for (final k in KoerperSignalKind.values)
              KoerperSignalView(signal: k, state: KoerperSignalStateView.missing),
          ]
        : [
            _sig(KoerperSignalKind.respRate, out ? 17.1 : 14.2, 13.5, 15.2, outside: out),
            _sig(KoerperSignalKind.restingHr, out ? 59 : 52, 48, 55, outside: out),
            _sig(KoerperSignalKind.skinTemp, .1, -.3, .4),
            _sig(KoerperSignalKind.hrv, 48, 40, 62),
            // SpO₂ not measured tonight.
            const KoerperSignalView(
                signal: KoerperSignalKind.spo2, state: KoerperSignalStateView.missing),
          ],
  );
}

const _redReasons = [
  KoerperReasonView(
      signal: KoerperSignalKind.respRate, kind: KoerperReasonKindView.outside, delta: 2, nights: 2),
  KoerperReasonView(
      signal: KoerperSignalKind.restingHr, kind: KoerperReasonKindView.outside, delta: 6, nights: 2),
];

Widget _host(Widget child, {Brightness brightness = Brightness.light, double scale = 1}) =>
    MaterialApp(
      locale: const Locale('de'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(brightness: brightness),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale), disableAnimations: true),
          child: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      ),
    );

void main() {
  final de = lookupAppLocalizations(const Locale('de'));
  final en = lookupAppLocalizations(const Locale('en'));

  group('sentence', () {
    test('red: signals grouped, nights appended', () {
      expect(koerperSentence(de, _data(KoerperLightView.red, reasons: _redReasons)),
          'Deutlich außerhalb deines Bereichs: Atemfrequenz und Ruhepuls seit 2 Nächten erhöht');
      expect(koerperSentence(en, _data(KoerperLightView.red, reasons: _redReasons)),
          'Well outside your range: Respiratory rate and Resting heart rate up for 2 nights');
    });

    test('green, learning, noData', () {
      expect(koerperSentence(de, _data(KoerperLightView.green)), 'Alles im grünen Bereich');
      expect(koerperSentence(de, _data(KoerperLightView.learning)),
          'Lernt dich kennen (9/14 Nächte)');
      expect(koerperSentence(de, _data(KoerperLightView.noData)), 'Letzte Nacht keine Messwerte');
    });

    test('yellow single night, mixed directions, supporting ignored', () {
      final s = koerperSentence(
          de,
          _data(KoerperLightView.yellow, reasons: const [
            KoerperReasonView(
                signal: KoerperSignalKind.restingHr, kind: KoerperReasonKindView.outside, delta: 5),
            KoerperReasonView(
                signal: KoerperSignalKind.hrv, kind: KoerperReasonKindView.outside, delta: -9),
            KoerperReasonView(
                signal: KoerperSignalKind.spo2, kind: KoerperReasonKindView.supporting, delta: -1),
          ]));
      expect(s, 'Körper unter Last, beobachten: Ruhepuls erhöht, HRV gesunken');
    });

    test('red without core reasons falls back to the plain sentence', () {
      expect(koerperSentence(de, _data(KoerperLightView.red)),
          'Mehrere Werte liegen deutlich außerhalb deines Bereichs');
    });

    test('three signals join with commas and "und"', () {
      expect(joinAnd(de, ['A', 'B', 'C']), 'A, B und C');
    });
  });

  group('push trigger', () {
    test('only a change to red pushes', () {
      expect(shouldPushKoerperAlert(previous: KoerperLightView.green, current: KoerperLightView.red),
          isTrue);
      expect(shouldPushKoerperAlert(previous: KoerperLightView.yellow, current: KoerperLightView.red),
          isTrue);
      expect(shouldPushKoerperAlert(previous: null, current: KoerperLightView.red), isTrue);
      expect(shouldPushKoerperAlert(previous: KoerperLightView.red, current: KoerperLightView.red),
          isFalse);
      for (final c in [
        KoerperLightView.green,
        KoerperLightView.yellow,
        KoerperLightView.learning,
        KoerperLightView.noData,
      ]) {
        expect(shouldPushKoerperAlert(previous: KoerperLightView.green, current: c), isFalse);
      }
      expect(koerperPushKey('2026-12-14'), 'koerper_check_red:2026-12-14');
    });
  });

  group('card', () {
    for (final light in [
      KoerperLightView.learning,
      KoerperLightView.green,
      KoerperLightView.yellow,
      KoerperLightView.red,
    ]) {
      testWidgets('renders ${light.name}', (t) async {
        await t.pumpWidget(_host(KoerperCheckCard(
            data: _data(light,
                reasons: light == KoerperLightView.green ? const [] : _redReasons))));
        expect(find.byKey(ValueKey('koerper-light-${light.name}')), findsOneWidget);
        for (final k in KoerperSignalKind.values) {
          expect(find.byKey(ValueKey('koerper-row-${k.name}')), findsOneWidget);
        }
        expect(find.text('dein Bereich: 48–55'), findsOneWidget);
        if (light == KoerperLightView.learning) {
          expect(find.text('Lernt dich kennen (9/14 Nächte)'), findsOneWidget);
          expect(find.byType(LinearProgressIndicator), findsOneWidget);
        }
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('missing signals render "—", never a number', (t) async {
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.noData, allMissing: true))));
      expect(find.text('—'), findsNWidgets(5));
      expect(find.text('Nicht gemessen'), findsNWidgets(5));
      expect(find.byKey(const ValueKey('koerper-light-noData')), findsOneWidget);
      // SpO₂ missing in a normal night, too.
      await t.pumpWidget(_host(KoerperCheckCard(data: _data(KoerperLightView.green))));
      expect(find.text('Nicht gemessen'), findsOneWidget);
    });

    testWidgets('large text and dark mode do not overflow', (t) async {
      await t.binding.setSurfaceSize(const Size(375, 2400));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_host(
          KoerperCheckCard(data: _data(KoerperLightView.red, reasons: _redReasons)),
          brightness: Brightness.dark,
          scale: 2.0));
      expect(t.takeException(), isNull);
      expect(find.textContaining('Deutlich außerhalb deines Bereichs'), findsOneWidget);
    });

    testWidgets('VoiceOver: card announces light and sentence', (t) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(_host(
          KoerperCheckCard(data: _data(KoerperLightView.red, reasons: _redReasons))));
      expect(find.bySemanticsLabel(RegExp('Ampel: Rot')), findsWidgets);
      h.dispose();
    });
  });

  group('detail', () {
    testWidgets('red: recommendations, cause, reliability, disclaimer', (t) async {
      await t.binding.setSurfaceSize(const Size(400, 4000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(brightness: Brightness.dark),
        home: KoerperCheckDetail(
            data: _data(KoerperLightView.red,
                reasons: _redReasons, cause: KoerperCauseView.alcohol)),
      ));
      expect(find.text('Belastung heute reduzieren'), findsOneWidget);
      expect(find.text('Früh schlafen gehen'), findsOneWidget);
      expect(find.text('Viel trinken'), findsOneWidget);
      expect(find.text('wahrscheinlich wegen: Alkohol'), findsOneWidget);
      expect(find.text('So zuverlässig ist der Körper-Check'), findsOneWidget);
      expect(find.textContaining('118 Personen'), findsOneWidget);
      expect(find.text('Frühwarnsignal, keine Diagnose, kein Medizinprodukt.'), findsOneWidget);
      expect(find.byType(RepaintBoundary), findsWidgets);
      expect(t.takeException(), isNull);
    });

    testWidgets('green hides the cause', (t) async {
      await t.pumpWidget(MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: KoerperCheckDetail(
            data: _data(KoerperLightView.green, cause: KoerperCauseView.alcohol)),
      ));
      expect(find.byKey(const ValueKey('koerper-cause')), findsNothing);
    });
  });
}
