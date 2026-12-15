import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:openstrap_analytics/garmin.dart' show kGarminIntradayBucketMs;

import '../../data/db.dart';
import '../../l10n/app_localizations.dart';
import '../grammar.dart';
import '../theme.dart';
import '../skeleton/guide_plot.dart';

/// Persistence contract for the Garmin cards on "Heute".
///
/// Scalars live in `metric_series` (date, key). Keys already written by
/// `garmin_ingest.dart` are marked (today); the rest are expected from the
/// `ps/garmin-felder` analytics lane and are read as soon as they exist.
/// Curves live in the day's `day_result.payload_json` under `series.<key>` as
/// `[{t: epochSeconds, v: value}, ...]`, the shape `hrv_timeline` already uses.
abstract final class GarminTodayKeys {
  static const bodyBatteryMax = 'body_battery_max'; // today
  static const bodyBatteryMin = 'body_battery_min'; // today
  static const bodyBatteryCharged = 'body_battery_charged';
  static const bodyBatteryDrained = 'body_battery_drained';
  static const bodyBatteryAtWake = 'body_battery_at_wake';
  static const bodyBatteryCurve = 'body_battery_curve'; // series, today
  static const stressCurve = 'stress_curve'; // series, today
  static const stressAvg = 'stress'; // today, Garmin days only
  static const stressRestSec = 'stress_rest_sec';
  static const stressLowSec = 'stress_low_sec';
  static const stressMediumSec = 'stress_medium_sec';
  static const stressHighSec = 'stress_high_sec';
  static const hrvLastNight = 'hrv_last_night';
  // Read only for a Garmin day: on a band day the derivation engine writes
  // these from the band's own data, and they must not pass as Garmin values.
  static const rmssd = 'rmssd'; // today: nightly RMSSD, Garmin days only
  static const hrvStatus = 'hrv_status'; // poor=0, low=1, unbalanced=2, balanced=3
  static const hrvWeeklyAvg = 'hrv_weekly_avg';
  static const hrvBaselineLowUpper = 'hrv_baseline_low_upper';
  static const hrvBaselineBalancedLow = 'hrv_baseline_balanced_low';
  static const hrvBaselineBalancedUpper = 'hrv_baseline_balanced_upper';

  static const scalars = [
    bodyBatteryMax, bodyBatteryMin, bodyBatteryCharged, bodyBatteryDrained,
    bodyBatteryAtWake, stressAvg, stressRestSec, stressLowSec,
    stressMediumSec, stressHighSec, hrvLastNight, rmssd, hrvStatus,
    hrvWeeklyAvg, hrvBaselineLowUpper, hrvBaselineBalancedLow,
    hrvBaselineBalancedUpper,
  ];
}

enum HrvStatus { poor, low, unbalanced, balanced }

HrvStatus? hrvStatusOf(double? code) => switch (code?.round()) {
      0 => HrvStatus.poor,
      1 => HrvStatus.low,
      2 => HrvStatus.unbalanced,
      3 => HrvStatus.balanced,
      _ => null,
    };

class BodyBatteryView {
  final double? max, min, charged, drained, atWake;

  /// Garmin's intraday Body Battery (PS-17): `(epochSeconds, level)`, one
  /// point per [bucketSec] bucket; a missing bucket is a gap.
  final List<(int, double)> curve;

  /// Garmin's intraday stress on the same buckets, drawn faintly under the
  /// curve. Never makes the card non-empty on its own.
  final List<(int, double)> stressCurve;
  const BodyBatteryView({this.max, this.min, this.charged, this.drained,
      this.atWake, this.curve = const [], this.stressCurve = const []});

  /// Storage resolution of the intraday curves (analytics' default bucket).
  static const bucketSec = kGarminIntradayBucketMs ~/ 1000;

  /// [curve] split into continuous runs: a new run starts after a bucket
  /// without a point (watch off, not synced yet). Same rule as analytics'
  /// `garminCurveSegments`.
  List<List<(int, double)>> get curveSegments => segmentsOf(curve);

  static List<List<(int, double)>> segmentsOf(List<(int, double)> pts) {
    if (pts.isEmpty) return const [];
    final out = <List<(int, double)>>[];
    var run = <(int, double)>[pts.first];
    for (var i = 1; i < pts.length; i++) {
      if (pts[i].$1 ~/ bucketSec - pts[i - 1].$1 ~/ bucketSec > 1) {
        out.add(run);
        run = <(int, double)>[];
      }
      run.add(pts[i]);
    }
    out.add(run);
    return out;
  }

  /// The latest reading only comes from the curve; without one the card shows
  /// the day's peak, labelled as the peak, never as "current".
  double? get current => curve.isEmpty ? null : curve.last.$2;
  bool get isEmpty => max == null && min == null && charged == null &&
      drained == null && curve.isEmpty;
}

class StressView {
  final double? avg;
  final int? restSec, lowSec, mediumSec, highSec;
  const StressView({this.avg, this.restSec, this.lowSec, this.mediumSec,
      this.highSec});
  List<int>? get buckets {
    final b = [restSec, lowSec, mediumSec, highSec];
    if (b.any((v) => v == null)) return null;
    final out = b.cast<int>();
    return out.fold<int>(0, (a, v) => a + v) > 0 ? out : null;
  }

  bool get isEmpty => avg == null && buckets == null;
}

class HrvStatusView {
  final double? lastNight, weeklyAvg, lowUpper, balancedLow, balancedUpper;
  final HrvStatus? status;
  const HrvStatusView({this.lastNight, this.weeklyAvg, this.lowUpper,
      this.balancedLow, this.balancedUpper, this.status});
  bool get hasBand => balancedLow != null && balancedUpper != null &&
      balancedUpper! > balancedLow!;
  bool get isEmpty => lastNight == null && status == null && weeklyAvg == null;
}

class GarminTodayData {
  final BodyBatteryView bodyBattery;
  final StressView stress;
  final HrvStatusView hrv;

  /// Whether the day's derived row came from the Garmin importer.
  final bool garminDay;
  const GarminTodayData({
    this.bodyBattery = const BodyBatteryView(),
    this.stress = const StressView(),
    this.hrv = const HrvStatusView(),
    this.garminDay = false,
  });

  bool get isEmpty => bodyBattery.isEmpty && stress.isEmpty && hrv.isEmpty;

  /// [garminDay] gates the keys the band's own derivation also writes
  /// (`stress`, `rmssd`); the Garmin-only keys are read either way.
  static GarminTodayData fromMaps(
    Map<String, double?> s, {
    Map<String, dynamic>? series,
    bool garminDay = false,
  }) {
    int? sec(String k) => s[k]?.round();
    return GarminTodayData(
      bodyBattery: BodyBatteryView(
        max: s[GarminTodayKeys.bodyBatteryMax],
        min: s[GarminTodayKeys.bodyBatteryMin],
        charged: s[GarminTodayKeys.bodyBatteryCharged],
        drained: s[GarminTodayKeys.bodyBatteryDrained],
        atWake: s[GarminTodayKeys.bodyBatteryAtWake],
        curve: _points(series?[GarminTodayKeys.bodyBatteryCurve]),
        stressCurve: _points(series?[GarminTodayKeys.stressCurve]),
      ),
      stress: StressView(
        avg: garminDay ? s[GarminTodayKeys.stressAvg] : null,
        restSec: sec(GarminTodayKeys.stressRestSec),
        lowSec: sec(GarminTodayKeys.stressLowSec),
        mediumSec: sec(GarminTodayKeys.stressMediumSec),
        highSec: sec(GarminTodayKeys.stressHighSec),
      ),
      hrv: HrvStatusView(
        lastNight: s[GarminTodayKeys.hrvLastNight] ??
            (garminDay ? s[GarminTodayKeys.rmssd] : null),
        weeklyAvg: s[GarminTodayKeys.hrvWeeklyAvg],
        lowUpper: s[GarminTodayKeys.hrvBaselineLowUpper],
        balancedLow: s[GarminTodayKeys.hrvBaselineBalancedLow],
        balancedUpper: s[GarminTodayKeys.hrvBaselineBalancedUpper],
        status: hrvStatusOf(s[GarminTodayKeys.hrvStatus]),
      ),
      garminDay: garminDay,
    );
  }

  static List<(int, double)> _points(Object? raw) {
    if (raw is! List) return const [];
    final out = <(int, double)>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final t = e['t'], v = e['v'];
      if (t is num && v is num && v.isFinite && v >= 0 && v <= 100) {
        out.add((t.toInt(), v.toDouble()));
      }
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out;
  }

  static Future<GarminTodayData> load(String date) async {
    final values = <String, double?>{};
    for (final k in GarminTodayKeys.scalars) {
      values[k] = await LocalDb.metricValueOn(date, k);
    }
    Map<String, dynamic>? series;
    var garminDay = false;
    final row = await LocalDb.dayResult(date, includeSource: true);
    if (row != null) {
      garminDay = row['series_source'] == kGarminSource ||
          row['series_family'] == kGarminSource;
      try {
        final raw = row['payload_json'];
        final payload = raw is String ? jsonDecode(raw) : null;
        if (payload is Map) {
          garminDay = garminDay || payload['device_family'] == kGarminSource;
          if (payload['series'] is Map) {
            series = Map<String, dynamic>.from(payload['series'] as Map);
          }
        }
      } on FormatException {
        series = null; // the curve is optional; the scalars still stand
      }
    }
    return fromMaps(values, series: series, garminDay: garminDay);
  }
}

/// `source` / `device_family` the Garmin importer stamps on its rows.
const kGarminSource = 'garmin';

String _n(double v) => v.round().toString();

String _noData(AppLocalizations? l, bool isToday) => isToday
    ? (l?.garminCardNoData ?? 'No Garmin data for today yet')
    : (l?.garminCardNoDataDay ?? 'No Garmin data for this day');

/// Shared frame: heading, chevron, loading / empty / failure states.
class _GarminCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color tint;
  final bool loading, failed, empty;
  final String emptyText;
  final String semantics;
  final VoidCallback? onTap;
  final Widget Function() body;
  const _GarminCard({
    required this.title,
    required this.icon,
    required this.tint,
    required this.loading,
    required this.failed,
    required this.empty,
    required this.emptyText,
    required this.semantics,
    required this.onTap,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final l = AppLocalizations.of(context);
    final Widget content;
    if (failed) {
      content = Text(l?.homeLoadFailedTitle ?? 'Could not load today',
          style: F.cap.copyWith(color: p.ink2));
    } else if (loading) {
      content = const Align(
        alignment: AlignmentDirectional.centerStart,
        child: SizedBox.square(
          dimension: 16,
          child: CircularProgressIndicator.adaptive(strokeWidth: 2),
        ),
      );
    } else if (empty) {
      content = Text(emptyText, style: F.cap.copyWith(color: p.ink2));
    } else {
      content = body();
    }
    return Padding(
      padding: const EdgeInsets.only(top: S.x3),
      child: Semantics(
        container: true,
        button: onTap != null,
        label: loading || failed || empty ? null : semantics,
        excludeSemantics: !(loading || failed || empty),
        child: Surface(
          elevation: 0,
          pad: const EdgeInsets.all(S.x4),
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              summaryHeading(
                context,
                Icon(icon, size: 22, color: p.on(tint)),
                title,
                trailing: onTap == null
                    ? null
                    : HealthIcon(CupertinoIcons.chevron_forward,
                        size: 16, color: p.chevron),
              ),
              const SizedBox(height: S.x2),
              content,
            ],
          ),
        ),
      ),
    );
  }
}

class BodyBatteryCard extends StatelessWidget {
  final BodyBatteryView? data;
  final bool loading, failed, isToday;
  final VoidCallback? onTap;

  /// Test seam for the age of the last curve point.
  final DateTime? now;
  const BodyBatteryCard({super.key, required this.data, this.loading = false,
      this.failed = false, this.isToday = true, this.onTap, this.now});

  /// A curve point counts as "now" for this many seconds; older ones say
  /// "Latest" with their time. Wall-clock age, not an animation.
  static const freshSeconds = 30 * 60;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final p = P.of(context);
    final d = data ?? const BodyBatteryView();
    final current = d.current;
    final ringValue = current ?? d.max;
    final at = current == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(d.curve.last.$1 * 1000);
    final nowSec = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    final isFresh = at != null && isToday &&
        nowSec - d.curve.last.$1 <= freshSeconds;
    final ringLabel = current != null
        ? (isFresh
            ? (l?.garminBodyBatteryNow ?? 'Now')
            : (l?.garminBodyBatteryLatest ?? 'Latest'))
        : (isToday
            ? (l?.garminBodyBatteryPeak ?? 'Peak today')
            : (l?.garminBodyBatteryDayPeak ?? 'Day peak'));
    final atText = at == null
        ? null
        : MaterialLocalizations.of(context).formatTimeOfDay(
            TimeOfDay.fromDateTime(at),
            alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    final asOfFull = atText == null
        ? null
        : (l?.garminBodyBatteryAsOf(atText) ?? 'As of $atText');
    // With the intraday chart (PS-17) the time always shows, under the
    // chart; without it, only an old reading names its time.
    final showChart = d.curve.length >= 2;
    final asOf = showChart || isFresh ? null : asOfFull;
    final segments = showChart ? d.curveSegments : const <List<(int, double)>>[];
    final parts = <String>[
      if (ringValue != null) '$ringLabel ${_n(ringValue)}',
      if (asOf != null && asOf.isNotEmpty) asOf,
      if (d.charged != null)
        '${l?.garminBodyBatteryCharged ?? 'Charged'} +${_n(d.charged!)}',
      if (d.drained != null)
        '${l?.garminBodyBatteryDrained ?? 'Drained'} −${_n(d.drained!)}',
      if (current == null && d.min != null)
        '${l?.garminBodyBatteryLow ?? 'Low'} ${_n(d.min!)}',
    ];
    final String semantics;
    if (showChart && current != null && atText != null) {
      final loc = l ?? lookupAppLocalizations(const Locale('en'));
      final level = current.round();
      final summary = d.charged != null && d.drained != null
          ? loc.garminBodyBatteryCurveSummary(
              level, d.charged!.round(), d.drained!.round(), atText)
          : loc.garminBodyBatteryCurveSummaryShort(level, atText);
      semantics = [
        summary,
        if (segments.length > 1) loc.garminBodyBatteryCurveGaps,
      ].join('. ');
    } else {
      semantics =
          '${l?.garminBodyBatteryTitle ?? 'Body Battery'}: ${parts.join(', ')}';
    }
    return _GarminCard(
      title: l?.garminBodyBatteryTitle ?? 'Body Battery',
      icon: LucideIcons.batteryCharging,
      tint: C.teal,
      loading: loading && data == null,
      failed: failed,
      empty: d.isEmpty,
      emptyText: _noData(l, isToday),
      semantics: semantics,
      onTap: onTap,
      body: () {
        final stats = Wrap(
          spacing: S.x3,
          runSpacing: S.x1,
          children: [
            if (d.charged != null)
              _Stat(l?.garminBodyBatteryCharged ?? 'Charged',
                  '+${_n(d.charged!)}', p.on(C.green)),
            if (d.drained != null)
              _Stat(l?.garminBodyBatteryDrained ?? 'Drained',
                  '−${_n(d.drained!)}', p.on(C.orange)),
            if (current == null && d.min != null)
              _Stat(l?.garminBodyBatteryLow ?? 'Low', _n(d.min!), p.ink2),
            if (asOf != null && asOf.isNotEmpty)
              Text(asOf, style: F.cap.copyWith(color: p.ink2)),
          ],
        );
        final ring = ringValue == null
            ? const SizedBox.shrink()
            : _Ring(value: ringValue, label: ringLabel, color: p.on(C.teal),
                track: p.line);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (bigText(context)) ...[
              ring,
              const SizedBox(height: S.x2),
              stats,
            ] else
              Row(children: [
                ring,
                const SizedBox(width: S.x4),
                Expanded(child: stats),
              ]),
            if (showChart) ...[
              const SizedBox(height: S.x3),
              SizedBox(
                key: const ValueKey('body-battery-curve'),
                height: d.stressCurve.isEmpty
                    ? _CurvePainter.lineHeight
                    : _CurvePainter.lineHeight +
                        _CurvePainter.bandGap +
                        _CurvePainter.bandHeight,
                child: CustomPaint(
                  painter: _CurvePainter(
                    segments,
                    d.stressCurve,
                    p.on(C.teal),
                    p.on(C.orange).withValues(alpha: 0.4),
                  ),
                  size: Size.infinite,
                ),
              ),
              const SizedBox(height: S.x1),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: S.x3,
                runSpacing: S.x1,
                children: [
                  if (d.stressCurve.isNotEmpty)
                    _Stat(l?.garminStressTitle ?? 'Stress', '',
                        p.on(C.orange).withValues(alpha: 0.4)),
                  if (asOfFull != null)
                    Text(asOfFull,
                        key: const ValueKey('body-battery-as-of'),
                        style: F.cap.copyWith(color: p.ink2)),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

class StressCard extends StatelessWidget {
  final StressView? data;
  final bool loading, failed, isToday;
  final VoidCallback? onTap;
  const StressCard({super.key, required this.data, this.loading = false,
      this.failed = false, this.isToday = true, this.onTap});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final p = P.of(context);
    final d = data ?? const StressView();
    final buckets = d.buckets;
    final names = [
      l?.garminStressRest ?? 'Rest',
      l?.garminStressLow ?? 'Low',
      l?.garminStressMedium ?? 'Medium',
      l?.garminStressHigh ?? 'High',
    ];
    final colors = [p.on(C.blue), p.on(C.green), p.on(C.orange), p.on(C.red)];
    final total = buckets?.fold<int>(0, (a, v) => a + v) ?? 0;
    String pct(int v) => '${(v * 100 / total).round()} %';
    final parts = <String>[
      if (d.avg != null) '${l?.garminStressAverage ?? 'Average'} ${_n(d.avg!)}',
      if (buckets != null)
        for (var i = 0; i < 4; i++) '${names[i]} ${pct(buckets[i])}',
    ];
    return _GarminCard(
      title: l?.garminStressTitle ?? 'Stress',
      icon: LucideIcons.gauge,
      tint: C.orange,
      loading: loading && data == null,
      failed: failed,
      empty: d.isEmpty,
      emptyText: _noData(l, isToday),
      semantics: '${l?.garminStressTitle ?? 'Stress'}: ${parts.join(', ')}',
      onTap: onTap,
      body: () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (d.avg != null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: S.x2,
              children: [
                Text(_n(d.avg!), style: F.t1.copyWith(color: p.ink)),
                Text(l?.garminStressAverage ?? 'Average',
                    style: F.cap.copyWith(color: p.ink2)),
              ],
            ),
          if (buckets != null) ...[
            const SizedBox(height: S.x2),
            ClipRRect(
              key: const ValueKey('stress-buckets'),
              borderRadius: R.rSm,
              child: SizedBox(
                height: 10,
                child: Row(children: [
                  for (var i = 0; i < 4; i++)
                    if (buckets[i] > 0)
                      Expanded(
                        flex: buckets[i],
                        child: ColoredBox(color: colors[i]),
                      ),
                ]),
              ),
            ),
            const SizedBox(height: S.x2),
            Wrap(
              spacing: S.x3,
              runSpacing: S.x1,
              children: [
                for (var i = 0; i < 4; i++)
                  _Stat(names[i], pct(buckets[i]), colors[i]),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class HrvStatusCard extends StatelessWidget {
  final HrvStatusView? data;
  final bool loading, failed, isToday;
  final VoidCallback? onTap;
  const HrvStatusCard({super.key, required this.data, this.loading = false,
      this.failed = false, this.isToday = true, this.onTap});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final p = P.of(context);
    final d = data ?? const HrvStatusView();
    final (statusText, statusColor) = switch (d.status) {
      HrvStatus.balanced => (l?.garminHrvBalanced ?? 'Balanced', p.on(C.green)),
      HrvStatus.unbalanced =>
        (l?.garminHrvUnbalanced ?? 'Unbalanced', p.on(C.orange)),
      HrvStatus.low => (l?.garminHrvLow ?? 'Low', p.on(C.red)),
      HrvStatus.poor => (l?.garminHrvPoor ?? 'Poor', p.on(C.red)),
      null => (null, p.ink2),
    };
    final night = l?.garminHrvLastNight ?? 'Last night';
    final baseline = l?.garminHrvUsualRange ?? 'Your usual range';
    final parts = <String>[
      ?statusText,
      if (d.lastNight != null) '$night ${_n(d.lastNight!)} ms',
      if (d.hasBand)
        '$baseline ${_n(d.balancedLow!)}–${_n(d.balancedUpper!)} ms',
      if (d.weeklyAvg != null)
        '${l?.garminHrvWeeklyAvg ?? '7-day average'} ${_n(d.weeklyAvg!)} ms',
    ];
    return _GarminCard(
      title: l?.garminHrvTitle ?? 'HRV status',
      icon: LucideIcons.heartPulse,
      tint: C.purple,
      loading: loading && data == null,
      failed: failed,
      empty: d.isEmpty,
      emptyText: _noData(l, isToday),
      semantics: '${l?.garminHrvTitle ?? 'HRV status'}: ${parts.join(', ')}',
      onTap: onTap,
      body: () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: S.x2,
            runSpacing: S.x1,
            children: [
              if (statusText != null)
                Text(statusText, style: F.head.copyWith(color: statusColor)),
              if (d.lastNight != null)
                Text('${_n(d.lastNight!)} ms',
                    style: F.head.copyWith(color: p.ink)),
              if (d.lastNight != null)
                Text(night, style: F.cap.copyWith(color: p.ink2)),
            ],
          ),
          if (d.hasBand && d.lastNight != null) ...[
            const SizedBox(height: S.x3),
            SizedBox(
              key: const ValueKey('hrv-band'),
              height: 18,
              child: CustomPaint(
                painter: _BandPainter(
                  value: d.lastNight!,
                  low: d.balancedLow!,
                  high: d.balancedUpper!,
                  band: p.on(C.green).withValues(alpha: 0.35),
                  track: p.line,
                  marker: p.ink,
                ),
                size: Size.infinite,
              ),
            ),
            const SizedBox(height: S.x1),
            Text('$baseline ${_n(d.balancedLow!)}–${_n(d.balancedUpper!)} ms',
                style: F.cap.copyWith(color: p.ink2)),
          ],
          if (d.weeklyAvg != null) ...[
            const SizedBox(height: S.x1),
            Text(
                '${l?.garminHrvWeeklyAvg ?? '7-day average'} ${_n(d.weeklyAvg!)} ms',
                style: F.cap.copyWith(color: p.ink2)),
          ],
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label, value;
  final Color color;
  const _Stat(this.label, this.value, this.color);
  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 4),
      Text('$label ', style: F.cap.copyWith(color: p.ink2)),
      Text(value, style: F.subhead.copyWith(color: p.ink)),
    ]);
  }
}

class _Ring extends StatelessWidget {
  final double value;
  final String label;
  final Color color, track;
  const _Ring({required this.value, required this.label, required this.color,
      required this.track});
  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final size = bigText(context) ? 104.0 : 76.0;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _RingPainter(value.clamp(0, 100) / 100, color, track),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_n(value), style: F.head.copyWith(color: p.ink)),
              Text(label, style: F.cap.copyWith(color: p.ink2)),
            ]),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter implements GuideRing {
  @override
  Color get guideLineColor => color;

  final double frac;
  final Color color, track;
  _RingPainter(this.frac, this.color, this.track);
  @override
  void paint(Canvas canvas, Size size) {
    const w = 7.0;
    final rect = (Offset.zero & size).deflate(w / 2);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..color = track;
    canvas.drawArc(rect, 0, 2 * math.pi, false, base);
    canvas.drawArc(rect, -math.pi / 2, 2 * math.pi * frac, false,
        base..color = color..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.frac != frac || o.color != color || o.track != track;
}

/// Body Battery as one line per continuous run (a gap is a break, never a
/// bridged line; a lone point is a dot), with Garmin's stress as a faint
/// bar lane underneath on the same time axis.
class _CurvePainter extends CustomPainter implements GuidePlot {
  @override
  Color get guideLineColor => color;

  static const lineHeight = 40.0;
  static const bandGap = 4.0;
  static const bandHeight = 10.0;

  final List<List<(int, double)>> segments;
  final List<(int, double)> stress;
  final Color color, stressColor;
  _CurvePainter(this.segments, this.stress, this.color, this.stressColor);

  @override
  void paint(Canvas canvas, Size size) {
    if (segments.isEmpty) return;
    var t0 = segments.first.first.$1, t1 = segments.last.last.$1;
    if (stress.isNotEmpty) {
      t0 = math.min(t0, stress.first.$1);
      t1 = math.max(t1, stress.last.$1);
    }
    final span = math.max(1, t1 - t0);
    double x(int t) => (t - t0) / span * size.width;
    final lineH = stress.isEmpty
        ? size.height
        : math.max(0.0, size.height - bandGap - bandHeight);
    // Inset by half the stroke so 0 and 100 are not clipped.
    double y(double v) => 1 + (lineH - 2) * (1 - v.clamp(0, 100) / 100);

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = color;
    for (final seg in segments) {
      if (seg.length == 1) {
        canvas.drawCircle(Offset(x(seg.first.$1), y(seg.first.$2)), 1.5,
            Paint()..color = color);
        continue;
      }
      final path = Path()..moveTo(x(seg.first.$1), y(seg.first.$2));
      for (var i = 1; i < seg.length; i++) {
        path.lineTo(x(seg[i].$1), y(seg[i].$2));
      }
      canvas.drawPath(path, line);
    }

    if (stress.isEmpty) return;
    final bottom = size.height;
    final band = Paint()..color = stressColor;
    final w = BodyBatteryView.bucketSec / span * size.width;
    for (final (t, v) in stress) {
      // The last bucket sits at the right edge; pull it back so it stays
      // visible instead of collapsing to zero width.
      final bar = math.max(1.0, w);
      final left = math.min(x(t), size.width - bar);
      final right = math.min(size.width, left + bar);
      final h = math.max(1.0, bandHeight * v.clamp(0, 100) / 100);
      canvas.drawRect(Rect.fromLTRB(left, bottom - h, right, bottom), band);
    }
  }

  @override
  bool shouldRepaint(_CurvePainter o) =>
      o.segments != segments ||
      o.stress != stress ||
      o.color != color ||
      o.stressColor != stressColor;
}

class _BandPainter extends CustomPainter implements GuidePlot {
  @override
  Color get guideLineColor => marker;

  final double value, low, high;
  final Color band, track, marker;
  _BandPainter({required this.value, required this.low, required this.high,
      required this.band, required this.track, required this.marker});
  @override
  void paint(Canvas canvas, Size size) {
    // Scale: the band sits in the middle half, with room either side so a
    // value outside the band still lands on the track.
    final width = high - low;
    final lo = math.min(low - width / 2, value), hi = math.max(high + width / 2, value);
    double x(double v) => (v - lo) / (hi - lo) * size.width;
    final cy = size.height / 2;
    final r = const Radius.circular(4);
    canvas.drawRRect(
        RRect.fromLTRBR(0, cy - 4, size.width, cy + 4, r), Paint()..color = track);
    canvas.drawRRect(RRect.fromLTRBR(x(low), cy - 4, x(high), cy + 4, r),
        Paint()..color = band);
    final mx = x(value).clamp(2.0, size.width - 2);
    canvas.drawRRect(
        RRect.fromLTRBR(mx - 2, 0, mx + 2, size.height, const Radius.circular(2)),
        Paint()..color = marker);
  }

  @override
  bool shouldRepaint(_BandPainter o) =>
      o.value != value || o.low != low || o.high != high || o.marker != marker;
}


/// The Garmin block on "Heute": shown only to someone whose day is a Garmin
/// day (or who is signed in to Garmin), and only once there is something to
/// show. A band-only user never sees it: the band's own stress and HRV are
/// not Garmin values.
class GarminTodaySection extends StatelessWidget {
  final GarminTodayData? data;
  final bool loaded, failed, garminSignedIn, isToday;
  final void Function(String metricKey)? onOpen;
  const GarminTodaySection({
    super.key,
    required this.data,
    required this.loaded,
    this.failed = false,
    required this.garminSignedIn,
    this.isToday = true,
    this.onOpen,
  });

  static bool visible(GarminTodayData? d, {required bool loaded,
      required bool failed, required bool garminSignedIn}) =>
      loaded && !failed && d != null && !d.isEmpty &&
      (garminSignedIn || d.garminDay);

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (d == null ||
        !visible(d, loaded: loaded, failed: failed,
            garminSignedIn: garminSignedIn)) {
      return const SizedBox.shrink();
    }
    VoidCallback? open(String k) => onOpen == null ? null : () => onOpen!(k);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BodyBatteryCard(data: d.bodyBattery, isToday: isToday,
            onTap: open(GarminTodayKeys.bodyBatteryMax)),
        StressCard(data: d.stress, isToday: isToday,
            onTap: open(GarminTodayKeys.stressAvg)),
        HrvStatusCard(data: d.hrv, isToday: isToday, onTap: open('hrv')),
      ],
    );
  }
}
