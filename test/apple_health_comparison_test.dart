import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/journal_fields.dart';
import 'package:openstrap_edge/data/nutrition_store.dart';
import 'package:openstrap_edge/data/local_repository_impl.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'package:openstrap_edge/ui2/screens/health_comparison.dart';
import 'package:openstrap_edge/ui2/screens/health_history.dart';
import 'package:openstrap_edge/ui2/screens/dashboard_layout.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'package:openstrap_edge/ui2/screens/year_review.dart';
import 'package:openstrap_edge/models/metric.dart';
import 'support/live_guide_harness.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/bundled_fonts.dart';

int _stamp(DateTime d, int offset) =>
    DateTime(d.year, d.month, d.day + offset, 12).millisecondsSinceEpoch ~/
    1000;

class _CompareRepo extends GuideFakeRepo {
  bool fail = false;
  @override
  Future<Map<String, dynamic>> getChart(
    String metric, {
    int? from,
    int? to,
    Set<String> signals = const {},
  }) async {
    if (fail && metric == 'strain') throw StateError('unavailable');
    final d = DateTime.now();
    return {
      'points': [
        for (var i = 0; i < 30; i++)
          if (i != 3 && (metric != 'strain' || i != 1))
            {
              't': _stamp(d, -i),
              'v': metric == 'strain' ? 9.4 - i % 5 : 72 - i % 10,
            },
      ],
    };
  }
}

class _StoredSeries extends LocalRepositoryImpl {
  _StoredSeries(this.start) : super(getProfileMap: () => null);
  final int start;
  bool stale = false;

  @override
  Future<Map<String, dynamic>> getInsights() async => {
    if (stale) 'stale': 'outdated',
    'regularity': {
      'value': {
        'sri': 80,
        'pairs': [
          {'date': '2025-03-30', 'prev_date': '2025-03-29', 'sri': -12},
          {'date': '2025-03-29', 'prev_date': '2025-03-28', 'sri': 0},
          {'date': '2025-03-28', 'prev_date': '2025-03-26', 'sri': 99},
          {'date': '2025-03-27', 'prev_date': '2025-03-26', 'sri': 105},
        ],
      },
    },
  };

  @override
  Future<List<Map<String, dynamic>>> getSessions({
    int? from,
    int? to,
    bool includeDetected = true,
  }) async {
    expect(includeDetected, isFalse);
    return [
      for (final (hour, done, hidden, vo2, hr) in [
        (6, true, true, 60.0, 162),
        (5, false, false, 58.1, 150),
        (4, true, false, double.nan, 0),
        (3, true, false, null, 133),
        (2, true, false, 44.8, 131),
        (1, true, false, 42.0, 125),
      ])
        {
          'start_ts': start + hour * 3600,
          'end_ts': start + hour * 3600 + 600,
          'status': done ? 'done' : 'active',
          'private': hidden,
          'avg_hr': hr,
          'vo2max_estimate': vo2,
        },
    ];
  }

  @override
  Future<List<Map<String, dynamic>>> sleepWindows({
    int days = 60,
    String? before,
  }) async => [
    {'date': '2025-03-30', 'onset_ts': start - 8 * 3600, 'wake_ts': start},
    {'date': '2025-03-29', 'onset_ts': start, 'wake_ts': start - 1},
    {'date': '2025-02-31', 'onset_ts': start - 100, 'wake_ts': start},
    {'date': '2025-03-28', 'onset_ts': null, 'wake_ts': start},
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadFonts();
    await r2OpenDb('comparison_apple_test.db');
  });
  tearDownAll(LocalDb.close);
  test(
    'local slots preserve missing days, calculation changes and actual zeros',
    () {
      for (final d in [DateTime(2026, 3, 30), DateTime(2026, 10, 26)]) {
        final series = compareDays(
          CompareMeasure.strain,
          {
            'points': [
              for (final (i, v) in [0, 22, double.nan, -1, 8.5].indexed)
                {'t': _stamp(d, i - 4), 'v': v},
              {'t': _stamp(d, 1), 'v': 7},
              {'t': double.nan, 'v': 11},
            ],
            'algo_breaks': [
              {'t': _stamp(d, -1)},
            ],
          },
          d,
          6,
        );
        expect(series.values, [null, 0, null, null, null, 8.5]);
        expect(series.breaks, {4});
        expect(CompareMeasure.resting.valid(0), isFalse);
      }
    },
  );
  test(
    'additional comparisons load their own stored series and preserve missing days',
    () async {
      final db = await LocalDb.instance;
      final repo = LocalRepositoryImpl(getProfileMap: () => null);
      final day = DateTime(2026, 10, 25);
      for (final (metric, key, value) in [
        (CompareMeasure.wear, 'worn_min', 1500),
        (CompareMeasure.need, 'sleep_need_min', 480),
        (CompareMeasure.naps, 'nap_min', 11),
        (CompareMeasure.awakenings, 'awakenings', 0),
        (CompareMeasure.longest, 'longest_sleep_min', 104),
        (CompareMeasure.latency, 'sol_min', 19),
        (CompareMeasure.gaps, 'unobserved_min', 6),
        (CompareMeasure.energy, 'calories_total', 2200),
        (CompareMeasure.active, 'active_min', 0),
        (CompareMeasure.peak, 'hr_ceiling_bpm', 169),
      ]) {
        await db.insert('metric_series', {
          'date': '2026-10-25',
          'key': key,
          'value': value,
        });
        final series = compareDays(
          metric,
          await repo.getChart(metric.key),
          day,
          2,
        );
        expect(series.values, [null, value], reason: key);
      }
      expect(CompareMeasure.need.valid(0), isFalse);
      expect(CompareMeasure.energy.valid(0), isFalse);
      expect(CompareMeasure.wear.valid(1501), isFalse);
    },
  );

  test('day HR, stored zone minutes and strength use only eligible days', () async {
    final today = DateTime.now();
    String day(int ago) => dayLabelBefore(dayLabelOf(today), ago)!;
    final repo = LocalRepositoryImpl(getProfileMap: () => null);
    for (final (ago, version, payload) in [
      (5, 1, '{"hr_stats":{"avg":71},"zones":{"z1":2,"z2":5,"z3":0,"z4":3,"z5":1}}'),
      (5, 999999, '{"hr_stats":{"avg":91}}'),
      (6, 1, '{"hr_stats":{"avg":0},"zones":{"z1":3}}'),
    ]) {
      await LocalDb.putDayResult(dayId: day(ago), algoVersion: version,
          payloadJson: payload, windowJson: '{}');
    }
    for (final (id, offset, minutes, hidden) in [
      ('a', 5, 20, 0), ('b', 5, 10, 0), ('c', 5, 50, 1),
      ('d', 6, 10, 0), ('e', 6, null, 0),
    ]) {
      final start = _stamp(today, -offset) + id.codeUnitAt(0) * 60;
      await LocalDb.putSession({'id': id, 'start_ts': start, 'end_ts': start+3600,
        'type': 'weight_training', 'status':'done','private':hidden,
        'duration_min':minutes,'created_at':start*1000});
    }
    addTearDown(() => LocalDb.debugJson1 = null);
    for (final json in [true,false]) {
      LocalDb.debugJson1 = json;
      for (final (measure, expected) in [
        (CompareMeasure.dayAverage, 71), (CompareMeasure.zonesAll, 11),
        (CompareMeasure.zonesLow, 7), (CompareMeasure.zonesHigh, 4),
        (CompareMeasure.zone3, 0), (CompareMeasure.strengthTime, 30),
      ]) {
        final series = await repo.getChart(measure.key, from: _stamp(today, -7), to: _stamp(today, -5));
        expect(compareDays(measure, series, today, 7).values.take(2), [null,expected], reason: measure.key);
      }
    }
  });

  test('original WHOOP values stay separate and weight uses the journal trend', () async {
    final db = await LocalDb.instance;
    final repo = LocalRepositoryImpl(getProfileMap: () => null);
    final today = DateTime.now();
    String day(int ago) => dayLabelBefore(dayLabelOf(today), ago)!;
    for (final (ago, field, value) in [
      (1, 'performance', 0), (2, 'performance', 101), (3, 'effPct', 95),
      (1, 'cycleAvgHr', 0), (2, 'cycleAvgHr', 60), (3, 'cycleAvgHr', 900),
    ]) {
      await db.insert('whoop_context', {'date': day(ago), 'field': field, 'value': value});
    }
    for (final (ago, kg) in [(7, 80.0), (0, 76.0)]) {
      await LocalDb.putJournalMetrics(day(ago), {'weight_kg': JournalMetricValue(kg)});
    }
    for (final (m, expected) in <(CompareMeasure, List<double?>)>[
      (CompareMeasure.whoopPerformance, [null,null,0,null]),
      (CompareMeasure.whoopAverage, [null,60,null,null]),
      (CompareMeasure.weight, [null,null,null,78]),
    ]) {
      expect(compareDays(m, await repo.getChart(m.key), today, 4).values, expected);
    }
  });

  test(
    'intake comparisons exclude today, partial days and per-nutrient floors but keep recorded zeros',
    () async {
      final db = await LocalDb.instance;
      final repo = LocalRepositoryImpl(getProfileMap: () => null);
      final today = DateTime.now();
      String day(int ago) => dayLabelBefore(dayLabelOf(today), ago)!;
      for (final (ago, hour, kcal, protein) in <(int, int, double?, double?)>[
        (0, 20, 400, 20),
        (1, 16, 300, 10),
        (2, 18, null, 15),
        (3, 10, 300, null),
        (3, 19, 400, 25),
        (4, 17, 200, 0),
      ]) {
        await NutritionDb.put(
          db,
          FoodEntry(
            id: 'test-$ago-$hour',
            date: day(ago),
            atTs: _stamp(today, -ago) + (hour - 12) * 3600,
            meal: 'dinner',
            label: 'Test',
            kcal: kcal,
            proteinG: protein,
            carbsG: 21,
            fatG: 2,
            fibreG: 0,
          ),
        );
      }
      await LocalDb.putJournalMetrics(day(0), {
        'water_ml': const JournalMetricValue(250),
      });
      await LocalDb.putJournalMetrics(day(2), {
        'water_ml': const JournalMetricValue(0),
      });
      await LocalDb.putJournalMetrics(day(3), {
        'water_ml': const JournalMetricValue(6001),
      });
      for (final (m, expected) in <(CompareMeasure, List<double?>)>[
        (CompareMeasure.intake, [200, 700, null, null, null]),
        (CompareMeasure.protein, [0, null, null, null, null]),
        (CompareMeasure.carbs, [21, 42, null, null, null]),
        (CompareMeasure.fat, [2, 4, null, null, null]),
        (CompareMeasure.fibre, [0, 0, null, null, null]),
        (CompareMeasure.water, [null, null, 0, null, 250]),
      ]) {
        expect(
          compareDays(m, await repo.getChart(m.key), today, 5).values,
          expected,
          reason: m.key,
        );
      }
      final past = await repo.getChart(
        CompareMeasure.intake.key,
        from: _stamp(today, -3),
        to: _stamp(today, -3),
      );
      expect(compareDays(CompareMeasure.intake, past, today, 5).values, [
        null,
        700,
        null,
        null,
        null,
      ]);
    },
  );
  test(
    'daily comparisons use the last valid non-private session per value and measured windows only',
    () async {
      final day = DateTime(2025, 3, 30);
      final repo = _StoredSeries(_stamp(day, 0));
      for (final (metric, expected) in [
        (CompareMeasure.vo2, 44.8),
        (CompareMeasure.workoutHr, 133),
        (CompareMeasure.window, 480),
      ]) {
        final chart = await repo.getChart(
          metric.key,
          from: _stamp(day, -2),
          to: _stamp(day, 1),
        );
        expect(compareDays(metric, chart, day, 3).values, [
          null,
          null,
          expected,
        ]);
        expect(metric.valid(0), isFalse);
      }
      expect(CompareMeasure.active.valid(0), isTrue);
      expect(CompareMeasure.peak.valid(0), isFalse);
    },
  );

  test(
    'regularity uses adjacent nights and preserves signed SRI, zeros and missing pairs',
    () async {
      final day = DateTime(2025, 3, 30);
      final repo = _StoredSeries(_stamp(day, 0));
      const metric = CompareMeasure.regularity;
      Future<List<double?>> read() async => compareDays(
        metric,
        await repo.getChart(
          metric.key,
          from: _stamp(day, -4),
          to: _stamp(day, 1),
        ),
        day,
        4,
      ).values;
      expect(await read(), [null, null, 0, -12]);
      repo.stale = true;
      expect(await read(), everyElement(isNull));
      expect(metric.valid(-101), isFalse);
    },
  );

  testWidgets(
    'small charts mark recorded zero but leave the missing day empty',
    (t) async {
      const chart = ValueKey('weekly-bars');
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Center(
              key: chart,
              child: appleHealthBars(c, [-10, null, 10, 0], C.blue),
            ),
          ),
        ),
      );
      final bars = find.descendant(
        of: find.byKey(chart),
        matching: find.byType(CustomPaint),
      );
      expect(bars, findsOneWidget);
      expect(
        bars,
        paints
          ..rrect(
            rrect: RRect.fromRectAndCorners(
              const Rect.fromLTWH(24, 17, 10, 17),
              topLeft: const Radius.circular(2),
              topRight: const Radius.circular(2),
              bottomLeft: const Radius.circular(5),
              bottomRight: const Radius.circular(5),
            ),
          )
          ..rrect()
          ..circle(x: 71, y: 17, color: const P(false).fill(C.blue)),
      );
      expect(bars, paintsExactlyCountTimes(#drawRRect, 2));
    },
  );

  test('weekly values exclude gaps and never combine algorithm versions', () {
    final values = <double?>[for (var i = 0; i < 28; i++) i.toDouble()];
    values[21] = null;
    final series = (values: values, breaks: <int>{10, 14});
    expect(sampleWeek(series, 0), (mean: 24.5, count: 6, changed: false));
    expect(sampleWeek(series, 1), (mean: 17.0, count: 7, changed: false));
    expect(sampleWeek(series, 2), (mean: null, count: 7, changed: true));
    expect(sampleWeek(series, 3), (mean: 3.0, count: 7, changed: false));
    expect(
      sampleWeek((
        values: List<double?>.filled(7, null),
        breaks: <int>{},
      ), 0).mean,
      isNull,
    );
  });
  testWidgets(
    'Heute custom sections cancel, reorder, hide and restore',
    (t) async {
      final app = await pumpLiveGuideApp(
        t,
        repo: _CompareRepo(),
        locale: const Locale('de'),
        textScale: 2,
        size: const Size(390, 844),
      );
      try {
        Prefs.setString('home.sections.v1', 'unknown');
        expect(todayLayout(), TodayBlock.values);
        Future<void> tap(Finder f) async {
          if (f.evaluate().isEmpty) {
            await t.scrollUntilVisible(
              f,
              300,
              scrollable: find.bySubtype<Scrollable>().first,
            );
          }
          await Scrollable.ensureVisible(t.element(f), alignment: .5);
          await settleLiveGuide(t);
          await t.tap(f.hitTestable());
          await settleLiveGuide(t);
        }

        Finder keyed(String s) => find.byKey(ValueKey(s));
        await tap(keyed('customize-today'));
        await tap(keyed('toggle-band'));
        await tap(find.text('Abbrechen'));
        expect(todayLayout(), TodayBlock.values);
        await tap(keyed('customize-today'));
        await tap(keyed('toggle-band'));
        await tap(keyed('move-rings-1'));
        await tap(keyed('apply-today'));
        // Rings moved down one slot, past the Garmin cards block.
        expect(todayLayout().take(2), [TodayBlock.garmin, TodayBlock.rings]);
        expect(todayLayout(), isNot(contains(TodayBlock.band)));
        await tap(keyed('customize-today'));
        await tap(find.text('Standard wiederherstellen'));
        await tap(keyed('apply-today'));
        expect(todayLayout(), TodayBlock.values);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  testWidgets(
    'long term health opens from the real health tab and edits visible metrics',
    (t) async {
      final app = await pumpLiveGuideApp(
        t,
        repo: _CompareRepo(),
        locale: const Locale('de'),
        size: const Size(390, 844),
      );
      try {
        Future<void> tap(Finder f) async {
          if (f.evaluate().isEmpty) {
            await t.scrollUntilVisible(
              f,
              300,
              scrollable: find.bySubtype<Scrollable>().first,
            );
          }
          await Scrollable.ensureVisible(t.element(f), alignment: .5);
          await settleLiveGuide(t);
          await t.tap(f.hitTestable());
          await settleLiveGuide(t);
        }

        await tap(find.byKey(const ValueKey(ShellDomain.health)));
        await tap(
          find.bySemanticsLabel('4 Wochen im Blick, Langzeitgesundheit'),
        );
        expect(find.text('6 von 7 Tagen'), findsWidgets);
        expect(find.textContaining('zur Vorwoche'), findsNothing);
        await tap(find.text('Bearbeiten'));
        await tap(find.byKey(const ValueKey('history-steps')));
        await tap(find.text('Übernehmen'));
        expect(historyMetrics(), isNot(contains(CompareMeasure.steps)));
        await tap(find.text('Ruhepuls'));
        expect(find.byKey(const ValueKey('compare-first')), findsOneWidget);
        expect(find.text('Ruhepuls'), findsOneWidget);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'three dashboard rows keep independent accessible touch targets',
    (t) async {
      final opened = <HomeRingKind>[];
      Metric m(double v) =>
          Metric(value: v, unit: '', confidence: 1, tier: MetricTier.high);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(
            body: SizedBox(
              width: 358,
              child: RingTrio(
                dashboard: true,
                d: HomeData(
                  dayId: '2026-03-30',
                  readiness: m(72),
                  strain: m(9.4),
                  sleepMin: m(430),
                  sleepNeedMin: m(480),
                ),
                onOpen: opened.add,
              ),
            ),
          ),
        ),
      );
      double previousBottom = 0;
      for (final ring in RingTrio.displayOrder) {
        final f = find.byKey(ValueKey('today-ring-${ring.name}'));
        final bounds = t.getRect(f);
        expect(bounds.top, greaterThanOrEqualTo(previousBottom));
        expect(bounds.width, greaterThan(300));
        previousBottom = bounds.bottom;
        expect(bounds.height, greaterThanOrEqualTo(44));
        await t.tap(f.hitTestable());
      }
      expect(opened, RingTrio.displayOrder);
    },
  );
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'Heute comparison, accessible day change, retry and saved selection $scale',
      (t) async {
        final repo = _CompareRepo();
        final app = await pumpLiveGuideApp(
          t,
          repo: repo,
          locale: const Locale('de'),
          textScale: scale,
          size: const Size(390, 844),
        );
        try {
          await settleLiveGuide(t);
          Prefs.setString('home.comparison.v1', 'unknown,unknown');
          final entry = find.text('Werte vergleichen');
          await t.scrollUntilVisible(
            entry,
            320,
            scrollable: find.bySubtype<Scrollable>().first,
          );
          Future<void> tap(Finder f) async {
            await Scrollable.ensureVisible(t.element(f), alignment: .5);
            await settleLiveGuide(t);
            await t.tap(f.hitTestable());
            await settleLiveGuide(t);
          }

          repo.fail = scale == 2;
          await tap(entry);
          if (repo.fail) {
            repo.fail = false;
            await tap(find.textContaining('Erneut versuchen'));
          }
          expect(find.text('72 /100'), findsOneWidget);
          expect(find.text('9,4 /21'), findsOneWidget);
          await tap(find.byIcon(CupertinoIcons.chevron_back).last);
          expect(find.text('71 /100'), findsOneWidget);
          expect(find.text('—'), findsOneWidget);
          await tap(find.text('7 Tage'));
          await tap(find.byKey(const ValueKey('compare-first')));
          final search = find.byType(EditableText);
          await t.enterText(search, 'zzzzz');
          await settleLiveGuide(t);
          expect(find.text('Keine passenden Werte'), findsOneWidget);
          if (scale == 2) {
            t.view.viewInsets = FakeViewPadding(
              bottom: 460 * t.view.devicePixelRatio,
            );
            await settleLiveGuide(t);
            await t.tap(find.bySemanticsLabel('Abbrechen').hitTestable().last);
            await settleLiveGuide(t);
            t.view.resetViewInsets();
            await settleLiveGuide(t);
          } else {
            await tap(find.text('Abbrechen'));
          }
          expect(chosenPair(), (
            CompareMeasure.recovery,
            CompareMeasure.strain,
          ));
          await tap(find.byKey(const ValueKey('compare-first')));
          await t.enterText(search, 'hrv');
          await settleLiveGuide(t);
          await tap(find.text('HRV'));
          expect(chosenPair(), (CompareMeasure.hrv, CompareMeasure.strain));
          await t.binding.handlePopRoute();
          await settleLiveGuide(t);
          await tap(find.text('Jahresrückblick'));
          expect(find.byType(YearReviewPage), findsOneWidget);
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
