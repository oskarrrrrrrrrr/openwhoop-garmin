// Pure aggregation behind the Trends screen. No Flutter, no database: the
// screen hands in already-persisted `metric_series` scalars (date → value per
// key) and gets back dense day series, period averages, deltas, the personal
// HRV normal range, the week-over-week comparison and simple level shifts.
//
// Honesty rules (AGENTS.md §3.3): an absent day stays null, an average over
// too few days is null, a delta needs BOTH periods to clear that bar, and a
// band with no spread abstains instead of drawing a zero-width "normal".

import 'dart:math' as math;

import '../../../data/day_label.dart';

/// The five persisted daily scalars the screen trends.
enum TrendMetric {
  hrv('rmssd', 0),
  rhr('rhr', 0),
  sleep('tst_min', 1),
  recovery('readiness', 0),
  strain('strain', 1);

  const TrendMetric(this.key, this.decimals);

  /// The `metric_series.key` this metric is stored under.
  final String key;

  /// Display precision of an average or a single day.
  final int decimals;

  /// Value as displayed. Sleep is stored in minutes and read in hours.
  double display(double stored) =>
      this == TrendMetric.sleep ? stored / 60.0 : stored;

  /// Strain is a running total that only settles at midnight, so today's
  /// partial value is never averaged, compared or plotted: the strain series
  /// ends at yesterday.
  bool get settlesAtMidnight => this == TrendMetric.strain;
}

/// The four ranges on the switch.
const trendRanges = [7, 30, 90, 365];

/// Days of history the normal range looks back over, and how many of them
/// must be measured before it says anything.
const kBandWindow = 28;
const kBandMinDays = 14;

/// Everything the screen needs, raw: per metric key, date label → stored value.
class TrendData {
  const TrendData(this.today, this.values);

  /// The local day label the ranges end on (inclusive).
  final String today;

  final Map<String, Map<String, double>> values;

  /// Days to read so the longest range, its previous period and the band's
  /// warm-up are all covered.
  static int get lookbackDays => trendRanges.last * 2 + kBandWindow;

  bool get isEmpty => values.values.every((m) => m.isEmpty);

  /// Local day labels, oldest first, ending on [end] (or [today]).
  static List<String> labels(String end, int days) {
    final p = end.split('-').map(int.parse).toList();
    return [
      for (var i = days - 1; i >= 0; i--)
        dayLabelOf(DateTime(p[0], p[1], p[2] - i)),
    ];
  }

  /// Dense display-unit series for [metric] over [days] ending [back] days
  /// before [today]. A day without a stored value is null, never zero.
  List<double?> series(TrendMetric metric, int days, {int back = 0}) {
    final end = back == 0 ? today : dayLabelBefore(today, back)!;
    return [for (final d in labels(end, days)) value(metric, d)];
  }

  /// One day's display-unit value, or null when absent — and always null for
  /// today's still-running strain ([TrendMetric.settlesAtMidnight]).
  double? value(TrendMetric metric, String day) {
    if (metric.settlesAtMidnight && day == today) return null;
    final v = values[metric.key]?[day];
    return v != null && v.isFinite ? metric.display(v) : null;
  }

  /// Median level of [metric] over the [half] days before [day] and the
  /// [half] days from [day] on (never past today), in display units. Null
  /// unless both sides have at least three measured days. Used to state the
  /// levels of a change point that arrived with a date only.
  (double, double)? levelsAround(TrendMetric metric, String day, {int half = 14}) {
    final p = day.split('-').map(int.parse).toList();
    double? at(int offset) {
      final d = dayLabelOf(DateTime(p[0], p[1], p[2] + offset));
      return d.compareTo(today) > 0 ? null : value(metric, d);
    }

    final before = [for (var i = -half; i < 0; i++) ?at(i)]..sort();
    final after = [for (var i = 0; i < half; i++) ?at(i)]..sort();
    if (before.length < 3 || after.length < 3) return null;
    return (_median(before), _median(after));
  }

  /// One range's view of one metric: the series, its average and the delta
  /// against the period immediately before it.
  TrendWindow window(TrendMetric metric, int days) {
    final cur = series(metric, days);
    final prev = series(metric, days, back: days);
    return TrendWindow(
      metric: metric,
      days: days,
      labels: labels(today, days),
      values: cur,
      current: PeriodStat.of(cur, minDays: minDaysFor(days)),
      previous: PeriodStat.of(prev, minDays: minDaysFor(days)),
    );
  }

  /// The HRV series for [days] plus, for every day, the personal normal range
  /// built from the [kBandWindow] days BEFORE it (so a day is judged against
  /// its own past, not against itself).
  List<NormalBand?> hrvBand(int days) {
    final warm = series(TrendMetric.hrv, days + kBandWindow);
    return rollingBand(warm, kBandWindow, kBandMinDays).sublist(kBandWindow);
  }

  /// Strain on day d against recovery the morning after (d + 1), every pair
  /// where both were measured, oldest first.
  List<StrainRecovery> strainVsRecovery(int days) {
    final ls = labels(today, days + 1);
    return [
      for (var i = 0; i + 1 < ls.length; i++)
        if ((
          value(TrendMetric.strain, ls[i]),
          value(TrendMetric.recovery, ls[i + 1]),
        ) case (final s?, final r?))
          StrainRecovery(ls[i], s, r),
    ];
  }

  /// This calendar week (Monday … today) against the whole week before.
  WeekCompare weekCompare(TrendMetric metric) {
    final p = today.split('-').map(int.parse).toList();
    final weekday = DateTime(p[0], p[1], p[2]).weekday; // 1 = Monday
    final thisWeek = series(metric, weekday);
    final lastWeek = series(metric, 7, back: weekday);
    return WeekCompare(
      metric,
      PeriodStat.of(thisWeek, minDays: 1),
      PeriodStat.of(lastWeek, minDays: 3),
    );
  }
}

/// How many measured days an average over [days] needs before it is shown:
/// three for a week, roughly a quarter of the period beyond that, capped so a
/// year is not held hostage by a lost month.
int minDaysFor(int days) => (days / 4).ceil().clamp(3, 30);

class PeriodStat {
  const PeriodStat(this.mean, this.n);

  /// Mean of the measured days, or null when fewer than the minimum exist.
  final double? mean;

  /// Measured days in the period.
  final int n;

  static PeriodStat of(Iterable<double?> values, {required int minDays}) {
    var sum = 0.0, n = 0;
    for (final v in values) {
      if (v == null || !v.isFinite) continue;
      sum += v;
      n++;
    }
    return PeriodStat(n >= minDays && n > 0 ? sum / n : null, n);
  }
}

/// [current] − [previous], or null when either side abstains.
double? periodDelta(PeriodStat current, PeriodStat previous) {
  final c = current.mean, p = previous.mean;
  if (c == null || p == null) return null;
  return c - p;
}

class TrendWindow {
  const TrendWindow({
    required this.metric,
    required this.days,
    required this.labels,
    required this.values,
    required this.current,
    required this.previous,
  });

  final TrendMetric metric;
  final int days;
  final List<String> labels;
  final List<double?> values;
  final PeriodStat current, previous;

  double? get delta => periodDelta(current, previous);
  bool get hasData => current.n > 0;
}

class WeekCompare {
  const WeekCompare(this.metric, this.thisWeek, this.lastWeek);
  final TrendMetric metric;
  final PeriodStat thisWeek, lastWeek;
  double? get delta => periodDelta(thisWeek, lastWeek);
}

class StrainRecovery {
  const StrainRecovery(this.day, this.strain, this.recovery);

  /// The day the strain was accumulated; recovery is the next morning's.
  final String day;
  final double strain, recovery;
}

/// A personal normal range: median ± 1.4826 · MAD (the robust stand-in for
/// one standard deviation).
class NormalBand {
  const NormalBand(this.median, this.spread);
  final double median, spread;
  double get lo => median - spread;
  double get hi => median + spread;
}

double _median(List<double> sorted) {
  final n = sorted.length;
  return n.isOdd
      ? sorted[n ~/ 2]
      : (sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) / 2;
}

/// For every index i, the band over the [window] values strictly before i.
/// Abstains (null) with fewer than [minDays] measured or zero spread.
List<NormalBand?> rollingBand(List<double?> values, int window, int minDays) {
  final out = List<NormalBand?>.filled(values.length, null);
  for (var i = 0; i < values.length; i++) {
    final w = <double>[
      for (var j = math.max(0, i - window); j < i; j++) ?values[j],
    ];
    if (w.length < minDays) continue;
    w.sort();
    final med = _median(w);
    final dev = [for (final v in w) (v - med).abs()]..sort();
    final mad = _median(dev);
    if (mad <= 0) continue;
    out[i] = NormalBand(med, 1.4826 * mad);
  }
  return out;
}

/// A level shift in one metric. Detected locally by [detectShifts], or handed
/// in from elsewhere through [ChangePointSource].
///
/// Unit contract: [before] and [after] are DISPLAY units — sleep in hours,
/// although `metric_series` stores `tst_min` in minutes (see
/// [TrendMetric.display]). A source that only knows the date passes null
/// levels and the direction; the screen then states the levels from the
/// stored series ([TrendData.levelsAround]) or only the direction.
class ChangePoint {
  const ChangePoint(this.metric, this.day, double before, double after)
    : before = before,
      after = after,
      direction = after > before ? 1 : (after < before ? -1 : 0);

  const ChangePoint.dated(this.metric, this.day, this.direction)
    : before = null,
      after = null;

  final TrendMetric metric;

  /// The first day of the new level.
  final String day;
  final double? before, after;

  /// +1 upward, −1 downward.
  final int direction;
}

/// Optional richer change-point feed (e.g. the analytics detector stored with
/// a Garmin ingest). Returns the points per metric it covers between [from]
/// and [to] inclusive; a metric missing from the map — or a null map, when the
/// source has nothing stored — falls back to the local [detectShifts].
abstract interface class ChangePointSource {
  Future<Map<TrendMetric, List<ChangePoint>>?> changePoints(
    String from,
    String to,
  );
}

/// A cheap two-window median shift test: at each day, compare the median of
/// the [half] days before with the [half] days from it on. Flags a shift when
/// the jump exceeds [z] robust spreads of the pooled windows and both sides
/// carry at least two thirds of their days. Overlapping hits collapse to the
/// strongest. O(n · half · log half); a year is a few thousand comparisons.
///
/// The local spread is floored at the series' own day-to-day noise (robust
/// spread of consecutive-day differences / √2, which a level shift barely
/// moves). Without it a briefly quiet stretch shrinks the 28-point MAD and
/// pure noise gets flagged as a "shift" in a few percent of years.
List<ChangePoint> detectShifts(
  TrendMetric metric,
  List<String> labels,
  List<double?> values, {
  int half = 14,
  double z = 3,
}) {
  final need = (half * 2 / 3).ceil();
  final steps = <double>[
    for (var j = 1; j < values.length; j++)
      if ((values[j - 1], values[j]) case (final p?, final q?)) (q - p).abs(),
  ]..sort();
  final floor =
      steps.isEmpty ? 0.0 : 1.4826 * _median(steps) / math.sqrt2;
  final hits = <(int, double, double, double)>[]; // index, score, before, after
  for (var i = half; i + half <= values.length; i++) {
    final a = [for (var j = i - half; j < i; j++) ?values[j]]..sort();
    final b = [for (var j = i; j < i + half; j++) ?values[j]]..sort();
    if (a.length < need || b.length < need) continue;
    final ma = _median(a), mb = _median(b);
    final dev = [
      for (final v in a) (v - ma).abs(),
      for (final v in b) (v - mb).abs(),
    ]..sort();
    final spread = math.max(1.4826 * _median(dev), floor);
    if (spread <= 0) continue;
    final score = (mb - ma).abs() / spread;
    if (score >= z) hits.add((i, score, ma, mb));
  }
  final kept = <(int, double, double, double)>[];
  for (final h in hits) {
    if (kept.isNotEmpty && h.$1 - kept.last.$1 < half) {
      if (h.$2 > kept.last.$2) kept[kept.length - 1] = h;
    } else {
      kept.add(h);
    }
  }
  return [
    for (final h in kept) ChangePoint(metric, labels[h.$1], h.$3, h.$4),
  ];
}
