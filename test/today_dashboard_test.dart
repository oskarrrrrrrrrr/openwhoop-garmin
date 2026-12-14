import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/sync/paired_device.dart';
import 'package:openstrap_edge/ui2/activity/picker.dart';
import 'package:openstrap_edge/ui2/profile/alarm.dart';
import 'package:openstrap_edge/ui2/screens/dashboard_layout.dart';
import 'package:openstrap_edge/ui2/screens/health_comparison.dart';
import 'package:openstrap_edge/ui2/screens/log_workout.dart';
import 'package:openstrap_edge/ui2/screens/metric_detail.dart';
import 'package:openstrap_edge/ui2/screens/journal_compose.dart';
import 'package:openstrap_edge/ui2/screens/naps.dart';
import 'package:openstrap_edge/ui2/screens/sleep_detail.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bundled_fonts.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';

const _layout = 'home.sections.v1';
const _seen = 'home.sections.seen.v1';
Finder _key(String id) => find.byKey(ValueKey(id));

class _Repo extends GuideFakeRepo {
  bool fail = false, empty = false;
  Completer<Map<String, dynamic>>? pending;
  int? start;

  @override
  Future<Map<String, dynamic>> getDaySleepV2(String date) async => {
    'has_sleep': false,
  };

  @override
  Future<Map<String, dynamic>> getChart(
    String metric, {
    int? from,
    int? to,
    Set<String> signals = const {},
  }) async {
    if (metric != 'vo2max_estimate') return const {'points': []};
    start = from;
    if (pending case final delayed?) return delayed.future;
    if (fail) throw StateError('unavailable');
    final d = DateTime.now();
    int stamp(int ago) =>
        DateTime(d.year, d.month, d.day - ago, 12).millisecondsSinceEpoch ~/
        1000;
    return {
      'points': [
        if (!empty) ...[
          {'t': stamp(3), 'v': 38.5},
          {'t': stamp(2), 'v': 41.3},
          {'t': stamp(1), 'v': 0},
          {'t': stamp(0), 'v': double.nan},
        ],
      ],
      'algo_breaks': [
        {'t': stamp(2)},
      ],
    };
  }
}

Future<void> _tap(WidgetTester t, Finder f) async {
  if (f.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      f,
      280,
      scrollable: find.bySubtype<Scrollable>().first,
    );
  }
  await Scrollable.ensureVisible(t.element(f), alignment: .5);
  await settleLiveGuide(t, frames: 4);
  expect(f.hitTestable(), findsOneWidget);
  await t.tap(f.hitTestable());
  await settleLiveGuide(t);
}

ChartFrame _frame(WidgetTester t) => t.widget<ChartFrame>(
  find.descendant(
    of: _key('chart-vo2max_estimate'),
    matching: find.byType(ChartFrame),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadFonts();
    await r2OpenDb('today_dashboard_test.db');
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.reload();
    // PS-05 offers a block added later (Garmin cards) once to a saved layout;
    // these layouts count as saved after that offer.
    Prefs.setString(_seen, TodayBlock.values.map((b) => b.id).join(','));
  });
  tearDownAll(LocalDb.close);

  test(
    'legacy order, invalid periods, duplicate entries and all comparison keys',
    () {
      Prefs.setString(_layout, 'food,band,food,unknown');
      expect(todayLayout(), [TodayBlock.food, TodayBlock.band]);
      Prefs.setString(_layout, 'chart-hrv:5,chart-unknown:7,chart-sleep:bad');
      expect(todayLayout(), TodayBlock.values);
      Prefs.setString(
        _layout,
        [
          'chart-hrv:90',
          'rings',
          'chart-hrv:7',
          for (final m in CompareMeasure.values) 'chart-${m.key}:30',
        ].join(','),
      );
      final saved = todayLayout();
      expect(saved.first.stored, 'chart-hrv:90');
      expect(saved[1], TodayBlock.rings);
      expect(
        saved.whereType<TodayChart>().map((b) => b.measure),
        unorderedEquals(CompareMeasure.values),
      );
      Prefs.setBool(_layout, true);
      expect(todayLayout(), TodayBlock.values);
      // A layout saved before the Garmin block existed gets it once (PS-05).
      Prefs.setString(_seen, '');
      Prefs.setString(_layout, 'food,band');
      expect(todayLayout(), [TodayBlock.food, TodayBlock.band, TodayBlock.garmin]);
    },
  );

  for (final de in [true, false]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'Today chart gaps, cursor, compare and periods de=$de scale=$scale',
        (t) async {
          Prefs.setString(_layout, 'chart-vo2max_estimate:7');
          final repo = _Repo();
          final app = await pumpLiveGuideApp(
            t,
            repo: repo,
            textScale: scale,
            locale: Locale(de ? 'de' : 'en'),
            size: const Size(375, 812),
          );
          try {
            final frame = _frame(t);
            expect(frame.series, [null, null, null, 38.5, 41.3, null, null]);
            expect(frame.xMarks, [4 / 6]);
            expect(frame.selectedReading, endsWith(' · —'));
            expect(frame.title, contains(CompareMeasure.vo2.title(de)));
            expect(frame.footnote, contains(CompareMeasure.vo2.detail(de)!));
            expect(
              repo.start,
              localDayStartSec(dayLabelBefore(todayLabel(), 6)!),
            );
            final scrubber = find.descendant(
              of: _key('chart-vo2max_estimate'),
              matching: find.byType(Scrubber),
            );
            await _tap(t, scrubber);
            expect(
              _frame(t).selectedReading,
              endsWith(de ? '38,5 ml/kg/min' : '38.5 ml/kg/min'),
            );
            final pair = chosenPair();
            await _tap(t, _key('compare-chart-vo2max_estimate'));
            expect(
              find.descendant(
                of: _key('compare-first'),
                matching: find.text(CompareMeasure.vo2.title(de)),
              ),
              findsOneWidget,
            );
            expect(chosenPair(), pair);
            app.navigator.pop();
            await settleLiveGuide(t);
            await _tap(t, _key('customize-today'));
            await _tap(t, find.text(de ? '90 Tage' : '90 days'));
            await _tap(t, _key('apply-today'));
            expect(todayLayout().single.stored, 'chart-vo2max_estimate:90');
            expect(_frame(t).series, hasLength(90));
            expect(
              repo.start,
              localDayStartSec(dayLabelBefore(todayLabel(), 89)!),
            );
            expect(t.takeException(), isNull);
          } finally {
            await t.pumpWidget(const SizedBox());
            app.dispose();
          }
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }
  }

  testWidgets(
    'Customize Today stages multiple charts and reorders them across a section',
    (t) async {
      Prefs.setString(_layout, 'band');
      final app = await pumpLiveGuideApp(
        t,
        locale: const Locale('de'),
        textScale: 2,
        repo: _Repo(),
      );
      try {
        await _tap(t, _key('customize-today'));
        await _tap(t, _key('select-today-charts'));
        await _tap(t, _key('history-hrv'));
        await t.enterText(find.byType(EditableText), 'vo2');
        await settleLiveGuide(t);
        await _tap(t, _key('history-vo2max_estimate'));
        await _tap(t, find.text('Übernehmen').last);
        expect(todayLayout(), [TodayBlock.band]);
        await _tap(
          t,
          find.descendant(
            of: _key('period-chart-hrv'),
            matching: find.text('30 Tage'),
          ),
        );
        await _tap(t, _key('move-chart-hrv--1'));
        await _tap(t, _key('apply-today'));
        expect(todayLayout().map((b) => b.stored), [
          'chart-hrv:30',
          'band',
          'chart-vo2max_estimate:7',
        ]);
        expect(find.text('Keine Werte im Zeitraum'), findsOneWidget);
        await _tap(t, _key('customize-today'));
        await _tap(t, _key('toggle-chart-vo2max_estimate'));
        await _tap(t, find.text('Abbrechen'));
        expect(todayLayout(), hasLength(3));
        await _tap(t, _key('customize-today'));
        await _tap(t, _key('toggle-chart-vo2max_estimate'));
        await _tap(t, _key('apply-today'));
        expect(todayLayout().map((b) => b.stored), ['chart-hrv:30', 'band']);
        expect(_key('chart-vo2max_estimate'), findsNothing);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Chart error retries separately and a late revision cannot overwrite an empty series',
    (t) async {
      Prefs.setString(_layout, 'chart-vo2max_estimate:7');
      final repo = _Repo()..fail = true;
      final app = await pumpLiveGuideApp(t, repo: repo);
      try {
        expect(find.text('No readings in this period'), findsNothing);
        repo.fail = false;
        await _tap(t, _key('retry-chart-vo2max_estimate'));
        expect(_frame(t).series.whereType<double>(), [38.5, 41.3]);
        final first = Completer<Map<String, dynamic>>();
        repo.pending = first;
        app.state.bumpInsights();
        await settleLiveGuide(t);
        expect(find.byType(ChartFrame), findsNothing);
        repo.pending = null;
        repo.empty = true;
        app.state.bumpInsights();
        await settleLiveGuide(t);
        expect(find.text('No readings in this period'), findsOneWidget);
        first.complete({
          'points': [
            {'t': localDayStartSec(todayLabel()), 'v': 52},
          ],
        });
        await settleLiveGuide(t);
        expect(_frame(t).series.whereType<double>(), isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
  );

  testWidgets(
    'Unpaired Today keeps the logging shortcuts available at large text',
    (t) async {
      Prefs.setString(_layout, 'shortcuts');
      final app = await pumpLiveGuideApp(
        t,
        textScale: 2,
        size: const Size(375, 812),
      );
      try {
        expect(_key('today-alarm'), findsNothing);
        for (final label in [
          'Start activity',
          'Log past workout',
          'Log sleep',
          'Log nap',
          'Log weight',
          'Steps',
          'Active energy',
          'Log water',
        ]) {
          final shortcut = find.text(label);
          await Scrollable.ensureVisible(t.element(shortcut), alignment: .5);
          await settleLiveGuide(t, frames: 3);
          expect(shortcut.hitTestable(), findsOneWidget);
        }
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Today shortcuts open the real alarm, activity and local logging routes',
    (t) async {
      Prefs.setString(_layout, 'shortcuts');
      final app = await pumpLiveGuideApp(
        t,
        repo: _Repo(),
        locale: const Locale('de'),
        paired: PairedDevice('guide', 'guide-band', generation: 'gen4'),
      );
      try {
        for (final (id, type) in [
          ('alarm', AlarmScreen),
          ('activity', ActivityPicker),
          ('log-workout', LogWorkout),
          ('log-sleep', SleepDetail),
          ('log-nap', NapsScreen),
          ('weight', JournalCompose),
          ('water', JournalCompose),
          ('steps', MetricDetail),
          ('energy', MetricDetail),
        ]) {
          await _tap(t, _key('today-$id'));
          final screen = find.byType(type);
          expect(screen, findsOneWidget);
          final l = AppLocalizations.of(t.element(screen))!;
          if (type == ActivityPicker) {
            final host = t.widget<ActivityPicker>(screen).host;
            expect(host.onStart, isNotNull);
            expect(host.onFinish, isNotNull);
          }
          if (type == SleepDetail) {
            expect(t.widget<SleepDetail>(screen).day, todayLabel());
            expect(find.text(l.sleepDetailIWasAsleep), findsOneWidget);
          }
          if (type == JournalCompose) {
            expect(
              t.widget<JournalCompose>(screen).initialField,
              id == 'water' ? 'water_ml' : 'weight_kg',
            );
          }
          if (type == NapsScreen) {
            expect(t.widget<NapsScreen>(screen).day, todayLabel());
            expect(find.text(l.napsLogANap), findsOneWidget);
          }
          app.navigator.pop();
          await settleLiveGuide(t);
        }
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
