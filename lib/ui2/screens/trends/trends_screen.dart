// Trends: the deep, multi-range replacement for the 7-day statistics tab.
//
// Reads only persisted daily scalars through [TrendsSource]; every number is
// aggregated by the pure functions in trends_model.dart. Change points and the
// HRV status band have optional seams ([ChangePointSource],
// [HrvStatusBandSource]) so a richer detector or Garmin's own HRV status can
// plug in later without touching this file; until then shifts are detected
// locally (cheap two-window median test) and the band is the rolling personal
// normal range.

import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show MaterialLocalizations, Scaffold;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../data/day_label.dart';
import '../../../l10n/app_localizations.dart';
import '../../../l10n/decimal_text.dart';
import '../../../l10n/display_text.dart';
import '../../profile/profile.dart' show ProfileAvatar, goto;
import '../../ui2.dart';
import '../long_term_rollups_screen.dart';
import '../statistics_screen.dart';
import 'trends_model.dart';
import 'trends_source.dart';

class TrendsScreen extends StatefulWidget {
  const TrendsScreen({
    super.key,
    this.onSleep,
    this.onHealth,
    this.source = const LocalTrendsSource(),
    this.changePoints,
    this.hrvStatusBand,
    this.today,
    this.initialDays = 30,
  });

  final VoidCallback? onSleep, onHealth;
  final TrendsSource source;

  /// Optional external change points. Null: shifts are detected locally.
  final ChangePointSource? changePoints;

  /// Optional HRV status band. Null: the rolling personal normal range.
  final HrvStatusBandSource? hrvStatusBand;

  /// The last day of every range; defaults to the local today. A test hook.
  final String? today;

  final int initialDays;

  @override
  State<TrendsScreen> createState() => _TrendsScreenState();
}

class _Loaded {
  const _Loaded(this.data, this.external, this.bands);
  final TrendData data;
  final Map<TrendMetric, List<ChangePoint>>? external;
  final Map<String, NormalBand>? bands;
}

/// One range's aggregates, computed once per range per load.
class _View {
  _View(_Loaded l, this.days)
    : windows = {for (final m in TrendMetric.values) m: l.data.window(m, days)},
      scatter = l.data.strainVsRecovery(days),
      week = [for (final m in TrendMetric.values) l.data.weekCompare(m)],
      _band = _hrvBand(l, days),
      shifts = _shifts(l, days);

  final int days;
  final Map<TrendMetric, TrendWindow> windows;
  final List<StrainRecovery> scatter;
  final List<WeekCompare> week;
  final ({List<NormalBand?> band, bool external}) _band;
  final List<ChangePoint> shifts;

  List<NormalBand?> get hrvBand => _band.band;

  /// Whether [hrvBand] is the external (Garmin) band, not the local one.
  bool get externalBand => _band.external;

  /// The external band when it has at least one day in this range (a day it
  /// has no band for then abstains), else the local rolling normal range.
  /// Never mixed per day: two definitions on one chart would read as a jump.
  static ({List<NormalBand?> band, bool external}) _hrvBand(
    _Loaded l,
    int days,
  ) {
    final ext = l.bands;
    if (ext != null) {
      final out = [
        for (final d in TrendData.labels(l.data.today, days)) ext[d],
      ];
      if (out.any((b) => b != null)) return (band: out, external: true);
    }
    return (band: l.data.hrvBand(days), external: false);
  }

  static List<ChangePoint> _shifts(_Loaded l, int days) {
    final labels = TrendData.labels(l.data.today, days);
    final inRange = labels.toSet();
    ChangePoint levelled(ChangePoint c) {
      if (c.before != null) return c;
      final lv = l.data.levelsAround(c.metric, c.day);
      return lv == null ? c : ChangePoint(c.metric, c.day, lv.$1, lv.$2);
    }

    return [
      for (final m in TrendMetric.values)
        if (l.external?[m] case final stored?) ...[
          for (final c in stored)
            if (inRange.contains(c.day)) levelled(c),
        ]
        // Local fallback. A 7-day range is shorter than the two 14-day
        // windows the test needs.
        else if (days >= 30)
          ...detectShifts(m, labels, l.data.series(m, days)),
    ];
  }
}

class _TrendsScreenState extends State<TrendsScreen> with RevisionReload {
  late int _days = trendRanges.contains(widget.initialDays)
      ? widget.initialDays
      : 30;
  late Future<_Loaded> _future = _start();
  final Map<int, _View> _views = {};
  final Map<TrendMetric, int> _selected = {};
  int? _scatterSelected;

  // A read can fail before the FutureBuilder subscribes (a reload's future is
  // made in setState, the builder sees it a frame later). Mark the error
  // handled now; the builder still receives it and offers the retry.
  Future<_Loaded> _start() {
    final f = _load();
    f.ignore();
    return f;
  }

  Future<_Loaded> _load() async {
    final today = widget.today ?? todayLabel();
    final data = await widget.source.load(today);
    final from = dayLabelBefore(today, TrendData.lookbackDays) ?? today;
    Map<TrendMetric, List<ChangePoint>>? external;
    Map<String, NormalBand>? bands;
    // The optional seams must never take the screen down with them: a failed
    // feed falls back to the local computation.
    if (widget.changePoints case final s?) {
      try {
        external = await s.changePoints(from, today);
      } catch (_) {}
    }
    if (widget.hrvStatusBand case final s?) {
      try {
        bands = await s.bands(from, today);
      } catch (_) {}
    }
    return _Loaded(data, external, bands);
  }

  @override
  void reload() => setState(() {
    _views.clear();
    _future = _start();
  });

  void _setRange(int days) => setState(() {
    _days = days;
    _selected.clear();
    _scatterSelected = null;
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    const accent = C.teal;
    return healthPage(
      context,
      l.trendsTitle,
      accent: accent,
      trailing: const ProfileAvatar(),
      onRefresh: () async => reload(),
      children: [
        Semantics(
          key: const ValueKey('trends-range'),
          container: true,
          child: StudioTabs(
            [for (final d in trendRanges) l.trendsRangeDays(d)],
            trendRanges.indexOf(_days),
            (i) => _setRange(trendRanges[i]),
            accent: accent,
          ),
        ),
        const SizedBox(height: S.x2),
        Wrap(
          spacing: S.x2,
          runSpacing: S.x2,
          children: [
            if (widget.onSleep != null)
              StudioLink(
                l.trendsSleep,
                LucideIcons.moon,
                widget.onSleep,
                tint: C.blueSoft,
                key: const ValueKey('open-sleep'),
              ),
            if (widget.onHealth != null)
              StudioLink(
                l.tabHealth,
                LucideIcons.heartPulse,
                widget.onHealth,
                tint: C.domMove,
                key: const ValueKey('open-health'),
              ),
            StudioLink(
              l.trendsMonthsYears,
              LucideIcons.calendarRange,
              () => goto(context, const LongTermRollupsScreen()),
              tint: C.purple,
              key: const ValueKey('open-long-term-rollups'),
            ),
          ],
        ),
        const SizedBox(height: S.x2),
        FutureBuilder<_Loaded>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return Padding(
                key: const ValueKey('trends-loading'),
                padding: const EdgeInsets.symmetric(vertical: S.x8),
                child: Semantics(
                  label: l.trendsLoading,
                  child: const Center(child: CupertinoActivityIndicator()),
                ),
              );
            }
            if (snap.hasError || snap.data == null) {
              return StatusCard(
                l.trendsLoadError,
                l.trendsLoadErrorBody,
                key: const ValueKey('trends-error'),
                fix: l.trendsRetry,
                icon: LucideIcons.databaseZap,
                onFix: reload,
              );
            }
            final loaded = snap.data!;
            if (loaded.data.isEmpty) {
              return StatusCard(
                l.trendsEmptyTitle,
                l.trendsEmptyBody,
                key: const ValueKey('trends-empty'),
                icon: LucideIcons.chartLine,
              );
            }
            final v = _views[_days] ??= _View(loaded, _days);
            return Column(
              key: ValueKey('trends-$_days'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final m in TrendMetric.values)
                  _TrendCard(
                    key: ValueKey('trend-${m.name}'),
                    window: v.windows[m]!,
                    band: m == TrendMetric.hrv ? v.hrvBand : null,
                    garminBand: m == TrendMetric.hrv && v.externalBand,
                    shifts: [
                      for (final c in v.shifts)
                        if (c.metric == m) c,
                    ],
                    selected: _selected[m] ?? _lastMeasured(v.windows[m]!),
                    onSelect: (i) => setState(() => _selected[m] = i),
                  ),
                _ScatterCard(
                  key: const ValueKey('trend-scatter'),
                  points: v.scatter,
                  selected: _scatterSelected,
                  onSelect: (i) => setState(() => _scatterSelected = i),
                ),
                _WeekCard(key: const ValueKey('trend-week'), rows: v.week),
                if (_days >= 30 || loaded.external != null)
                  _ShiftsCard(
                    key: const ValueKey('trend-shifts'),
                    shifts: v.shifts,
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: S.x4),
        Wrap(
          children: [
            StudioLink(
              l.trendsStatisticsDetail,
              LucideIcons.chartColumn,
              _openStatistics,
              tint: C.domMove,
              key: const ValueKey('open-statistics'),
            ),
          ],
        ),
      ],
    );
  }

  /// The former statistics tab (training and nutrition charts), pushed as a
  /// page. As a tab it sat inside the shell's Scaffold; pushed, it needs its
  /// own, or its period menu has no Material to draw on. Its Sleep/Health
  /// links leave the page before switching tabs, so the tab change is not
  /// hidden underneath it.
  void _openStatistics() => goto(
    context,
    Builder(
      builder: (c) => Scaffold(
        backgroundColor: P.of(c).bg,
        body: StatisticsScreen(
          onSleep: () {
            Navigator.of(c).pop();
            widget.onSleep?.call();
          },
          onHealth: () {
            Navigator.of(c).pop();
            widget.onHealth?.call();
          },
        ),
      ),
    ),
  );
}

/// The selected day before any tap: the last day with a value, not today —
/// today is often still empty (strain never has one).
int _lastMeasured(TrendWindow w) {
  final i = w.values.lastIndexWhere((v) => v != null);
  return i < 0 ? w.days - 1 : i;
}

// ── formatting ───────────────────────────────────────────────────────────────

String _lang(BuildContext c) => Localizations.localeOf(c).languageCode;

String _title(AppLocalizations l, TrendMetric m) => switch (m) {
  TrendMetric.hrv => 'HRV',
  TrendMetric.rhr => l.trendsRhr,
  TrendMetric.sleep => l.trendsSleep,
  TrendMetric.recovery => l.trendsRecovery,
  TrendMetric.strain => l.trendsStrain,
};

String _unit(TrendMetric m) => switch (m) {
  TrendMetric.hrv => 'ms',
  TrendMetric.rhr => 'bpm',
  TrendMetric.sleep => 'h',
  TrendMetric.recovery => '%',
  TrendMetric.strain => '',
};

Color _color(TrendMetric m) => switch (m) {
  TrendMetric.hrv => C.teal,
  TrendMetric.rhr => C.red,
  TrendMetric.sleep => C.blue,
  TrendMetric.recovery => C.green,
  TrendMetric.strain => C.orange,
};

String _value(BuildContext c, TrendMetric m, double? v) {
  if (v == null) return '—';
  return '${displayFixed(v, m.decimals, locale: _lang(c))} ${uiText(c, _unit(m))}'
      .trim();
}

String _signed(BuildContext c, TrendMetric m, double d) {
  final s = displayFixed(d.abs(), m.decimals, locale: _lang(c));
  final zero = double.tryParse(s.replaceAll(',', '.')) == 0;
  final sign = zero ? '±' : (d > 0 ? '+' : '−');
  return '$sign$s ${uiText(c, _unit(m))}'.trim();
}

DateTime _date(String label) {
  final p = label.split('-').map(int.parse).toList();
  return DateTime(p[0], p[1], p[2]);
}

String _day(BuildContext c, String label) =>
    MaterialLocalizations.of(c).formatShortDate(_date(label));

// ── one metric over the range ────────────────────────────────────────────────

class _TrendCard extends StatelessWidget {
  const _TrendCard({
    super.key,
    required this.window,
    required this.band,
    this.garminBand = false,
    required this.shifts,
    required this.selected,
    required this.onSelect,
  });

  final TrendWindow window;
  final List<NormalBand?>? band;

  /// [band] is Garmin's balanced HRV range, not the local 4-week range.
  final bool garminBand;
  final List<ChangePoint> shifts;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final p = P.of(context);
    final m = window.metric;
    final title = _title(l, m);
    final ink = p.on(_color(m));
    final values = window.values;
    final days = window.days;
    final last = days - 1;
    final sel = selected.clamp(0, last);
    final present = values.whereType<double>();
    final bands = band ?? const <NormalBand?>[];
    final axis = AxisSpec.of([
      ...present,
      for (final b in bands)
        if (b != null) ...[b.lo, b.hi],
    ], format: m.decimals > 0 ? axisFixedOrInt : axisInt);
    final dataAxis = present.isEmpty ? null : axis;
    int slot(double x) => (x * last).round().clamp(0, last);
    String reading(int i) {
      final b = i < bands.length ? bands[i] : null;
      final range = b == null
          ? ''
          : ' · ${l.trendsNormalRange} ${_value(context, m, b.lo)}–${_value(context, m, b.hi)}';
      return '${_day(context, window.labels[i])} · ${_value(context, m, values[i])}$range';
    }

    final index = {for (var i = 0; i < days; i++) window.labels[i]: i};
    final marks = [
      for (final c in shifts)
        if (index[c.day] case final i?) i / last,
    ];
    final delta = window.delta;
    final dates = MaterialLocalizations.of(context);
    final notes = [
      if (dataAxis != null) l.trendsDaysWithData(window.current.n, days),
      if (band != null && dataAxis != null)
        garminBand ? l.trendsHrvGarminRangeNote : l.trendsNormalRangeNote,
    ];
    final big = bigText(context);

    return Padding(
      padding: const EdgeInsets.only(top: S.x3),
      child: Surface(
        elevation: 0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: S.x2,
              runSpacing: S.x1,
              children: [
                Text(title, style: F.head.copyWith(color: p.ink)),
                Text(
                  l.trendsAverage(_value(context, m, window.current.mean)),
                  key: ValueKey('avg-${m.name}'),
                  style: F.subhead.copyWith(color: ink),
                ),
              ],
            ),
            const SizedBox(height: S.x1),
            Text(
              delta == null
                  ? l.trendsDeltaUnavailable
                  : l.trendsDelta(_signed(context, m, delta), days),
              key: ValueKey('delta-${m.name}'),
              style: F.cap.copyWith(color: p.ink2),
            ),
            const SizedBox(height: S.x3),
            ChartFrame(
              height: big ? 160 : 120,
              title: '$title · ${l.trendsRangeSemantics(days)}',
              unit: _unit(m),
              series: values,
              yAxis: dataAxis,
              legend: [
                if (band != null && dataAxis != null) ...[
                  (title, ink),
                  (l.trendsNormalRange, ink.withValues(alpha: .35)),
                ],
              ],
              selectedReading: dataAxis == null ? null : reading(sel),
              xLabels: [
                if (dataAxis != null) ...[
                  dates.formatShortMonthDay(_date(window.labels.first)),
                  dates.formatShortMonthDay(_date(window.labels.last)),
                ],
              ],
              xMarks: dataAxis == null ? const [] : marks,
              xMarkLabel: marks.isEmpty ? null : l.trendsShiftMark,
              footnote: notes.isEmpty ? null : notes.join('\n'),
              empty: dataAxis == null
                  ? Text(
                      l.trendsNoReadings,
                      key: ValueKey('empty-${m.name}'),
                      textAlign: TextAlign.center,
                      style: F.body.copyWith(color: p.ink2),
                    )
                  : null,
              child: Scrubber(
                label: title,
                value: sel / last,
                step: 1 / last,
                describe: (x) => reading(slot(x)),
                onChanged: (x) => onSelect(slot(x)),
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: dataAxis == null || band == null
                        ? null
                        : _BandPainter(bands, dataAxis, ink),
                    foregroundPainter: dataAxis == null
                        ? null
                        : LineChart(
                            values,
                            ink,
                            axis: dataAxis,
                            fill: false,
                            dots: days <= 7,
                            dotInk: p.card,
                            markGaps: days <= 30,
                            selectedX: sel / last,
                          ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The personal normal range as a shaded corridor behind the line. A day
/// without a band (warm-up, zero spread) is a gap, never an interpolation.
class _BandPainter extends CustomPainter {
  _BandPainter(this.band, this.axis, this.color);
  final List<NormalBand?> band;
  final AxisSpec axis;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final n = band.length;
    if (n < 2) return;
    double x(int i) => size.width * i / (n - 1);
    double y(double v) => size.height - axis.t(v) * size.height;
    final fill = Paint()..color = color.withValues(alpha: .16);
    var i = 0;
    while (i < n) {
      if (band[i] == null) {
        i++;
        continue;
      }
      var j = i;
      while (j + 1 < n && band[j + 1] != null) {
        j++;
      }
      final path = Path()..moveTo(x(i), y(band[i]!.hi));
      for (var k = i + 1; k <= j; k++) {
        path.lineTo(x(k), y(band[k]!.hi));
      }
      for (var k = j; k >= i; k--) {
        path.lineTo(x(k), y(band[k]!.lo));
      }
      path.close();
      if (i == j) {
        // A lone day: a short bar so it is still visible.
        canvas.drawRect(
          Rect.fromLTRB(x(i) - 1.5, y(band[i]!.hi), x(i) + 1.5, y(band[i]!.lo)),
          fill,
        );
      } else {
        canvas.drawPath(path, fill);
      }
      i = j + 1;
    }
  }

  @override
  bool shouldRepaint(covariant _BandPainter old) =>
      old.band != band || old.axis != axis || old.color != color;
}

// ── recovery vs strain ───────────────────────────────────────────────────────

class _ScatterCard extends StatelessWidget {
  const _ScatterCard({
    super.key,
    required this.points,
    required this.selected,
    required this.onSelect,
  });

  final List<StrainRecovery> points;
  final int? selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final p = P.of(context);
    final ink = p.on(_color(TrendMetric.recovery));
    final n = points.length;
    final enough = n >= 3;
    final yAxis = enough
        ? AxisSpec.of([for (final q in points) q.recovery])
        : null;
    final xAxis = enough
        ? AxisSpec.of([
            for (final q in points) q.strain,
          ], format: axisFixedOrInt)
        : null;
    final int sel = (selected ?? n - 1).clamp(0, math.max(0, n - 1)).toInt();
    String reading(int i) {
      final q = points[i];
      return l.trendsScatterReading(
        _day(context, q.day),
        _value(context, TrendMetric.strain, q.strain),
        _value(context, TrendMetric.recovery, q.recovery),
      );
    }

    int nearest(Offset f) {
      var best = 0;
      var bestD = double.infinity;
      for (var i = 0; i < n; i++) {
        final dx = xAxis!.t(points[i].strain) - f.dx;
        final dy = (1 - yAxis!.t(points[i].recovery)) - f.dy;
        final d = dx * dx + dy * dy;
        if (d < bestD) {
          bestD = d;
          best = i;
        }
      }
      return best;
    }

    int slot(double x) => (x * (n - 1)).round().clamp(0, n - 1);
    final title = l.trendsScatterTitle;

    return Padding(
      padding: const EdgeInsets.only(top: S.x3),
      child: Surface(
        elevation: 0,
        child: ChartFrame(
          height: bigText(context) ? 200 : 160,
          title: title,
          unit: '%',
          yAxis: yAxis,
          selectedReading: enough ? reading(sel) : null,
          xLabels: [
            if (xAxis != null) ...[
              '${l.trendsStrain} ${xAxis.format(xAxis.min)}',
              xAxis.format(xAxis.max),
            ],
          ],
          footnote: enough ? l.trendsScatterNote : null,
          empty: enough
              ? null
              : Text(
                  l.trendsScatterEmpty,
                  key: const ValueKey('empty-scatter'),
                  textAlign: TextAlign.center,
                  style: F.body.copyWith(color: p.ink2),
                ),
          child: !enough
              ? const SizedBox.shrink()
              : Scrubber(
                  label: title,
                  value: sel / (n - 1),
                  step: 1 / (n - 1),
                  positionAt: (f) => nearest(f) / (n - 1),
                  describe: (x) => reading(slot(x)),
                  onChanged: (x) => onSelect(slot(x)),
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _ScatterPainter(
                        points,
                        xAxis!,
                        yAxis!,
                        ink,
                        sel,
                        p.card,
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _ScatterPainter extends CustomPainter {
  _ScatterPainter(
    this.points,
    this.x,
    this.y,
    this.color,
    this.selected,
    this.knockout,
  );
  final List<StrainRecovery> points;
  final AxisSpec x, y;
  final Color color, knockout;
  final int selected;

  @override
  void paint(Canvas canvas, Size size) {
    Offset at(StrainRecovery q) => Offset(
      x.t(q.strain) * size.width,
      size.height - y.t(q.recovery) * size.height,
    );
    // Thousands of dots on a year are one draw call.
    canvas.drawPoints(
      PointMode.points,
      [for (final q in points) at(q)],
      Paint()
        ..color = color.withValues(alpha: .5)
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
    if (selected >= 0 && selected < points.length) {
      final c = at(points[selected]);
      canvas.drawCircle(c, 6, Paint()..color = color);
      canvas.drawCircle(c, 2.5, Paint()..color = knockout);
    }
  }

  @override
  bool shouldRepaint(covariant _ScatterPainter old) =>
      old.points != points ||
      old.x != x ||
      old.y != y ||
      old.color != color ||
      old.selected != selected ||
      old.knockout != knockout;
}

// ── this week vs last week ───────────────────────────────────────────────────

class _WeekCard extends StatelessWidget {
  const _WeekCard({super.key, required this.rows});
  final List<WeekCompare> rows;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final p = P.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: S.x3),
      child: Surface(
        elevation: 0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.trendsWeekTitle, style: F.head.copyWith(color: p.ink)),
            for (final r in rows) ...[
              const SizedBox(height: S.x3),
              Text(
                _title(l, r.metric),
                style: F.body.copyWith(
                  color: p.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Wrap(
                key: ValueKey('week-${r.metric.name}'),
                spacing: S.x3,
                runSpacing: S.x1,
                children: [
                  Text(
                    '${l.trendsThisWeek} ${_value(context, r.metric, r.thisWeek.mean)}',
                    style: F.cap.copyWith(color: p.ink),
                  ),
                  Text(
                    '${l.trendsLastWeek} ${_value(context, r.metric, r.lastWeek.mean)}',
                    style: F.cap.copyWith(color: p.ink2),
                  ),
                  if (r.delta case final d?)
                    Text(
                      _signed(context, r.metric, d),
                      style: F.cap.copyWith(
                        color: p.on(_color(r.metric)),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── shifts ───────────────────────────────────────────────────────────────────

class _ShiftsCard extends StatelessWidget {
  const _ShiftsCard({super.key, required this.shifts});
  final List<ChangePoint> shifts;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final p = P.of(context);
    final newest = [...shifts]..sort((a, b) => b.day.compareTo(a.day));
    return Padding(
      padding: const EdgeInsets.only(top: S.x3),
      child: Surface(
        elevation: 0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.trendsShiftsTitle, style: F.head.copyWith(color: p.ink)),
            const SizedBox(height: S.x2),
            if (newest.isEmpty)
              Text(l.trendsNoShifts, style: F.body.copyWith(color: p.ink2))
            else
              for (final c in newest)
                Padding(
                  padding: const EdgeInsets.only(top: S.x1),
                  child: Text(switch ((c.before, c.after)) {
                    (final b?, final a?) => l.trendsShiftLine(
                      _title(l, c.metric),
                      _value(context, c.metric, b),
                      _value(context, c.metric, a),
                      _day(context, c.day),
                    ),
                    // A stored point whose levels the series cannot state.
                    _ =>
                      (c.direction >= 0 ? l.trendsShiftUp : l.trendsShiftDown)(
                        _title(l, c.metric),
                        _day(context, c.day),
                      ),
                  }, style: F.body.copyWith(color: p.ink)),
                ),
          ],
        ),
      ),
    );
  }
}
