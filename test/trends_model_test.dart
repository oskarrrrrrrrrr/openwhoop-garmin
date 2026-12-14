import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_model.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_source.dart';

/// Label [back] calendar days before [today].
String ago(String today, int back) => dayLabelBefore(today, back)!;

void main() {
  group('TrendData.labels', () {
    test('oldest first, ends on the given day', () {
      expect(TrendData.labels('2026-12-17', 3), [
        '2026-12-15',
        '2026-12-16',
        '2026-12-17',
      ]);
    });

    test('crosses a month boundary', () {
      expect(TrendData.labels('2026-03-02', 4), [
        '2026-02-27',
        '2026-02-28',
        '2026-03-01',
        '2026-03-02',
      ]);
    });

    test('crosses a year boundary and a leap day', () {
      expect(TrendData.labels('2027-01-01', 2), ['2026-12-31', '2027-01-01']);
      expect(TrendData.labels('2028-03-01', 2), ['2028-02-29', '2028-03-01']);
    });

    test('local calendar arithmetic: no day skipped or doubled over DST', () {
      // US spring-forward 2026-03-08, EU 2026-03-29, US/EU fall-back in
      // Oct/Nov. Whatever the test machine's zone, every label is distinct
      // and consecutive.
      for (final end in ['2026-03-10', '2026-03-31', '2026-10-27', '2026-11-03']) {
        final ls = TrendData.labels(end, 5);
        expect(ls.length, 5);
        expect(ls.toSet().length, 5, reason: 'duplicate label near $end');
        for (var i = 1; i < ls.length; i++) {
          final a = DateTime.parse(ls[i - 1]);
          final b = DateTime.parse(ls[i]);
          expect(calendarDaysBetween(a, b), 1, reason: '${ls[i - 1]} → ${ls[i]}');
        }
        expect(ls.last, end);
      }
      expect(TrendData.labels('2026-03-10', 4), [
        '2026-03-07',
        '2026-03-08',
        '2026-03-09',
        '2026-03-10',
      ]);
    });

    test('zero days is empty', () {
      expect(TrendData.labels('2026-12-17', 0), isEmpty);
    });
  });

  group('TrendData.series', () {
    const today = '2026-12-17';

    test('absent day is null, never 0; a stored 0 stays 0', () {
      final d = TrendData(today, {
        'rmssd': {
          ago(today, 3): 40,
          ago(today, 1): 0,
          today: 55,
        },
      });
      expect(d.series(TrendMetric.hrv, 4), [40, null, 0, 55]);
    });

    test('non-finite stored values are treated as absent', () {
      final d = TrendData(today, {
        'rmssd': {ago(today, 1): double.nan, today: double.infinity},
      });
      expect(d.series(TrendMetric.hrv, 2), [null, null]);
    });

    test('metric without any stored key is all null', () {
      final d = TrendData(today, const {});
      expect(d.series(TrendMetric.rhr, 3), [null, null, null]);
      expect(d.isEmpty, isTrue);
    });

    test('sleep minutes are converted to hours', () {
      final d = TrendData(today, {
        'tst_min': {ago(today, 1): 450, today: 420},
      });
      expect(d.series(TrendMetric.sleep, 2), [7.5, 7.0]);
    });

    test('back: offset ends the series that many days before today', () {
      final d = TrendData(today, {
        'rhr': {
          for (var i = 0; i < 10; i++) ago(today, i): (100 - i).toDouble(),
        },
      });
      // Ends 3 days before today: offsets 5,4,3 → values 95,96,97.
      expect(d.series(TrendMetric.rhr, 3, back: 3), [95, 96, 97]);
      expect(d.series(TrendMetric.rhr, 3), [98, 99, 100]);
    });
  });

  group('PeriodStat.of', () {
    test('mean of the finite values', () {
      final s = PeriodStat.of([1, 2, null, 3], minDays: 3);
      expect(s.mean, 2);
      expect(s.n, 3);
    });

    test('null below minDays, n still reported', () {
      final s = PeriodStat.of([1, 2, null, 3], minDays: 4);
      expect(s.mean, isNull);
      expect(s.n, 3);
    });

    test('n counts only finite values', () {
      final s = PeriodStat.of(
        [10, double.nan, double.infinity, double.negativeInfinity, null, 20],
        minDays: 2,
      );
      expect(s.n, 2);
      expect(s.mean, 15);
    });

    test('empty input abstains even with minDays 0', () {
      final s = PeriodStat.of(const [], minDays: 0);
      expect(s.mean, isNull);
      expect(s.n, 0);
    });
  });

  test('minDaysFor 7/30/90/365', () {
    expect(minDaysFor(7), 3);
    expect(minDaysFor(30), 8);
    expect(minDaysFor(90), 23);
    expect(minDaysFor(365), 30);
  });

  group('periodDelta', () {
    test('current − previous', () {
      expect(periodDelta(const PeriodStat(60, 5), const PeriodStat(55, 5)), 5);
    });

    test('null when either side abstains', () {
      expect(periodDelta(const PeriodStat(null, 2), const PeriodStat(55, 5)),
          isNull);
      expect(periodDelta(const PeriodStat(60, 5), const PeriodStat(null, 1)),
          isNull);
      expect(periodDelta(const PeriodStat(null, 0), const PeriodStat(null, 0)),
          isNull);
    });
  });

  group('TrendData.window', () {
    const today = '2026-12-17';

    for (final days in trendRanges) {
      test('$days days: average and delta vs previous period', () {
        // Current period, oldest → newest: 50, 51, …, 50 + days − 1.
        // Previous period, oldest → newest: 40, 41, …, 40 + days − 1.
        // Expected means: 50 + (days−1)/2 and 40 + (days−1)/2, delta 10.
        final hrv = <String, double>{};
        for (var i = 0; i < days; i++) {
          hrv[ago(today, days - 1 - i)] = 50.0 + i;
          hrv[ago(today, 2 * days - 1 - i)] = 40.0 + i;
        }
        // Outside both periods: must not leak into either.
        hrv[ago(today, 2 * days)] = 1000;
        hrv[ago(today, -1)] = 1000;
        final w = TrendData(today, {'rmssd': hrv}).window(TrendMetric.hrv, days);

        expect(w.days, days);
        expect(w.labels.length, days);
        expect(w.labels.last, today);
        expect(w.labels.first, ago(today, days - 1));
        expect(w.values.length, days);
        expect(w.values.first, 50);
        expect(w.values.last, 50.0 + days - 1);
        expect(w.current.n, days);
        expect(w.previous.n, days);
        expect(w.current.mean, closeTo(50 + (days - 1) / 2, 1e-9));
        expect(w.previous.mean, closeTo(40 + (days - 1) / 2, 1e-9));
        expect(w.delta, closeTo(10, 1e-9));
        expect(w.hasData, isTrue);
      });
    }

    test('7 days by hand, with gaps, in display units (sleep hours)', () {
      // Current: 6h,7h,8h,—,—,—,— (n=3 ≥ 3) → mean 7h.
      // Previous: 5h,—,—,—,—,6h,7h (n=3) → mean 6h. Delta +1h.
      final d = TrendData(today, {
        'tst_min': {
          ago(today, 6): 360,
          ago(today, 5): 420,
          ago(today, 4): 480,
          ago(today, 13): 300,
          ago(today, 8): 360,
          ago(today, 7): 420,
        },
      });
      final w = d.window(TrendMetric.sleep, 7);
      expect(w.values, [6.0, 7.0, 8.0, null, null, null, null]);
      expect(w.current.mean, closeTo(7, 1e-9));
      expect(w.previous.mean, closeTo(6, 1e-9));
      expect(w.delta, closeTo(1, 1e-9));
    });

    test('previous period below minDays → delta abstains', () {
      final d = TrendData(today, {
        'rhr': {
          for (var i = 0; i < 7; i++) ago(today, i): 55,
          ago(today, 7): 60,
          ago(today, 8): 60, // only 2 of the needed 3
        },
      });
      final w = d.window(TrendMetric.rhr, 7);
      expect(w.current.mean, 55);
      expect(w.previous.n, 2);
      expect(w.previous.mean, isNull);
      expect(w.delta, isNull);
    });

    test('no data at all → hasData false, everything abstains', () {
      final w = TrendData(today, const {}).window(TrendMetric.strain, 30);
      expect(w.hasData, isFalse);
      expect(w.current.mean, isNull);
      expect(w.delta, isNull);
      expect(w.values, everyElement(isNull));
    });
  });

  group('rollingBand', () {
    test('median ± 1.4826·MAD on a known window', () {
      // At index 5 the window is [1,2,3,4,5]: median 3, |dev| [2,1,0,1,2] →
      // MAD 1 → spread 1.4826.
      final out = rollingBand([1, 2, 3, 4, 5, 999], 5, 3);
      final b = out[5]!;
      expect(b.median, 3);
      expect(b.spread, closeTo(1.4826, 1e-12));
      expect(b.lo, closeTo(3 - 1.4826, 1e-12));
      expect(b.hi, closeTo(3 + 1.4826, 1e-12));
    });

    test('even-sized window uses the mean of the middle two', () {
      // Window [2,4,6,8]: median 5, |dev| [3,1,1,3] → MAD 2.
      final b = rollingBand([2, 4, 6, 8, 0], 4, 4)[4]!;
      expect(b.median, 5);
      expect(b.spread, closeTo(2 * 1.4826, 1e-12));
    });

    test('uses only PRIOR days: the day itself never moves its band', () {
      final a = rollingBand([1, 2, 3, 4, 5, 6], 5, 3);
      final b = rollingBand([1, 2, 3, 4, 5, 1e6], 5, 3);
      expect(b[5]!.median, a[5]!.median);
      expect(b[5]!.spread, a[5]!.spread);
      // Index 0 has no past at all.
      expect(a[0], isNull);
    });

    test('window slides: only the last [window] prior values count', () {
      // At index 6 the window is values[1..5] = [10,2,3,4,5] (the 1000 at
      // index 0 has dropped out): sorted [2,3,4,5,10], median 4,
      // |dev| [2,1,0,1,6] → sorted [0,1,1,2,6] → MAD 1.
      final b = rollingBand([1000, 10, 2, 3, 4, 5, 0], 5, 3)[6]!;
      expect(b.median, 4);
      expect(b.spread, closeTo(1.4826, 1e-12));
    });

    test('abstains below minDays (nulls do not count)', () {
      final out = rollingBand([1, null, 2, null, 3, null, 0], 6, 4);
      expect(out, everyElement(isNull));
      // Same values, minDays 3: index 5 sees [1,2,3].
      final ok = rollingBand([1, null, 2, null, 3, null, 0], 6, 3);
      expect(ok[4], isNull); // sees only [1,2]
      expect(ok[5]!.median, 2);
    });

    test('abstains on zero MAD instead of drawing a zero-width band', () {
      // [5,5,5,5,9]: median 5, |dev| [0,0,0,0,4] → MAD 0.
      final out = rollingBand([5, 5, 5, 5, 9, 0], 5, 3);
      expect(out[5], isNull);
      // A perfectly flat history also abstains.
      expect(rollingBand([7, 7, 7, 7], 3, 3)[3], isNull);
    });
  });

  group('TrendData.hrvBand', () {
    const today = '2026-12-17';

    test('length == days', () {
      final d = TrendData(today, const {});
      for (final days in trendRanges) {
        expect(d.hrvBand(days).length, days);
      }
    });

    test('first day is judged against the 28 days before it', () {
      // 28 days before the window: alternate 40/60 → median 50, MAD 10.
      final hrv = <String, double>{
        for (var i = 0; i < kBandWindow; i++)
          ago(today, 7 + i): i.isEven ? 40 : 60,
        // Inside the window: must not affect day 0's band.
        for (var i = 0; i < 7; i++) ago(today, i): 500,
      };
      final band = TrendData(today, {'rmssd': hrv}).hrvBand(7);
      expect(band.length, 7);
      expect(band.first!.median, 50);
      expect(band.first!.spread, closeTo(10 * 1.4826, 1e-9));
    });

    test('abstains without enough history', () {
      final d = TrendData(today, {
        'rmssd': {for (var i = 0; i < 10; i++) ago(today, i): 40.0 + i},
      });
      expect(d.hrvBand(7), everyElement(isNull));
    });
  });

  group('TrendData.strainVsRecovery', () {
    test('pairs strain day d with recovery day d+1 and skips missing', () {
      const today = '2026-03-10';
      final d = TrendData(today, {
        'strain': {
          '2026-03-06': 99, // its d+1 (03-07) is outside the 3-day range
          '2026-03-07': 10,
          '2026-03-08': 12,
          '2026-03-09': 14,
          '2026-03-10': 16, // its recovery is tomorrow, not yet measured
        },
        'readiness': {
          '2026-03-07': 1, // same-day recovery must NOT be paired with 03-07
          '2026-03-08': 70,
          // 03-09 missing → strain 03-08 has no pair
          '2026-03-10': 50,
          '2026-03-11': 5, // future
        },
      });
      final pairs = d.strainVsRecovery(3);
      expect(pairs.map((p) => p.day), ['2026-03-07', '2026-03-09']);
      expect(pairs[0].strain, 10);
      expect(pairs[0].recovery, 70);
      expect(pairs[1].strain, 14);
      expect(pairs[1].recovery, 50);
    });

    test('pairs across a month boundary', () {
      final d = TrendData('2026-03-01', {
        'strain': {'2026-02-28': 11},
        'readiness': {'2026-03-01': 66},
      });
      final pairs = d.strainVsRecovery(7);
      expect(pairs.length, 1);
      expect(pairs.single.day, '2026-02-28');
      expect(pairs.single.recovery, 66);
    });

    test('non-finite values are skipped', () {
      final d = TrendData('2026-03-10', {
        'strain': {'2026-03-09': double.nan},
        'readiness': {'2026-03-10': 50},
      });
      expect(d.strainVsRecovery(3), isEmpty);
    });
  });

  group('TrendData.weekCompare', () {
    const today = '2026-12-17'; // Thursday

    test('fixture sanity: 2026-12-17 is a Thursday', () {
      expect(DateTime(2026, 12, 17).weekday, DateTime.thursday);
    });

    test('this week = Mon..Thu, last week = previous Mon..Sun', () {
      final d = TrendData(today, {
        'rhr': {
          // This week, Mon 14 .. Thu 17.
          '2026-12-14': 50,
          '2026-12-15': 52,
          '2026-12-16': 54,
          '2026-12-17': 56,
          // Last week, Mon 7 .. Sun 13.
          '2026-12-07': 60,
          '2026-12-08': 60,
          '2026-12-09': 60,
          '2026-12-10': 60,
          '2026-12-11': 60,
          '2026-12-12': 60,
          '2026-12-13': 67,
          // Outside both: Sun 6 and Fri 18.
          '2026-12-06': 1000,
          '2026-12-18': 1000,
        },
      });
      final w = d.weekCompare(TrendMetric.rhr);
      expect(w.thisWeek.n, 4);
      expect(w.thisWeek.mean, 53);
      expect(w.lastWeek.n, 7);
      expect(w.lastWeek.mean, 61);
      expect(w.delta, -8);
    });

    test('this week needs 1 day, last week needs 3', () {
      final d = TrendData(today, {
        'rmssd': {
          '2026-12-17': 70,
          '2026-12-08': 60,
          '2026-12-13': 62,
        },
      });
      final w = d.weekCompare(TrendMetric.hrv);
      expect(w.thisWeek.mean, 70);
      expect(w.lastWeek.n, 2);
      expect(w.lastWeek.mean, isNull);
      expect(w.delta, isNull);
    });

    test('on a Monday this week is just today', () {
      final d = TrendData('2026-12-14', {
        'rmssd': {
          '2026-12-14': 70,
          '2026-12-07': 50,
          '2026-12-10': 50,
          '2026-12-13': 50,
          '2026-12-06': 1000,
        },
      });
      final w = d.weekCompare(TrendMetric.hrv);
      expect(w.thisWeek.n, 1);
      expect(w.lastWeek.n, 3);
      expect(w.delta, 20);
    });
  });

  group('detectShifts', () {
    const today = '2026-12-17';

    List<double?> noisy(int n, double Function(int i) level, int seed) {
      final r = math.Random(seed);
      return [for (var i = 0; i < n; i++) level(i) + (r.nextDouble() * 6 - 3)];
    }

    test('finds a clean 40 → 60 step near the step day', () {
      const n = 120, step = 60;
      final ls = TrendData.labels(today, n);
      final vs = noisy(n, (i) => i < step ? 40 : 60, 7);
      final shifts = detectShifts(TrendMetric.hrv, ls, vs);
      expect(shifts.length, 1);
      final s = shifts.single;
      final idx = ls.indexOf(s.day);
      expect((idx - step).abs(), lessThanOrEqualTo(2),
          reason: 'found at index $idx, step at $step');
      expect(s.metric, TrendMetric.hrv);
      expect(s.before, closeTo(40, 3));
      expect(s.after, closeTo(60, 3));
    });

    test('a flat noisy series finds nothing (uniform and Gaussian, 20 seeds)',
        () {
      // Regression: before the day-to-day noise floor, seeds 1, 6 and 10 of
      // uniform ±3 noise each produced a phantom "shift" (score ≈ 3.2) where
      // a quiet stretch collapsed the local MAD.
      const n = 365;
      final ls = TrendData.labels(today, n);
      for (var seed = 1; seed <= 20; seed++) {
        final uni = noisy(n, (_) => 50, seed);
        expect(detectShifts(TrendMetric.hrv, ls, uni), isEmpty,
            reason: 'uniform seed $seed');
        final r = math.Random(seed);
        final gauss = [
          for (var i = 0; i < n; i++)
            50 +
                3 *
                    math.sqrt(-2 * math.log(1 - r.nextDouble())) *
                    math.cos(2 * math.pi * r.nextDouble()),
        ];
        expect(detectShifts(TrendMetric.hrv, ls, gauss), isEmpty,
            reason: 'gaussian seed $seed');
      }
    });

    test('sparse data finds nothing, even across a real step', () {
      const n = 120, step = 60;
      final ls = TrendData.labels(today, n);
      final dense = noisy(n, (i) => i < step ? 40 : 60, 7);
      // Every third day measured: ~5 of 14 per side, below the 10 needed.
      final sparse = [
        for (var i = 0; i < n; i++) i % 3 == 0 ? dense[i] : null,
      ];
      expect(detectShifts(TrendMetric.hrv, ls, sparse), isEmpty);
    });

    test('too short a series finds nothing', () {
      final ls = TrendData.labels(today, 20);
      final vs = [for (var i = 0; i < 20; i++) i < 10 ? 40.0 : 60.0];
      expect(detectShifts(TrendMetric.hrv, ls, vs), isEmpty);
    });
  });

  test('performance: 3 years × 5 metrics, window + hrvBand + shifts < 1 s', () {
    const today = '2026-12-17';
    final r = math.Random(11);
    final values = <String, Map<String, double>>{};
    for (final m in TrendMetric.values) {
      values[m.key] = {
        for (var i = 0; i < 1100; i++)
          if (r.nextDouble() > 0.1) ago(today, i): 30 + r.nextDouble() * 40,
      };
    }
    final d = TrendData(today, values);

    final sw = Stopwatch()..start();
    for (final m in TrendMetric.values) {
      final w = d.window(m, 365);
      expect(w.values.length, 365);
      detectShifts(m, w.labels, w.values);
    }
    final band = d.hrvBand(365);
    sw.stop();

    expect(band.length, 365);
    expect(sw.elapsedMilliseconds, lessThan(1000),
        reason: 'took ${sw.elapsedMilliseconds} ms');
  });

  group('strain settles at midnight', () {
    // Monday morning: today's strain is a partial running total.
    const monday = '2026-12-14';
    TrendData data() {
      final strain = <String, double>{monday: 3.0};
      for (var i = 1; i <= 13; i++) {
        strain[dayLabelBefore(monday, i)!] = 10.0 + i;
      }
      return TrendData(monday, {'strain': strain});
    }

    test('the strain series ends at yesterday', () {
      final s = data().series(TrendMetric.strain, 7);
      expect(s.last, isNull);
      expect(s[5], 11.0);
    });

    test('the 7-day average and delta leave today out', () {
      final w = data().window(TrendMetric.strain, 7);
      // Yesterday … six days back: 11..16, mean 13.5.
      expect(w.current.n, 6);
      expect(w.current.mean, closeTo(13.5, 1e-9));
      // Previous period: 7..13 days back = 17..23.
      expect(w.previous.n, 7);
      expect(w.previous.mean, closeTo(20.0, 1e-9));
      expect(w.delta, closeTo(-6.5, 1e-9));
    });

    test('this week on a Monday morning has no strain yet', () {
      final c = data().weekCompare(TrendMetric.strain);
      expect(c.thisWeek.n, 0);
      expect(c.thisWeek.mean, isNull);
      expect(c.delta, isNull);
      // Last week (Mon 7th … Sun 13th) = 1..7 days back = 11..17.
      expect(c.lastWeek.mean, closeTo(14.0, 1e-9));
    });

    test('other metrics keep today', () {
      final d = TrendData(monday, {'rhr': {monday: 50.0}});
      expect(d.series(TrendMetric.rhr, 1).single, 50.0);
    });
  });

  group('StoredChangePoints', () {
    test('maps the stored keys, filters the range, keeps the direction', () async {
      final src = StoredChangePoints(read: () async => {
        'change_points': {
          'hrv': [
            {'date': '2026-11-02', 'direction': -1, 'stat': 4.1},
            {'date': '2020-01-01', 'direction': 1, 'stat': 4.0},
          ],
          'sleep_hours': [
            {'date': '2026-12-01', 'direction': 1, 'stat': 3.3},
          ],
          'rhr': <Object>[],
        },
      });
      final m = (await src.changePoints('2026-01-01', '2026-12-17'))!;
      expect(m.keys, containsAll([TrendMetric.hrv, TrendMetric.sleep, TrendMetric.rhr]));
      // Strain is missing from the stored map, recovery is never stored: both
      // fall back to the local detector.
      expect(m.containsKey(TrendMetric.strain), isFalse);
      expect(m.containsKey(TrendMetric.recovery), isFalse);
      expect(m[TrendMetric.hrv]!.single.day, '2026-11-02');
      expect(m[TrendMetric.hrv]!.single.direction, -1);
      expect(m[TrendMetric.hrv]!.single.before, isNull);
      expect(m[TrendMetric.sleep]!.single.direction, 1);
      expect(m[TrendMetric.rhr], isEmpty);
    });

    test('no insights or no change points is null (local fallback)', () async {
      expect(await StoredChangePoints(read: () async => null).changePoints('a', 'z'), isNull);
      expect(await StoredChangePoints(read: () async => {'latest_date': 'x'}).changePoints('a', 'z'), isNull);
    });

    test('levels of a dated point come from the series in display units', () {
      // Sleep is stored in minutes and stated in hours.
      final sleep = <String, double>{};
      for (var i = 0; i < 28; i++) {
        sleep[dayLabelBefore('2026-12-17', i)!] = i < 14 ? 480.0 : 420.0;
      }
      final d = TrendData('2026-12-17', {'tst_min': sleep});
      final lv = d.levelsAround(TrendMetric.sleep, dayLabelBefore('2026-12-17', 13)!)!;
      expect(lv.$1, 7.0);
      expect(lv.$2, 8.0);
      expect(d.levelsAround(TrendMetric.sleep, '2020-01-01'), isNull);
    });
  });
}
