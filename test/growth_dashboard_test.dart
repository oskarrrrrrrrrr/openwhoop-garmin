import 'package:flutter/material.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'package:openstrap_edge/ui2/screens/readiness_detail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/nutrition_store.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/grammar.dart' show Surface;
import 'package:openstrap_edge/ui2/activity/setup.dart';
import 'package:openstrap_edge/ui2/screens/growth_dashboard.dart';
import 'package:openstrap_edge/ui2/screens/nutrition_screen.dart';
import 'support/live_guide_harness.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb, r2OpenTab, r2Tab;

class _History extends GuideFakeRepo {
  final prior = dayLabelBefore(todayLabel(), 4)!;

  @override
  Future<List<String>> availableDays() async => [todayLabel(), prior];

  @override
  Future<Map<String, dynamic>> getDayOverview(String date) async =>
      {'readiness': date == prior ? 46 : 72};
}

void main() {
  setUpAll(() => r2OpenDb('growth_dashboard_test.db'));
  tearDownAll(LocalDb.close);
  testWidgets('month selection shows the day in place and recovery switches back', (t) async {
    final repo = _History();
    final app = await pumpLiveGuideApp(t, repo: repo, locale: const Locale('en'));
    try {
      Finder key(String id) => find.byKey(ValueKey(id));
      await t.tap(key('calendar-toggle'));
      await settleLiveGuide(t);
      final previous = key('calendar-day-${repo.prior}');
      if (previous.evaluate().isEmpty) {
        await t.tap(key('calendar-month--1'));
        await settleLiveGuide(t);
      }
      await t.tap(previous.hitTestable());
      await settleLiveGuide(t, frames: 20);
      // Today itself switches to the picked day; no band page is pushed.
      expect(find.byType(HomeScreen), findsNothing);
      expect(t.widget<RingTrio>(find.byType(RingTrio)).d.dayId, repo.prior);
      expect(t.widget<RingTrio>(find.byType(RingTrio)).d.readiness.value, 46);
      final recovery = key('today-ring-recovery');
      await Scrollable.ensureVisible(t.element(recovery), alignment: .5);
      await settleLiveGuide(t);
      await t.tap(recovery.hitTestable());
      await settleLiveGuide(t, frames: 20);
      expect(find.byType(ReadinessDetail), findsOneWidget);
      expect(find.text('46'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Next day'));
      await settleLiveGuide(t);
      expect(find.text('72'), findsOneWidget);
      expect(find.text('46'), findsNothing);
    } finally {
      await t.pumpWidget(const SizedBox());
      app.dispose();
    }
  });

  testWidgets('Home opens Smart Search directly and cancellation leaves no entry',(t)async{
    final app=await pumpLiveGuideApp(t,locale:const Locale('de'),size:const Size(390,844));
    try {
      final db=await t.runAsync(()=>LocalDb.instance);
      final before=await t.runAsync(()=>NutritionDb.entriesForDay(db!,todayLabel()));
      await t.tap(find.text('Eintragen').first.hitTestable());
      await settleLiveGuide(t);
      expect(find.text('Zuletzt'),findsOneWidget);
      app.navigator.pop();
      await settleLiveGuide(t);
      expect((await t.runAsync(()=>NutritionDb.entriesForDay(db!,todayLabel())))!.length,before!.length);
    } finally {await t.pumpWidget(const SizedBox());app.dispose();}
  },variant:TargetPlatformVariant.only(TargetPlatform.iOS));
  testWidgets(
    'one short touch in the middle of the Today food card opens Nutrition',
    (t) async {
      await pumpLiveGuideApp(t, locale: const Locale('de'), size: const Size(402, 874));
      // The three rings sit above the fold now, as on WHOOP's Home; the food
      // card is one scroll down.
      final foodCard = find.widgetWithText(Surface, 'Ernährung');
      await t.scrollUntilVisible(foodCard, 250,
          scrollable: find.bySubtype<Scrollable>().first);
      await Scrollable.ensureVisible(t.element(foodCard), alignment: .5);
      await settleLiveGuide(t);
      expect(foodCard.hitTestable(), findsOneWidget);
      final press = await t.startGesture(t.getCenter(foodCard));
      await t.pump(const Duration(milliseconds: 50));
      await press.up();
      await settleLiveGuide(t);
      expect(find.byType(NutritionScreen), findsOneWidget);
      // Every meal slot is on Today with its own add row (MCI layout).
      expect(find.text('Frühstück').hitTestable(), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  testWidgets(
    'dashboard opens the guided plan and food tab on a German phone',
    (t) async {
      final app = await pumpLiveGuideApp(
        t,
        locale: const Locale('de'),
        size: const Size(393, 852),
      );
      try {
        expect(find.byType(GrowthDashboard), findsOneWidget);
        // The list builds lazily, and pending detected activities sit above
        // the plan since they moved onto Today: scroll to it.
        await t.scrollUntilVisible(find.text('Einheit ansehen'), 200,
            scrollable: find.byWidgetPredicate((w) =>
                w is Scrollable && w.axisDirection == AxisDirection.down).first);
        await t.ensureVisible(find.text('Einheit ansehen'));
        await settleLiveGuide(t);
        expect(find.text('Einheit ansehen').hitTestable(), findsOneWidget);
        Prefs.setBool('gym.guided', false);
        await t.tap(find.text('Einheit ansehen'));
        await settleLiveGuide(t);
        expect(find.byType(ActivitySetup), findsOneWidget);
        expect(find.text('Training starten').hitTestable(), findsOneWidget);
        await t.binding.handlePopRoute();
        await settleLiveGuide(t);
        // PS-04: Nutrition left the dock; open it the way the app does.
        await r2OpenTab(t, 4);
        expect(find.byType(NutritionScreen), findsOneWidget);
        await t.runAsync(
          () async => NutritionDb.put(
            await LocalDb.instance,
            FoodEntry(
              id: 'fixture',
              date: todayLabel(),
              meal: 'breakfast',
              label: 'Fixture',
              kcal: 320,
              proteinG: 25,
            ),
          ),
        );
        await t.tap(r2Tab(0));
        await settleLiveGuide(t);
        expect(find.byType(GrowthDashboard), findsOneWidget);
        expect(find.text('25 g'), findsOneWidget);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
  );
}
