// Where the Trends screen reads from. Only already-persisted daily scalars
// (`metric_series`) — the same store the months & years rollups aggregate —
// so a parser change elsewhere cannot break this screen.

import '../../../data/day_label.dart';
import '../../../data/db.dart';
import '../../../import/garmin_ingest.dart';
import 'trends_model.dart';

/// Reads the raw daily values the screen aggregates. Swappable for tests.
abstract interface class TrendsSource {
  Future<TrendData> load(String today);
}

/// Optional HRV status band from elsewhere (e.g. Garmin's own HRV status
/// baseline once it is persisted). Given one, its band is drawn instead of
/// the locally computed rolling normal range; a day it has no band for
/// abstains.
abstract interface class HrvStatusBandSource {
  Future<Map<String, NormalBand>> bands(String from, String to);
}

/// Garmin's own balanced HRV range, from the `hrv_baseline_balanced_low` /
/// `hrv_baseline_balanced_upper` rows the Garmin ingest stores (PS-07). A day
/// without both edges, or with an empty range, has no band. Band-only users
/// have no rows, so the screen keeps its local range for them.
class StoredHrvStatusBands implements HrvStatusBandSource {
  const StoredHrvStatusBands();

  static const lowKey = 'hrv_baseline_balanced_low';
  static const highKey = 'hrv_baseline_balanced_upper';

  @override
  Future<Map<String, NormalBand>> bands(String from, String to) async {
    final db = await LocalDb.instance;
    final rows = await db.rawQuery(
      'SELECT date, key, value FROM metric_series '
      'WHERE key IN (?, ?) AND date >= ? AND date <= ? AND value IS NOT NULL',
      [lowKey, highKey, from, to],
    );
    final lo = <String, double>{}, hi = <String, double>{};
    for (final r in rows) {
      final d = r['date'], k = r['key'], v = r['value'];
      if (d is! String || v is! num || !v.isFinite) continue;
      (k == lowKey ? lo : hi)[d] = v.toDouble();
    }
    return {
      for (final MapEntry(key: d, value: l) in lo.entries)
        if (hi[d] case final h? when h > l)
          d: NormalBand((l + h) / 2, (h - l) / 2),
    };
  }
}

/// One bounded query over `metric_series`: five keys, the last
/// [TrendData.lookbackDays] days. Three years of history stay a few thousand
/// rows because the longest range never needs more than two years plus the
/// band warm-up.
class LocalTrendsSource implements TrendsSource {
  const LocalTrendsSource();

  @override
  Future<TrendData> load(String today) async {
    final db = await LocalDb.instance;
    final from = dayLabelBefore(today, TrendData.lookbackDays) ?? today;
    final keys = [for (final m in TrendMetric.values) m.key];
    final rows = await db.rawQuery(
      'SELECT date, key, value FROM metric_series '
      'WHERE key IN (${List.filled(keys.length, '?').join(',')}) '
      'AND date >= ? AND date <= ? AND value IS NOT NULL',
      [...keys, from, today],
    );
    final out = {for (final k in keys) k: <String, double>{}};
    for (final r in rows) {
      final d = r['date'], k = r['key'], v = r['value'];
      if (d is! String || k is! String || v is! num) continue;
      final x = v.toDouble();
      if (x.isFinite) out[k]?[d] = x;
    }
    return TrendData(today, out);
  }
}

/// Change points from storage: the analytics regime detector's output that a
/// Garmin ingest writes into its history insights
/// (`GarminIngest.loadHistoryInsights()['change_points']`).
///
/// Stored shape: `{hrv|rhr|sleep_hours|strain: [{date, direction, stat, …}]}`
/// — a date and a direction, no levels. Points come back as
/// [ChangePoint.dated]; the screen states their levels from `metric_series`
/// in display units (sleep: stored in minutes, shown in hours, which is why
/// the key reads `sleep_hours`). Recovery has no stored points and keeps the
/// local detector; no insights at all (band-only users, before the first
/// ingest, after a reset) returns null, so every metric keeps it.
class StoredChangePoints implements ChangePointSource {
  const StoredChangePoints({this.read = GarminIngest.loadHistoryInsights});

  final Future<Map<String, dynamic>?> Function() read;

  static const _keys = {
    'hrv': TrendMetric.hrv,
    'rhr': TrendMetric.rhr,
    'sleep_hours': TrendMetric.sleep,
    'strain': TrendMetric.strain,
  };

  @override
  Future<Map<TrendMetric, List<ChangePoint>>?> changePoints(
    String from,
    String to,
  ) async {
    final cps = (await read())?['change_points'];
    if (cps is! Map) return null;
    final out = <TrendMetric, List<ChangePoint>>{};
    for (final MapEntry(:key, value: metric) in _keys.entries) {
      final list = cps[key];
      if (list is! List) continue;
      out[metric] = [
        for (final e in list)
          if (e is Map &&
              e['date'] is String &&
              (e['date'] as String).compareTo(from) >= 0 &&
              (e['date'] as String).compareTo(to) <= 0)
            ChangePoint.dated(
              metric,
              e['date'] as String,
              (e['direction'] as num?)?.sign.toInt() ?? 0,
            ),
      ];
    }
    return out;
  }
}
