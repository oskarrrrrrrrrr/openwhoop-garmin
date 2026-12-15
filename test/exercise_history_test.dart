import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/ui2/activity/exercise_history.dart';
import 'package:openstrap_edge/ui2/activity/summary.dart';
import 'package:openstrap_edge/ui2/charts.dart';
import 'package:openstrap_edge/ui2/grammar.dart';
import 'package:openstrap_edge/ui2/screens/workout_screen.dart';
import 'package:openstrap_edge/ui2/theme.dart';

import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final day = DateTime(2026, 6, 12, 12);
  LoggedSet lift(double? kg, int reps, {String key = 'bench_press'}) =>
      LoggedSet(key, reps, loadKg: kg, at: day);

  setUpAll(() async {
    final font = FontLoader(F.head.fontFamily!)
      ..addFont(rootBundle.load('assets/fonts/Manrope/Manrope-600.ttf'));
    await font.load();
    await r2OpenDb('exercise_history_test.db');
  });
  tearDownAll(LocalDb.close);

  test(
    'chooses a whole recorded set, preserving null, zero and invalid loads',
    () {
      LoggedSet? top(List<LoggedSet> sets) =>
          ExerciseSession('a', day, sets).top;
      final heaviest = lift(60, 6);
      expect(
        top([lift(50, 12), lift(60, 4), heaviest, lift(null, 20)]),
        same(heaviest),
      );
      expect(top([lift(null, 10), lift(null, 13)])?.reps, 13);
      expect(top([lift(null, 10), lift(0, 6)])?.loadKg, 0);
      expect(
        top([
          lift(-1, 8),
          lift(double.nan, 7),
          lift(50, 0),
          lift(600, 5),
          LoggedSet('bench_press', 10, holdSec: 30, at: day),
        ]),
        isNull,
      );
    },
  );

  test('Epley estimates require 2–10 valid loaded reps', () {
    expect(oneRepMax(lift(100, 6)), 120);
    expect(oneRepMax(lift(90, 10)), 120);
    expect(oneRepMax(lift(100, 1)), isNull);
    expect(oneRepMax(lift(100, 11)), isNull);
    expect(oneRepMax(lift(0, 8)), isNull);
    expect(oneRepMax(lift(20, 6, key: 'pull_up')), isNull);
  });

  testWidgets(
    'Training shares the finished log with live sets and exposes each visit to VoiceOver',
    (t) async {
      await t.runAsync(() async {
        final db = await LocalDb.instance;
        final now = DateTime.now();
        final noon = DateTime(now.year, now.month, now.day - 1, 12);
        for (final (id, end, sets) in [
          ('first', noon, [lift(52.5, 7)]),
          ('second', noon.add(const Duration(hours: 2)), [lift(null, 11)]),
          (
            'third',
            noon.add(const Duration(hours: 4)),
            [lift(55, 10), lift(62.5, 5), lift(null, 12, key: 'push_up')],
          ),
          ('private', noon.add(const Duration(hours: 5)), [lift(200, 1)]),
          ('open', noon.add(const Duration(hours: 6)), [lift(210, 1)]),
          ('old', noon.subtract(const Duration(days: 30)), [lift(220, 1)]),
        ]) {
          final seconds = end.millisecondsSinceEpoch ~/ 1000;
          await db.insert('sessions', {
            'id': id,
            'start_ts': seconds - 600,
            'end_ts': seconds,
            'type': 'weight_training',
            'status': id == 'open' ? 'live' : 'done',
            'private': id == 'private' ? 1 : 0,
            'created_at': seconds,
          });
          await LocalDb.saveStrengthSets(id, strengthSetsToRows(sets));
        }
        final history = await loadSetHistory();
        expect(
          history['bench_press']!.completed.map((s) => (s.loadKg, s.reps)),
          [(55.0, 10), (62.5, 5)],
        );
      });
      final app = await pumpLiveGuideApp(
        t,
        home: const Scaffold(body: WorkoutScreen()),
        size: const Size(375, 812),
        locale: const Locale('de'),
      );
      try {
        final card = find.byType(ExerciseHistory);
        await t.scrollUntilVisible(
          card,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await settleLiveGuide(t);
        Finder within(Finder finder) =>
            find.descendant(of: card, matching: finder);
        final slider = within(find.byType(Scrubber));
        expect(within(find.text('ÜBUNGSVERLAUF')), findsOneWidget);
        expect(
          t.widget<Text>(within(find.text('ÜBUNGSVERLAUF'))).semanticsLabel,
          'Übungsverlauf',
        );
        expect(within(find.text('62,5 kg × 5 Wdh.')), findsOneWidget);
        expect(within(find.text('Satz 1 · 55 kg × 10 Wdh.')), findsOneWidget);
        final bars = t
            .widgetList<CustomPaint>(within(find.byType(CustomPaint)))
            .map((paint) => paint.painter)
            .whereType<Bars>()
            .single;
        expect(bars.d, [52.5, null, 62.5]);
        final node = t.getSemantics(slider);
        expect(node.value, contains('Training 3 von 3'));
        expect(node.value, contains('62,5 kg × 5 Wdh.'));
        node.owner!.performAction(node.id, SemanticsAction.decrease);
        await t.pump();
        expect(within(find.text('Körpergewicht · 11 Wdh.')), findsOneWidget);
        expect(within(find.textContaining('0 kg')), findsNothing);
        await Scrollable.ensureVisible(t.element(slider), alignment: .5);
        await settleLiveGuide(t);
        expect(slider.hitTestable(), findsOneWidget);
        final plot = t.getRect(slider);
        await t.tapAt(Offset(plot.left + plot.width / 6, plot.center.dy));
        await t.pump();
        expect(within(find.text('52,5 kg × 7 Wdh.')), findsOneWidget);
        Future<void> tap(Finder f) async {
          await Scrollable.ensureVisible(t.element(f), alignment: .5);
          await settleLiveGuide(t);
          await t.tap(f.hitTestable());
          await settleLiveGuide(t);
        }

        await tap(within(find.text('1RM geschätzt')));
        final estimateBars = t
            .widgetList<CustomPaint>(within(find.byType(CustomPaint)))
            .map((paint) => paint.painter)
            .whereType<Bars>()
            .single;
        expect(estimateBars.d[0], closeTo(64.75, .001));
        expect(estimateBars.d[1], isNull);
        expect(estimateBars.d[2], closeTo(72.9167, .001));
        expect(within(find.text('1RM geschätzt · 65 kg')), findsOneWidget);
        await tap(within(find.text('Gewicht')));
        await tap(within(find.text('28 Tage')));
        await tap(find.text('Gesamt').last);
        await settleLiveGuide(t, frames: 18);
        expect(within(find.text('Training 4 von 4')), findsOneWidget);
        final full = t
            .widgetList<CustomPaint>(within(find.byType(CustomPaint)))
            .map((paint) => paint.painter)
            .whereType<Bars>()
            .single;
        expect(full.d, [220, 52.5, null, 62.5]);
        await tap(within(find.text('Gesamt')));
        await tap(find.text('7 Tage').last);
        await settleLiveGuide(t, frames: 18);
        expect(within(find.text('Training 3 von 3')), findsOneWidget);
        final exercise = within(find.text('Bankdrücken'));
        await t.ensureVisible(exercise);
        await t.tap(exercise.hitTestable());
        await settleLiveGuide(t);
        await t.tap(find.text('Liegestütz').hitTestable().last);
        await settleLiveGuide(t);
        expect(within(find.text('Körpergewicht · 12 Wdh.')), findsOneWidget);
        // One visit: no "Training 1 von 1" position and no scrubber; the
        // line under the heading counts the visit's sets instead
        // (exercise_history.dart dateLine: n == 1 ? setCount : position).
        expect(within(find.text('1 Satz')), findsOneWidget);
        expect(within(find.text('Training 1 von 1')), findsNothing);
        expect(slider, findsNothing);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
  );

  testWidgets(
    'bodyweight visits use reps and a missing reading stays a gap at 2x',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SingleChildScrollView(
                child: SizedBox(
                  width: 320,
                  child: ExerciseHistory(
                    sessions: {
                      'push_up': [
                        ExerciseSession('b', day, [
                          lift(-2, 8, key: 'push_up'),
                        ]),
                        ExerciseSession('a', day, [
                          lift(null, 8, key: 'push_up'),
                          lift(null, 9, key: 'push_up'),
                        ]),
                      ],
                    },
                    onRetry: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final bars = t
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((paint) => paint.painter)
          .whereType<Bars>()
          .single;
      expect(bars.d, [9.0, null]);
      expect(find.text('Invalid set'), findsOneWidget);
      expect(find.textContaining('kg'), findsNothing);
      final back = find.byWidgetPredicate(
        (w) => w is Pressable && w.semanticLabel == 'Previous workout',
      );
      await t.ensureVisible(back);
      await t.tap(back.hitTestable());
      await t.pump();
      expect(find.text('Bodyweight · 9 reps'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('empty and retryable read failure remain distinct', (t) async {
    var retries = 0;
    Widget host(Map<String, List<ExerciseSession>>? data) => MaterialApp(
      theme: buildTheme(Brightness.light),
      home: Scaffold(
        body: ExerciseHistory(sessions: data, onRetry: () => retries++),
      ),
    );
    await t.pumpWidget(host({}));
    expect(find.textContaining('No sets with reps'), findsOneWidget);
    expect(find.byType(ChartFrame), findsNothing);
    await t.pumpWidget(host(null));
    expect(find.textContaining('No sets with reps'), findsNothing);
    await t.tap(find.text('Could not load sets'));
    expect(retries, 1);
  });
}
