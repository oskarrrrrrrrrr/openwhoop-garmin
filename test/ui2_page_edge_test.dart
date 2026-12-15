// The shared page edge: the pushed-screen header, the jump chip and the
// diagnostics card's two actions (UI polish, iPhone 16 Pro report).
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

import 'support/bundled_fonts.dart';

Widget _host(Widget child,
        {EdgeInsets padding = EdgeInsets.zero,
        double textScale = 1,
        Locale locale = const Locale('de'),
        Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: buildTheme(brightness),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Builder(
        builder: (c) => MediaQuery(
          data: MediaQuery.of(c).copyWith(
            padding: padding,
            viewPadding: padding,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(body: child),
        ),
      ),
    );

/// Number of laid-out lines of the paragraph [f] finds.
int _lines(WidgetTester t, Finder f) {
  final p = t.renderObject<RenderParagraph>(
      find.descendant(of: f, matching: find.byType(RichText)).first);
  final line = p.getFullHeightForCaret(const TextPosition(offset: 0));
  return (p.size.height / line).round();
}

void main() {
  // The real faces: the test font draws every glyph 1 em wide, which would
  // wrap labels that fit on a phone.
  setUpAll(loadFonts);

  testWidgets('the back button sits on the page edge, centred on the title',
      (t) async {
    await t.pumpWidget(_host(const Column(children: [
      NavBar('Körper-Check'),
    ])));
    await t.pumpAndSettle();
    final back = find.bySemanticsLabel('Zurück');
    expect(back, findsOneWidget);
    final rect = t.getRect(back);
    expect(rect.left, S.edge, reason: 'back button on the 16-pt content edge');
    expect(rect.width, greaterThanOrEqualTo(S.tap));
    expect(rect.height, greaterThanOrEqualTo(S.tap));
    final title = t.getRect(find.text('Körper-Check'));
    expect(rect.center.dy, moreOrLessEquals(title.center.dy, epsilon: 1));
  }, variant: const TargetPlatformVariant(
      {TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('in landscape the header adds the unspent safe-area inset',
      (t) async {
    await t.pumpWidget(_host(
      const Column(children: [NavBar('Trends')]),
      padding: const EdgeInsets.only(left: 59, right: 59),
    ));
    await t.pumpAndSettle();
    final back = t.getRect(find.bySemanticsLabel('Zurück'));
    expect(back.left, 59 + S.edge);
    // Inside a SafeArea the inset is spent, so the edge is plain S.edge again.
    await t.pumpWidget(_host(
      const SafeArea(child: Column(children: [NavBar('Trends')])),
      padding: const EdgeInsets.only(left: 59, right: 59),
    ));
    await t.pumpAndSettle();
    expect(t.getRect(find.bySemanticsLabel('Zurück')).left, 59 + S.edge);
    expect(pageEdge(t.element(find.text('Trends'))).left, S.edge);
  });

  testWidgets('the jump chip is a 44-pt target on the content edge', (t) async {
    var taps = 0;
    await t.pumpWidget(_host(Padding(
      padding: const EdgeInsets.symmetric(horizontal: S.edge),
      child: Column(children: [
        JumpChip('Heute',
            icon: Icons.today, semanticLabel: 'Zurück zu heute', onTap: () => taps++),
      ]),
    )));
    await t.pumpAndSettle();
    final chip = find.bySemanticsLabel('Zurück zu heute');
    final rect = t.getRect(chip);
    expect(rect.left, S.edge);
    expect(rect.height, greaterThanOrEqualTo(S.tap));
    expect(rect.width, greaterThanOrEqualTo(S.tap));
    await t.tap(chip);
    expect(taps, 1);
  });

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 1.35, 2.0, 3.0]) {
      testWidgets('diagnostics actions never wrap (${brightness.name}, '
          'text ×$scale)', (t) async {
        t.view.physicalSize = const Size(393, 852);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final l = lookupAppLocalizations(const Locale('de'));
        await t.pumpWidget(_host(
          const SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: S.edge),
            child: TelemetryNotice(always: true),
          ),
          textScale: scale,
          brightness: brightness,
        ));
        await t.pumpAndSettle();
        final off = find.byKey(const ValueKey('diagnostics-turn-off'));
        final keep = find.byKey(const ValueKey('diagnostics-keep-on'));
        expect(find.text(l.diagnosticsTurnOff), findsOneWidget);
        expect(find.text(l.diagnosticsKeepOn), findsOneWidget);
        expect(_lines(t, off), 1, reason: 'turn-off label on one line');
        expect(_lines(t, keep), 1, reason: 'keep-on label on one line');
        for (final b in [off, keep]) {
          expect(t.getSize(b).height, greaterThanOrEqualTo(S.tap));
        }
        final sideBySide =
            (t.getCenter(off).dy - t.getCenter(keep).dy).abs() < 1;
        if (scale == 1.0) {
          expect(sideBySide, isTrue, reason: 'both fit on one row at 1x');
        }
        if (scale >= 2.0) {
          expect(sideBySide, isFalse, reason: 'stacked at large text');
        }
        expect(t.takeException(), isNull);
      });
    }
  }
}
