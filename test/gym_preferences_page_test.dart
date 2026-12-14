import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/nutrition_store.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/activity/catalogue.dart';
import 'package:openstrap_edge/ui2/activity/growth_cycle.dart';
import 'package:openstrap_edge/ui2/activity/growth_cycle_page.dart';
import 'package:openstrap_edge/ui2/activity/growth_plan.dart';
import 'package:openstrap_edge/ui2/activity/growth_review.dart';
import 'package:openstrap_edge/ui2/activity/live.dart';
import 'package:openstrap_edge/ui2/activity/muscle_soreness.dart';
import 'package:openstrap_edge/ui2/activity/setup.dart';
import 'package:openstrap_edge/ui2/activity/soreness_sheet.dart';
import 'package:openstrap_edge/ui2/activity/strength_agenda.dart';
import 'package:openstrap_edge/ui2/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bundled_fonts.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester t, Finder finder) async {
  await Scrollable.ensureVisible(t.element(finder), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(finder.hitTestable());
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Future<void> _pump(WidgetTester t, Widget home, bool de, double scale) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(375, 812);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: Locale(de ? 'de' : 'en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildTheme(
        Brightness.light,
      ).copyWith(platform: TargetPlatform.iOS),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: home,
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.reload();
  });

  for (final de in [true, false]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'personal plan previews, discards, applies and undoes de=$de scale=$scale',
        (t) async {
          await _pump(
            t,
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => GrowthCyclePage(
                        days: 2,
                        focus: GymFocus.balanced,
                        history: const {},
                        load: (_) async => const GrowthCycle([], {}),
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
            de,
            scale,
          );
          await _tap(t, find.text('Open'));
          for (final (group, value) in [
            ('posture', 'WorkPosture.standing'),
            ('activity', 'DailyActivity.strenuous'),
            ('gear', 'GymGear.bench'),
            ('area', 'MuscleArea.biceps'),
            ('exclude', 'leg_press'),
          ]) {
            await _tap(t, _key('gym-$group'));
            await _tap(t, _key('gym-$group-$value'));
          }
          await _tap(t, _key('gym-coach'));
          final field = _key('gym-wish');
          await t.ensureVisible(field);
          await t.enterText(field, '20 min');
          await t.pumpAndSettle();
          expect(
            find.text(
              de
                  ? 'Wähle die Umsetzung unten.'
                  : 'Choose how to apply it below.',
            ),
            findsOneWidget,
          );
          await _tap(
            t,
            find.text(
              de ? 'Nur ein Satz je Übung' : 'Just one set per exercise',
            ),
          );
          final preview = find.text(de ? 'Vorschau' : 'Preview');
          await _tap(t, preview);
          expect(
            find.textContaining(
              de ? 'Fliegende am Kabelzug · Sätze 1' : 'Cable fly · Sets 1',
            ),
            findsOneWidget,
          );
          expect(
            find.textContaining(
              de ? 'Beinpresse · Entfällt' : 'Leg press · Omitted',
            ),
            findsOneWidget,
          );
          expect(find.textContaining('20 min'), findsOneWidget);
          await _tap(
            t,
            find.text(de ? 'Plan beibehalten' : 'Keep current plan'),
          );
          expect(GymProgramStore.read().previous, isNull);
          await _tap(t, preview);
          await _tap(t, _key('cycle-confirm'));
          expect(nextGymPlan({}), ['cable_fly', 'romanian_deadlift']);
          expect(GymProgramStore.read().current.preferences.wish, '20 min');
          await _tap(t, find.text('Open'));
          await _tap(
            t,
            find.text(de ? 'Änderung zurücknehmen' : 'Undo change'),
          );
          await _tap(t, _key('cycle-confirm'));
          expect(nextGymPlan({}), gymA);
          expect(GymProgramStore.read().current.preferences.wish, isEmpty);
          expect(GymProgramStore.read().previous, isNull);
        },
      );

      testWidgets(
        'skip wellness, edit later and clear without invented ratings de=$de scale=$scale',
        (t) async {
          final scores = <MuscleArea, int>{};
          final host = ActivityHost(
            loadReview: () async => GrowthReview(
              lifts: const {},
              energy: const NutrientMean(null, 0, 0),
              protein: const NutrientMean(null, 0, 0),
              soreness: MuscleSoreness(scores: {...scores}),
            ),
            saveSoreness: (_, changes) async {
              for (final entry in changes.entries) {
                if (entry.value == null) {
                  scores.remove(entry.key);
                } else {
                  scores[entry.key] = entry.value!;
                }
              }
            },
          );
          await _pump(
            t,
            ActivitySetup(
              activityByName('weight_training')!,
              openGuided: true,
              host: host,
            ),
            de,
            scale,
          );
          final open = find.text(
            de ? 'Muskelkater heute' : 'Muscle soreness today',
          );
          Map<String, int> targets() =>
              t.widget<StrengthAgenda>(find.byType(StrengthAgenda)).targets;
          final before = targets();
          await _tap(t, open);
          await _tap(t, _key('checkin-wellness'));
          await _tap(t, _key('checkin-tired'));
          await _tap(t, _key('checkin-skip'));
          expect(scores, isEmpty);
          expect(targets(), before);
          await _tap(t, open);
          await _tap(t, _key('checkin-wellness'));
          await _tap(t, _key('checkin-tired'));
          await _tap(t, find.byType(FilledButton));
          expect(scores, isEmpty);
          expect(targets()['bench_press'], before['bench_press']! - 1);
          await _tap(t, open);
          await _tap(t, _key('checkin-wellness'));
          await _tap(t, _key('checkin-tired'));
          await _tap(t, _key('chest'));
          await _tap(t, find.widgetWithText(ChoiceChip, '9 / 10'));
          await _tap(t, find.byType(FilledButton));
          expect(scores, {MuscleArea.chest: 9});
          expect(targets()['bench_press'], 0);
          expect(targets()['leg_press'], before['leg_press']);
          expect(find.byType(SorenessSheet), findsNothing);
          await t.pumpWidget(const SizedBox());
        },
      );
    }
  }
}
