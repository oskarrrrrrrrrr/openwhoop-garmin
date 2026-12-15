import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/local_repository_impl.dart';
import 'package:openstrap_edge/data/step_calibration.dart';
import 'package:openstrap_edge/data/workout_links.dart';
import 'package:openstrap_edge/data/workout_comparison.dart';
import 'package:openstrap_edge/ui2/activity/catalogue.dart';
import 'package:openstrap_edge/ui2/activity/strength_measure.dart';
import 'package:openstrap_edge/ui2/activity/summary.dart';
import 'package:openstrap_edge/ui2/screens/workout_screen.dart';

import 'support/bundled_fonts.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';

const _links = WorkoutLinks();

class _HistoryRepo extends GuideFakeRepo {
  _HistoryRepo() : super(withPending: false);

  @override
  Future<Map<String, dynamic>> getWorkouts({String range = 'month'}) async {
    final actual = await LocalRepositoryImpl(
      getProfileMap: () => {'age': 30},
    ).getWorkouts(range: 'all');
    final now = DateTime.now();
    for (final row in actual['workouts'] as List) {
      // Exercise the current-week UI independently of the fixture date.
      row['start_ts'] = now.millisecondsSinceEpoch ~/ 1000;
    }
    return actual;
  }

  @override
  Future<Map<String, dynamic>> getRecords() async => {};
}

final _day = DateTime(2026, 3, 29, 12);
const _sets = [
  {
    'exercise_key': 'bench_press',
    'set_index': 1,
    'reps': 8,
    'load_kg': 60.0,
    'note': 'PRIVATE NOTE',
  },
  {'exercise_key': 'plank', 'set_index': 1, 'hold_sec': 45},
];

Future<void> _add(
  String id, {
  DateTime? at,
  bool private = false,
  bool live = false,
  bool log = false,
}) async {
  final start = (at ?? _day).millisecondsSinceEpoch ~/ 1000;
  final db = await LocalDb.instance;
  await db.insert('sessions', {
    'id': id,
    'start_ts': start,
    'end_ts': live ? null : start + 1800,
    'created_at': start * 1000,
    'type': 'weight_training',
    'status': live ? 'live' : 'done',
    'private': private ? 1 : 0,
    'source': log ? 'manual' : 'auto',
    'duration_min': 30,
    'calories': log ? 150 : 220,
    'strain': log ? 4.0 : 7.0,
    'zone_min_json': '[1,2,3,4,5]',
  });
  if (log) await LocalDb.saveStrengthSets(id, _sets);
}

Future<WorkoutAttachment> _read(String id) async => (await _links.read(id))!;

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester t, String key) async {
  final f = _key(key);
  for (var n = 0; n < 8 && f.evaluate().isEmpty; n++) {
    await t.drag(find.byType(Scrollable).first, const Offset(0, -280));
    await settleLiveGuide(t, frames: 4);
  }
  expect(f, findsOneWidget);
  await Scrollable.ensureVisible(t.element(f), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(f.hitTestable());
  await settleLiveGuide(t);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadFonts();
    await r2OpenDb('workout_links_test.db');
  });
  tearDownAll(LocalDb.close);
  setUp(() async {
    final db = await LocalDb.instance;
    await db.delete('strength_set');
    await db.delete('sessions');
    await _add('watch');
    await _add('lift', log: true, at: DateTime(2026, 3, 29, 13));
  });

  test(
    'milestones respect time, links, source, privacy and missing scores',
    () async {
      final db = await LocalDb.instance;
      await _add('first', at: DateTime(2026, 2, 27));
      await _add('missing', at: DateTime(2026, 3, 10));
      await db.update('sessions', {
        'calories': null,
        'avg_hr': 115,
      }, where: "id = 'missing'");
      await _add('outside', at: DateTime(2026, 2, 26, 23));
      await _add('today', at: DateTime(2026, 3, 29, 8));
      await _add('other', at: DateTime(2026, 3, 18), log: true);
      await _add('hidden', at: DateTime(2026, 3, 15), private: true);
      await _add('future', at: DateTime(2026, 3, 30));
      await _add('otherSport', at: DateTime(2026, 3, 5));
      await db.update('sessions', {
        'type': 'walking',
      }, where: "id = 'otherSport'");
      final comparison = (await WorkoutComparison.read('watch'))!;
      expect(comparison.count, 6);
      expect(comparison.milestone, 10);
      expect(comparison.stats['calories'], (
        current: 220.0,
        mean: 220.0,
        samples: 1,
      ));
      expect(comparison.stats['avg_hr'], (
        current: null,
        mean: 115.0,
        samples: 1,
      ));
      expect(comparison.stats['max_hr']!.mean, isNull);
      expect(comparison.stats['strain']!.samples, 2);
      expect(await WorkoutComparison.read('hidden'), isNull);
      final watch = await _read('watch');
      await _links.link(watch, (await _links.choices(watch)).single);
      expect(await WorkoutComparison.read('lift'), isNull);
      expect((await WorkoutComparison.read('future'))!.count, 7);
    },
  );

  test('privacy changes and range deletion clear the stored link', () async {
    final db = await LocalDb.instance;
    for (final id in ['lift', 'watch', null]) {
      final watch = await _read('watch');
      expect(
        await _links.link(watch, (await _links.choices(watch)).single),
        isTrue,
      );
      if (id == null) {
        await db.delete('sessions', where: 'id = ?', whereArgs: ['lift']);
      } else {
        for (final flag in [1, 0]) {
          await db.update(
            'sessions',
            {'private': flag},
            where: 'id = ?',
            whereArgs: [id],
          );
        }
      }
      final row = (await db.query('sessions', where: "id = 'watch'")).single;
      expect(row['strength_log_id'], isNull);
    }
  });

  test(
    'link counts one workout and preserves both originals through unlink',
    () async {
      final db = await LocalDb.instance;
      final repo = LocalRepositoryImpl(getProfileMap: () => {'age': 30});
      final before = await db.query('sessions', orderBy: 'id');
      final sets = await LocalDb.strengthSets('lift');
      final watch = await _read('watch');
      final preview = (await _links.choices(watch)).single;
      expect(preview.exercises, {'bench_press': 1, 'plank': 1});
      expect(await _links.linkedLogIds(), isEmpty);
      expect(await _links.link(watch, preview), isTrue);
      expect((await _read('watch')).preview!.count, 2);
      expect(await LocalDb.strengthSets('watch'), isEmpty);
      expect(await LocalDb.strengthSets('lift'), sets);
      expect(await LocalDb.finishedSessionCount(), 1);
      expect((await db.query('v_sessions')).single['id'], 'watch');
      final result = await repo.getWorkouts(range: 'all');
      expect(result['summary'], {
        'count': 1,
        'total_min': 30,
        'total_calories': 220,
        'zone_min': [1, 2, 3, 4, 5],
      });
      final rows = result['workouts'] as List;
      expect(rows, hasLength(2));
      expect(rows.singleWhere((r) => r['linked_log'] == true)['id'], 'lift');
      final original = await _read('lift');
      expect(original.recording, watch.window);
      expect(await _links.unlink(original), isTrue);
      expect(await _links.unlink(original), isFalse);
      expect(await db.query('sessions', orderBy: 'id'), before);
      expect(await LocalDb.strengthSets('lift'), sets);
      expect(await LocalDb.finishedSessionCount(), 2);
    },
  );

  test('private, live, outside-day and stale previews never attach', () async {
    await _add('hidden', log: true, private: true);
    await _add('live', log: true, live: true);
    await _add('old', log: true, at: DateTime(2026, 3, 28, 22));
    await _add('next', log: true, at: DateTime(2026, 3, 30));
    await _add('hidden-watch', private: true);
    expect((await _read('hidden-watch')).canChoose, isFalse);
    expect((await _read('lift')).canChoose, isFalse);
    expect(await _links.read('live'), isNull);
    final watch = await _read('watch');
    final log = (await _links.choices(watch)).single;
    expect(log.window.id, 'lift');
    await LocalDb.setSessionPrivate('lift', true);
    expect(await _links.link(watch, log), isFalse);
    expect(await _links.choices(watch), isEmpty);
    await LocalDb.setSessionPrivate('lift', false);
    await LocalDb.replaceStrengthSets('lift', [_sets.first]);
    expect(await _links.link(watch, log), isFalse);
    expect(await _links.linkedLogIds(), isEmpty);
    await LocalDb.saveStrengthSets('watch', _sets);
    expect((await _read('watch')).canChoose, isFalse);
    await expectLater(_links.choices(watch), throwsStateError);
  });

  test(
    'overlap through midnight and competing claims resolve to one owner',
    () async {
      final at = DateTime(2026, 3, 30, 0, 5);
      await _add('first', at: at);
      await _add('second', at: at);
      await _add('night', log: true, at: DateTime(2026, 3, 29, 23, 50));
      final first = await _read('first');
      final second = await _read('second');
      final log = (await _links.choices(first)).single;
      expect(log.window.id, 'night');
      final winners = await Future.wait([
        _links.link(first, log),
        _links.link(second, log),
      ]);
      expect(winners.where((won) => won), hasLength(1));
      expect(await _links.linkedLogIds(), {'night'});
      final owner = winners.first ? first : second;
      await LocalDb.setSessionPrivate('night', true);
      expect((await _read(owner.window.id)).preview, isNull);
      expect((await _read('night')).recording, isNull);
      expect(await _links.linkedLogIds(), isEmpty);
      expect(
        (await (await LocalDb.instance).query(
          'v_sessions',
          where: "id = 'night'",
        )),
        isEmpty,
      );
      await LocalDb.deleteSession('night');
      expect((await _read(owner.window.id)).canChoose, isTrue);
    },
  );

  test('wearing stays local to the session and rejects stale edits', () async {
    final a = await _read('watch');
    expect(a.wearing, isNull);
    expect(await _links.setWearing(a, 999), isFalse);
    expect(await _links.setWearing(a, Wearing.bicep), isTrue);
    expect(await _links.setWearing(a, Wearing.other), isFalse);
    final current = await _read('watch');
    expect(current.wearing, Wearing.bicep);
    expect((await _read('lift')).wearing, isNull);
    expect(await _links.setWearing(current, null), isTrue);
    expect((await _read('watch')).wearing, isNull);
  });

  test(
    'a left and right pair counts once, invalid work never qualifies',
    () async {
      final watch = await _read('watch');
      await LocalDb.replaceStrengthSets('lift', [
        for (final side in LiftSide.values)
          {
            'exercise_key': 'custom_row',
            'set_index': 1,
            'reps': 8,
            'note': side.marker,
          },
        {'exercise_key': 'bench_press', 'set_index': 1, 'reps': 201},
      ]);
      final log = (await _links.choices(watch)).single;
      expect(log.exercises, {'custom_row': 1});
      expect(await _links.link(watch, log), isTrue);
      await LocalDb.replaceStrengthSets('lift', [
        {'exercise_key': 'plank', 'set_index': 1, 'hold_sec': -1},
      ]);
      expect(await _links.linkedLogIds(), isEmpty);
      expect((await _read('watch')).preview, isNull);
    },
  );

  testWidgets(
    'History counts the recording once for weekly load and both counters',
    (t) async {
      await t.runAsync(() async {
        final a = await _read('watch');
        expect(await _links.link(a, (await _links.choices(a)).single), isTrue);
      });
      final app = await pumpLiveGuideApp(
        t,
        home: const Scaffold(body: WorkoutScreen()),
        repo: _HistoryRepo(),
      );
      try {
        await t.tap(find.text('History').hitTestable());
        await settleLiveGuide(t);
        for (final (label, value) in [
          ('Tracked', '1'),
          ('This week', '1'),
          ('Weekly load', '7'),
        ]) {
          // The three totals share one Surface (workout_screen.dart
          // _historyTotals); each counter is its own value-over-label column.
          final card = find
              .ancestor(of: find.text(label), matching: find.byType(Column))
              .first;
          expect(
            find.descendant(of: card, matching: find.text(value)),
            findsOneWidget,
          );
        }
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
  );

  for (final language in ['de', 'en']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        '$language ${scale}x saved summary previews, links, annotates and unlinks',
        (t) async {
          final de = language == 'de';
          if (de) {
            await (await LocalDb.instance).update('sessions', {
              'source': 'whoop', 'whoop_zone0_min': 4.5,
            }, where: "id = 'watch'");
          }
          final result = ActivityResult(
            activityByName('weight_training')!,
            start: _day,
            duration: const Duration(minutes: 30),
            sessionId: 'watch',
          );
          final app = await pumpLiveGuideApp(
            t,
            home: ActivitySummary(result),
            size: const Size(375, 812),
            locale: Locale(language),
            textScale: scale,
          );
          try {
            await _tap(t, 'activity-comparison');
            expect(
              find.text(de ? 'Meilenstein · 1 von 10' : 'Milestone · 1 of 10'),
              findsOneWidget,
            );
            expect(find.textContaining('220 kcal · Ø —'), findsOneWidget);
            expect(find.text('WHOOP · Zone 0'), de ? findsOneWidget : findsNothing);
            if (de) expect(find.textContaining('4,5 min · Ø —'), findsOneWidget);
            await _tap(t, 'activity-comparison');
            await _tap(t, 'strength-choose');
            await _tap(t, 'strength-choice-lift');
            expect(find.text(de ? 'Vorschau' : 'Preview'), findsOneWidget);
            expect(
              find.textContaining(de ? 'Bankdrücken' : 'Bench press'),
              findsOneWidget,
            );
            expect(find.textContaining('PRIVATE NOTE'), findsNothing);
            expect(await _links.linkedLogIds(), isEmpty);
            app.navigator.pop();
            await settleLiveGuide(t);
            expect(await _links.linkedLogIds(), isEmpty);
            await _tap(t, 'strength-choose');
            await _tap(t, 'strength-choice-lift');
            await _tap(t, 'strength-link');
            expect(await _links.linkedLogIds(), {'lift'});
            expect(
              find.text(
                de ? 'Verknüpftes Kraftprotokoll' : 'Linked strength log',
              ),
              findsOneWidget,
            );
            expect(result.strength.sets, isEmpty);
            await _tap(t, 'activity-wearing');
            await _tap(t, 'wearing-2');
            expect(find.text(de ? 'Oberarm' : 'Upper arm'), findsOneWidget);
            expect((await _read('watch')).wearing, Wearing.bicep);
            await _tap(t, 'strength-unlink');
            await _tap(t, 'strength-confirm-unlink');
            expect(await _links.linkedLogIds(), isEmpty);
            expect((await _read('watch')).wearing, Wearing.bicep);
            expect(_key('strength-choose'), findsOneWidget);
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
}
