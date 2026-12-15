import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/local_repository_impl.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'package:openstrap_edge/ui2/screens/whoop_band_card.dart';
import 'package:openstrap_edge/ui2/screens/metric_detail.dart' show DayNav;
import 'package:openstrap_edge/ui2/ui2.dart' show RingReading, ActivityRing;
import 'package:openstrap_edge/models/metric.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';
import 'support/wearable_source.dart';

void main() {
  // The band overview door only stays on Today in WHOOP mode; in Garmin mode
  // Today's week strip replaces that page.
  setUpAll(() async {
    await pinWhoopSource();
    await r2OpenDb('whoop_band_overview_test.db');
  });
  tearDownAll(LocalDb.close);
  test(
    'overlap keeps native strain including zero and fills each missing measure',
    () {
      const native = HomeData(strain: Metric(value: 0, confidence: 0.8));
      final day = native.withBandReadings({
        'strain': 12,
        'asleepMin': 400,
        'recovery': 104,
      });
      expect(day.strain.value, 0);
      expect(day.strain.inputsUsed, isEmpty);
      expect(day.sleepMin.value, 400);
      expect(day.whoopPerformance, isNull);
      expect(day.withBandReadings({'performance': 103, 'effPct': 80}).whoopPerformance, isNull);
      expect(const HomeData(sleepMin: Metric(value: 410, confidence: 1))
          .withBandReadings({'performance': 89}).whoopPerformance, isNull);
      expect(day.readiness.isEmpty, isTrue);
      expect(const HomeData().withBandReadings({'strain': 0}).strain.value, 0);
    },
  );
  test('resting HR source follows the served result version and abstains on a missing stamp', () async {
    const day = '2020-03-01';
    final repo = LocalRepositoryImpl(getProfileMap: () => {});
    Future<Map<String, dynamic>> overview() => repo.getDayOverview(day);
    await LocalDb.putDayResult(dayId: day, algoVersion: 1,
        payloadJson: '{"scalars":{"rhr":52}}', windowJson: '{}',
        source: 'band', deviceFamily: 'gen4', series: {'rhr': 52});
    expect(await overview(), containsPair('rhr_source', 'band'));
    expect(await overview(), containsPair('rhr_device_family', 'gen4'));

    // The series still carries the first version's stamp while a newer
    // partial version already has its own headline.
    await LocalDb.putDayResult(dayId: day, algoVersion: 2, partial: true,
        payloadJson: '{"scalars":{"rhr":51}}', windowJson: '{}');
    final newer = await overview();
    expect(newer['resting_hr'], 51);
    expect(newer['rhr_source'], isNull);
    expect(newer['rhr_device_family'], isNull);

    await LocalDb.putDayResult(dayId: day, algoVersion: 3,
        payloadJson: '{"imported":true,"source":"cloud_v2","scalars":{"rhr":53}}',
        windowJson: '{}');
    expect(await overview(), containsPair('rhr_source', 'cloud_v2'));
  });
  test('strain detail rejects an out-of-range archived export score', () async {
    const day = '2020-03-02';
    await LocalDb.putDayResult(dayId: day, algoVersion: 1,
      payloadJson: '{"source":"whoop_export","scalars":{"strain":24}}',
      windowJson: '{}', source: 'whoop_export', series: {'strain': 24});
    final detail = await LocalRepositoryImpl(getProfileMap: () => {}).getDayStrain(day);
    expect(detail['strain'], isNull);
  });
  testWidgets(
    'Bandübersicht fills its rings from both sources and opens the dated prior strain',
    (t) async {
      final today = todayLabel();
      final earlier = dayLabelBefore(today, 35)!;
      await t.runAsync(() async {
        final db = await LocalDb.instance;
        for (final (field, value) in [
          ('recovery', 83),
          ('asleepMin', 420),
          ('performance', 87),
          ('effPct', 91),
          ('rhr', 52),
          ('rmssd', 82),
        ]) {
          await db.insert('whoop_context', {
            'date': today,
            'field': field,
            'value': value,
          });
        }
        await db.insert('whoop_context', {
          'date': dayLabelBefore(today, 3), 'field': 'recovery', 'value': 48,
        });
        await LocalDb.putDayResult(
          dayId: today,
          algoVersion: 1,
          payloadJson: '{"scalars":{"rhr":54}}',
          windowJson: '{}',
          source: 'band',
          series: {'rhr': 54},
        );
        await LocalDb.putDayResult(
          dayId: earlier,
          algoVersion: 1,
          payloadJson:
              '{"source":"whoop_export","imported":true,"scalars":{"strain":9.2}}',
          windowJson: '{}',
          source: 'whoop_export',
          series: {'strain': 9.2},
        );
      });
      final app = await pumpLiveGuideApp(
        t,
        locale: const Locale('de'),
        repo: LocalRepositoryImpl(getProfileMap: () => {}),
      );
      try {
        final recovery = find.byKey(const ValueKey('today-ring-recovery'));
        for (var i = 0; i < 80; i++) {
          await settleLiveGuide(t, frames: 3);
          if (find.byType(RingTrio).evaluate().isNotEmpty &&
              t.widget<RingTrio>(find.byType(RingTrio)).d.readiness.value == 83) { break; }
        }
        await t.ensureVisible(recovery);
        final dates = MaterialLocalizations.of(t.element(recovery));
        await t.tap(recovery.hitTestable());
        await settleLiveGuide(t);
        final date = dates.formatFullDate(DateTime.parse(today));
        expect(find.text('WHOOP · $date').hitTestable(), findsOneWidget);
        double? fraction() => (t.widget<RingReading>(find.byType(RingReading)).painter as ActivityRing).fraction;
        expect(fraction(), .83);
        final prior = dayLabelBefore(today, 3)!;
        final nav = t.widget<DayNav>(find.byType(DayNav));
        expect(nav.days, contains(prior));
        nav.onDay(prior);
        await settleLiveGuide(t);
        expect(fraction(), .48);
        expect(find.text('WHOOP · ${dates.formatFullDate(DateTime.parse(prior))}'), findsOneWidget);
        await t.binding.handlePopRoute();
        await settleLiveGuide(t);
        final door = find.text('Bandübersicht');
        await t.scrollUntilVisible(door, 200, scrollable: find.byType(Scrollable).first);
        await Scrollable.ensureVisible(t.element(door), alignment: .5);
        await settleLiveGuide(t);
        await t.tap(door.hitTestable());
        await settleLiveGuide(t);
        // Today has its own ring row now; read the band page's.
        final trio = find.descendant(
            of: find.byType(HomeScreen), matching: find.byType(RingTrio));
        HomeData shown() => t.widget<RingTrio>(trio).d;
        Future<void> waitForDay(String date) async {
          for (var i = 0; i < 80; i++) {
            await settleLiveGuide(t, frames: 3);
            if (trio.evaluate().isNotEmpty && shown().dayId == date &&
                (date != today || shown().readiness.value != null)) {
              return;
            }
          }
          fail('The band overview did not finish loading $date');
        }
        await waitForDay(today);
        expect(shown().readiness.value, 83);
        expect(shown().readiness.inputsUsed, contains('whoop_export'));
        expect(shown().whoopPerformance, 87);
        expect(shown().sleepMin.value, 420);
        expect(shown().strain.value, isNull);
        final more = find.text('Weitere Tageswerte');
        await t.scrollUntilVisible(more, 200, scrollable: find.byType(Scrollable).first);
        await Scrollable.ensureVisible(t.element(more), alignment: .5);
        await settleLiveGuide(t);
        await t.tap(more.hitTestable());
        await settleLiveGuide(t);
        expect(find.descendant(of: find.byType(BandDayDetails),
            matching: find.text('82 ms')), findsOneWidget);
        final previous = find.textContaining('Letzter WHOOP-Strain');
        await Scrollable.ensureVisible(t.element(previous), alignment: 0.5);
        await settleLiveGuide(t);
        await t.tap(previous);
        await waitForDay(earlier);
        expect(shown().dayId, earlier);
        expect(shown().strain.value, 9.2);
        expect(shown().strain.inputsUsed, contains('whoop_export'));
        expect(shown().readiness.isEmpty, isTrue);
      } finally {
        await t.pumpWidget(const SizedBox());
        app.dispose();
      }
    },
  );
}
