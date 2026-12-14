// Körper-Check detail: 14-night trend per signal with the personal band,
// recommendations by state, likely cause, reliability and disclaimer.

import 'package:flutter/material.dart';

import 'package:provider/provider.dart';
import '../../import/garmin_ingest.dart';
import '../../state/app_state.dart';
import '../../l10n/app_localizations.dart';
import '../charts.dart' show AxisSpec, LineChart;
import '../grammar.dart' show Surface;
import '../theme.dart';
import 'koerper_check_card.dart';
import 'koerper_check_view_data.dart';
import '../skeleton/guide_plot.dart';

/// Recommendations for a light, in display order.
List<String> koerperRecommendations(AppLocalizations l, KoerperLightView v) => switch (v) {
      KoerperLightView.red => [
          l.koerperRecoLoad,
          l.koerperRecoSleep,
          l.koerperRecoDrink,
          l.koerperRecoSymptoms,
        ],
      KoerperLightView.yellow => [l.koerperRecoSleep, l.koerperRecoDrink, l.koerperRecoSymptoms],
      KoerperLightView.green => [l.koerperRecoKeep],
      KoerperLightView.learning || KoerperLightView.noData => [l.koerperRecoLearning],
    };

String koerperConfidenceName(AppLocalizations l, KoerperConfidenceView c) => switch (c) {
      KoerperConfidenceView.none => l.koerperConfidenceNone,
      KoerperConfidenceView.low => l.koerperConfidenceLow,
      KoerperConfidenceView.medium => l.koerperConfidenceMedium,
      KoerperConfidenceView.high => l.koerperConfidenceHigh,
    };

class KoerperCheckDetail extends StatelessWidget {
  final KoerperCheckViewData data;

  /// Filled by the integrator from the validation report.
  final String? reliabilityText;

  const KoerperCheckDetail({super.key, required this.data, this.reliabilityText});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(context);
    final cause = data.likelyCause;
    final showCause = cause != null &&
        (data.light == KoerperLightView.yellow || data.light == KoerperLightView.red);
    Widget section(String title) => Padding(
          padding: const EdgeInsets.fromLTRB(S.x1, S.x6, S.x1, S.x2),
          child: Semantics(
              header: true,
              child: Text(title, style: F.head.copyWith(color: p.ink))),
        );
    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.bg,
        foregroundColor: p.ink,
        elevation: 0,
        title: Text(l.koerperTitle),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(S.x4, S.x2, S.x4, S.x10),
          children: [
            // Hero.
            Surface(
              elevation: 0,
              pad: const EdgeInsets.all(S.x5),
              child: Row(
                children: [
                  KoerperTrafficLight(
                      light: data.light, damped: data.damped, lamp: S.x10),
                  const SizedBox(width: S.x5),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(koerperSentence(l, data), style: F.t2.copyWith(color: p.ink)),
                        if (data.dampedBy case final damper?) ...[
                          const SizedBox(height: S.x2),
                          Text(l.koerperDamped(koerperCauseName(l, damper)),
                              key: const ValueKey('koerper-damped'),
                              style: F.body.copyWith(color: p.ink2)),
                        ] else if (showCause) ...[
                          const SizedBox(height: S.x2),
                          Text(l.koerperLikelyCause(koerperCauseName(l, cause)),
                              key: const ValueKey('koerper-cause'),
                              style: F.body.copyWith(color: p.ink2)),
                        ],
                        const SizedBox(height: S.x2),
                        Text(
                            l.koerperConfidence(koerperConfidenceName(l, data.confidence)),
                            style: F.cap.copyWith(color: p.ink3)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            section(l.koerperRecoTitle),
            Surface(
              elevation: 0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final r in koerperRecommendations(l, data.light))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: S.x1),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: S.x2, right: S.x3),
                            child: Container(
                              width: S.x2,
                              height: S.x2,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: koerperLightColor(data.light, p)),
                            ),
                          ),
                          Expanded(child: Text(r, style: F.body.copyWith(color: p.ink))),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (context.read<AppState?>() != null)
              _CheckFeedback(key: ValueKey(data.date), data: data),
            section(l.koerperTrendTitle),
            for (final k in KoerperSignalKind.values) ...[
              _TrendCard(kind: k, signal: data.signal(k)),
              const SizedBox(height: S.x3),
            ],
            section(l.koerperReliabilityTitle),
            Surface(
              elevation: 0,
              child: Text(reliabilityText ?? l.koerperReliabilityBody,
                  key: const ValueKey('koerper-reliability'),
                  style: F.body.copyWith(color: p.ink2)),
            ),
            const SizedBox(height: S.x6),
            Text(l.koerperDisclaimer,
                key: const ValueKey('koerper-disclaimer'),
                textAlign: TextAlign.center,
                style: F.cap.copyWith(color: p.ink3)),
          ],
        ),
      ),
    );
  }
}

class _TrendCard extends StatelessWidget {
  final KoerperSignalKind kind;
  final KoerperSignalView? signal;
  const _TrendCard({required this.kind, this.signal});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(context);
    final s = signal;
    final series = s?.series ?? const <double?>[];
    final finite = [for (final v in series) if (v != null && v.isFinite) v];
    final name = koerperSignalName(l, kind);
    final axis = _axis(finite, s);
    return Surface(
      elevation: 0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KoerperSignalRow(kind: kind, signal: s),
          const SizedBox(height: S.x2),
          if (axis == null || finite.length < 2)
            Text('—', style: F.body.copyWith(color: p.ink3))
          else
            Semantics(
              label: l.koerperTrendSemantics(name),
              child: RepaintBoundary(
                child: SizedBox(
                  height: S.x16 + S.x8,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _BandTrendPainter(
                      series: series,
                      axis: axis,
                      low: s?.rangeLow,
                      high: s?.rangeHigh,
                      baseline: s?.baseline,
                      band: p.wash(C.green, strength: .9),
                      baselineColor: p.ink3,
                      line: p.ink,
                      dotInk: p.card,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// An axis covering the series and the band, padded so neither touches the
  /// edge. Null when nothing finite is there to draw.
  AxisSpec? _axis(List<double> finite, KoerperSignalView? s) {
    final all = [
      ...finite,
      if (s?.rangeLow != null) s!.rangeLow!,
      if (s?.rangeHigh != null) s!.rangeHigh!,
    ];
    if (all.isEmpty) return null;
    var lo = all.reduce((a, b) => a < b ? a : b);
    var hi = all.reduce((a, b) => a > b ? a : b);
    final pad = (hi - lo) == 0 ? 1.0 : (hi - lo) * .15;
    lo -= pad;
    hi += pad;
    return AxisSpec(min: lo, max: hi, format: (v) => v.toStringAsFixed(1));
  }
}

class _BandTrendPainter extends CustomPainter implements GuidePlot {
  @override
  Color get guideLineColor => line;

  final List<double?> series;
  final AxisSpec axis;
  final double? low, high, baseline;
  final Color band, baselineColor, line, dotInk;

  _BandTrendPainter({
    required this.series,
    required this.axis,
    required this.low,
    required this.high,
    required this.baseline,
    required this.band,
    required this.baselineColor,
    required this.line,
    required this.dotInk,
  });

  @override
  void paint(Canvas canvas, Size size) {
    double y(double v) => size.height - axis.t(v) * size.height;
    if (low != null && high != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTRB(0, y(high!), size.width, y(low!)), const Radius.circular(R.sm)),
        Paint()..color = band,
      );
    }
    if (baseline != null) {
      final paint = Paint()
        ..color = baselineColor.withValues(alpha: .6)
        ..strokeWidth = 1;
      final by = y(baseline!);
      for (var x = 0.0; x < size.width; x += S.x2) {
        canvas.drawLine(Offset(x, by), Offset((x + S.x1).clamp(0, size.width), by), paint);
      }
    }
    LineChart(series, line,
            axis: axis, fill: false, dots: true, markGaps: true, dotInk: dotInk)
        .paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _BandTrendPainter o) =>
      o.series != series ||
      o.low != low ||
      o.high != high ||
      o.baseline != baseline ||
      o.line != line ||
      o.band != band;
}


class _CheckFeedback extends StatefulWidget {
  final KoerperCheckViewData data;
  const _CheckFeedback({super.key, required this.data});
  @override
  State<_CheckFeedback> createState() => _CheckFeedbackState();
}

class _CheckFeedbackState extends State<_CheckFeedback> {
  bool? answer;
  bool busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      answer = await GarminIngest.checkFeedback(widget.data.date);
    } catch (_) {
      // Unreadable: start without a previous answer, chips still usable.
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _say(String Function(AppLocalizations l) text) {
    if (!mounted) return;
    final l = AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text(l))));
  }

  Future<void> _save(bool sick) async {
    final app = context.read<AppState>();
    setState(() => busy = true);
    try {
      final next = answer == sick ? null : sick;
      try {
        await GarminIngest.recordCheckFeedback(widget.data.date, next,
            signals: {
              for (final s in widget.data.signals)
                if (s.outside) s.signal.name,
            });
      } catch (_) {
        _say((l) => l.devicesRequestNotSaved);
        return;
      }
      answer = next;
      // The answer is stored. A reprojection that cannot run now (a Garmin
      // sync is already running, or it failed) is no failure to save: the
      // next sync evaluates every night with the answer.
      try {
        await app.reprojectGarminDays();
      } catch (_) {
        _say((l) => l.checkFeedbackSavedLater);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    return Padding(
      padding: const EdgeInsets.only(top: S.x4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: S.x2, children: [
          for (final sick in [true, false])
            if (sick || answer == false || widget.data.signals.any((s) => s.outside))
              ChoiceChip(label: Text(sick ? l.checkSickLocal : l.checkFalseLocal),
                selected: answer == sick, onSelected: busy ? null : (_) => _save(sick)),
        ]),
        Text(l.checkLocalNote, style: F.cap.copyWith(color: P.of(context).ink2)),
      ]),
    );
  }
}
