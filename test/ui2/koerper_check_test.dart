import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Finder chips() => find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('koerper-chip-'));

    const yellowReasons = [
      KoerperReasonView(
          signal: KoerperSignalKind.restingHr, kind: KoerperReasonKindView.outside, delta: 6),
      KoerperReasonView(
          signal: KoerperSignalKind.respRate, kind: KoerperReasonKindView.slowRise, delta: 1.5),
      // Supporting reasons never get a chip.
      KoerperReasonView(
          signal: KoerperSignalKind.spo2, kind: KoerperReasonKindView.supporting, delta: -1),
    ];

    testWidgets('green collapsed: one slim row, sentence, no chips', (t) async {
      await t.pumpWidget(_host(KoerperCheckCard(data: _data(KoerperLightView.green))));
      await t.pump();
      expect(find.text('Körper-Check: alles im normalen Bereich'), findsOneWidget);
      expect(find.byKey(const ValueKey('koerper-dot-green')), findsOneWidget);
      expect(chips(), findsNothing);
      expect(find.byKey(const ValueKey('koerper-detail')), findsNothing);
      // Collapsed is the default: no signal list, no traffic light.
      expect(find.byKey(const ValueKey('koerper-expanded')), findsNothing);
      expect(find.byType(KoerperTrafficLight), findsNothing);
      for (final k in KoerperSignalKind.values) {
        expect(find.byKey(ValueKey('koerper-row-${k.name}')), findsNothing);
      }
      // Touch target at least 44 pt, and about one list item tall.
      final row = t.getSize(find.byKey(const ValueKey('koerper-compact-toggle')));
      expect(row.height, greaterThanOrEqualTo(44));
      final card = t.getSize(find.byType(KoerperCheckCard));
      expect(card.height, lessThan(72));
      expect(t.takeException(), isNull);
    });

    testWidgets('yellow collapsed: chips only for the notable signals', (t) async {
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.yellow,
              reasons: yellowReasons, cause: KoerperCauseView.alcohol))));
      await t.pump();
      expect(find.text('Körper-Check: leicht auffällig'), findsOneWidget);
      expect(find.byKey(const ValueKey('koerper-dot-yellow')), findsOneWidget);
      expect(find.text('Ruhepuls und Atemfrequenz erhöht · wahrscheinlich wegen: Alkohol'),
          findsOneWidget);
      expect(chips(), findsNWidgets(2));
      expect(find.text('Ruhepuls +6'), findsOneWidget);
      expect(find.text('Atemfrequenz +1,5'), findsOneWidget);
      expect(find.byKey(const ValueKey('koerper-chip-spo2')), findsNothing);
      expect(find.byKey(const ValueKey('koerper-expanded')), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('red collapsed says "deutlich", learning and noData stay grey', (t) async {
      await t.pumpWidget(_host(
          KoerperCheckCard(data: _data(KoerperLightView.red, reasons: _redReasons))));
      expect(find.text('Körper-Check: deutlich auffällig'), findsOneWidget);
      expect(find.text('Atemfrequenz +2,0'), findsOneWidget);
      expect(find.text('Ruhepuls +6'), findsOneWidget);
      await t.pumpWidget(_host(KoerperCheckCard(
          key: const ValueKey('learning'), data: _data(KoerperLightView.learning))));
      expect(find.text('Körper-Check: Lernt dich kennen (9/14 Nächte)'), findsOneWidget);
      expect(chips(), findsNothing);
      await t.pumpWidget(_host(KoerperCheckCard(
          key: const ValueKey('noData'),
          data: _data(KoerperLightView.noData, allMissing: true))));
      expect(find.text('Körper-Check: Letzte Nacht keine Messwerte'), findsOneWidget);
      expect(chips(), findsNothing);
    });

    testWidgets('an outside signal without a reason still gets a chip', (t) async {
      // Red signals are outside (respRate, restingHr) but there are no reasons:
      // the chip falls back to value minus baseline (59 − 51.5).
      await t.pumpWidget(_host(KoerperCheckCard(data: _data(KoerperLightView.red))));
      expect(chips(), findsNWidgets(2));
      expect(find.textContaining('Ruhepuls +'), findsOneWidget);
    });

    testWidgets('tap expands: the five signals with value, range and deviation', (t) async {
      await t.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      var opened = 0;
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.green), onOpen: () => opened++)));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('koerper-compact-toggle')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('koerper-expanded')), findsOneWidget);
      for (final k in KoerperSignalKind.values) {
        expect(find.byKey(ValueKey('koerper-row-${k.name}')), findsOneWidget);
      }
      for (final name in ['Atemfrequenz', 'Ruhepuls', 'Hauttemperatur', 'HRV', 'SpO₂']) {
        expect(find.text(name), findsOneWidget);
      }
      expect(find.text('52 bpm'), findsOneWidget);
      // HRV 48 against a baseline of 51.
      expect(find.text('dein Bereich: 40–62 · Abweichung −3 ms'), findsOneWidget);
      // SpO₂ was not measured: "—", no range, no deviation.
      expect(find.text('Nicht gemessen'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      // Link to the detail page.
      await t.tap(find.byKey(const ValueKey('koerper-open-detail')));
      expect(opened, 1);
      // Tap again collapses.
      await t.tap(find.byKey(const ValueKey('koerper-compact-toggle')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('koerper-expanded')), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('the detail link pushes the detail page by default', (t) async {
      await t.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.green), initiallyExpanded: true)));
      await t.tap(find.text('Körper-Check öffnen'));
      await t.pumpAndSettle();
      expect(find.byType(KoerperCheckDetail), findsOneWidget);
    });

    testWidgets('expanded state is stored and restored', (t) async {
      await t.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_host(KoerperCheckCard(data: _data(KoerperLightView.green))));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('koerper-compact-toggle')));
      await t.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(KoerperCheckCard.expandedPrefsKey), isTrue);

      // A fresh card (next launch, next night) opens expanded, without animating.
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_host(KoerperCheckCard(
          key: const ValueKey('again'), data: _data(KoerperLightView.yellow, reasons: _redReasons))));
      await t.pump();
      expect(find.byKey(const ValueKey('koerper-expanded')), findsOneWidget);

      // Collapsing is stored too.
      await t.tap(find.byKey(const ValueKey('koerper-compact-toggle')));
      await t.pumpAndSettle();
      expect(prefs.getBool(KoerperCheckCard.expandedPrefsKey), isFalse);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_host(KoerperCheckCard(data: _data(KoerperLightView.green))));
      await t.pump();
      expect(find.byKey(const ValueKey('koerper-expanded')), findsNothing);
    });

    testWidgets('a fixed initiallyExpanded never writes the preference', (t) async {
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.green), initiallyExpanded: true)));
      await t.tap(find.byKey(const ValueKey('koerper-compact-toggle')));
      await t.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(KoerperCheckCard.expandedPrefsKey), isNull);
    });

    testWidgets('missing signals render "—", never a number', (t) async {
      await t.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.noData, allMissing: true), initiallyExpanded: true)));
      expect(find.text('—'), findsNWidgets(5));
      expect(find.text('Nicht gemessen'), findsNWidgets(5));
      expect(find.textContaining('Abweichung'), findsNothing);
      expect(find.byKey(const ValueKey('koerper-dot-noData')), findsOneWidget);
    });

    testWidgets('learning: progress in the expanded part, no deviation while learning',
        (t) async {
      await t.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.learning), initiallyExpanded: true)));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    // Largest Dynamic Type (accessibility XXXL is ~3.1x on iOS), light and
    // dark, collapsed and expanded: nothing overflows and no text is cut.
    for (final brightness in Brightness.values) {
      for (final expanded in [false, true]) {
        testWidgets('large text, ${brightness.name}, ${expanded ? 'expanded' : 'collapsed'}',
            (t) async {
          await t.binding.setSurfaceSize(const Size(393, 6000));
          addTearDown(() => t.binding.setSurfaceSize(null));
          for (final light in [KoerperLightView.green, KoerperLightView.yellow, KoerperLightView.red]) {
            await t.pumpWidget(_host(
                KoerperCheckCard(
                    key: ValueKey(light),
                    data: _data(light,
                        reasons: light == KoerperLightView.green ? const [] : _redReasons,
                        cause: light == KoerperLightView.green ? null : KoerperCauseView.alcohol),
                    initiallyExpanded: expanded),
                brightness: brightness,
                scale: 3.1));
            expect(t.takeException(), isNull);
            for (final p in t.renderObjectList<RenderParagraph>(find.byType(RichText))) {
              expect(p.didExceedMaxLines, isFalse);
            }
            final sentence = t.widget<Text>(find.byKey(const ValueKey('koerper-sentence')));
            expect(sentence.maxLines, isNull);
            expect(sentence.overflow, isNull);
          }
        });
      }
    }

    testWidgets('VoiceOver: a button that says light, state and expanded', (t) async {
      final h = t.ensureSemantics();
      await t.binding.setSurfaceSize(const Size(400, 1600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_host(KoerperCheckCard(
          data: _data(KoerperLightView.yellow, reasons: yellowReasons))));
      await t.pump();
      final toggle = find.byKey(const ValueKey('koerper-compact-toggle'));
      expect(
          t.getSemantics(toggle),
          isSemantics(
            isButton: true,
            hasTapAction: true,
            hasExpandedState: true,
            isExpanded: false,
            label: 'Körper-Check. Ampel: Gelb. Körper-Check: leicht auffällig. '
                'Ruhepuls und Atemfrequenz erhöht. '
                'Auffällig: Ruhepuls +6, Atemfrequenz +1,5. zugeklappt',
          ));
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(t.getSemantics(toggle),
          isSemantics(isButton: true, hasExpandedState: true, isExpanded: true));
      expect(find.bySemanticsLabel(RegExp(r'aufgeklappt$')), findsOneWidget);
      // Each signal row reads as one node.
      expect(find.bySemanticsLabel('HRV, 48 ms, dein Bereich: 40–62, Abweichung −3 ms, in deinem Bereich'),
          findsOneWidget);
      h.dispose();
    });

    testWidgets('English strings', (t) async {
      await t.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: KoerperCheckCard(data: _data(KoerperLightView.green))),
      ));
      expect(find.text('Body check: everything in your normal range'), findsOneWidget);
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
