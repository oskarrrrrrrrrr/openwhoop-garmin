// PS-07: the Trends HRV card draws Garmin's own balanced range when one is
// stored for the visible range, and keeps the local 4-week range otherwise.
// Synthetic data only.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_model.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_screen.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_source.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

const _today = '2026-12-17';

class _Source implements TrendsSource {
  @override
  Future<TrendData> load(String today) async {
    final out = {for (final m in TrendMetric.values) m.key: <String, double>{}};
    for (var i = 0; i < 120; i++) {
      final d = dayLabelBefore(_today, i)!;
      out['rmssd']![d] = 50.0 + (i % 7);
      out['rhr']![d] = 52.0 + (i % 3);
      out['tst_min']![d] = 430.0;
      out['readiness']![d] = 60.0;
      out['strain']![d] = 10.0;
    }
    return TrendData(today, out);
  }
}

class _Bands implements HrvStatusBandSource {
  const _Bands(this.days);
  final int days;
  @override
  Future<Map<String, NormalBand>> bands(String from, String to) async => {
        for (var i = 0; i < days; i++)
          dayLabelBefore(_today, i)!: const NormalBand(52.5, 7.5),
      };
}

Widget _app(Widget child) => MaterialApp(
      theme: buildTheme(Brightness.light),
      locale: const Locale('de'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

Future<void> _toHrv(WidgetTester t) async {
  await t.scrollUntilVisible(find.byKey(const ValueKey('avg-hrv')), 300,
      scrollable: find.byType(Scrollable).first);
  await t.pumpAndSettle();
}

void main() {
  testWidgets("Garmin's band replaces the local range and says so", (t) async {
    await t.pumpWidget(_app(TrendsScreen(
      today: _today,
      source: _Source(),
      hrvStatusBand: const _Bands(30),
    )));
    await t.pumpAndSettle();
    await _toHrv(t);
    expect(find.textContaining('Garmins ausgeglichener Bereich'),
        findsOneWidget);
    expect(find.textContaining('in den letzten 4 Wochen normal'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('no Garmin band in range keeps the local 4-week range',
      (t) async {
    await t.pumpWidget(_app(TrendsScreen(
      today: _today,
      source: _Source(),
      hrvStatusBand: const _Bands(0),
    )));
    await t.pumpAndSettle();
    await _toHrv(t);
    expect(find.textContaining('in den letzten 4 Wochen normal'),
        findsOneWidget);
    expect(find.textContaining('Garmins ausgeglichener Bereich'), findsNothing);
  });

  test('StoredHrvStatusBands is a HrvStatusBandSource', () {
    expect(const StoredHrvStatusBands(), isA<HrvStatusBandSource>());
  });
}
