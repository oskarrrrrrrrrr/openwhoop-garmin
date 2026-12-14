// German capitalises nouns. The blank-metric title used to lowercase the row
// name for every locale, so a German user read "Kein Wert: ruhepuls".

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:openstrap_edge/data/local_repository.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/app_state.dart';
import 'package:openstrap_edge/theme/theme_controller.dart';
import 'package:openstrap_edge/ui2/screens/screens.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

class _Repo extends LocalRepository {
  bool failRead = false;
  bool distinctRhrReason = false;

  @override
  Future<Map<String, dynamic>> getToday() async => {
        if (distinctRhrReason) 'daily': const {'resting_hr': {'note': 'need_baseline:have=3,need=7'}},
        'status': {'today_day': '2026-08-16'}
      };

  @override
  Future<Map<String, dynamic>> getInsights() async {
    if (failRead) throw StateError('read failed');
    return {};
  }

  @override
  Future<Map<String, dynamic>> getProfile() async => {};

  @override
  Future<Map<String, dynamic>> getChart(String metric,
          {int? from, int? to, Set<String> signals = const {}}) async => {};

  @override
  Future<List<String>> availableDays() async => const ['2026-08-16'];
}

Future<void> _pump(WidgetTester t, Locale locale, {_Repo? repo, Widget screen = const HealthScreen(), double scale = 1}) async {
  final app = AppState.forTesting();
  addTearDown(app.dispose);
  app.repo = repo ?? _Repo();
  await t.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: app),
      ChangeNotifierProvider(
          create: (_) => ThemeController.seed(AppThemeChoice.light, Brightness.light)),
    ],
    child: MaterialApp(
      theme: buildTheme(Brightness.light).copyWith(platform: TargetPlatform.iOS),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(body: screen),
    ),
  ));
  for (var i = 0; i < 20; i++) {
    await t.pump();
  }
}

void main() {
  testWidgets('german keeps the noun case in the blank-metric title',
      (t) async {
    t.view.physicalSize = const Size(800 * 3, 4000 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await _pump(t, const Locale('de'), repo: _Repo()..distinctRhrReason = true);
    expect(find.text('Kein Wert: Ruhepuls'), findsOneWidget);
    expect(find.text('Kein Wert: ruhepuls'), findsNothing);
  });

  testWidgets('english still lowercases it', (t) async {
    t.view.physicalSize = const Size(800 * 3, 4000 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await _pump(t, const Locale('en'), repo: _Repo()..distinctRhrReason = true);
    expect(find.text('No resting heart rate'), findsOneWidget);
  });

  testWidgets('German metric catalogue opens the resting heart rate detail at large text', (t) async {
    t.view.physicalSize = const Size(375 * 3, 812 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await _pump(t, const Locale('de'), scale: 1.3,
        screen: const HealthScreen(explore: ExploreData(counts: {'rhr': 2})));
    expect(find.text('Für diese Nacht liegt keine Messung vor.'), findsOneWidget);
    await t.tap(find.text('Katalog').hitTestable());
    await t.pumpAndSettle();
    final rhr = find.text('Ruhepuls');
    await t.ensureVisible(rhr);
    await t.tap(rhr);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(t.widget<MetricDetail>(find.byType(MetricDetail)).metricKey, 'resting_hr');
    expect(t.takeException(), isNull);
  });

  testWidgets('empty catalogue groups reveal names without claiming a measurement', (t) async {
    t.view.physicalSize = const Size(375 * 3, 812 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await _pump(t, const Locale('de'), scale: 1.3,
        screen: const HealthScreen(explore: ExploreData()));
    await t.tap(find.text('Katalog').hitTestable());
    await t.pumpAndSettle();
    expect(find.text('Kein Verlauf gespeichert'), findsOneWidget);
    expect(find.text('Ruhepuls'), findsNothing);
    expect(find.textContaining('mit Verlauf'), findsNothing);
    final family = find.text('Herz und Rhythmus');
    await t.ensureVisible(family);
    await t.pumpAndSettle();
    await t.tap(family);
    await t.pumpAndSettle();
    expect(find.text('Ruhepuls'), findsOneWidget);
    await t.tap(family);
    await t.pumpAndSettle();
    expect(find.text('Ruhepuls'), findsNothing);
    expect(t.takeException(), isNull);
  });

  test('the legacy resting heart rate key uses the canonical chart and detail unit', () {
    expect(specOf('rhr'), same(specOf('resting_hr')));
    expect(specOf('rhr').unit, 'bpm');
    expect(const MetricDetail('rhr').metricKey, 'resting_hr');
    expect(const Investigate('rhr').metricKey, 'resting_hr');
  });

  testWidgets('legacy resting heart rate screens show the German name and pulse unit', (t) async {
    t.view.physicalSize = const Size(375 * 3, 1400 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final day = DateTime.now();
    await _pump(t, const Locale('de'), screen: MetricDetail('rhr',
      data: MetricData(series: [
        for (var i = 0; i < 3; i++)
          (t: DateTime(day.year, day.month, day.day - 2 + i, 12).millisecondsSinceEpoch ~/ 1000,
           v: (50 + i).toDouble()),
      ], daysAvailable: 3),
    ));
    expect(find.text('Ruhepuls'), findsWidgets);
    for (final value in ['50 bpm', '51 bpm', '52 bpm']) {
      expect(find.text(value), findsOneWidget);
    }
    await t.pumpWidget(const SizedBox());
    await _pump(t, const Locale('de'),
        screen: const Investigate('rhr', data: InvestigateData(series: [50, 51, 52])));
    expect(find.text('Ruhepuls'), findsWidgets);
    expect(find.text('bpm'), findsWidgets);
    expect(find.text('einheitenlos'), findsNothing);
  });

  testWidgets('a German iPhone opens Medication from the Health overview', (t) async {
    t.view.physicalSize = const Size(390 * 3, 844 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await _pump(t, const Locale('de'));
    final meds = find.text('Medikamente');
    // PS-12's fitness-age section sits above the wellness links now; scroll to them.
    await t.ensureVisible(meds);
    await t.pump();
    expect(meds.hitTestable(), findsOneWidget);
    await t.tap(meds);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final wellness = find.byType(WellnessScreen);
    expect(wellness, findsOneWidget);
    expect(t.widget<WellnessScreen>(wellness).initialTab, 3);
    final tabs = t.widget<SubTabs>(find.descendant(
      of: wellness,
      matching: find.byType(SubTabs),
    ));
    expect(tabs.items[tabs.index], 'Medikamente');
  });

  testWidgets('a failed trend read retries before reporting stored history', (t) async {
    final repo = _Repo()..failRead = true;
    await _pump(t, const Locale('en'), repo: repo);
    await t.tap(find.text('Trends'));
    await t.pump();
    expect(find.text('0 days stored.'), findsNothing);
    final retry = find.text('Try again');
    expect(retry, findsOneWidget);
    repo.failRead = false;
    await t.tap(retry);
    await t.pumpAndSettle();
    expect(find.text('0 days stored.'), findsOneWidget);
  });

  Future<void> openTrends(WidgetTester t) async {
    await t.tap(find.text('Trends'));
    for (var i = 0; i < 20; i++) {
      await t.pump();
    }
  }

  for (final language in ['en', 'de']) {
    testWidgets('$language groups missing trends with their original labels', (t) async {
      t.view.physicalSize = const Size(390 * 3, 3000 * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final locale = Locale(language);
      final l = lookupAppLocalizations(locale);
      await _pump(t, locale);
      expect(find.text(l.healthTabCatalogue).hitTestable(), findsOneWidget);
      expect(find.text(l.healthTabLabs).hitTestable(), findsOneWidget);
      expect(find.text(l.wellnessTabMedication), findsOneWidget);
      await openTrends(t);
      expect(find.text('${l.healthRowRestingHr} · ${l.healthRowHrv} · ${l.healthTimeAsleep}'), findsOneWidget);
      expect(find.text(l.healthZeroDaysStored), findsOneWidget);
    });
  }
}
