// Körper-Check for "Heute": loads tonight's verdict and hands it to a builder.
//
// The shell (app.dart) wraps the Garmin Today page in [KoerperCheckToday] and
// passes the result on as `GrowthDashboard.koerperCheck`. It re-reads on
// [AppState.insightsRevision] (RevisionReload), which every Garmin sync ticks,
// so the card follows a new night like the rest of Today.

import 'package:flutter/widgets.dart';
import 'package:openstrap_analytics/garmin.dart' show KoerperCheckHistory;

import '../../data/day_label.dart';
import '../../import/garmin_ingest.dart';
import '../revision.dart';
import 'koerper_check_view_data.dart';

/// Tonight's Körper-Check from the stored Garmin history (the same days the
/// last ingest evaluated and stored), or null: no Garmin history, no verdict,
/// or a newest night older than yesterday (a watch left in a drawer must not
/// keep showing an old light as today's).
Future<KoerperCheckViewData?> loadTodayKoerperCheck({DateTime? now}) async {
  final v = koerperCheckViewDataFromEngine(
    await GarminIngest.loadKoerperCheckHistory(),
  );
  if (v == null) return null;
  final t = now ?? DateTime.now();
  final yesterday = dayLabelOf(DateTime(t.year, t.month, t.day - 1));
  return v.date.compareTo(yesterday) < 0 ? null : v;
}

/// The Körper-Check of [day] itself, for a past day picked on Today. The
/// history is cut at [day], so the trends end there too and nothing from a
/// later night leaks in. Null when [day] has no verdict of its own — never the
/// nearest other night's light under [day]'s date.
Future<KoerperCheckViewData?> loadKoerperCheckForDay(String day) async {
  final history = await GarminIngest.loadKoerperCheckHistory();
  if (history == null) return null;
  final upTo = [
    for (final d in history.days)
      if (d.date.compareTo(day) <= 0) d,
  ];
  if (upTo.isEmpty || upTo.last.date != day) return null;
  return koerperCheckViewDataFromEngine(
    KoerperCheckHistory(days: upTo, trends: history.trends),
  );
}

class KoerperCheckToday extends StatefulWidget {
  final Widget Function(BuildContext context, KoerperCheckViewData? data)
      builder;

  /// Seam for tests; [loadTodayKoerperCheck] by default.
  final Future<KoerperCheckViewData?> Function()? load;

  const KoerperCheckToday({super.key, required this.builder, this.load});

  @override
  State<KoerperCheckToday> createState() => _KoerperCheckTodayState();
}

class _KoerperCheckTodayState extends State<KoerperCheckToday>
    with RevisionReload {
  KoerperCheckViewData? _data;

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  Future<void> reload() async {
    final token = beginRead(#koerper);
    try {
      final v = await (widget.load ?? loadTodayKoerperCheck)();
      if (stillNewest(#koerper, token)) setState(() => _data = v);
    } catch (_) {
      // A failed read keeps the last verdict; the next revision retries.
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _data);
}
