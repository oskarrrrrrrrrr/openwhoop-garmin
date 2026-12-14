// The everyday dock: six labelled entries, the right one lit on every domain,
// readable at the largest text size, honest to VoiceOver, still under Reduce
// Motion, in both themes.

import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

Finder _entry(ShellDomain d) => find.byKey(ValueKey(d));

bool _lit(WidgetTester t, ShellDomain d) => t
    .getSemantics(_entry(d))
    .getSemanticsData()
    .flagsCollection
    .isSelected == Tristate.isTrue;

Future<ValueNotifier<ShellDomain>> _pump(
  WidgetTester t, {
  Locale locale = const Locale('en'),
  ShellDomain initial = ShellDomain.today,
  double textScale = 1,
  Brightness brightness = Brightness.light,
  bool reduceMotion = false,
  Size size = const Size(390, 844),
  List<ShellDomain>? selected,
}) async {
  t.view.physicalSize = size * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  final selection = ValueNotifier(initial);
  addTearDown(selection.dispose);
  await t.pumpWidget(MaterialApp(
    theme: buildTheme(brightness),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (c, child) => MediaQuery(
      data: MediaQuery.of(c).copyWith(
        textScaler: TextScaler.linear(textScale),
        disableAnimations: reduceMotion,
      ),
      child: child!,
    ),
    home: AppShell(
      compactNavigation: true,
      initial: initial,
      selection: selection,
      onSelect: (d) => selected?.add(d),
      builder: (c, d) => Center(child: Text('screen:${d.name}')),
    ),
  ));
  await t.pumpAndSettle();
  return selection;
}

void main() {
  test('the dock order is Today, Sleep, Activity, Health, Trends, Coach', () {
    expect(ShellDomain.dockOrder, [
      ShellDomain.today, ShellDomain.sleep, ShellDomain.activity,
      ShellDomain.health, ShellDomain.statistics, ShellDomain.coach,
    ]);
  });

  test('every domain lights exactly one dock entry', () {
    for (final d in ShellDomain.values) {
      expect(ShellDomain.dockOrder, contains(d.dockEntry), reason: '$d');
    }
    expect(ShellDomain.nutrition.dockEntry, ShellDomain.today);
    expect(ShellDomain.sleep.dockEntry, ShellDomain.sleep);
    expect(ShellDomain.health.dockEntry, ShellDomain.health);
  });

  testWidgets('every entry carries a visible label, in English and German',
      (t) async {
    await _pump(t);
    for (final label in ['Today', 'Sleep', 'Activity', 'Health', 'Trends', 'Coach']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('Statistics'), findsNothing);

    await _pump(t, locale: const Locale('de'));
    for (final label in ['Heute', 'Schlaf', 'Training', 'Gesundheit', 'Trends', 'Coach']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('Statistiken'), findsNothing);
  });

  testWidgets('every supported locale has a Trends label of its own', (t) async {
    for (final locale in AppLocalizations.supportedLocales) {
      await _pump(t, locale: locale);
      final c = t.element(find.byType(AppShell));
      final l = AppLocalizations.of(c)!;
      expect(ShellDomain.statistics.title(c), l.tabTrends, reason: '$locale');
      for (final d in ShellDomain.dockOrder) {
        expect(find.descendant(of: _entry(d), matching: find.text(d.title(c))),
            findsOneWidget, reason: '$locale $d');
      }
    }
  });

  testWidgets('the lit entry follows the domain, Nutrition lighting Today',
      (t) async {
    final semantics = t.ensureSemantics();
    final selection = await _pump(t);
    for (final d in ShellDomain.values) {
      selection.value = d;
      await t.pumpAndSettle();
      for (final e in ShellDomain.dockOrder) {
        expect(_lit(t, e), e == d.dockEntry, reason: 'on $d, entry $e');
      }
    }
    semantics.dispose();
  });

  testWidgets('tapping an entry opens its domain; Today returns from Nutrition',
      (t) async {
    final semantics = t.ensureSemantics();
    final selected = <ShellDomain>[];
    await _pump(t, initial: ShellDomain.nutrition, selected: selected);
    expect(find.text('screen:nutrition'), findsOneWidget);
    for (final d in [ShellDomain.sleep, ShellDomain.health,
        ShellDomain.statistics, ShellDomain.coach, ShellDomain.activity]) {
      await t.tap(_entry(d));
      await t.pumpAndSettle();
      expect(find.text('screen:${d.name}'), findsOneWidget, reason: '$d');
      expect(_lit(t, d), isTrue, reason: '$d');
    }
    await t.tap(_entry(ShellDomain.today));
    await t.pumpAndSettle();
    expect(find.text('screen:today'), findsOneWidget);
    expect(selected, [ShellDomain.sleep, ShellDomain.health,
      ShellDomain.statistics, ShellDomain.coach, ShellDomain.activity,
      ShellDomain.today]);
    semantics.dispose();
  });

  testWidgets('VoiceOver reads each entry by name, as a selectable button',
      (t) async {
    final semantics = t.ensureSemantics();
    await _pump(t, initial: ShellDomain.health);
    for (final (label, d) in [('Today', ShellDomain.today),
        ('Health', ShellDomain.health), ('Trends', ShellDomain.statistics)]) {
      expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      final data = t.getSemantics(_entry(d)).getSemanticsData();
      expect(data.label, label);
      expect(data.flagsCollection.isButton, isTrue, reason: label);
    }
    expect(_lit(t, ShellDomain.health), isTrue);
    expect(_lit(t, ShellDomain.today), isFalse);
    semantics.dispose();
  });

  for (final brightness in Brightness.values) {
    for (final locale in const [Locale('en'), Locale('de'), Locale('fr'), Locale('ru')]) {
      testWidgets('3.1x text on a 320 pt phone does not overflow '
          '(${brightness.name}, $locale)', (t) async {
        await _pump(t, locale: locale, textScale: 3.1, brightness: brightness,
            size: const Size(320, 568), initial: ShellDomain.statistics);
        expect(t.takeException(), isNull);
        final dock = t.getRect(find.byType(AppShell));
        for (final d in ShellDomain.dockOrder) {
          final r = t.getRect(_entry(d));
          expect(r.left >= dock.left && r.right <= dock.right, isTrue,
              reason: '$d $r');
          // Every entry stays a full tap target.
          expect(r.height, greaterThanOrEqualTo(44), reason: '$d');
          expect(r.width, greaterThanOrEqualTo(44), reason: '$d');
        }
        // Labels stay visible, capped rather than wrapped or clipped.
        for (final d in ShellDomain.dockOrder) {
          final text = t.widget<Text>(find.byKey(ValueKey('dock-label-${d.name}')));
          expect(text.maxLines, 1);
          final scaler = MediaQuery.textScalerOf(
              t.element(find.byKey(ValueKey('dock-label-${d.name}'))));
          expect(scaler.scale(10), closeTo(13, .01), reason: '$d');
        }
      });
    }
  }

  testWidgets('Reduce Motion switches the lit entry without animating',
      (t) async {
    final semantics = t.ensureSemantics();
    final selection = await _pump(t, reduceMotion: true);
    selection.value = ShellDomain.sleep;
    await t.pump();
    expect(_lit(t, ShellDomain.sleep), isTrue);
    semantics.dispose();
    final box = t.widget<AnimatedContainer>(find.descendant(
        of: _entry(ShellDomain.sleep), matching: find.byType(AnimatedContainer)));
    expect(box.duration, Duration.zero);
  });

  testWidgets('with motion on, the highlight eases in', (t) async {
    final selection = await _pump(t);
    selection.value = ShellDomain.sleep;
    await t.pump();
    final box = t.widget<AnimatedContainer>(find.descendant(
        of: _entry(ShellDomain.sleep), matching: find.byType(AnimatedContainer)));
    expect(box.duration, greaterThan(Duration.zero));
    await t.pumpAndSettle();
  });

  testWidgets('guides keep their five-tab bar', (t) async {
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AppShell(builder: (c, d) => const SizedBox.shrink()),
    ));
    await t.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w.runtimeType.toString() == '_TabBar'),
        findsOneWidget);
    expect(find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Dock'),
        findsNothing);
  });
}
