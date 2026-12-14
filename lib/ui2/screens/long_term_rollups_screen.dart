// Long-term monthly (YYYY-MM) and yearly (YYYY) rollup explorer built strictly
// inside the `lib/ui2/` design system. Turns multi-month and multi-year Garmin
// Connect syncs and GDPR-ZIP exports into immediate longitudinal insight.

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:openstrap_analytics/garmin.dart'
    show GarminMetricDistribution, GarminPeriodSummary;

import '../../import/garmin_ingest.dart';
import '../profile/garmin_connect_screen.dart';
import '../profile/profile.dart' show goto;
import '../studio.dart';
import '../ui2.dart';

enum _RollupMetric {
  readiness,
  hrv,
  rhr,
  strain,
  sleep,
  ctl;

  String label(bool de) => switch (this) {
    readiness => de ? 'Erholung' : 'Recovery',
    hrv => 'HRV',
    rhr => de ? 'Ruhepuls' : 'Resting HR',
    strain => 'Strain',
    sleep => de ? 'Schlaf' : 'Sleep',
    ctl => 'Fitness (CTL)',
  };

  String get unit => switch (this) {
    readiness => '%',
    hrv => 'ms',
    rhr => 'bpm',
    strain => '/21',
    sleep => 'h',
    ctl => 'CTL',
  };

  Color get color => switch (this) {
    readiness => C.green,
    hrv => C.teal,
    rhr => C.red,
    strain => C.orange,
    sleep => C.blue,
    ctl => C.purple,
  };

  GarminMetricDistribution? pick(GarminPeriodSummary s) => switch (this) {
    readiness => s.readinessScore,
    hrv => s.hrvMs,
    rhr => s.rhrBpm,
    strain => s.strainScore,
    sleep => s.sleepHours,
    ctl => s.ctl,
  };

  String format(double v) => switch (this) {
    readiness => '${v.round()}',
    hrv => v.toStringAsFixed(0),
    rhr => v.toStringAsFixed(1),
    strain => v.toStringAsFixed(1),
    sleep => v.toStringAsFixed(1),
    ctl => v.toStringAsFixed(0),
  };
}

class LongTermRollupsScreen extends StatefulWidget {
  /// Optional preloaded rollups for widget tests or instant preview.
  final ({
    List<GarminPeriodSummary> monthly,
    List<GarminPeriodSummary> yearly,
    int totalDays,
  })?
  initialData;

  const LongTermRollupsScreen({super.key, this.initialData});

  @override
  State<LongTermRollupsScreen> createState() => _LongTermRollupsScreenState();
}

class _LongTermRollupsScreenState extends State<LongTermRollupsScreen> {
  int _tab = 0; // 0 = Monate, 1 = Jahre
  _RollupMetric _metric = _RollupMetric.readiness;
  late Future<
    ({
      List<GarminPeriodSummary> monthly,
      List<GarminPeriodSummary> yearly,
      int totalDays,
    })
  >
  _future;

  @override
  void initState() {
    super.initState();
    _future = widget.initialData != null
        ? Future.value(widget.initialData!)
        : GarminIngest.loadPeriodRollups();
  }

  void _reload() {
    setState(() {
      _future = GarminIngest.loadPeriodRollups();
    });
  }

  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    final p = P.of(context);
    final accent = _metric.color;

    return appleSubPage(context, de ? 'Monate & Jahre' : 'Months & Years', [
      StudioTabs(
        [de ? 'Monate' : 'Months', de ? 'Jahre' : 'Years'],
        _tab,
        (i) => setState(() => _tab = i),
        accent: accent,
      ),
      const SizedBox(height: S.x3),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final m in _RollupMetric.values)
              Padding(
                padding: const EdgeInsets.only(right: S.x2),
                child: ChoiceChip(
                  label: Text(m.label(de)),
                  selected: _metric == m,
                  selectedColor: m.color.withValues(alpha: 0.14),
                  labelStyle: F.cap.copyWith(
                    color: _metric == m ? p.on(m.color) : p.ink2,
                    fontWeight: _metric == m
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                  side: BorderSide(
                    color: _metric == m ? p.on(m.color) : p.line,
                  ),
                  onSelected: (_) => setState(() => _metric = m),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: S.x4),
      FutureBuilder(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: S.x8),
              child: Center(child: CircularProgressIndicator.adaptive()),
            );
          }
          if (snap.hasError) {
            return StatusCard(
              de
                  ? 'Verlauf konnte nicht geladen werden'
                  : 'Could not load history',
              de
                  ? 'Die lokalen Daten sind derzeit nicht lesbar.'
                  : 'Local data is currently unavailable.',
              fix: de ? 'Erneut laden' : 'Retry',
              icon: LucideIcons.databaseZap,
              onFix: _reload,
            );
          }
          final data = snap.data!;
          final periods = _tab == 0 ? data.monthly : data.yearly;
          if (periods.isEmpty) {
            return StatusCard(
              de ? 'Noch keine Langzeitdaten' : 'No long-term history yet',
              de
                  ? 'Synchronisiere deine Garmin oder importiere deinen offiziellen Garmin-GDPR-ZIP-Export, um Monate und Jahre zu vergleichen.'
                  : 'Sync your Garmin or import your official Garmin GDPR ZIP export to compare months and years.',
              fix: de ? 'Garmin Connect öffnen' : 'Open Garmin Connect',
              icon: LucideIcons.calendarRange,
              onFix: () async {
                await goto(context, const GarminConnectScreen());
                if (mounted) _reload();
              },
            );
          }

          // Latest first for the list; chronological (up to last 12) for the bar chart.
          final chartPeriods = periods.length > 12
              ? periods.sublist(periods.length - 12)
              : periods;
          final newestFirst = periods.reversed.toList();

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PeriodBarChart(periods: chartPeriods, metric: _metric, de: de),
              const SizedBox(height: S.x4),
              Text(
                de
                    ? '${periods.length} ${_tab == 0 ? (periods.length == 1 ? 'Monat' : 'Monate') : (periods.length == 1 ? 'Jahr' : 'Jahre')} · ${data.totalDays} ${data.totalDays == 1 ? 'Tag' : 'Tage'} ausgewertet'
                    : '${periods.length} ${_tab == 0 ? 'months' : 'years'} · ${data.totalDays} days evaluated',
                style: F.cap.copyWith(color: p.ink3),
              ),
              const SizedBox(height: S.x2),
              Text(
                de
                    ? 'Alle Quellen · Der Bereich P10–90 zeigt, wie stark die mittleren 80 % der Werte schwanken.'
                    : 'All sources · P10–90 shows the range of the middle 80% of observations.',
                style: F.cap.copyWith(color: p.ink3),
              ),
              const SizedBox(height: S.x3),
              for (final summary in newestFirst) ...[
                _PeriodSummaryCard(
                  summary: summary,
                  highlighted: _metric,
                  de: de,
                ),
                const SizedBox(height: S.x3),
              ],
            ],
          );
        },
      ),
    ]);
  }
}

class _PeriodBarChart extends StatelessWidget {
  final List<GarminPeriodSummary> periods;
  final _RollupMetric metric;
  final bool de;

  const _PeriodBarChart({
    required this.periods,
    required this.metric,
    required this.de,
  });

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final vals = [for (final s in periods) metric.pick(s)?.median];
    final present = vals.whereType<double>().toList();
    if (present.isEmpty) {
      return Surface(
        pad: const EdgeInsets.all(S.x4),
        child: Text(
          de
              ? 'Für „${metric.label(de)}“ liegen in diesem Zeitraum noch keine Werte vor.'
              : 'No readings for ${metric.label(de)} in this range yet.',
          style: F.cap.copyWith(color: p.ink3),
        ),
      );
    }
    final maxV = present.reduce((a, b) => a > b ? a : b);
    final minV = present.reduce((a, b) => a < b ? a : b);
    final span = (maxV - minV).abs() < 1e-6
        ? (maxV.abs() > 0 ? maxV : 1.0)
        : (maxV - minV);

    return Surface(
      pad: const EdgeInsets.all(S.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              HealthIcon(
                LucideIcons.barChart3,
                size: 16,
                color: p.on(metric.color),
              ),
              const SizedBox(width: S.x2),
              Text(
                '${metric.label(de)} (${de ? 'Median' : 'median'}, ${metric.unit})',
                style: F.body.copyWith(
                  color: p.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: S.x4),
          SizedBox(
            height: 132,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < periods.length; i++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: _BarColumn(
                        label: _shortPeriod(periods[i].period),
                        value: vals[i],
                        formatted: vals[i] == null
                            ? '—'
                            : metric.format(vals[i]!),
                        fraction: vals[i] == null
                            ? 0.0
                            : (0.25 + 0.75 * ((vals[i]! - minV) / span)).clamp(
                                0.15,
                                1.0,
                              ),
                        color: metric.color,
                        isLatest: i == periods.length - 1,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _shortPeriod(String period) {
    if (period.length == 7) {
      const mNames = [
        'Jan',
        'Feb',
        'Mär',
        'Apr',
        'Mai',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Okt',
        'Nov',
        'Dez',
      ];
      final m = int.tryParse(period.substring(5, 7));
      if (m != null && m >= 1 && m <= 12) return mNames[m - 1];
    }
    return period;
  }
}

class _BarColumn extends StatelessWidget {
  final String label;
  final double? value;
  final String formatted;
  final double fraction;
  final Color color;
  final bool isLatest;

  const _BarColumn({
    required this.label,
    required this.value,
    required this.formatted,
    required this.fraction,
    required this.color,
    required this.isLatest,
  });

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          formatted,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: F.cap.copyWith(
            fontSize: 10,
            color: isLatest ? p.ink : p.ink3,
            fontWeight: isLatest ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: FractionallySizedBox(
              heightFactor: value == null ? 0.04 : fraction,
              widthFactor: 0.72,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: value == null
                      ? p.line
                      : (isLatest ? color : color.withValues(alpha: 0.55)),
                  borderRadius: BorderRadius.circular(5),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: F.cap.copyWith(fontSize: 10, color: p.ink3),
        ),
      ],
    );
  }
}

class _PeriodSummaryCard extends StatelessWidget {
  final GarminPeriodSummary summary;
  final _RollupMetric highlighted;
  final bool de;

  const _PeriodSummaryCard({
    required this.summary,
    required this.highlighted,
    required this.de,
  });

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final workoutHours = summary.totalWorkoutMin / 60.0;
    final sub = [
      '${summary.daysObserved} ${de ? 'Tage' : 'days'}',
      if (summary.workoutCount > 0)
        '${summary.workoutCount} Workouts (${workoutHours.toStringAsFixed(1)} h)',
    ].join(' · ');

    Widget tile(
      String label,
      GarminMetricDistribution? dist,
      String unit, {
      int decimals = 0,
      bool accent = false,
      Color? color,
    }) {
      final text = dist == null
          ? '—'
          : '${dist.median.toStringAsFixed(decimals)}$unit';
      final spread = dist == null || dist.count < 3
          ? null
          : '${dist.p10.toStringAsFixed(decimals)}–${dist.p90.toStringAsFixed(decimals)}';
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: F.cap.copyWith(color: p.ink3)),
            const SizedBox(height: 2),
            Text(
              text,
              style: F.body.copyWith(
                color: accent && color != null ? p.on(color) : p.ink,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (spread != null)
              Text(
                'P10–90: $spread',
                style: F.cap.copyWith(fontSize: 10, color: p.ink3),
              ),
          ],
        ),
      );
    }

    return Surface(
      pad: const EdgeInsets.all(S.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _formatPeriodTitle(summary.period, de),
                  style: F.body.copyWith(
                    color: p.ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(sub, style: F.cap.copyWith(color: p.ink3)),
            ],
          ),
          const SizedBox(height: S.x3),
          Row(
            children: [
              tile(
                de ? 'Erholung' : 'Recovery',
                summary.readinessScore,
                '%',
                accent: highlighted == _RollupMetric.readiness,
                color: C.green,
              ),
              tile(
                'HRV',
                summary.hrvMs,
                ' ms',
                accent: highlighted == _RollupMetric.hrv,
                color: C.teal,
              ),
              tile(
                de ? 'Ruhepuls' : 'RHR',
                summary.rhrBpm,
                ' bpm',
                decimals: 1,
                accent: highlighted == _RollupMetric.rhr,
                color: C.red,
              ),
            ],
          ),
          const SizedBox(height: S.x3),
          Row(
            children: [
              tile(
                'Strain',
                summary.strainScore,
                '',
                decimals: 1,
                accent: highlighted == _RollupMetric.strain,
                color: C.orange,
              ),
              tile(
                de ? 'Schlaf' : 'Sleep',
                summary.sleepHours,
                ' h',
                decimals: 1,
                accent: highlighted == _RollupMetric.sleep,
                color: C.blue,
              ),
              tile(
                'CTL',
                summary.ctl,
                '',
                accent: highlighted == _RollupMetric.ctl,
                color: C.purple,
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _formatPeriodTitle(String period, bool de) {
    if (period.length == 7) {
      const deMonths = [
        'Januar',
        'Februar',
        'März',
        'April',
        'Mai',
        'Juni',
        'Juli',
        'August',
        'September',
        'Oktober',
        'November',
        'Dezember',
      ];
      const enMonths = [
        'January',
        'February',
        'March',
        'April',
        'May',
        'June',
        'July',
        'August',
        'September',
        'October',
        'November',
        'December',
      ];
      final y = period.substring(0, 4);
      final m = int.tryParse(period.substring(5, 7));
      if (m != null && m >= 1 && m <= 12) {
        return '${(de ? deMonths : enMonths)[m - 1]} $y';
      }
    }
    return period;
  }
}
