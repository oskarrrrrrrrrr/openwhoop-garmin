import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/activity/catalogue.dart';
import 'package:openstrap_edge/ui2/activity/growth_cycle.dart';
import 'package:openstrap_edge/ui2/activity/growth_plan.dart';
import 'package:openstrap_edge/ui2/activity/growth_week.dart';
import 'package:openstrap_edge/ui2/activity/muscle_soreness.dart';
import 'package:openstrap_edge/ui2/activity/setup.dart';
import 'package:openstrap_edge/ui2/activity/strength_agenda.dart';
import 'package:openstrap_edge/ui2/activity/summary.dart';
import 'package:openstrap_edge/ui2/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'support/failing_preferences_store.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';

Map<String, Object?> _row(DateTime now, int back, String key, int reps) {
  final start =
      DateTime(now.year, now.month, now.day - back).millisecondsSinceEpoch ~/
      1000;
  return {
    'session_id': 'session-$back',
    'session_start': start,
    'session_end': start + 60,
    'exercise_key': key,
    'load_kg': 45.0,
    'reps': reps,
    'rpe': 8,
  };
}

List<Map<String, Object?>> _history(DateTime now) => [
  for (final ago in [1, 8, 15, 22]) ...[
    _row(now, ago, 'bench_press', 10),
    _row(now, ago, 'leg_press', ago > 10 ? 12 : 9),
  ],
];

Future<void> _tap(WidgetTester t, Finder finder) async {
  await Scrollable.ensureVisible(t.element(finder), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(finder.hitTestable());
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 4, 6, 12);
  setUpAll(() async {
    for (final family in {F.head.fontFamily, F.t2.fontFamily}.nonNulls) {
      final loader = FontLoader(family)
        ..addFont(rootBundle.load('assets/fonts/Manrope/Manrope-600.ttf'));
      await loader.load();
    }
    await r2OpenDb('growth_cycle_test.db');
    final db = await LocalDb.instance;
    for (final (i, row) in _history(DateTime.now()).indexed) {
      final id = row['session_id'];
      if (i.isEven) {
        await db.insert('sessions', {
          'id': id,
          'start_ts': row['session_start'],
          'end_ts': row['session_end'],
          'created_at': row['session_start'],
          'status': 'done',
          'type': 'weight_training',
        });
      }
      await db.insert('strength_set', {
        'session_id': id,
        'seq': i,
        'set_index': 1,
        'exercise_key': row['exercise_key'],
        'reps': row['reps'],
        'load_kg': row['load_kg'],
        'rpe': row['rpe'],
      });
    }
  });
  tearDownAll(LocalDb.close);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.reload();
  });

  test(
    'six calendar windows, one night per date, no invented sleep or imported sets',
    () {
      final cycle = GrowthCycle.fromRows(
        now,
        [
          ..._history(now),
          _row(now, 41, 'leg_press', 10),
          _row(now, 42, 'leg_press', 10),
          _row(now, -1, 'leg_press', 10),
          {..._row(now, 1, 'leg_press', 10), 'load_kg': double.nan},
        ],
        strengthDays: {'2026-04-05', '2026-04-04'},
        localSleep: {
          '2026-04-05': 420,
          '2026-04-04': double.nan,
          '2026-04-03': 0,
        },
        imported: {
          '2026-04-05': {'asleepMin': 100},
          '2026-04-04': {'asleepMin': 480},
          '2026-04-03': {'asleepMin': 1441},
          '2026-04-07': {'asleepMin': 390},
        },
      );
      expect(cycle.weeks, hasLength(6));
      expect(cycle.weeks.first.from, dayLabelBefore('2026-04-06', 41));
      expect(cycle.weeks.first.sets, 1);
      expect(cycle.weeks.first.meanMinutes, isNull);
      expect(cycle.weeks.last, (
        from: '2026-03-31',
        through: '2026-04-06',
        loggedDays: 2,
        sets: 2,
        nights: 2,
        whoopNights: 1,
        meanMinutes: 450,
      ));
      for (var i = 1; i < 6; i++) {
        expect(
          dayLabelBefore(cycle.weeks[i].from, 1),
          cycle.weeks[i - 1].through,
        );
      }
    },
  );

  test(
    'a draft needs four comparable visits, persists only after confirmation and undoes once',
    () async {
      final store = GymProgramStore.read();
      final rows = _history(now);
      final thinCycle = GrowthCycle.fromRows(now, rows.take(6).toList());
      // Three visits are too few for a trend: no plateau swap and no
      // decline. The only change left is the set-count rule ("Two shorter
      // logs can inform set counts"): one logged set against a target of
      // three on the last two days.
      expect(thinCycle.changes(store.current, GymFocus.balanced, 2), {
        'bench_press': GymChange.shorter,
        'leg_press': GymChange.shorter,
      });
      final thin = thinCycle.suggest(store.current, GymFocus.balanced, 2);
      expect(thin.swaps, isEmpty);
      expect(thin.reduced, {'bench_press', 'leg_press'});
      final draft = GrowthCycle.fromRows(
        now,
        rows,
      ).suggest(store.current, GymFocus.balanced, 2);
      expect(draft.swaps, {'bench_press'});
      expect(draft.reduced, {'leg_press'});
      expect(nextGymPlan({}), gymA);
      expect(await store.apply(draft), isTrue);
      expect(await store.apply(const GymProgram()), isFalse);
      await Prefs.reload();
      final plan = nextGymPlan({});
      expect(plan, contains('cable_fly'));
      expect(plan, isNot(contains('bench_press')));
      expect(
        nextGymPlan({
          'cable_fly': [LoggedSet('cable_fly', 9, at: now)],
        }),
        gymB,
      );
      final week = prescribeGymWeek(
        const GrowthWeek(0, 7, 0, {}),
        plan,
        GymFocus.balanced,
        2,
      );
      expect(week.limits['leg_press'], 2);
      expect(week.goal[MuscleArea.quads], 5);
      expect(week.limits['cable_fly'], 3);
      expect(await GymProgramStore.read().undo(), isTrue);
      await Prefs.reload();
      expect(nextGymPlan({}), gymA);
      expect(await GymProgramStore.read().undo(), isFalse);
    },
  );

  test('split rotation, cap, rest and volume stay consistent at 2–6 days', () {
    for (final split in GymSplit.values) {
      for (final goal in GymGoal.values) {
        for (var days = 2; days <= 6; days++) {
          final program = GymProgram(
            split: split,
            goal: goal,
            swaps: gymAlternatives.keys.toSet(),
            reduced: const {'leg_press'},
          );
          final a = nextGymPlan({}, program: program);
          final b = nextGymPlan({
            a.first: [LoggedSet(a.first, 10, at: now)],
          }, program: program);
          expect(a.toSet().intersection(b.toSet()), isEmpty);
          expect({...a, ...b}, hasLength(10));
          for (final k in [...a, ...b]) {
            expect(exerciseByKey(k), isNotNull);
            expect(
              program.target(k, GymFocus.balanced, days, easy: true),
              greaterThanOrEqualTo(1),
            );
          }
          final capped = prescribeGymWeek(
            GrowthWeek(days, 1, 0, const {}),
            a,
            GymFocus.chest,
            days,
            program: program,
          );
          expect(activeGymLifts(a, capped, const MuscleSoreness()), isEmpty);
          final normal = prescribeGymWeek(
            const GrowthWeek(0, 7, 0, {}),
            a,
            GymFocus.chest,
            days,
            program: program,
          );
          expect(normal.limits.keys, a);
          expect(
            activeGymLifts(
              a,
              normal,
              const MuscleSoreness(scores: {MuscleArea.chest: 10}),
            ),
            isNot(contains('cable_fly')),
          );
        }
      }
    }
  });

  test(
    'invalid backups and a rejected write cannot activate a partial plan',
    () async {
      SharedPreferences.setMockInitialValues({
        GymProgramStore.key:
            '{"current":{"goal":"lose","split":"pushPull","swaps":["made_up"],"reduced":[]}}',
      });
      await Prefs.reload();
      expect(nextGymPlan({}), gymA);
      final original = SharedPreferencesStorePlatform.instance;
      addTearDown(() => SharedPreferencesStorePlatform.instance = original);
      SharedPreferencesStorePlatform.instance = FailingPreferencesStore(
        original,
        key: GymProgramStore.key,
      );
      expect(
        await GymProgramStore.read().apply(
          const GymProgram(split: GymSplit.upperLower),
        ),
        isFalse,
      );
      await Prefs.reload();
      expect(nextGymPlan({}), gymA);
    },
  );

  test(
    'scheduled training phases last exactly six local weeks and do not stack',
    () async {
      const plan = GymProgram(cycleStart: '2026-03-26');
      expect(
        GymProgram.parse({...plan.toJson(), 'cycleStart': '2026-02-31'}),
        isNull,
      );
      expect(GymProgram.parse({...plan.toJson(), 'cycleStart': 42}), isNull);
      expect(await GymProgramStore.read().apply(plan), isTrue);
      await Prefs.reload();
      final restored = GymProgramStore.read().current;
      for (final (offset, week, sets) in [
        (-1, null, 3),
        (0, 1, 2),
        (6, 1, 2),
        (7, 2, 3),
        (34, 5, 3),
        (35, 6, 2),
        (41, 6, 2),
        (42, null, 3),
      ]) {
        final date = DateTime(2026, 3, 26 + offset);
        expect(restored.cycleWeek(date), week);
        expect(
          restored.target('leg_press', GymFocus.balanced, 2, on: date),
          sets,
        );
        expect(
          restored.target(
            'leg_press',
            GymFocus.balanced,
            2,
            on: date,
            easy: true,
          ),
          2,
        );
        expect(restored.target('leg_press', GymFocus.balanced, 6, on: date), 1);
      }
      expect(await GymProgramStore.read().undo(), isTrue);
      expect(GymProgramStore.read().current.cycleStart, isNull);
    },
  );

  for (final de in [true, false]) {
    testWidgets(
      'setup → six weeks → keep, confirm, undo → agenda, de=$de',
      (t) async {
        await pumpLiveGuideApp(
          t,
          home: ActivitySetup(
            activityByName('weight_training')!,
            openGuided: true,
          ),
          locale: Locale(de ? 'de' : 'en'),
          size: const Size(375, 812),
          textScale: de ? 2 : 1,
        );
        final settings = find.text(de ? 'Einstellungen' : 'Settings');
        final open = find.text(
          de ? 'Trainingsplan anpassen' : 'Adjust training plan',
        );
        final suggest = find.byKey(const ValueKey('cycle-suggest'));
        final confirm = find.byKey(const ValueKey('cycle-confirm'));
        await _tap(t, settings);
        await _tap(t, open);
        await _tap(t, suggest);
        expect(
          find.text(de ? 'A · Beinpresse · Sätze 2' : 'A · Leg press · Sets 2'),
          findsOneWidget,
        );
        expect(
          find.text(
            de
                ? 'A · Fliegende am Kabelzug · Sätze 3'
                : 'A · Cable fly · Sets 3',
          ),
          findsOneWidget,
        );
        expect(GymProgramStore.read().previous, isNull);
        await _tap(t, find.text(de ? 'Plan beibehalten' : 'Keep current plan'));
        expect(nextGymPlan({}), gymA);
        await _tap(t, suggest);
        await _tap(t, confirm);
        Map<String, int> targets() =>
            t.widget<StrengthAgenda>(find.byType(StrengthAgenda)).targets;
        expect(targets()['leg_press'], 2);
        expect(targets()['cable_fly'], 3);
        await _tap(t, settings);
        await _tap(t, open);
        await _tap(t, find.text(de ? 'Änderung zurücknehmen' : 'Undo change'));
        expect(GymProgramStore.read().previous, isNotNull);
        await _tap(t, confirm);
        expect(targets()['leg_press'], 3);
        expect(targets()['bench_press'], 3);
        await _tap(t, settings);
        await _tap(t, open);
        // Training phases is a collapsed ExpansionTile; its options are not
        // built until the section is opened.
        expect(
          find.text(de ? 'Sechs Wochen ab heute' : 'Six weeks from today'),
          findsNothing,
        );
        await _tap(t, find.byKey(const ValueKey('gym-phases')));
        await _tap(
          t,
          find.text(de ? 'Sechs Wochen ab heute' : 'Six weeks from today'),
        );
        // The undone change is still what the log suggests, and Preview
        // applies every checked suggestion. Skip both so this preview
        // carries only the six-week schedule.
        for (final slot in ['bench_press', 'leg_press']) {
          final pick = find.byKey(ValueKey('cycle-pick-$slot'));
          expect(pick, findsOneWidget);
          await _tap(t, pick);
        }
        await _tap(t, find.text(de ? 'Vorschau' : 'Preview'));
        expect(GymProgramStore.read().current.cycleStart, isNull);
        await _tap(t, confirm);
        expect(GymProgramStore.read().current.cycleStart, todayLabel());
        // Week 1 is one set lighter than the regular 3 of the undone plan.
        expect(targets()['bench_press'], 2);
        expect(targets()['leg_press'], 2);
        expect(targets()['cable_fly'], isNull);
        expect(
          find.text(de ? 'Woche 1 / 6 · Einstieg' : 'Week 1 / 6 · Intro'),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
