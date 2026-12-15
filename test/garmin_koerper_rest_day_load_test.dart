// Körper-Check training load: a rest day reaches the engine as a known load
// of 0, a real gap stays unknown (null).
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';

GarminWorkoutInput _run({double? kcal}) => GarminWorkoutInput(
      sport: 'running',
      startMs: 1,
      endMs: 1800001,
      garminCaloriesKcal: kcal,
    );

double? _loadOn(List<GarminDayInput> days, String date) => GarminIngest
    .koerperNightsOf(days)
    .firstWhere((n) => n.date == date)
    .priorDayTrainingLoad;

void main() {
  test('a worn day without workouts is a rest day: load 0 for the next night',
      () {
    final days = [
      const GarminDayInput(date: '2026-03-01', steps: 4200),
      const GarminDayInput(date: '2026-03-02', steps: 3900),
    ];
    expect(_loadOn(days, '2026-03-02'), 0.0);
  });

  test('a day with a workout carries its recorded energy', () {
    final days = [
      GarminDayInput(
        date: '2026-03-01',
        steps: 9000,
        workouts: [_run(kcal: 300), _run(kcal: 150)],
      ),
      const GarminDayInput(date: '2026-03-02', steps: 3900),
    ];
    expect(_loadOn(days, '2026-03-02'), 450.0);
  });

  test('a missing prior day stays unknown, never 0', () {
    final days = [
      const GarminDayInput(date: '2026-03-01', steps: 4200),
      const GarminDayInput(date: '2026-03-03', steps: 3900),
    ];
    expect(_loadOn(days, '2026-03-03'), isNull);
    expect(_loadOn(days, '2026-03-01'), isNull, reason: 'first day, no prior');
  });

  test('a prior day without daytime data stays unknown', () {
    final days = [
      const GarminDayInput(date: '2026-03-01', restingHr: 52),
      const GarminDayInput(date: '2026-03-02', steps: 3900),
    ];
    expect(_loadOn(days, '2026-03-02'), isNull);
  });

  test('workouts without energy stay unknown, not a rest day', () {
    final days = [
      GarminDayInput(date: '2026-03-01', steps: 9000, workouts: [_run()]),
      const GarminDayInput(date: '2026-03-02', steps: 3900),
    ];
    expect(_loadOn(days, '2026-03-02'), isNull);
  });
}
