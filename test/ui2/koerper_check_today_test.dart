// Körper-Check on Today: the shell's loader hands the verdict to the page
// and re-reads it after a sync (AppState.insightsRevision), like the rest of
// Today. Synthetic data only.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/state/app_state.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_loader.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_view_data.dart';
import 'package:provider/provider.dart';

KoerperCheckViewData _data(KoerperLightView light) => KoerperCheckViewData(
      date: '2026-12-14',
      light: light,
      signals: const [],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('loads once, then re-reads when a sync bumps the revision',
      (t) async {
    final app = AppState.forTesting();
    addTearDown(app.dispose);
    var loads = 0;
    var next = KoerperLightView.green;
    final seen = <KoerperLightView?>[];
    await t.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: KoerperCheckToday(
        load: () async {
          loads++;
          return _data(next);
        },
        builder: (_, d) {
          seen.add(d?.light);
          return const SizedBox();
        },
      ),
    ));
    await t.pump();
    expect(loads, 1);
    expect(seen.last, KoerperLightView.green);

    next = KoerperLightView.red;
    app.bumpInsights(); // what every Garmin sync does
    await t.pump();
    await t.pump();
    expect(loads, 2);
    expect(seen.last, KoerperLightView.red);
  });

  testWidgets('no verdict (no Garmin history) hands null on', (t) async {
    final app = AppState.forTesting();
    addTearDown(app.dispose);
    KoerperCheckViewData? got = _data(KoerperLightView.green);
    await t.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: KoerperCheckToday(
        load: () async => null,
        builder: (_, d) {
          got = d;
          return const SizedBox();
        },
      ),
    ));
    await t.pump();
    expect(got, isNull);
  });
}
