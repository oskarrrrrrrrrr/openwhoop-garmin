// PS Workouts — the workout summary for a Garmin-imported activity.
//
// Synthetic data only: made-up coordinates and numbers. What is pinned:
// Garmin's name becomes the title, Garmin's training effect / VO2max sit in
// their own labelled card, the Graphs tab stacks the Garmin streams on one
// time axis, an indoor workout gets charts and no map, and a detail with
// nothing in it renders nothing — no "null", no "0.0", no empty card.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/integrations/garmin_activity_detail.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/activity/catalogue.dart';
import 'package:openstrap_edge/ui2/activity/summary.dart';
import 'package:openstrap_edge/ui2/grammar.dart';
import 'package:openstrap_edge/ui2/paint_activity.dart';
import 'package:openstrap_edge/ui2/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Activity _first(Arch a) => allActivities.firstWhere((x) => archOf(x) == a);

final _t0 = DateTime(2026, 5, 20, 7, 15).millisecondsSinceEpoch;

List<GarminActivitySample> _outdoorSamples() => [
      for (var i = 0; i < 60; i++)
        GarminActivitySample(
          tsMs: _t0 + i * 30000,
          lat: 10.0 + i / 2000,
          lng: 20.0 + i / 3000,
          speedMps: 2.8 + (i % 5) * 0.1,
          elevationM: 100 + (i % 10).toDouble(),
          hr: 140 + (i % 7).toDouble(),
          cadence: 170 + (i % 3).toDouble(),
          distanceM: i * 85.0,
        ),
    ];

ActivityResult _outdoor() => ActivityResult(
      _first(Arch.route),
      start: DateTime(2026, 5, 20, 7, 15),
      duration: const Duration(minutes: 30),
      sessionId: 'garmin_1',
      route: [for (var i = 0; i < 20; i++) Offset(.1 + i / 25, .5)],
      geo: [for (var i = 0; i < 20; i++) (10.0 + i / 1000, 20.0)],
      distanceKm: 5.0,
      garminDetail: GarminActivityDetail(
        activityId: '1',
        name: 'Synthetic Morning Loop',
        elevationGainM: 42,
        avgSpeedMps: 2.9,
        aerobicTrainingEffect: 3.4,
        anaerobicTrainingEffect: 1.2,
        vo2max: 51,
        samples: _outdoorSamples(),
      ),
    );

ActivityResult _indoor() => ActivityResult(
      _first(Arch.basic),
      start: DateTime(2026, 5, 21, 18, 0),
      duration: const Duration(minutes: 20),
      sessionId: 'garmin_2',
      garminDetail: GarminActivityDetail(
        activityId: '2',
        name: 'Synthetic Indoor Ride',
        samples: [
          for (var i = 0; i < 40; i++)
            GarminActivitySample(
              tsMs: _t0 + i * 30000,
              hr: 120 + (i % 9).toDouble(),
              cadence: 85 + (i % 4).toDouble(),
            ),
        ],
      ),
    );

ActivityResult _bare() => ActivityResult(
      _first(Arch.route),
      start: DateTime(2026, 5, 22, 6, 0),
      duration: const Duration(minutes: 25),
      sessionId: 'garmin_3',
      garminDetail: const GarminActivityDetail(activityId: '3'),
    );

final _routeMap =
    find.byWidgetPredicate((w) => w is CustomPaint && w.painter is RouteMap);

Finder _chart(String title) =>
    find.byWidgetPredicate((w) => w is ChartFrame && w.title == title);

Future<void> _pump(WidgetTester t, ActivityResult r,
    {Brightness b = Brightness.light, double scale = 1}) async {
  t.view.physicalSize = const Size(390 * 3, 5000 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: buildTheme(b),
    builder: (c, child) => MediaQuery(
      data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: ActivitySummary(r),
  ));
  await t.pumpAndSettle();
}

Future<void> _openGraphs(WidgetTester t) async {
  await t.tap(find.text('Graphs'));
  await t.pumpAndSettle();
}

List<String> _texts(WidgetTester t) => [
      for (final w in t.widgetList<Text>(find.byType(Text)))
        w.data ?? w.textSpan?.toPlainText() ?? '',
    ];

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    await Prefs.ensureLoaded();
  });

  testWidgets('outdoor: Garmin name, header, training effect and pace chart',
      (t) async {
    await _pump(t, _outdoor());
    expect(t.takeException(), isNull);
    expect(find.text('Synthetic Morning Loop'), findsWidgets);
    expect(find.text('Avg pace'), findsOneWidget);
    expect(find.text('Elevation gain'), findsOneWidget);
    expect(find.text('+42 m'), findsOneWidget);
    expect(find.text('Garmin training effect'), findsOneWidget);
    expect(find.text('3.4 / 5'), findsOneWidget);
    expect(find.text('1.2 / 5'), findsOneWidget);
    expect(find.text('Garmin VO₂max'), findsOneWidget);
    expect(find.text('51 ml/kg/min'), findsOneWidget);

    await _openGraphs(t);
    expect(t.takeException(), isNull);
    for (final title in ['Pace', 'Elevation', 'Heart rate', 'Cadence']) {
      expect(_chart(title), findsOneWidget, reason: title);
    }
    // One shared time axis: every chart carries the same x labels.
    final frames = t.widgetList<ChartFrame>(find.byType(ChartFrame)).toList();
    expect({for (final f in frames) f.xLabels.join('|')}, hasLength(1));
  });

  testWidgets('indoor: no map, HR and cadence charts only', (t) async {
    await _pump(t, _indoor());
    expect(t.takeException(), isNull);
    expect(find.text('Synthetic Indoor Ride'), findsWidgets);
    expect(_routeMap, findsNothing);
    // Garmin sent no TE / VO2max for this one: no card at all.
    expect(find.text('Garmin training effect'), findsNothing);

    await _openGraphs(t);
    expect(_routeMap, findsNothing);
    expect(_chart('Heart rate'), findsOneWidget);
    expect(_chart('Cadence'), findsOneWidget);
    expect(_chart('Pace'), findsNothing);
    expect(_chart('Elevation'), findsNothing);
  });

  testWidgets('missing fields: no crash, no null, no 0.0, no TE card',
      (t) async {
    await _pump(t, _bare());
    expect(t.takeException(), isNull);
    expect(find.text('Garmin training effect'), findsNothing);
    expect(find.text('Garmin VO₂max'), findsNothing);
    expect(find.text('Avg pace'), findsNothing);
    expect(find.text('Elevation gain'), findsNothing);
    final texts = _texts(t);
    expect(texts.where((s) => s.contains('null')), isEmpty);
    expect(texts.where((s) => s.contains('0.0 / 5')), isEmpty);

    await _openGraphs(t);
    expect(t.takeException(), isNull);
    expect(_chart('Pace'), findsNothing);
    expect(_texts(t).where((s) => s.contains('null')), isEmpty);
  });

  testWidgets('large text and dark mode build without overflow', (t) async {
    await _pump(t, _outdoor(), b: Brightness.dark, scale: 2.0);
    expect(t.takeException(), isNull);
    expect(find.text('Garmin training effect'), findsOneWidget);
    await _openGraphs(t);
    expect(t.takeException(), isNull);
    expect(_chart('Pace'), findsOneWidget);
  });
}
