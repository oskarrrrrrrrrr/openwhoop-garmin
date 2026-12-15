// The Sleep screen's judgement layer, below the fold.
//
// The goldens capture the top of the screen — the viewport is 1400 pt and the
// answer, the hypnogram and the stages fill it. Everything the screen actually
// DECIDES lives further down: which comparison verdict a measure earns, whether
// last night was extreme enough to mention, and whether there is enough history
// to say either. This pumps the whole page into a tall viewport and reads it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/local_repository.dart';
import 'package:openstrap_edge/import/garmin_night_gaps.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/models/metric.dart';
import 'package:openstrap_edge/ui2/screens/screens.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

import 'support/wearable_source.dart';

final _onset = DateTime(2026, 5, 19, 23, 7).millisecondsSinceEpoch ~/ 1000;

Map<String, dynamic> _night({
  int tst = 443,
  int deep = 85,
  bool elevated = false,
}) => {
      'duration_min': tst,
      'in_bed_min': 486,
      'awake_min': 20,
      'efficiency': .91,
      'onset_ts': _onset,
      'wake_ts': _onset + 486 * 60,
      'light_min': 170,
      'deep_min': deep,
      'rem_min': 95,
      'hypnogram': [
        {'t': _onset, 'stage': 'light'},
        {'t': _onset + 3600, 'stage': 'deep'},
        {'t': _onset + 7200, 'stage': 'rem'},
        {'t': _onset + 486 * 60, 'stage': 'awake'},
      ],
      'nocturnal': {
        'sleeping_hr_avg': 52,
        'sleeping_hr_min': 46,
        'vs_baseline_bpm': elevated ? 4.6 : 0.4,
        'elevated': elevated,
      },
    };

List<double> _flat(int n, double v) => List<double>.filled(n, v);

/// The whole page, in a viewport tall enough to build every section — a
/// `RenderFlex` overflow anywhere below the fold fails the pump.
Future<void> _pump(WidgetTester t, SleepData d, {double scale = 1}) async {
  t.view.physicalSize = Size(390 * 3, 5200 * 3 * scale);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MediaQuery(
    data: MediaQueryData(textScaler: TextScaler.linear(scale)),
    child: MaterialApp(
      theme: buildTheme(Brightness.light),
      home: SleepDetail(data: d),
    ),
  ));
  await t.pumpAndSettle();
}

Finder _rangeText(String plain) => find.byWidgetPredicate((w) =>
    w is Text &&
    (w.data ?? '').replaceAll('\u2060', '').replaceAll('\u00A0', ' ') == plain);

void _expectUnusualHeading(WidgetTester t, String day) {
  final heading = 'Unusual on ${prettyDay(day)}';
  final label = find.text(heading.toUpperCase());
  expect(label, findsOneWidget);
  expect(t.widget<Text>(label).semanticsLabel, heading);
}

void main() {
  // These cover the band's own night flow; Garmin mode is pinned per test below.
  setUpAll(pinWhoopSource);

  testWidgets('sleep ring uses asleep time and only the selected night’s target', (t) async {
    Future<ActivityRing> ring(Map<String, dynamic> night) async {
      await t.pumpWidget(const SizedBox());
      await _pump(t, SleepData(day: '2026-05-20', night: night));
      final header = t.widget<RingReading>(find.byKey(const ValueKey('activity-ring-sleep')));
      return header.painter as ActivityRing;
    }
    expect((await ring({..._night(), 'need_min': 400})).fraction, closeTo(443 / 400, .001));
    expect((await ring({'duration_min': 443})).fraction, closeTo(443 / 480, .001));
    expect(find.textContaining('default'), findsWidgets);
    expect(find.text('7h 23m'), findsWidgets);
    expect((await ring({})).fraction, isNull);
  });

  testWidgets('a measure inside the middle half of your nights is typical',
      (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: _night(),
        tstHistory: [for (var i = 0; i < 20; i++) 400 + i * 5],
        deepHistory: _flat(20, 85),
        effHistory: _flat(20, 91),
      ),
    );
    expect(find.text('Did you sleep enough?'), findsOneWidget);
    expect(find.textContaining('Typical for you'), findsWidgets);
  });

  testWidgets('a short night is measured against the median, not the band edge',
      (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        // 60 minutes under a history that never moves.
        night: _night(tst: 340),
        tstHistory: _flat(20, 400),
      ),
    );
    expect(find.textContaining('1h 00m shorter than usual'), findsOneWidget);
  });

  testWidgets('an extreme night and an elevated sleeping heart rate are called '
      'out; nothing else is', (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: _night(deep: 120, elevated: true),
        tstHistory: _flat(20, 440),
        deepHistory: [for (var i = 0; i < 20; i++) 60 + i.toDouble()],
        effHistory: _flat(20, 91),
      ),
    );
    _expectUnusualHeading(t, '2026-05-20');
    // SLP-13a — the Light/Deep split is unvalidated and flagged
    // `deep_low_confidence` all the way up, so ranking last night's deep
    // minutes against 20 other nights of the same split is not a claim we own.
    expect(find.text('Most deep sleep lately'), findsNothing);
    expect(find.textContaining('Deep sleep came to'), findsNothing);
    expect(find.text('Sleeping heart rate ran high'), findsOneWidget);
    // Detection against the user's own baseline is never a diagnosis, and the
    // card has to say so on the card.
    expect(find.textContaining('not a diagnosis'), findsOneWidget);
    expect(find.textContaining('Nothing stood out'), findsNothing);
  });

  testWidgets('a tie with the record is not an extreme', (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        // Stage minutes are whole minutes, so tying the lowest of the last 20
        // is ordinary. It used to print "less than any of your last 20 nights,
        // the lowest of which was 41m".
        night: _night(deep: 41),
        tstHistory: _flat(20, 443),
        deepHistory: [41, for (var i = 0; i < 19; i++) 60 + i.toDouble()],
        effHistory: _flat(20, 91),
      ),
    );
    expect(find.text('Least deep sleep lately'), findsNothing);
    expect(find.textContaining('Nothing stood out'), findsOneWidget);
  });

  // ── SLP-13: stage minutes are intervals, and the width is this night's ──
  //
  // The share column that used to be here is gone with the exact minutes it was
  // computed from — a percentage beside a range restores, on the same row, the
  // precision the range exists to retire.
  group('stage ranges', () {
    Map<String, dynamic> staged({double? conf}) => {
          ..._night(tst: 420, deep: 80),
          'light_min': 250,
          'rem_min': 90,
          'awake_min': 60,
          'stages_confidence': ?conf,
        };

    testWidgets('a stage is a range, never a count', (t) async {
      await _pump(t,
          SleepData(day: '2026-05-20', night: staged(), tstHistory: _flat(20, 420)));
      // No confidence published => the WIDEST interval, which is the honest
      // default: we do not know how well we saw the night, so we say least.
      // deep 80m, half-width 0.75x = 60m.
      // Twice: the Stages row and the header of the Deep comparison below
      // it. Both had to move — one card showing a range while another still
      // showed a count is the contradiction this item exists to remove. Range
      // totals are too wide to sit beside the lanes on a 390pt phone without
      // starving the plot, so the hypnogram leaves them to the table.
      expect(_rangeText('0:20–2:20h'), findsNWidgets(2));
      expect(find.textContaining('Each stage is a range'), findsNothing);
      await t.tap(find.text('Method'));
      await t.pumpAndSettle();
      expect(find.textContaining('Each stage is a range'), findsOneWidget);
      await t.tap(find.text('Done'));
      await t.pumpAndSettle();
      // And the share column is gone with the count it was computed from.
      for (final share in const ['52%', '17%', '19%', '13%']) {
        expect(find.text(share), findsNothing);
      }
      expect(find.textContaining('Shares of'), findsNothing);
    });

    testWidgets("a device-staged night shows the device's own minutes, no "
        'range', (t) async {
      final n = {
        ...staged(conf: 0.95),
        'sleep_source': 'vendor_staged',
        'rem_min': null,
      };
      await _pump(t,
          SleepData(day: '2026-05-20', night: n, tstHistory: _flat(20, 420)));
      // Three times: the Deep lane, the Stages row and the Deep comparison,
      // all the count.
      expect(find.text('1h 20m'), findsNWidgets(3));
      // Beside the Light lane and in the Stages row.
      expect(find.text('4h 10m'), findsNWidgets(2));
      expect(find.textContaining('Each stage is a range'), findsNothing);
    });

    testWidgets('a better-seen night gets a narrower range', (t) async {
      await _pump(
          t,
          SleepData(
              day: '2026-05-20',
              night: staged(conf: 0.6), // the segmenter's ceiling
              tstHistory: _flat(20, 420)));
      // Same 80 minutes, half-width 0.45x = 36m. Narrower than the 60m above,
      // from the night's own confidence rather than one published figure.
      expect(_rangeText('0:44–1:56h'), findsNWidgets(2));
    });

    testWidgets('the deep comparison stops asserting a difference', (t) async {
      await _pump(
        t,
        SleepData(
          day: '2026-05-20',
          night: staged(),
          tstHistory: _flat(20, 420),
          // Every past night 70 minutes: a degenerate band that last night's 80
          // sits above. On the old scalar row that printed "10m more than
          // usual" — a confident difference between two numbers neither of
          // which is a count.
          deepHistory: _flat(20, 70),
        ),
      );
      expect(find.textContaining('more than usual'), findsNothing);
      expect(find.textContaining('Not far enough from usual to call'),
          findsOneWidget);
    });
  });

  testWidgets('an ordinary night says so rather than manufacturing a finding',
      (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: _night(),
        tstHistory: [for (var i = 0; i < 20; i++) 400 + i * 5],
        deepHistory: [for (var i = 0; i < 20; i++) 70 + i.toDouble()],
        effHistory: _flat(20, 91),
      ),
    );
    expect(find.textContaining('Nothing stood out'), findsOneWidget);
  });

  testWidgets('with no history the screen compares nothing and claims nothing',
      (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: _night(elevated: true),
        tstHistory: const [430, 465, 410],
      ),
    );
    // Too little history to compare against. The section stays, carrying the
    // COUNT — absent-but-expected says when it arrives — but it must not claim
    // a comparison it cannot make.
    expect(find.textContaining('3 of 7 nights so far'), findsOneWidget);
    expect(find.textContaining('Typical for you'), findsNothing);
    // The extremes need history; the nocturnal detection carries its own
    // baseline, so the section is present for that alone.
    expect(find.text('Your shortest night lately'), findsNothing);
    expect(find.text('Sleeping heart rate ran high'), findsOneWidget);
  });

  for (final scale in const [2.0, 3.1]) {
    testWidgets('every section survives ${scale}x text', (t) async {
      await _pump(
        t,
        SleepData(
          day: '2026-05-20',
          night: _night(deep: 120, elevated: true),
          timeline: {
            'hr': [
              for (var i = 0; i < 60; i++)
                {'t': _onset + i * 480, 'v': 52 + (i % 11) - 5},
            ],
          },
          need: const Metric(
              value: 462, unit: 'min', confidence: .7, tier: MetricTier.estimate),
          bedtime: const Metric(
              value: 1360, confidence: .7, tier: MetricTier.estimate),
          tstHistory: _flat(20, 440),
          deepHistory: [for (var i = 0; i < 20; i++) 60 + i.toDouble()],
          effHistory: _flat(20, 91),
          onsetHistory: [
            for (var i = 0; i < 20; i++) _onset - (i + 1) * 86400 - 900,
          ],
        ),
        scale: scale,
      );
      _expectUnusualHeading(t, '2026-05-20');
    });
  }

  // The lane names and totals sit beside the plot. Russian names and range
  // totals are long, so on a narrow phone at large text they used to squeeze
  // the hypnogram to a sliver or overflow the row outright.
  for (final (lang, scale) in const [
    ('ru', 1.0), ('ru', 1.3), ('ru', 3.1), ('en', 1.3),
  ]) {
    testWidgets('$lang at ${scale}x on a 360pt phone keeps the hypnogram wide',
        (t) async {
      t.view.physicalSize = Size(360 * 3, 5200 * 3 * scale);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        locale: Locale(lang),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildTheme(Brightness.light),
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: SleepDetail(data: SleepData(day: '2026-05-20', night: _night())),
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final label = lang == 'ru' ? 'Гипнограмма' : 'Hypnogram';
      final plot =
          find.byWidgetPredicate((w) => w is Scrubber && w.label == label);
      expect(plot, findsOneWidget);
      // Over half of the 360pt screen, whatever the language or text size.
      expect(t.getSize(plot).width, greaterThanOrEqualTo(180));
    });
  }

  // ── SLP-01 · a hole in the record is not sleep ────────────────────────────

  test('an unobserved stretch is not light sleep', () {
    // First half of the window never recorded, second half deep. The old
    // `_ => SleepStage.light` catch-all turned the whole first half into light
    // sleep, so a band that dropped four hours drew — and read — as a night.
    final runs = SleepData.stageIntervals({
      ..._night(),
      'hypnogram': [
        {'t': _onset, 'stage': 'unobserved'},
        {'t': _onset + 243 * 60, 'stage': 'deep'},
        {'t': _onset + 486 * 60, 'stage': 'deep'},
      ],
    });
    expect(runs.map((r) => r.stage), [null, SleepStage.deep]);
    expect(runs.first.end - runs.first.start, 243 * 60);
    expect(runs.last.end - runs.last.start, 243 * 60);
  });

  testWidgets('the phase list selects a subpixel interval and an adjacent gap', (t) async {
    await _pump(t, SleepData(day: '2026-05-20', night: {
      ..._night(),
      'hypnogram': [
        {'t': _onset, 'stage': 'light'},
        {'t': _onset + 20, 'stage': 'deep'},
        {'t': _onset + 28, 'stage': 'unobserved'},
        {'t': _onset + 34, 'stage': 'rem'},
        {'t': _onset + 486 * 60, 'stage': 'rem'},
      ],
    }));
    final opener = find.widgetWithText(TextButton, 'Stage times');
    for (final (label, second) in [('Deep sleep', '20'), ('Not measured', '28')]) {
      await t.ensureVisible(opener);
      await t.tap(opener);
      await t.pumpAndSettle();
      final row = find.widgetWithText(ListTile, label);
      expect(find.descendant(of: row, matching: find.textContaining(':$second')), findsOneWidget);
      await t.tap(row.hitTestable());
      await t.pumpAndSettle();
      final panel = t.widgetList<ChartPanel>(find.byType(ChartPanel)).first;
      expect(panel.cells.first.value, label);
      expect(panel.time, contains(':$second'));
    }
  });

  testWidgets('a night with a hole names the window it was measured over',
      (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: _night(),
        tstHistory: _flat(20, 440),
        unobservedMin: 106, // 486 in bed, 380 watched
      ),
    );
    expect(find.text('Watched'), findsOneWidget);
    expect(find.text('6h 20m'), findsOneWidget);
    expect(find.textContaining('is not a measurement'), findsOneWidget);
  });

  testWidgets('a fully observed night says nothing about watching', (t) async {
    await _pump(t, SleepData(day: '2026-05-20', night: _night()));
    expect(find.text('Watched'), findsNothing);
    expect(find.text('Asleep of that'), findsOneWidget);
  });

  Map<String, dynamic> withPeriods(int mainMin, List<int> others, int total) =>
      {
        ..._night(),
        'total_asleep_min': total,
        'periods': [
          {'is_main': true, 'duration_min': mainMin},
          for (final o in others) {'is_main': false, 'duration_min': o},
        ],
      };

  testWidgets('a second sleep the same day is added under the total, once',
      (t) async {
    // 443 min main + 240 min second sleep = 683 min (11h 23m) in all.
    await _pump(
      t,
      SleepData(day: '2026-05-20', night: withPeriods(443, [240], 683)),
    );
    expect(find.textContaining('Plus 4h'), findsOneWidget);
    expect(find.textContaining('11h 23m in all'), findsOneWidget);
  });

  testWidgets('other sleep comes from the periods, so a clamped main does not '
      'hide it', (t) async {
    // The headline duration (600) is bigger than the bounded main period (480):
    // total - duration_min would read 0 and drop the line.
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: {...withPeriods(480, [120], 600), 'duration_min': 600},
      ),
    );
    expect(find.textContaining('Plus 2h'), findsOneWidget);
  });

  testWidgets('no line without a total, without periods, or for a few minutes '
      'of nap', (t) async {
    await _pump(t, SleepData(day: '2026-05-20', night: _night()));
    expect(find.textContaining('other sleep'), findsNothing);
    await _pump(
      t,
      SleepData(day: '2026-05-20', night: withPeriods(443, [10], 453)),
    );
    expect(find.textContaining('other sleep'), findsNothing);
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: {...withPeriods(443, [240], 683)}..remove('total_asleep_min'),
      ),
    );
    expect(find.textContaining('other sleep'), findsNothing);
  });

  // ── SLP-02 · settling time, forced windows only ───────────────────────────

  testWidgets('sleep-onset latency is banded, and only on your own window',
      (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: {..._night(), 'sleep_source': 'manual'},
        solMin: 37,
      ),
    );
    expect(find.textContaining('30–45 minutes'), findsOneWidget);
    // Never a single minute: the stager sees a wrist.
    expect(find.textContaining('37 minutes'), findsNothing);
  });

  testWidgets('an auto window never claims a settling time', (t) async {
    await _pump(
      t,
      SleepData(day: '2026-05-20', night: _night(), solMin: 37),
    );
    expect(find.textContaining('to asleep'), findsNothing);
  });

  // ── SLP-03 · the shape of the night ───────────────────────────────────────

  testWidgets('wake-ups are a floor with the threshold stated', (t) async {
    await _pump(
      t,
      SleepData(
        day: '2026-05-20',
        night: _night(),
        awakenings: 3,
        longestSleepMin: 162,
      ),
    );
    expect(find.textContaining('At least 3 wake-ups of 5 minutes or more'),
        findsOneWidget);
    expect(find.textContaining('invisible to a wrist'), findsOneWidget);
    expect(
        find.textContaining('Longest unbroken stretch 2h 42m'), findsOneWidget);
  });

  SleepData planned(String day, {String? latest}) => SleepData(
        day: day,
        latestDay: latest,
        night: _night(),
        need: const Metric(
            value: 462, unit: 'min', confidence: .7, tier: MetricTier.estimate),
        debt: const Metric(
            value: 22, unit: 'min', confidence: .7, tier: MetricTier.estimate),
        bedtime:
            const Metric(value: 1360, confidence: .7, tier: MetricTier.estimate),
      );

  // The calendar also dates a single night with no navigation arrows.
  testWidgets('a lone night is dated by name, never by its raw key',
      (t) async {
    await _pump(t, SleepData(day: '2026-05-20', night: _night()));
    expect(find.text('2026-05-20'), findsNothing);
    final locale = MaterialLocalizations.of(t.element(find.byType(SleepDetail)));
    expect(find.text(locale.formatMediumDate(DateTime(2026, 5, 20))), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(locale.formatFullDate(DateTime(2026, 5, 20)))), findsWidgets);
  });

  testWidgets('tonight is one takeaway, not six numbers', (t) async {
    await _pump(t, planned(todayLabel()));
    expect(find.text('lights out'), findsOneWidget);
    expect(find.textContaining('Your need is 7h 42m'), findsOneWidget);
    expect(find.textContaining('22m down'), findsOneWidget);
  });

  // Need, debt and bedtime are today's rollup whichever night is selected.
  testWidgets('a past night carries no plan for tonight', (t) async {
    await _pump(t, planned('2026-05-20'));
    expect(find.text('lights out'), findsNothing);
    expect(find.textContaining('Your need is'), findsNothing);
  });

  // The landing view sits on a held-over night whenever one is served, which
  // is a day or more behind the calendar. Tonight's plan still belongs there.
  testWidgets('a held-over night the screen opened on keeps tonight',
      (t) async {
    await _pump(t, planned('2026-05-20', latest: '2026-05-20'));
    expect(find.text('lights out'), findsOneWidget);
  });

  testWidgets('a night older than the held-over one carries no plan',
      (t) async {
    await _pump(t, planned('2026-05-18', latest: '2026-05-20'));
    expect(find.text('lights out'), findsNothing);
  });

  testWidgets('a stage timeline without durations keeps its measured stages', (t) async {
    final night = _night();
    for (final key in ['light_min', 'deep_min', 'rem_min', 'awake_min']) {
      night.remove(key);
    }
    await _pump(t, SleepData(day: '2026-05-20', night: night));
    final deepLane = find.descendant(
      of: find.byType(ChartFrame),
      matching: find.byWidgetPredicate(
        (w) => w is Text && (w.data == 'Deep' || w.data == 'Deep sleep'),
      ),
    );
    expect(deepLane, findsOneWidget);
    expect(find.text('Stage durations unavailable'), findsOneWidget);
    expect(find.text('No hypnogram for this night'), findsNothing);
  });

  group('SleepData.load', () {
    test('the newest night on offer is the held-over one, not the calendar',
        () async {
      final repo = _HeldOverRepo();
      final opened = await SleepData.load(repo);
      expect(opened.day, '2026-05-20');
      expect(opened.latestDay, '2026-05-20');
      expect(opened.isLatestNight, isTrue);

      final stepped = await SleepData.load(repo, want: '2026-05-19');
      expect(stepped.day, '2026-05-19');
      expect(stepped.latestDay, '2026-05-20');
      expect(stepped.isLatestNight, isFalse);
    });

    test('today\'s provisional night wins over the held-over one', () async {
      // #739: Home's Sleep ring is drawn from `sleep_provisional` while the
      // night drains, so the tap that opens this screen must land on TODAY.
      // The held-over 2026-05-20 night is not the night the ring showed.
      final opened = await SleepData.load(_ProvisionalRepo());
      expect(opened.day, '2026-05-22');
      expect(opened.latestDay, '2026-05-22');

      // Stepping back to a named night still opens that night.
      final stepped = await SleepData.load(_ProvisionalRepo(), want: '2026-05-19');
      expect(stepped.day, '2026-05-19');
      expect(stepped.latestDay, '2026-05-22');
    });
  });

  group('sleepScrubTempDelta', () {
    test('a relative sensor delta is signed and keeps its one decimal', () {
      expect(sleepScrubTempDelta(-12.4), '−12.4');
      expect(sleepScrubTempDelta(3.1), '+3.1');
    });

    test('zero carries no sign it does not have', () {
      expect(sleepScrubTempDelta(0), '±0.0');
      expect(sleepScrubTempDelta(-0.04), '±0.0');
    });
  });

  group('sleepStepperDay', () {
    test('stepping onto the newest night follows it rather than pinning it',
        () {
      expect(sleepStepperDay('2026-10-17', '2026-10-17'), isNull);
    });

    test('an older night stays pinned', () {
      expect(sleepStepperDay('2026-10-16', '2026-10-17'), '2026-10-16');
    });

    test('without a known newest night the chosen date is kept', () {
      expect(sleepStepperDay('2026-10-17', null), '2026-10-17');
    });
  });

  group('sleepDayAfterOverride', () {
    test('a correction to the newest night stops pinning it', () {
      expect(sleepDayAfterOverride('2026-10-17', '2026-10-17', '2026-10-17'),
          isNull);
    });

    test('an edited night that is no longer the newest stays pinned', () {
      expect(sleepDayAfterOverride('2026-10-16', '2026-10-16', '2026-10-17'),
          '2026-10-16');
    });

    test('a night the user stepped to meanwhile is left alone', () {
      expect(sleepDayAfterOverride('2026-10-15', '2026-10-17', '2026-10-17'),
          '2026-10-15');
      expect(sleepDayAfterOverride(null, '2026-10-16', '2026-10-17'), isNull);
    });
  });

  group('the Sleep tab', () {
    Future<void> tab(WidgetTester t, String day, {String? latest}) async {
      t.view.physicalSize = const Size(390 * 3, 5200 * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: SleepDetail(
            embedded: true,
            data: planned(day, latest: latest),
            todayFooter: const [Text('the sleep plan')],
            footer: const [Text('alarm and body clock')],
          ),
        ),
      ));
      await t.pumpAndSettle();
    }

    testWidgets('leaves tonight to the plan below instead of saying it twice',
        (t) async {
      await tab(t, todayLabel());
      expect(find.text('lights out'), findsNothing);
      expect(find.text('the sleep plan'), findsOneWidget);
      // The decluttered tab: tonight's plan follows the night summary and
      // comes before the quieter adjust-the-times rows.
      expect(t.getTopLeft(find.text('the sleep plan')).dy,
          lessThan(t.getTopLeft(find.text('Set the times myself')).dy));
      expect(find.text('alarm and body clock'), findsOneWidget);
    });

    testWidgets('a duration-only summary uses just the recorded provenance', (t) async {
      const origins = {
        'auto': 'This window was staged from the signals',
        'auto_fallback': 'This window was inferred from heart rate',
        'manual': 'You set this window',
        'confirmed': 'You confirmed this window',
        'vendor_staged': 'Staged by your device',
        'whoop_export': 'Imported from WHOOP',
      };
      for (final source in [...origins.keys, null]) {
        await t.pumpWidget(MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(body: SleepDetail(
            key: ValueKey(source),
            embedded: true,
            data: SleepData(day: '2026-05-20', night: {
              'duration_min': 420, 'sleep_source': ?source,
            }),
          )),
        ));
        await t.pumpAndSettle();
        for (final entry in origins.entries) {
          expect(find.text(entry.value), entry.key == source ? findsOneWidget : findsNothing);
        }
      }
    });

    testWidgets('a duration-only night keeps its reading and one explanation', (t) async {
      await t.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: SleepDetail(
          embedded: true,
          data: SleepData(day: todayLabel(), night: const {'duration_min': 420}),
        )),
      ));
      await t.pumpAndSettle();
      expect(find.text('7h 00m'), findsOneWidget);
      for (final section in ['Overnight signals', 'Stages', 'Against your usual']) {
        expect(find.text(section), findsNothing);
      }
      final why = find.text('Missing sleep details (4)');
      expect(why, findsOneWidget);
      await t.tap(why);
      await t.pumpAndSettle();
      expect(find.text('No hypnogram for this night'), findsOneWidget);
      expect(find.text('No overnight signal lines'), findsOneWidget);
    });

    testWidgets('dates the served night and offers a direct route to tonight', (t) async {
      await tab(t, '2026-05-20', latest: '2026-05-20');
      final locale = MaterialLocalizations.of(t.element(find.byType(SleepDetail)));
      expect(find.text(locale.formatMediumDate(DateTime(2026, 5, 20))), findsOneWidget);
      expect(find.text('Go to tonight’s plan'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await tab(t, '2026-05-19', latest: '2026-05-20');
      expect(find.text('Go to tonight’s plan'), findsNothing);
    });

    testWidgets('keeps the plan on a held-over night it opened on',
        (t) async {
      await tab(t, '2026-05-20', latest: '2026-05-20');
      expect(find.text('the sleep plan'), findsOneWidget);
    });

    testWidgets('drops the plan under a past night, keeps the links',
        (t) async {
      await tab(t, '2026-05-20');
      expect(find.text('the sleep plan'), findsNothing);
      expect(find.text('alarm and body clock'), findsOneWidget);
    });
  });

  group('correctedSleepWindow', () {
    test('a bedtime moved past midnight stays on the same night', () {
      final (on, off) = correctedSleepWindow(
        DateTime(2026, 3, 1, 23, 50),
        DateTime(2026, 3, 2, 7, 0),
        const TimeOfDay(hour: 0, minute: 20),
        const TimeOfDay(hour: 7, minute: 10),
      );
      expect(on, DateTime(2026, 3, 2, 0, 20));
      expect(off, DateTime(2026, 3, 2, 7, 10));
    });

    test('a bedtime moved back before midnight stays on the same night', () {
      final (on, off) = correctedSleepWindow(
        DateTime(2026, 3, 2, 0, 30),
        DateTime(2026, 3, 2, 7, 0),
        const TimeOfDay(hour: 23, minute: 40),
        const TimeOfDay(hour: 7, minute: 0),
      );
      expect(on, DateTime(2026, 3, 1, 23, 40));
      expect(off, DateTime(2026, 3, 2, 7, 0));
    });

    test('an ordinary correction only moves the clock', () {
      final (on, off) = correctedSleepWindow(
        DateTime(2026, 3, 1, 23, 7),
        DateTime(2026, 3, 2, 7, 5),
        const TimeOfDay(hour: 22, minute: 45),
        const TimeOfDay(hour: 6, minute: 30),
      );
      expect(on, DateTime(2026, 3, 1, 22, 45));
      expect(off, DateTime(2026, 3, 2, 6, 30));
    });

    test('a wake moved far later on a truncated night lands the same day', () {
      final (on, off) = correctedSleepWindow(
        DateTime(2026, 3, 2, 0, 30),
        DateTime(2026, 3, 2, 1, 0),
        const TimeOfDay(hour: 0, minute: 30),
        const TimeOfDay(hour: 13, minute: 30),
      );
      expect(on, DateTime(2026, 3, 2, 0, 30));
      expect(off, DateTime(2026, 3, 2, 13, 30));
    });
  });

  group('a device\'s own staging, beside ours', () {
    Map<String, Object?> deviceNight(String id, String label, String family,
            Map<String, int> minutes) =>
        {
          'device_id': id,
          'label': label,
          'family': family,
          'onset_ts': _onset,
          'wake_ts': _onset + 480 * 60,
          'duration_min': 460,
          'stage_min': minutes,
          'hypnogram': [
            {'t': _onset, 'stage': 'light'},
            {'t': _onset + 3600, 'stage': 'deep'},
            {'t': _onset + 480 * 60, 'stage': 'deep'},
          ],
        };

    testWidgets('a switcher offers OpenStrap and each device; picking one '
        'says whose staging it is and what it cannot report', (t) async {
      await _pump(
        t,
        SleepData(
          day: '2026-05-20',
          night: _night(),
          deviceNights: [
            deviceNight('mb-1', 'Mi Band', 'miband234',
                {'light': 400, 'deep': 60, 'wake': 20}),
            deviceNight('cm-1', 'Colmi ring', 'colmi',
                {'light': 250, 'deep': 100, 'rem': 110, 'wake': 20}),
          ],
        ),
      );
      expect(find.text('OpenStrap'), findsOneWidget);
      expect(find.text('Mi Band'), findsOneWidget);
      expect(find.text('Colmi ring'), findsOneWidget);
      expect(find.textContaining('Staged by'), findsNothing,
          reason: 'ours is the default view');

      await t.tap(find.text('Mi Band'));
      await t.pumpAndSettle();
      expect(find.text('Staged by Mi Band'), findsOneWidget);
      expect(find.textContaining('Deep 1h'), findsOneWidget);
      expect(find.textContaining('does not report REM'), findsOneWidget);

      // The pill row scrolls sideways; bring the last pill into view first.
      await t.ensureVisible(find.text('Colmi ring'));
      await t.pumpAndSettle();
      await t.tap(find.text('Colmi ring'));
      await t.pumpAndSettle();
      expect(find.text('Staged by Colmi ring'), findsOneWidget);
      expect(find.textContaining('does not report'), findsNothing);

      await t.ensureVisible(find.text('OpenStrap'));
      await t.pumpAndSettle();
      await t.tap(find.text('OpenStrap'));
      await t.pumpAndSettle();
      expect(find.textContaining('Staged by'), findsNothing);
    });

    testWidgets('no device night means no switcher', (t) async {
      await _pump(t, SleepData(day: '2026-05-20', night: _night()));
      expect(find.text('OpenStrap'), findsNothing);
    });
  });

  testWidgets("a band that folds REM into light: its light and deep show, "
      "and no REM row of 0", (t) async {
    final n = _night()..['rem_min'] = null;
    n['hypnogram'] = [
      for (final p in n['hypnogram'] as List)
        if ((p as Map)['stage'] != 'rem') p,
    ];
    await _pump(t, SleepData(day: '2026-05-20', night: _night()));
    final light = find.text('Light').evaluate().length;
    final deep = find.text('Deep').evaluate().length;
    await t.pumpWidget(const SizedBox());
    await _pump(t, SleepData(day: '2026-05-20', night: n));
    expect(find.text('Light').evaluate().length, light);
    expect(find.text('Deep').evaluate().length, deep);
    expect(find.text('REM'), findsNothing);
  });

  testWidgets('a night with nothing found offers "I was asleep" at 44 pt',
      (t) async {
    await _pump(t, const SleepData(day: '2026-05-20'));
    expect(find.text('No night to show'), findsOneWidget);
    final b = find.widgetWithText(TextButton, 'I was asleep');
    expect(b, findsOneWidget);
    expect(t.getSize(b).height, greaterThanOrEqualTo(44));
    await t.tap(b);
    await t.pumpAndSettle();
    // The same pickers as "Change the times", seeded on the night before.
    expect(find.text('1/2 · WHEN YOU GOT INTO BED'), findsOneWidget);
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
    expect(find.textContaining('2/2 · WHEN YOU GOT UP'), findsOneWidget);
    expect(find.textContaining('Went to bed'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
  });

  testWidgets('in Garmin mode a night with nothing found points at Garmin Connect',
      (t) async {
    // Preferences persist through the mocked plugin: real async, not the
    // widget test's fake clock.
    await t.runAsync(() => WearablePreferences.instance.setSource(WearableSourceMode.garmin));
    addTearDown(() => t.runAsync(() => WearablePreferences.instance.setSource(WearableSourceMode.whoop)));
    await _pump(t, const SleepData(day: '2026-05-20'));
    expect(find.text('No Garmin sleep data'), findsOneWidget);
    expect(find.text('Garmin Connect'), findsOneWidget);
    expect(find.text('No night to show'), findsNothing);
  });

  testWidgets('in Garmin mode a worn day whose night is still being fetched '
      'says so, and once given up says Garmin sent none (PS-18)', (t) async {
    await t.runAsync(() => WearablePreferences.instance.setSource(WearableSourceMode.garmin));
    addTearDown(() => t.runAsync(() => WearablePreferences.instance.setSource(WearableSourceMode.whoop)));
    addTearDown(() => GarminNightGaps.debugSet(const {}));
    GarminNightGaps.debugSet(const {'2026-05-20': NightGapState.retrying});
    await _pump(t, const SleepData(day: '2026-05-20'));
    expect(find.text('Night not at Garmin yet'), findsOneWidget);
    expect(find.textContaining('tries again on its own'), findsOneWidget);
    expect(find.text('No Garmin sleep data'), findsNothing);

    GarminNightGaps.debugSet(const {'2026-05-20': NightGapState.exhausted});
    await _pump(t, const SleepData(day: '2026-05-21'));
    await _pump(t, const SleepData(day: '2026-05-20'));
    expect(find.text('No night data from Garmin'), findsOneWidget);
    expect(find.text('Night not at Garmin yet'), findsNothing);
  });

  testWidgets('in Garmin mode the missing-night cards in German (PS-18)',
      (t) async {
    await t.runAsync(() => WearablePreferences.instance.setSource(WearableSourceMode.garmin));
    addTearDown(() => t.runAsync(() => WearablePreferences.instance.setSource(WearableSourceMode.whoop)));
    addTearDown(() => GarminNightGaps.debugSet(const {}));
    final de = lookupAppLocalizations(const Locale('de'));
    Future<void> pump(String day) async {
      t.view.physicalSize = const Size(390 * 3, 2400 * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        key: ValueKey(day),
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildTheme(Brightness.light),
        home: SleepDetail(data: SleepData(day: day)),
      ));
      await t.pumpAndSettle();
    }

    GarminNightGaps.debugSet(const {
      '2026-05-20': NightGapState.retrying,
      '2026-05-21': NightGapState.exhausted,
    });
    await pump('2026-05-20');
    expect(find.text(de.garminNightGapRetryingTitle), findsOneWidget);
    expect(find.text(de.garminNightGapRetryingBody), findsOneWidget);
    await pump('2026-05-21');
    expect(find.text(de.garminNightGapExhaustedTitle), findsOneWidget);
    expect(find.text(de.garminNightGapExhaustedBody), findsOneWidget);
    expect(find.text(de.garminNightGapRetryingTitle), findsNothing);
  });

  testWidgets('the wake-time shortcut opens just the wake picker', (t) async {
    await _pump(t, SleepData(day: '2026-05-20', night: _night()));
    await t.tap(find.text('Got up'));
    await t.pumpAndSettle();
    expect(find.text('WHEN YOU GOT UP'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(find.text('WHEN YOU GOT INTO BED'), findsNothing);
  });

  testWidgets('a night marked not sleep offers undo, not "I was asleep"',
      (t) async {
    await _pump(t, const SleepData(
        day: '2026-05-20', night: {'sleep_source': 'rejected'}));
    expect(find.text('Marked as not sleep'), findsOneWidget);
    expect(find.text('I was asleep'), findsNothing);
  });
}

/// `getToday` holding the 2026-05-20 night over while TODAY's own night is
/// still draining (#638): both nights are in the payload at once.
class _ProvisionalRepo extends _HeldOverRepo {
  @override
  Future<Map<String, dynamic>> getToday() async => {
        'status': {
          'today_day': '2026-05-22',
          'showing_prior_overnight': true,
          'overnight_day': '2026-05-20',
          'recovery_state': 'night_in_progress',
        },
        'sleep_provisional': {
          'duration_min': {
            'value': 360,
            'confidence': .8,
            'tier': 'ESTIMATE',
            'unit': 'min',
          },
          'provisional': true,
        },
      };
}

/// `getToday` holding the 2026-05-20 night over, with older nights on disk.
class _HeldOverRepo extends LocalRepository {
  @override
  Future<Map<String, dynamic>> getToday() async => {
        'status': {
          'today_day': '2026-05-22',
          'showing_prior_overnight': true,
          'overnight_day': '2026-05-20',
        },
      };

  @override
  Future<List<String>> availableDays() async =>
      ['2026-05-22', '2026-05-20', '2026-05-19'];

  @override
  Future<Map<String, dynamic>> getDaySleepV2(String date) async => {};

  @override
  Future<Map<String, dynamic>> getDayTimeline(String date) async => {};

  @override
  Future<Map<String, dynamic>> getInsights() async => {};

  @override
  Future<Map<String, dynamic>> getChart(String metric,
          {int? from, int? to, Set<String> signals = const {}}) async =>
      {};

  @override
  Future<List<Map<String, dynamic>>> sleepWindows(
          {int days = 60, String? before}) async =>
      [];
}
