import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/nutrition_store.dart';
import 'package:openstrap_edge/ui2/screens/nutrition_overview.dart';
import 'package:openstrap_edge/ui2/screens/statistics_screen.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

import 'support/bundled_fonts.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';

class _Week extends GuideFakeRepo {
  @override
  Future<Map<String, dynamic>> getChart(
    String metric, {
    int? from,
    int? to,
    Set<String> signals = const {},
  }) async {
    final today = DateTime.parse(todayLabel());
    int stamp(int ago) =>
        DateTime(
          today.year,
          today.month,
          today.day - ago,
          12,
        ).millisecondsSinceEpoch ~/
        1000;
    return {
      'points': [
        if (metric == 'steps') ...[
          {'t': stamp(5), 'v': 0},
          {'t': stamp(3), 'v': 450},
          {'t': stamp(0), 'v': 800},
        ],
      ],
    };
  }
}

Finder _key(String id) => find.byKey(ValueKey(id));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadFonts();
    await r2OpenDb('nutrition_statistics_layout.db');
  });
  tearDownAll(LocalDb.close);

  for (final brightness in Brightness.values) {
    testWidgets(
      'Page fade respects system contrast and insets in $brightness',
      (t) async {
        final p = P(brightness == Brightness.dark);
        for (final contrast in [false, true]) {
          await t.pumpWidget(
            MaterialApp(
              theme: buildTheme(brightness),
              home: MediaQuery(
                data: MediaQueryData(
                  highContrast: contrast,
                  padding: const EdgeInsets.only(top: 54),
                ),
                child: const StudioFade.safe(
                  accent: C.domSleep,
                  child: SizedBox.expand(key: ValueKey('page-content')),
                ),
              ),
            ),
          );
          final box = find.descendant(
            of: find.byType(StudioFade),
            matching: find.byType(DecoratedBox),
          );
          expect(t.getTopLeft(box).dy, 0);
          expect(t.getTopLeft(_key('page-content')).dy, 54);
          final gradient =
              (t.widget<DecoratedBox>(box).decoration as BoxDecoration).gradient
                  as RadialGradient;
          expect(gradient.colors.last, p.bg);
          expect(gradient.colors.first, contrast ? p.bg :
              Color.alphaBlend(C.domSleep.withValues(alpha: .67), p.bg));
          expect(
            P.contrast(p.ink, gradient.colors.first),
            greaterThanOrEqualTo(4.5),
          );
        }
      },
    );
  }

  for (final (scale, brightness) in [
    (1.0, Brightness.dark),
    (2.0, Brightness.light),
  ]) {
    testWidgets(
      'Nutrient tiles preserve zero, lower bounds and absent salt at ${scale}x',
      (t) async {
        var edited = false;
        await pumpLiveGuideApp(
          t,
          textScale: scale,
          brightness: brightness,
          locale: const Locale('de'),
          size: const Size(375, 812),
          home: Scaffold(
            body: SingleChildScrollView(
              child: NutrientOverview(
                entries: [
                  FoodEntry(
                    id: 'a',
                    date: todayLabel(),
                    meal: 'lunch',
                    label: 'A',
                    sugarG: 0,
                    fibreG: 4.5,
                  ),
                  FoodEntry(
                    id: 'b',
                    date: todayLabel(),
                    meal: 'lunch',
                    label: 'B',
                    sugarG: 0,
                  ),
                ],
                selected: {
                  ExtraNutrient.sugar,
                  ExtraNutrient.fibre,
                  ExtraNutrient.salt,
                },
                onEdit: () => edited = true,
              ),
            ),
          ),
        );
        final sugar = t.getRect(_key('nutrient-sugar'));
        final fibre = t.getRect(_key('nutrient-fibre'));
        if (scale == 1) {
          expect(sugar.top, fibre.top);
          expect(sugar.right, lessThan(fibre.left));
        } else {
          expect(sugar.bottom, lessThan(fibre.top));
        }
        expect(find.text('0 g'), findsOneWidget);
        expect(find.text('≥ 4,5 g'), findsOneWidget);
        expect(find.bySemanticsLabel('Salz, Keine Angabe'), findsOneWidget);
        final edit = find.text('Tagesübersicht anpassen');
        await Scrollable.ensureVisible(t.element(edit), alignment: .5);
        await t.pump();
        await t.tap(edit.hitTestable());
        expect(edited, isTrue);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'Statistics controls, daily buckets and period change at ${scale}x',
      (t) async {
        var sleep = false;
        await pumpLiveGuideApp(
          t,
          repo: _Week(),
          textScale: scale,
          brightness: brightness,
          locale: const Locale('de'),
          size: const Size(375, 812),
          home: Scaffold(
            body: StatisticsScreen(
              onSleep: () => sleep = true,
              onHealth: () {},
            ),
          ),
        );

        Future<void> tap(Finder f) async {
          await t.tap(f.hitTestable());
          await settleLiveGuide(t);
        }

        void expectFade(Color tone, double origin) {
          final fade = t.widget<StudioFade>(find.byType(StudioFade));
          expect(fade.accent, tone);
          expect(fade.origin, origin);
        }

        expectFade(C.domMove, -.63);
        await tap(_key('open-sleep'));
        expect(sleep, isTrue);
        await tap(find.text('Ernährung'));
        expectFade(C.domFood, 0);
        // The header carries a third link (Monate & Jahre) since the long-term
        // rollups landed; at 2.0x that puts the food card past the lazily built
        // part of the page. Read the weight card where it is, scroll the food
        // card in as a user would, compare both in page coordinates, then go
        // back to the top for the period controls.
        final page = t.state<ScrollableState>(find
            .byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down)
            .first);
        double pageY(Finder f) => t.getTopLeft(f).dy + page.position.pixels;
        final weightY = pageY(_key('stats-weight_trend_kg'));
        await t.scrollUntilVisible(_key('stats-food_kcal'), 200,
            scrollable: find.byWidget(page.widget));
        await settleLiveGuide(t);
        expect(weightY, lessThan(pageY(_key('stats-food_kcal'))));
        expect(
          find.descendant(
            of: _key('stats-food_kcal'),
            matching: find.text('Mahlzeit eintragen'),
          ),
          findsOneWidget,
        );
        page.position.jumpTo(0);
        await settleLiveGuide(t);
        await tap(find.text('Cardio'));
        expectFade(C.cardio, .63);
        final steps = _key('stats-steps');
        final frame = find.descendant(
          of: steps,
          matching: find.byType(ChartFrame),
        );
        final week = t.widget<ChartFrame>(frame);
        expect(week.series, [null, 0, null, 450, null, null, 800]);
        expect(week.yAxis!.min, 0);
        expect(week.xLabels, hasLength(scale == 1 ? 7 : 2));
        final scrubber = find.descendant(
          of: steps,
          matching: find.byType(Scrubber),
        );
        final plot = t.getRect(scrubber);
        await t.tapAt(Offset(plot.left + plot.width * 1.1 / 7, plot.center.dy));
        await t.pump();
        expect(
          find.descendant(of: steps, matching: find.textContaining(' · 0')),
          findsOneWidget,
        );
        await t.tapAt(Offset(plot.left + plot.width * 2.1 / 7, plot.center.dy));
        await t.pump();
        expect(
          find.descendant(of: steps, matching: find.textContaining(' · —')),
          findsOneWidget,
        );
        await tap(_key('stats-period'));
        await tap(find.text('30 Tage'));
        expect(t.widget<ChartFrame>(frame).series, hasLength(30));
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
}
