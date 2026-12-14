import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:openstrap_edge/state/units_controller.dart';

import 'package:openstrap_edge/data/journal_fields.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/models/metric.dart';
import 'package:openstrap_edge/ui2/profile/alarm.dart';
import 'package:openstrap_edge/ui2/profile/devices.dart';
import 'package:openstrap_edge/ui2/profile/gallery.dart';
import 'package:openstrap_edge/ui2/screens/cycle_screen.dart';
import 'package:openstrap_edge/ui2/screens/calm_breathing.dart';
import 'package:openstrap_edge/ui2/screens/workout_screen.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'package:openstrap_edge/ui2/screens/journal_compose.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

import 'support/bundled_fonts.dart';
import 'support/shown_text.dart';
import 'support/wearable_source.dart';

Future<void> _phone(WidgetTester t, Widget child, {double scale = 1}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('de'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: buildTheme(
        Brightness.light,
      ).copyWith(platform: TargetPlatform.iOS),
      home: Builder(
        builder: (c) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void _whole(WidgetTester t, String text) {
  final para = t.renderObject<RenderParagraph>(find.text(text));
  expect(para.didExceedMaxLines, isFalse, reason: text);
  expect(para.size.width, greaterThan(0), reason: text);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFonts();
  });
  // The gallery's cases are the WHOOP band's states (G072's held-over night
  // speaks the band's copy, not the Garmin "no night recorded" line).
  setUpAll(pinWhoopSource);

  for (final scale in [1.0, 2.0]) {
    testWidgets('G028 reading and unit stay together at ${scale}x', (t) async {
      for (final value in ['64', '128']) {
        await _phone(t, DeepDiveCard('Herzfrequenzvariabilität', value, 'ms',
            'Nacht öffnen', C.purple), scale: scale);
        _whole(t, value);
        _whole(t, 'ms');
        expect(t.getTopLeft(find.text('ms')).dx - t.getTopRight(find.text(value)).dx,
            closeTo(S.x1, .01));
      }
    });
    testWidgets('G024 duration and comparison fit at ${scale}x', (t) async {
      await _phone(t, galleryCases()['trend']!, scale: scale);
      _whole(t, '7 Std. 42 Min.');
      _whole(t, '+38 Min.');
      final spoken = t.getSemantics(find.byType(TrendCard)).label;
      expect('7 Std. 42 Min.'.allMatches(spoken), hasLength(1));
      final trend = t.widget<TrendCard>(find.byType(TrendCard));
      expect(trend.series.last, trend.latest);
    });

    testWidgets(
      'S07 half-width alarm shows and speaks its full state at ${scale}x',
      (t) async {
        await _phone(
          t,
          Row(
            children: [
              Expanded(
                child: Builder(
                  builder: (c) => alarmGlanceCard(
                    c,
                    null,
                    AlarmArmState.none,
                    now: DateTime(2026, 12, 8),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              const Spacer(),
            ],
          ),
          scale: scale,
        );
        _whole(t, 'Nicht gestellt');
        _whole(t, 'Wecker stellen');
        expect(
          t.getSemantics(find.byType(SignalCard)).label,
          'Wecker, Nicht gestellt, Wecker stellen',
        );
      },
    );
  }

  testWidgets('G140 plotted endpoint, displayed RHR and band verdict use one reading', (t) async {
    await _phone(t, galleryCases()['trend_banded']!);
    final card = t.widget<TrendCard>(find.byType(TrendCard));
    expect(card.series.last, card.latest);
    expect(card.value, card.format!(card.latest!));
  });

  testWidgets('G139/G143 compare the plotted latest value with fourteen measured nights',
      (t) async {
    for (final (key, delta, unit) in [
      ('trend_down_bad', -13, 'ms'),
      ('trend_with_gap', 4, 'bpm'),
    ]) {
      await _phone(t, galleryCases()[key]!);
      final card = t.widget<TrendCard>(find.byType(TrendCard));
      final prior = card.series.take(card.series.length - 1).nonNulls;
      expect(prior, hasLength(14));
      final mean = prior.reduce((a, b) => a + b) / prior.length;
      expect(card.series.last, card.latest);
      expect(card.latest! - mean, closeTo(delta, .01));
      expect(card.window, endsWith('${mean.round()}\u00a0$unit'));
      expect(card.delta, '${delta < 0 ? '−' : '+'}${delta.abs()} $unit');
    }
    final l = AppLocalizations.of(t.element(find.byType(TrendCard)))!;
    final card = t.widget<TrendCard>(find.byType(TrendCard));
    _whole(t, l.trendLatestGap('${card.dayOf!(9)} – ${card.dayOf!(11)}'));
  });

  testWidgets('G012 both missing readings keep their full German reason', (
    t,
  ) async {
    await _phone(t, galleryCases()['rings_absent']!);
    final l = AppLocalizations.of(t.element(find.byType(Surface).first))!;
    final beats = l.cleanBeatNone;
    _whole(t, beats);
    _whole(t, l.supplementTodayHasNotProducedAnyf103a0);
    _whole(t, l.homeGapNoReason);
    expect(find.bySemanticsLabel(RegExp('Too few clean')), findsNothing);
    expect(find.bySemanticsLabel(RegExp(RegExp.escape(beats))), findsWidgets);
  });

  testWidgets('G056 name rules can be opened beside the editable field', (
    t,
  ) async {
    await _phone(t, const RenameBandDialog(current: 'WHOOP 4A1B2C'));
    final l = AppLocalizations.of(t.element(find.byType(TextField)))!;
    expect(find.text(l.devicesNameCharset), findsNothing);
    await t.tap(find.text(l.devicesNameRules));
    await t.pumpAndSettle();
    _whole(t, l.devicesNameCharset);
    await t.enterText(find.byType(TextField), '<');
    await t.tap(find.text(l.actionSave));
    await t.pumpAndSettle();
    _whole(t, '${l.devicesNameCharsetError} «<»');
  });

  testWidgets(
    'S14 opens the complete setting and offers logging before history',
    (t) async {
      await _phone(
        t,
        const CycleTab(data: CycleData(enabled: true, cycleDay: 23)),
      );
      final l = AppLocalizations.of(t.element(find.byType(CycleTab)))!;
      _whole(t, l.cycleWhatAppliesToYou);
      expect(
        t.getTopLeft(find.text(l.cycleLogPeriodButton)).dy,
        lessThan(t.getTopLeft(findShown(l.cycleWhatYouNoticedToday)).dy),
      );
      await t.ensureVisible(find.text(l.cycleWhatAppliesToYou));
      await t.tap(find.text(l.cycleWhatAppliesToYou));
      await t.pumpAndSettle();
      expect(find.text(l.cycleWhatAppliesToYou), findsNWidgets(2));
    },
  );

  testWidgets('G072 a prior night contributes no current overnight score', (
    t,
  ) async {
    await _phone(t, galleryCases()['rings_held_over']!);
    final l = AppLocalizations.of(t.element(find.byType(Surface).first))!;
    expect(find.textContaining(l.homeOvernightNothingYet), findsOneWidget);
    expect(
      find.textContaining(l.homeNothingTodayBody(prettyDay('2026-08-14', l))),
      findsOneWidget,
    );
    expect(find.text(l.readinessDetailUnit), findsNothing);
    expect(find.text('41'), findsNothing);
    _whole(t, '/21');
    _whole(t, l.homeCaloriesEstimated);
    expect(t.getTopLeft(find.textContaining(l.homeNothingTodayBody(prettyDay('2026-08-14', l)))).dy,
        lessThan(t.getTopLeft(find.text('/21')).dy));
  });
  testWidgets('readings with zero confidence cannot fill or explain a ring', (t) async {
    const unscored = Metric(value: 5, confidence: 0, tier: MetricTier.estimate);
    const data = HomeData(readiness: unscored, strain: unscored, sleepMin: unscored);
    expect(RingTrio.has(data), isFalse);
    expect(pressingRings(data), isEmpty);
    await _phone(t, const RingTrio(d: data));
    expect(find.text('/100'), findsNothing);
    expect(find.text('/21'), findsNothing);
    expect(find.text('5'), findsNothing);
  });
  testWidgets('a scored recovery keeps its denominator and source', (t) async {
    await _phone(
      t,
      const RingTrio(
        d: HomeData(
          readiness: Metric(
            value: 72,
            confidence: .7,
            inputsUsed: ['whoop_export'],
          ),
        ),
      ),
    );
    _whole(t, '/100');
    _whole(t, 'WHOOP');
    expect(find.bySemanticsLabel(RegExp(r'72 /100.*WHOOP')), findsOneWidget);
  });

  testWidgets('G065 stepper labels identify the amount and resulting value', (
    t,
  ) async {
    double? value = 1500;
    await _phone(
      t,
      StatefulBuilder(
        builder: (c, setState) => FieldStepper(
          spec: kJournalFieldsByKey['water_ml']!,
          value: value,
          onChanged: (next) => setState(() => value = next),
        ),
      ),
    );
    _whole(t, '±250 ml');
    final increase = find.bySemanticsLabel(RegExp('Wasser, Erhöhen, 1750 ml'));
    await t.tap(increase);
    await t.pumpAndSettle();
    expect(value, 1750);
    expect(find.text('1750 ml'), findsOneWidget);
    final decrease = find.bySemanticsLabel(
      RegExp('Wasser, Verringern, 1500 ml'),
    );
    await t.tap(decrease);
    await t.pumpAndSettle();
    expect(value, 1500);
  });

  testWidgets('G092 the day, reading and gap follow the same selected bar', (t) async {
    await _phone(t, galleryCases()['slot_scrub']!, scale: 2);
    final scrub = find.byType(Scrubber);
    final frame = t.widget<ChartFrame>(find.byType(ChartFrame));
    expect(frame.xLabels, ['12', '13', '14', '15', '16', '17', '18']);
    final l = AppLocalizations.of(t.element(scrub))!;
    final box = t.getRect(scrub);
    expect(box.height, 88);
    ChartPanel panel() => t.widget<ChartPanel>(find.byType(ChartPanel));
    final calendar = MaterialLocalizations.of(t.element(scrub));
    expect(panel().time, calendar.formatFullDate(DateTime(2026, 8, 18)));
    expect(panel().cells.single.value, '80 ${l.workoutTrimpUnit}');
    for (final (index, date, value) in [
      (2, '2026-08-14', null),
      (1, '2026-08-13', 55),
    ]) {
      await t.tapAt(Offset(box.left + box.width * (index + 0.5) / 7, box.center.dy));
      await t.pumpAndSettle();
      expect(panel().scrubbed, isTrue);
      expect(panel().time, calendar.formatFullDate(DateTime.parse(date)));
      expect(panel().cells.single.value, value == null ? null : '$value ${l.workoutTrimpUnit}');
      expect(t.getRect(scrub), box);
    }
    expect(find.text(l.workoutDailyLoadFootnoteIntro.trim()), findsNothing);
    final method = find.text(l.workoutHeartPointsMethod);
    await t.ensureVisible(method);
    await t.tap(method);
    await t.pumpAndSettle();
    expect(find.text(l.workoutDailyLoadFootnoteIntro.trim()), findsOneWidget);
  });

  testWidgets('G090 touching the chart gives the stage at the selected time', (
    t,
  ) async {
    await _phone(t, galleryCases()['scrubber']!);
    final scrub = find.byType(Scrubber);
    final l = AppLocalizations.of(t.element(scrub))!;
    expect(find.text(l.sleepDetailTapDragNone), findsOneWidget);
    await t.tapAt(t.getCenter(scrub));
    await t.pumpAndSettle();
    final selected = l.sleepDetailScrubAt(
      formatMinuteOfDay(2 * 60 + 55),
      l.sleepDetailDeep,
    );
    expect(find.text(selected), findsOneWidget);
    expect(find.text(l.sleepDetailTapDragNone), findsOneWidget);
    expect(t.getSemantics(scrub).value, selected);
  });

  testWidgets('G029–G177 German samples use the selected units and locale', (t) async {
    final cases = galleryCases();
    Future<void> show(String key, {bool imperial = false}) => _phone(t,
      ChangeNotifierProvider(
        key: ValueKey(imperial),
        create: (_) => UnitsController.seed(imperial ? UnitSystem.imperial : UnitSystem.metric),
        child: cases[key]!,
      ),
    );
    await show('metric_row');
    for (final text in ['+0,3', '°C', '14,2', '2.310']) {
      expect(find.text(text), findsOneWidget);
    }
    await show('goal_trajectory');
    expect(find.text('78,4 kg'), findsOneWidget);
    final goal = find.byType(GoalTrajectory);
    expect(find.text('−0,3 kg pro Woche'), findsOneWidget);
    expect(t.widget<GoalTrajectory>(goal).frac, isNull);
    expect(t.widget<GoalTrajectory>(goal).rateDown, isTrue);
    expect(t.getSemantics(goal).label, contains('−0,3 kg pro Woche'));
    await show('goal_trajectory_gaining');
    expect(find.text('+0,25 kg pro Woche'), findsOneWidget);
    expect(t.widget<GoalTrajectory>(goal).rateDown, isFalse);
    expect(t.getSemantics(goal).label, contains('+0,25 kg pro Woche'));
    await show('chart_bars');
    final bars = t.widget<ChartFrame>(find.byType(ChartFrame));
    expect(bars.xLabels, hasLength(7));
    final bounds = t.getRect(find.byType(Scrubber));
    await t.tapAt(Offset(bounds.left + bounds.width * 4.5 / 7, bounds.center.dy));
    await t.pumpAndSettle();
    expect(t.widget<ChartPanel>(find.byType(ChartPanel)).time,
        MaterialLocalizations.of(t.element(find.byType(ChartPanel))).formatFullDate(DateTime(2026, 8, 14)));
    await show('observation', imperial: true);
    expect(find.textContaining('0,7 °F'), findsOneWidget);
    await show('observation_no_advice');
    expect(find.textContaining('+0,6 °C'), findsOneWidget);
    await show('observation_no_advice', imperial: true);
    expect(find.textContaining('+1,1 °F'), findsOneWidget);
    await show('chart_night_stack', imperial: true);
    expect(find.text('Hauttemperatur (°F) · 91,4–92,8'), findsOneWidget);
    final traces = t.widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((paint) => paint.painter).whereType<NightStack>().toList();
    expect(traces.last.series.single[45], isNull);
    expect(traces.last.series.single.first, closeTo(91.4, .0001));
    expect(traces.last.series.single.last, closeTo(92.84, .0001));
    await show('chart_actogram');
    final chart = t.widget<ChartFrame>(find.byType(ChartFrame));
    final calendar = MaterialLocalizations.of(t.element(find.byType(ChartFrame)));
    expect(chart.xLabels, [calendar.formatShortMonthDay(DateTime(2026, 7, 18)),
      calendar.formatShortMonthDay(DateTime(2026, 8, 14))]);
    final l = AppLocalizations.of(t.element(find.byType(ChartFrame)))!;
    expect(chart.footnote, l.circadianWindowLegend);
    expect(chart.footnote, contains('keine Aufzeichnung'));
    await show('activity_route');
    expect(find.text('8,4 km'), findsOneWidget);
    await show('poster_stat_row');
    expect(find.text('2.310'), findsOneWidget);
    expect(find.text('10:24:18'), findsOneWidget);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('G044/G093–96 show the actual and reference on one scale at ${scale}x', (t) async {
      final cases = galleryCases();
      await _phone(t, cases['chart_line']!, scale: scale);
      final chart = t.widget<ChartFrame>(find.byType(ChartFrame));
      final band = t.widget<BandLayer>(find.byType(BandLayer));
      final curve = t.widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((paint) => paint.painter).whereType<LineChart>().single;
      expect(band.axis, same(curve.axis));
      expect(chart.yAxis!.tickValues, containsAll([band.band.lo, band.band.hi]));
      for (final edge in [band.band.lo, band.band.hi]) {
        expect(find.text(chart.yAxis!.format(edge)), findsOneWidget);
      }
      for (final (key, labels) in [
        ('chart_ring', ['72', 'Basis: eigene Nächte', 'Zeitraum unbekannt']),
        ('chart_ring_spiral', ['9 Std. 02 Min.']),
        ('chart_ring_overflow', ['150', 'der Obergrenze']),
        ('chart_macro_ring', ['67 g', '140 g', 'Noch 73 g']),
      ]) {
        await _phone(t, cases[key]!, scale: scale);
        for (final label in labels) {
          expect(find.textContaining(label), findsWidgets, reason: key);
        }
        if (key == 'chart_ring_spiral') {
          expect(find.textContaining('113'), findsOneWidget);
          expect(find.textContaining('Standard'), findsOneWidget);
          final painter = t.widgetList<CustomPaint>(find.byType(CustomPaint))
              .map((paint) => paint.painter).whereType<StageRing>().single;
          expect(painter.arcs.fold<double>(0, (a, arc) => a + arc.fraction), closeTo(542 / 480, .0001));
        } else {
          final spoken = t.getSemantics(find.byType(RingReading)).label;
          for (final label in labels) {
            expect(spoken, contains(label), reason: key);
          }
        }
      }
    });
  }

  testWidgets('G098–99 chart frames expose the values and keys', (
    t,
  ) async {
    final cases = galleryCases();
    for (final (key, labels) in [
      ('chart_heatmap', ['Punkt: 0 % gemessen', 'Füllhöhe: Abdeckung bis 100 %', 'Leerer Rahmen: kein Eintrag']),
      (
        'chart_night_stack',
        [
          'Herzfrequenz (bpm) · 52–70',
          'Bewegung (Zählwerte) · 0–12',
          'Hauttemperatur (°C) · 33–33,8',
        ],
      ),
    ]) {
      await _phone(t, cases[key]!);
      final spoken = find.byType(ChartFrame).evaluate().map((e) =>
          t.getSemantics(find.byWidget(e.widget)).label).join(' ');
      for (final label in labels) {
        expect(spoken, contains(label), reason: key);
      }
    }
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets('G099 every signal has a local time axis and an aligned midpoint at ${scale}x', (t) async {
      await _phone(t, galleryCases()['chart_night_stack']!, scale: scale);
      final frames = find.byType(ChartFrame);
      expect(frames, findsNWidgets(3));
      final mid = formatMinuteOfDay(2 * 60 + 55);
      for (var i = 0; i < 3; i++) {
        final frame = frames.at(i);
        final chart = t.widget<ChartFrame>(frame);
        expect(chart.xLabels, [formatMinuteOfDay(23 * 60 + 10), mid, formatMinuteOfDay(6 * 60 + 40)]);
        final clock = find.descendant(of: frame, matching: find.text(mid));
        final plot = find.descendant(of: frame, matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is NightStack));
        expect(t.getCenter(clock).dx, closeTo(t.getCenter(plot).dx, .01));
        expect(t.getTopLeft(clock).dy - t.getBottomLeft(plot).dy, closeTo(S.x1, .01));
        final lane = (t.widget<CustomPaint>(plot).painter! as NightStack).series.single;
        if (i == 0) expect(lane[45], lane.nonNulls.reduce((a, b) => a > b ? a : b));
      }
    });
  }

  testWidgets('a calendar touch reads the exact day including missing and zero coverage', (t) async {
    await _phone(t, galleryCases()['chart_heatmap']!);
    final scrub = find.byType(Scrubber);
    final rect = t.getRect(scrub);
    final l = AppLocalizations.of(t.element(scrub))!;
    final dates = MaterialLocalizations.of(t.element(scrub));
    Future<void> read(int week, int weekday, DateTime date, String value) async {
      await t.tapAt(Offset(rect.left + rect.width * (week + .5) / 12,
          rect.top + rect.height * (weekday + .5) / 7));
      await t.pump();
      final detail = find.text('${dates.formatFullDate(date)} · $value');
      expect(detail, findsOneWidget);
      expect(t.getBottomLeft(detail).dy, lessThan(t.getTopLeft(find.text(l.galleryCoverageKey)).dy));
    }
    await read(0, 0, DateTime(2026, 5, 25), l.metricDetailNoRecordLabel);
    await read(0, 5, DateTime(2026, 5, 30), '0 %');
    await read(1, 0, DateTime(2026, 6, 1), '25 %');
  });
  for (final scale in [1.0, 3.1]) {
    testWidgets(
      'G029/G035/G038 status, comparison and device reason at ${scale}x',
      (t) async {
        final cases = galleryCases();
        await _phone(t, cases['metric_row']!, scale: scale);
        final energy = find.text(AppLocalizations.of(t.element(find.byType(MetricRow).last))!.homeActiveEnergy);
        final status = find.text('Im Zielbereich');
        _whole(t, '2.310');
        _whole(t, 'Im Zielbereich');
        if (scale == 1) {
          expect(
            t.getTopLeft(status).dx,
            t.getTopLeft(energy).dx,
          );
        }

        await _phone(t, cases['pill_row']!, scale: scale);
        final l = AppLocalizations.of(t.element(find.byType(Surface)))!;
        _whole(t, l.driverAboveUsual('6\u00a0ms'));
        _whole(t, l.galleryReference30Days('54\u00a0ms'));
        _whole(t, l.homeCaloriesEstimated);
        expect(find.byType(Pill), findsOneWidget);

        await _phone(t, cases['device_filter']!, scale: scale);
        _whole(t, '${l.galleryChestStrap} · ${l.deviceFilterNoIndividualView} · ${l.missingSignalAccel1Hz}');
        final ring = find.text('Colmi R02');
        await t.ensureVisible(ring);
        await t.tap(ring);
        await t.pumpAndSettle();
        _whole(t, 'Colmi R02 · ${l.deviceFilterNoDataInRange}');
        expect(t.widget<SubTabs>(find.byType(SubTabs)).items, [
          l.deviceFilterAllDevices,
          'WHOOP 4.0',
          'Colmi R02',
        ]);
      },
    );

    testWidgets(
      'G045/G047/G091 chart marks, lanes and missing day at ${scale}x',
      (t) async {
        final cases = galleryCases();
        await _phone(t, cases['chart_line_algo_break']!, scale: scale);
        final l = AppLocalizations.of(t.element(find.byType(ChartFrame)))!;
        _whole(t, l.chartCalculationChange);
        final recovery = t.widget<ChartFrame>(find.byType(ChartFrame));
        expect(recovery.xMarks, [15.5 / 29]);
        expect(recovery.yAxis!.tickValues, [100, 50, 0]);
        await _phone(t, cases['chart_hypnogram']!, scale: scale);
        final plot = find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is Hypnogram,
        );
        for (final stage in SleepStage.values) {
          final label = find.text(stage.label(l));
          expect(t.getTopRight(label).dx, lessThan(t.getTopLeft(plot).dx));
        }
        final scrub = find.byType(Scrubber);
        final stagePlot = t.getRect(scrub);
        final middle = find.text(formatMinuteOfDay(175));
        expect(t.getCenter(middle).dx, closeTo(stagePlot.center.dx, 1));
        await t.tapAt(Offset(stagePlot.left + stagePlot.width * .23, stagePlot.center.dy));
        await t.pumpAndSettle();
        final interval = '${formatMinuteOfDay(34)} – ${formatMinuteOfDay(90)}';
        final selected = l.sleepDetailScrubAt(interval, l.sleepDetailDeep);
        _whole(t, selected);
        _whole(t, l.sleepPhaseTimeHint);
        expect(t.getSemantics(scrub).value, selected);
        await _phone(t, cases['chart_panel']!, scale: scale);
        final panels = find.byType(ChartPanel);
        expect(panels, findsOneWidget);
        ChartPanel panel() => t.widget<ChartPanel>(panels);
        expect(panel().cells.single.value, '52 bpm');
        expect(panel().scrubbed, isFalse);
        final rect = t.getRect(find.byType(Scrubber));
        for (final (fraction, value, delta) in [(.5, null, null), (2 / 6, '56 bpm', '+2 bpm')]) {
          await t.tapAt(Offset(rect.left + rect.width * fraction, rect.center.dy));
          await t.pumpAndSettle();
          expect(panel().scrubbed, isTrue);
          expect(panel().cells.single.value, value);
          expect(panel().stats.first.value, '54 bpm');
          expect(panel().stats.first.label, contains('6 von 7 Tagen'));
          expect(find.textContaining('52 bpm · ZULETZT'), findsOneWidget);
          expect(panel().stats.last.value, delta);
          if (value == null) _whole(t, l.chartPanelNoReadingOnDay);
        }
      },
    );

    testWidgets(
      'G070/G088 reachable named tabs and a directional link at ${scale}x',
      (t) async {
        final cases = galleryCases();
        await _phone(t, cases['scroll_hint']!, scale: scale);
        final tabs = t.widget<SubTabs>(find.byType(SubTabs));
        for (final name in tabs.items) {
          expect(find.text(name).hitTestable(), findsOneWidget);
        }
        await t.tap(find.text(tabs.items.last));
        await t.pumpAndSettle();
        expect(t.widget<SubTabs>(find.byType(SubTabs)).index, tabs.items.length - 1);
        await _phone(t, cases['pressable']!, scale: scale);
        final l = AppLocalizations.of(t.element(find.byType(Pressable)))!;
        _whole(t, l.healthSubLastNight);
        final arrow = find.byWidgetPredicate(
          (w) => w is HealthIcon && w.icon == LucideIcons.chevronRight,
        );
        expect(
          t.getTopLeft(arrow).dx,
          greaterThanOrEqualTo(
            t.getTopRight(find.text(l.healthSubLastNight)).dx,
          ),
        );
      },
    );

    testWidgets('Training values pair each measured number with a readable label at ${scale}x',
        (t) async {
      final cases = galleryCases();
      await _phone(t, cases['activity_elevation']!, scale: scale);
      _whole(t, 'Höchster Punkt · 438 m');
      await _phone(t, cases['session_stats']!, scale: scale);
      _whole(t, '47,2 ml/kg/min');
      _whole(t, 'Dauer (mm:ss)');
      _whole(t, 'Pulsabfall');
      final average = t.getRect(find.text('156 bpm'));
      final peak = t.getRect(find.text('181 bpm'));
      expect(scale == 1 ? average.right : average.left,
          closeTo(scale == 1 ? peak.right : peak.left, .1));
      expect(t.getTopLeft(find.text('Kalorien')).dy,
          lessThan(t.getTopLeft(find.text('Mittlerer Puls')).dy));
      await _phone(t, cases['session_stats_strength']!, scale: scale);
      _whole(t, 'Sätze');
      _whole(t, 'Wiederholungen');
      await _phone(t, cases['live_heart']!, scale: scale);
      _whole(t, 'Ein voller Balken zeigt die längste Zeit in einer Zone.');
      await _phone(t, cases['live_big_num']!, scale: scale);
      _whole(t, 'Dauer');
      _whole(t, '12,42');
      _whole(t, 'Distanz');
      await _phone(t, cases['activity_row']!, scale: scale);
      _whole(t, '10,5 × Ruheumsatz');
      _whole(t, '6 × Ruheumsatz');
      expect(find.textContaining('kcal'), findsOneWidget);
    });

    testWidgets(
      'G100/G103/G104 map key, breathing cue and actual round lengths at ${scale}x',
      (t) async {
        final cases = galleryCases();
        await _phone(t, cases['activity_route']!, scale: scale);
        final l = AppLocalizations.of(t.element(find.byType(ChartFrame)))!;
        final route =
            t
                    .widget<CustomPaint>(
                      find.byWidgetPredicate(
                        (w) => w is CustomPaint && w.painter is RouteMap,
                      ),
                    )
                    .painter!
                as RouteMap;
        final frame = t.widget<ChartFrame>(find.byType(ChartFrame));
        expect(frame.legend, [
          (l.activitySummarySlower, route.slow),
          (l.activitySummaryFaster, route.fast),
        ]);
        await _phone(t, cases['activity_breath_ring']!, scale: scale);
        expect(
          t.getCenter(find.text(l.breathPhaseInhale)),
          t.getCenter(find.byType(BreathCircle)),
        );
        await _phone(t, cases['activity_interval_ladder']!, scale: scale);
        expect(find.text('40 s'), findsNWidgets(5));
        for (final (i, rest) in [20, 20, 25, 30, 35].indexed) {
          expect(find.bySemanticsLabel(
              '${l.activitySummaryRoundLabel(i + 1)}, ${l.activitySummaryWork} 40 s, '
              '${l.activitySummaryRest} $rest s'), findsOneWidget);
        }
        expect(find.text(l.activitySummaryWork), findsWidgets);
        expect(find.text(l.activitySummaryRest), findsWidgets);
      },
    );

    testWidgets(
      'G109/G115/G119 absent history, reps and quick-start targets at ${scale}x',
      (t) async {
        final cases = galleryCases();
        await _phone(t, cases['session_stats_history']!, scale: scale);
        final l = AppLocalizations.of(t.element(find.byType(Surface)))!;
        _whole(t, l.workoutNotCostedValue);
        _whole(t, l.workoutNoReadingValue);
        await _phone(t, cases['live_counter_buttons']!, scale: scale);
        _whole(t, l.activityLiveRepsLabel);
        await t.tap(
          find.bySemanticsLabel(
            l.activityLiveIncrease(l.activityLiveRepsLabel),
          ),
        );
        await t.pumpAndSettle();
        _whole(t, '9');
        await t.tap(
          find.bySemanticsLabel(
            l.activityLiveDecrease(l.activityLiveRepsLabel),
          ),
        );
        await t.pumpAndSettle();
        _whole(t, '8');
        await _phone(t, cases['workout_quick_tile']!, scale: scale);
        final tiles = find.byType(WorkoutQuickTile);
        expect(tiles, findsNWidgets(3));
        for (var i = 1; i < 3; i++) {
          expect(
            t.getTopLeft(tiles.at(i)).dx,
            greaterThan(t.getTopRight(tiles.at(i - 1)).dx),
          );
        }
      },
    );

    testWidgets(
      'G141/G142/G164 localized comparison, shared axis and sync reason at ${scale}x',
      (t) async {
        final cases = galleryCases();
        await _phone(t, cases['reading_verdict']!, scale: scale);
        final l = AppLocalizations.of(
          t.element(find.byType(ReadingVerdict).first),
        )!;
        _whole(t, '+3,2\u00a0${l.driverScorePointsUnit}');
        _whole(t, '${l.monthGridLegendUsual} · 9,8\u00a0${l.driverScorePointsUnit}');
        await _phone(t, cases['band_layer']!, scale: scale);
        final frame = t.widget<ChartFrame>(find.byType(ChartFrame));
        final line =
            t
                    .widget<CustomPaint>(
                      find.byWidgetPredicate(
                        (w) => w is CustomPaint && w.painter is LineChart,
                      ),
                    )
                    .painter!
                as LineChart;
        expect(frame.band, isNotNull);
        expect(line.axis, same(frame.yAxis));
        await _phone(t, cases['section_no_action']!, scale: scale);
        _whole(t, l.pairingPairedBody);
      },
    );
  }
}
