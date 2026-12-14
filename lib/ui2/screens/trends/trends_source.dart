// Where the Trends screen reads from. Only already-persisted daily scalars
// (`metric_series`) — the same store the months & years rollups aggregate —
// so a parser change elsewhere cannot break this screen.

import '../../../data/day_label.dart';
import '../../../data/db.dart';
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
