import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/screens/statistics_screen.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_model.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_screen.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_source.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

const _today = '2026-12-17';

class _Fake implements TrendsSource {
  _Fake(this.data, {this.fail = false});
  final Map<String, Map<String, double>> data;
  final bool fail;
  int loads = 0;
  @override
  Future<TrendData> load(String today) async {
    loads++;
    if (fail) throw StateError('db closed');
    return TrendData(today, data);
  }
}

/// [days] of every metric, ending today, with an HRV step half-way.
Map<String, Map<String, double>> _history(int days) {
  final r = math.Random(7);
  final out = {for (final m in TrendMetric.values) m.key: <String, double>{}};
  for (var i = 0; i < days; i++) {
    final d = dayLabelBefore(_today, i)!;
    out['rmssd']![d] = (i < days / 2 ? 60 : 45) + r.nextDouble() * 4;
    out['rhr']![d] = 52 + r.nextDouble() * 3;
    out['tst_min']![d] = 420 + r.nextDouble() * 40;
    out['readiness']![d] = 50 + r.nextDouble() * 40;
    out['strain']![d] = 8 + r.nextDouble() * 8;
  }
  return out;
}

/// What a Garmin ingest stores: dates and directions, no levels.
Map<String, dynamic> _insights() => {
  'latest_date': _today,
  'change_points': {
    'rhr': [
      {'date': dayLabelBefore(_today, 3), 'direction': 1, 'stat': 5.2},
    ],
    // Far outside every range: never listed.
    'hrv': [
      {'date': '2019-05-01', 'direction': -1, 'stat': 4.0},
    ],
    'sleep_hours': <Object>[],
    'strain': <Object>[],
  },
};

Widget _app(
  Widget child, {
  Brightness brightness = Brightness.light,
  double textScale = 1,
  bool reduceMotion = false,
  Locale locale = const Locale('de'),
}) => MaterialApp(
  theme: buildTheme(brightness),
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (c, w) => MediaQuery(
    data: MediaQuery.of(c).copyWith(
      textScaler: TextScaler.linear(textScale),
      disableAnimations: reduceMotion,
    ),
    child: w!,
  ),
  home: Scaffold(body: child),
);

Finder _k(String id) => find.byKey(ValueKey(id));

Future<void> _scrollTo(WidgetTester t, String id) async {
  await t.scrollUntilVisible(_k(id), 300, scrollable: find.byType(Scrollable).first);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('shows a loading state, then the cards', (t) async {
    await t.pumpWidget(_app(TrendsScreen(today: _today, source: _Fake(_history(800)))));
    expect(_k('trends-loading'), findsOneWidget);
    await t.pumpAndSettle();
    expect(_k('trends-loading'), findsNothing);
    expect(_k('trend-hrv'), findsOneWidget);
  });

  for (final days in trendRanges) {
    testWidgets('range $days d renders every metric with an average and a delta', (t) async {
      await t.pumpWidget(_app(TrendsScreen(today: _today, initialDays: days, source: _Fake(_history(800)))));
      await t.pumpAndSettle();
      expect(_k('trends-$days'), findsOneWidget);
      for (final m in TrendMetric.values) {
        await _scrollTo(t, 'avg-${m.name}');
        final avg = t.widget<Text>(_k('avg-${m.name}')).data!;
        expect(avg, startsWith('Durchschnitt '));
        expect(avg, isNot(contains('—')));
        final delta = t.widget<Text>(_k('delta-${m.name}')).data!;
        expect(delta, contains('ggü. den $days Tagen davor'));
      }
      await _scrollTo(t, 'trend-week');
      if (days >= 30) await _scrollTo(t, 'trend-shifts');
      expect(t.takeException(), isNull);
    });

    testWidgets('range $days d with no data in the window abstains', (t) async {
      // Data exists, but only far outside every range: each card is empty,
      // averages read "—", deltas abstain.
      final old = {
        for (final m in TrendMetric.values) m.key: {'2020-01-01': 50.0},
      };
      await t.pumpWidget(_app(TrendsScreen(today: _today, initialDays: days, source: _Fake(old))));
      await t.pumpAndSettle();
      for (final m in TrendMetric.values) {
        await _scrollTo(t, 'avg-${m.name}');
        expect(t.widget<Text>(_k('avg-${m.name}')).data, 'Durchschnitt —');
        expect(
          t.widget<Text>(_k('delta-${m.name}')).data,
          'Zu wenige Tage für einen Vergleich mit dem Zeitraum davor',
        );
        expect(_k('empty-${m.name}'), findsOneWidget);
      }
      await _scrollTo(t, 'empty-scatter');
    });
  }

  testWidgets('switching the range re-aggregates without reloading', (t) async {
    final src = _Fake(_history(800));
    await t.pumpWidget(_app(TrendsScreen(today: _today, source: src)));
    await t.pumpAndSettle();
    expect(_k('trends-30'), findsOneWidget);
    await t.tap(find.text('365 Tage'));
    await t.pumpAndSettle();
    expect(_k('trends-365'), findsOneWidget);
    await t.tap(find.text('7 Tage'));
    await t.pumpAndSettle();
    expect(_k('trends-7'), findsOneWidget);
    expect(src.loads, 1);
  });

  testWidgets('no data at all shows the empty state', (t) async {
    await t.pumpWidget(_app(TrendsScreen(today: _today, source: _Fake(const {}))));
    await t.pumpAndSettle();
    expect(_k('trends-empty'), findsOneWidget);
    expect(find.text('Noch keine Trends'), findsOneWidget);
    // Source-neutral: a band-only user is not sent to Garmin Connect.
    expect(find.textContaining('Garmin'), findsNothing);
  });

  testWidgets('a failed read offers a retry that reloads', (t) async {
    final src = _Fake(const {}, fail: true);
    await t.pumpWidget(_app(TrendsScreen(today: _today, source: src)));
    await t.pumpAndSettle();
    expect(_k('trends-error'), findsOneWidget);
    await t.tap(find.text('Erneut laden'));
    await t.pumpAndSettle();
    expect(src.loads, 2);
  });

  testWidgets('tapping the chart reads that day\'s value', (t) async {
    await t.pumpWidget(_app(TrendsScreen(today: _today, initialDays: 7, source: _Fake(_history(800)))));
    await t.pumpAndSettle();
    final scrub = find.descendant(of: _k('trend-rhr'), matching: find.byType(Scrubber));
    await t.scrollUntilVisible(scrub, 300, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    final before = t.widget<ChartFrame>(
      find.descendant(of: _k('trend-rhr'), matching: find.byType(ChartFrame)),
    ).selectedReading;
    final box = t.getRect(scrub);
    await t.tapAt(Offset(box.left + 2, box.center.dy));
    await t.pumpAndSettle();
    final after = t.widget<ChartFrame>(
      find.descendant(of: _k('trend-rhr'), matching: find.byType(ChartFrame)),
    ).selectedReading!;
    expect(after, isNot(before));
    expect(after, contains('bpm'));
  });

  testWidgets('external change points replace the local detector', (t) async {
    await t.pumpWidget(_app(TrendsScreen(
      today: _today,
      initialDays: 7,
      source: _Fake(_history(800)),
      changePoints: StoredChangePoints(read: () async => _insights()),
    )));
    await t.pumpAndSettle();
    await _scrollTo(t, 'trend-shifts');
    // Levels come from the stored series around the stored date.
    expect(find.textContaining(RegExp(r'Ruhepuls hat sich ab .* von \d+ bpm auf \d+ bpm')), findsOneWidget);
    expect(find.textContaining('HRV'), findsWidgets);
    expect(find.textContaining('HRV hat sich'), findsNothing);
  });

  testWidgets('no stored insights keep the local detector and hide the 7-day shift card', (t) async {
    await t.pumpWidget(_app(TrendsScreen(
      today: _today,
      initialDays: 7,
      source: _Fake(_history(800)),
      changePoints: StoredChangePoints(read: () async => null),
    )));
    await t.pumpAndSettle();
    await _scrollTo(t, 'trend-week');
    expect(_k('trend-shifts'), findsNothing);
  });

  testWidgets('the selected day defaults to the last day with a value', (t) async {
    await t.pumpWidget(_app(TrendsScreen(today: _today, initialDays: 7, source: _Fake(_history(800)))));
    await t.pumpAndSettle();
    await _scrollTo(t, 'trend-strain');
    final c = t.element(_k('trend-strain'));
    final yesterday = MaterialLocalizations.of(c).formatShortDate(DateTime(2026, 12, 16));
    final reading = t.widget<ChartFrame>(
      find.descendant(of: _k('trend-strain'), matching: find.byType(ChartFrame)),
    ).selectedReading!;
    // Today's strain is still running, so yesterday is the last value.
    expect(reading, startsWith(yesterday));
    expect(reading, isNot(contains('—')));
  });

  testWidgets('training and nutrition statistics stay reachable', (t) async {
    await t.pumpWidget(_app(TrendsScreen(today: _today, source: _Fake(_history(60)))));
    await t.pumpAndSettle();
    await _scrollTo(t, 'open-statistics');
    expect(find.text('Training & Ernährung im Detail'), findsOneWidget);
    await t.tap(_k('open-statistics'));
    await t.pump();
    await t.pump(Motion.slow);
    expect(find.byType(StatisticsScreen), findsOneWidget);
  });

  testWidgets('dark mode, large text and reduced motion lay out cleanly', (t) async {
    await t.pumpWidget(_app(
      TrendsScreen(today: _today, initialDays: 365, source: _Fake(_history(1100))),
      brightness: Brightness.dark,
      textScale: 2,
      reduceMotion: true,
      locale: const Locale('en'),
    ));
    await t.pumpAndSettle();
    for (final id in ['trend-hrv', 'trend-scatter', 'trend-week', 'trend-shifts']) {
      await _scrollTo(t, id);
    }
    expect(t.takeException(), isNull);
  });
}
