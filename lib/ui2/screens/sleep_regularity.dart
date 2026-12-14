// Sleep regularity card on the Sleep tab: SRI, 7-day sleep debt, social
// jetlag and chronotype.
//
// DATA ROUTE. SRI, social jetlag and chronotype come from the analytics'
// `evaluateGarminSleepLongTerm` (GarminSleepLongTerm). The Garmin ingest
// already persists its JSON in garmin_history_insights.json
// (`GarminIngest.loadHistoryInsights()`, key `sleep_long_term`), so this card
// only reads it; it computes nothing of its own. The analytics' own
// `sleep_debt` is a free-night vs habitual gap over the whole history, not a
// 7-day debt, so the 7-day figure here is summed per night from the stored
// `tst_min` series against the night's need. The need is `sleep_need_min`
// where it exists (written by the cross-day pass, only for days the app was
// open, with no backfill), else Garmin's per-day `sleep_need_eval_min` (written
// by the ingest for every imported day). Every value abstains on its own:
// absent input shows "—", never a default.
//
// VISIBILITY. This is a Garmin card: without the stored insights (a band-only
// user, or before the first Garmin ingest) it is not shown at all, so nobody
// without Garmin is told to wait for Garmin sleep.

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/day_label.dart';
import '../../import/garmin_ingest.dart';
import '../../l10n/app_localizations.dart';
import '../ui2.dart';
import 'home_screen.dart' show pointsOf, repoOf;

/// Fewest nights with both a need and a sleep total before the 7-day debt is
/// shown.
const int sleepDebtMinNights = 3;

enum ChronotypeBand { early, middle, late }

/// The analytics' five MCTQ labels folded to three.
ChronotypeBand? chronotypeBandOf(String? label) {
  final s = label?.toLowerCase().trim();
  if (s == null || s.isEmpty) return null;
  if (s.contains('early')) return ChronotypeBand.early;
  if (s.contains('evening') || s.contains('late')) return ChronotypeBand.late;
  if (s.contains('intermediate')) return ChronotypeBand.middle;
  return null;
}

/// Sum over the last 7 local days (ending [today]) of `max(0, need − slept)`
/// in minutes, over nights that carry both. The need is [needMinByDay] for the
/// day, else [evalNeedMinByDay] (Garmin's own per-day need). Null below
/// [sleepDebtMinNights] such nights.
double? sevenDayDebtMin(
  Map<String, double> needMinByDay,
  Map<String, double> sleptMinByDay, {
  required String today,
  Map<String, double> evalNeedMinByDay = const {},
}) {
  final base = DateTime.tryParse(today);
  if (base == null) return null;
  var nights = 0;
  var debt = 0.0;
  for (var i = 0; i < 7; i++) {
    // Calendar arithmetic, not 86400 s steps (DST).
    final day = dayLabelOf(DateTime(base.year, base.month, base.day - i));
    final own = needMinByDay[day];
    final need = own != null && own.isFinite && own > 0
        ? own
        : evalNeedMinByDay[day];
    final slept = sleptMinByDay[day];
    if (need == null || slept == null || !need.isFinite || !slept.isFinite ||
        need <= 0 || slept < 0) {
      continue;
    }
    nights++;
    if (need > slept) debt += need - slept;
  }
  return nights < sleepDebtMinNights ? null : debt;
}

class SleepRegularity {
  final double? sri;
  final double? debt7Min;
  final double? jetlagHours; // signed, positive: free days run later
  final ChronotypeBand? chronotype;

  const SleepRegularity({
    this.sri,
    this.debt7Min,
    this.jetlagHours,
    this.chronotype,
  });

  bool get isEmpty =>
      sri == null && debt7Min == null && jetlagHours == null &&
      chronotype == null;

  /// Whether [insights] carry the Garmin long-term sleep block at all.
  static bool hasGarminInsights(Map<String, dynamic>? insights) =>
      insights?['sleep_long_term'] is Map;

  /// Parses the stored `sleep_long_term` block; an absent metric is `'—'`.
  static SleepRegularity fromInsights(Map<String, dynamic>? insights,
      {double? debt7Min}) {
    final lt = insights?['sleep_long_term'];
    Map? valueOf(String key) {
      final m = lt is Map ? lt[key] : null;
      final v = m is Map ? m['value'] : null;
      return v is Map ? v : null;
    }

    double? num0(Map? m, String k) {
      final v = m?[k];
      return v is num && v.isFinite ? v.toDouble() : null;
    }

    final sri = num0(valueOf('sri'), 'sri');
    return SleepRegularity(
      // Phillips SRI runs −100..100; shown as is, below 0 included.
      sri: sri,
      debt7Min: debt7Min,
      jetlagHours: num0(valueOf('social_jetlag'), 'sjl_hours'),
      chronotype:
          chronotypeBandOf(valueOf('chronotype')?['type_label'] as String?),
    );
  }
}

/// Loads the stored insights and nightly series, then draws the card.
class SleepRegularitySection extends StatefulWidget {
  const SleepRegularitySection({super.key});

  @override
  State<SleepRegularitySection> createState() => _SleepRegularitySectionState();
}

class _SleepRegularitySectionState extends State<SleepRegularitySection>
    with RevisionReload {
  SleepRegularity? _data;

  @override
  void reload() => _load();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final token = beginRead(#sleepRegularity);
    final repo = repoOf(context);
    final insights = await GarminIngest.loadHistoryInsights();
    if (!SleepRegularity.hasGarminInsights(insights)) {
      if (stillNewest(#sleepRegularity, token)) setState(() => _data = null);
      return;
    }
    double? debt;
    if (repo != null) {
      try {
        Map<String, double> byDay(Object? chart) => {
              for (final pt in pointsOf(chart))
                dayLabelOf(DateTime.fromMillisecondsSinceEpoch(pt.t * 1000)):
                    pt.v,
            };
        final need = byDay(await repo.getChart('sleep_need_min'));
        final evalNeed = byDay(await repo.getChart('sleep_need_eval_min'));
        final slept = byDay(await repo.getChart('tst_min'));
        debt = sevenDayDebtMin(need, slept,
            today: todayLabel(), evalNeedMinByDay: evalNeed);
      } catch (_) {
        debt = null;
      }
    }
    if (!stillNewest(#sleepRegularity, token)) return;
    setState(() =>
        _data = SleepRegularity.fromInsights(insights, debt7Min: debt));
  }

  @override
  Widget build(BuildContext c) {
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    return SleepRegularityCard(data: d);
  }
}

class SleepRegularityCard extends StatelessWidget {
  final SleepRegularity data;
  const SleepRegularityCard({super.key, required this.data});

  @override
  Widget build(BuildContext c) {
    final l = AppLocalizations.of(c) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(c);
    final d = data;
    final child = d.isEmpty
        ? Row(children: [
            Icon(LucideIcons.moonStar, color: p.ink3, size: S.x6),
            const SizedBox(width: S.x3),
            Expanded(
              child: Text(l.sleepRegularityEmpty,
                  style: F.body.copyWith(color: p.ink2)),
            ),
          ])
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _row(c, l.sleepRegularitySriLabel,
                d.sri == null ? '—' : d.sri!.round().toString(),
                l.sleepRegularitySriHint),
            Divider(color: p.line, height: S.x6),
            _row(c, l.sleepRegularityDebtLabel,
                d.debt7Min == null ? '—' : _hm(l, d.debt7Min!),
                l.sleepRegularityDebtHint),
            Divider(color: p.line, height: S.x6),
            _row(
                c,
                l.sleepRegularityJetlagLabel,
                d.jetlagHours == null
                    ? '—'
                    : _hm(l, d.jetlagHours!.abs() * 60),
                l.sleepRegularityJetlagHint),
            Divider(color: p.line, height: S.x6),
            _row(c, l.sleepRegularityChronotypeLabel,
                _chronotype(l, d.chronotype), l.sleepRegularityChronotypeHint),
          ]);
    return Section(l.sleepRegularityTitle, Surface(child: child));
  }

  static String _hm(AppLocalizations l, double minutes) {
    final m = minutes.round();
    return l.sleepRegularityHoursMinutes(m ~/ 60, m % 60);
  }

  static String _chronotype(AppLocalizations l, ChronotypeBand? b) =>
      switch (b) {
        ChronotypeBand.early => l.sleepRegularityChronotypeEarly,
        ChronotypeBand.middle => l.sleepRegularityChronotypeMiddle,
        ChronotypeBand.late => l.sleepRegularityChronotypeLate,
        null => '—',
      };

  Widget _row(BuildContext c, String label, String value, String hint) {
    final p = P.of(c);
    return Semantics(
      container: true,
      label: '$label: $value. $hint',
      excludeSemantics: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: S.x2,
          children: [
            Text(label, style: F.subhead.copyWith(color: p.ink)),
            Text(value, style: F.n24.copyWith(color: p.ink)),
          ],
        ),
        const SizedBox(height: S.x1),
        Text(hint, style: F.cap.copyWith(color: p.ink3)),
      ]),
    );
  }
}
