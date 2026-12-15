// Fitness age and VO2max card on the Health tab.
//
// DATA ROUTE (PS-12). Garmin's own VO2max comes first: the Garmin ingest
// stores the value Garmin recorded with each activity in
// `sessions.garmin_vo2max`, read through `getChart('garmin_vo2max')` (one
// value per day, the latest activity). Chosen over a separate daily series
// because the activity row already carries it, with its date, and a stale
// value ages out by the same 90-day window as the run estimates. Garmin
// smooths its VO2max itself, so its LATEST value within the window is used
// as is, never a median of Garmin values.
//
// Fallback: the app's own per-run submax estimate,
// `sessions.vo2max_estimate`, read through `getChart('vo2max_estimate')`. The
// standing VO2max and the fitness age are the analytics' `vo2maxStanding` and
// `fitnessAge` (clinical/vo2max_standing.dart); both abstain on thin input
// (fewer than three runs in 90 days, or no age/sex in the profile) and so
// does this card. A short line under the value names the source.
//
// CATEGORY BAR. Placed against the HUNT 3 mean for the wearer's age and sex
// (Loe et al. 2013, the same table the analytics' fitness age uses), in steps
// of half and one and a half population SDs (~8 mL/kg/min, per the analytics'
// header). A display band, not a metric. The table is a copy of the
// analytics' private one until analytics makes it public;
// test/sleep_regularity_fitness_age_test.dart pins the two together.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:openstrap_analytics/onehz.dart' as ana;

import '../../data/day_label.dart' show dayLabelOf;
import '../../l10n/app_localizations.dart';
import '../../l10n/decimal_text.dart' show displayFixed;
import '../ui2.dart';
import 'home_screen.dart' show ChartPoint, pointsOf, repoOf;
import '../skeleton/guide_plot.dart';

enum Vo2Category { veryPoor, poor, fair, good, excellent }

/// Where the card's VO2max came from.
enum Vo2Source { garmin, ownRuns }

const List<double> _normAges = [24.5, 34.5, 44.5, 54.5, 64.5, 74.5];
const List<double> _normMen = [54.4, 49.1, 47.2, 42.6, 39.2, 35.3];
const List<double> _normWomen = [43.0, 40.0, 38.4, 34.4, 31.1, 28.3];
const double vo2PopulationSd = 8.0;

/// HUNT 3 mean VO2max for [age] and [sex] (`'m'`/`'f'`), linear between decade
/// midpoints and flat outside. Null for an unknown sex.
double? vo2ReferenceMean(int age, String? sex) {
  final norm = switch (sex) { 'm' => _normMen, 'f' => _normWomen, _ => null };
  if (norm == null) return null;
  final a = age.toDouble();
  if (a <= _normAges.first) return norm.first;
  if (a >= _normAges.last) return norm.last;
  for (var i = 0; i < norm.length - 1; i++) {
    if (a <= _normAges[i + 1]) {
      final t = (a - _normAges[i]) / (_normAges[i + 1] - _normAges[i]);
      return norm[i] + t * (norm[i + 1] - norm[i]);
    }
  }
  return norm.last;
}

/// Category boundaries (4 cut points, ascending) for [age] and [sex].
List<double>? vo2CategoryCuts(int age, String? sex) {
  final m = vo2ReferenceMean(age, sex);
  if (m == null) return null;
  const s = vo2PopulationSd;
  return [m - 1.5 * s, m - 0.5 * s, m + 0.5 * s, m + 1.5 * s];
}

Vo2Category? vo2CategoryOf(double vo2max, int age, String? sex) {
  final cuts = vo2CategoryCuts(age, sex);
  if (cuts == null || !vo2max.isFinite || vo2max <= 0) return null;
  var i = 0;
  while (i < cuts.length && vo2max >= cuts[i]) {
    i++;
  }
  return Vo2Category.values[i];
}

class FitnessAgeData {
  final List<ChartPoint> estimates; // per-run (or per Garmin day), oldest first
  final double? vo2max; // Garmin's latest or the own median; null abstains
  final Vo2Source? source; // null exactly when [vo2max] is null
  final double? fitnessAge;
  final bool fitnessAgeClamped;
  final int? ageYears;
  final String? sex;
  final Vo2Category? category;

  const FitnessAgeData({
    this.estimates = const [],
    this.vo2max,
    this.source,
    this.fitnessAge,
    this.fitnessAgeClamped = false,
    this.ageYears,
    this.sex,
    this.category,
  });

  bool get hasProfile =>
      ageYears != null && (sex == 'm' || sex == 'f');

  /// An age the fitness-age model does not cover (analytics: 18..110).
  bool get ageOutOfRange =>
      ageYears != null && (ageYears! < 18 || ageYears! > 110);

  /// Builds the card's data from Garmin's VO2max values ([garmin], one per
  /// day) or, without a recent one, from the app's per-run [estimates].
  static FitnessAgeData compute(
    List<ChartPoint> estimates, {
    required int nowSec,
    List<ChartPoint> garmin = const [],
    int? ageYears,
    String? sex,
  }) {
    final cutoff = nowSec - ana.vo2maxStandingWindowDays * 86400;
    // Garmin's points sit at local noon of their day, so "not in the future"
    // is a day comparison: a VO2max measured this morning is today's even
    // before 12:00 (an epoch `<= nowSec` dropped it until noon).
    String dayOf(int sec) =>
        dayLabelOf(DateTime.fromMillisecondsSinceEpoch(sec * 1000));
    final today = dayOf(nowSec);
    final garminPts = [
      for (final p in garmin)
        if (p.v.isFinite &&
            p.v > 0 &&
            p.t >= cutoff &&
            dayOf(p.t).compareTo(today) <= 0)
          p,
    ]..sort((a, b) => a.t.compareTo(b.t));
    final pts = [...estimates]..sort((a, b) => a.t.compareTo(b.t));
    final double? vo2;
    final double confidence;
    final Vo2Source? source;
    final List<ChartPoint> shown;
    if (garminPts.isNotEmpty) {
      vo2 = garminPts.last.v;
      confidence = ana.vo2maxStandingConfidence;
      source = Vo2Source.garmin;
      shown = garminPts;
    } else {
      final standing = ana.vo2maxStanding(
        [for (final p in pts) (tsSec: p.t, vo2max: p.v)],
        nowSec: nowSec,
      );
      vo2 = standing.value?.vo2max;
      confidence = standing.confidence;
      source = vo2 == null ? null : Vo2Source.ownRuns;
      shown = pts;
    }
    final fa = vo2 == null
        ? null
        : ana.fitnessAge(
            vo2max: vo2,
            ageYears: ageYears,
            sex: sex,
            vo2maxConfidence: confidence,
          ).value;
    return FitnessAgeData(
      estimates: shown,
      vo2max: vo2,
      source: source,
      fitnessAge: fa?.ageYears,
      fitnessAgeClamped: fa?.clamped ?? false,
      ageYears: ageYears,
      sex: sex,
      category: vo2 == null || ageYears == null ||
              ageYears < 18 || ageYears > 110
          ? null
          : vo2CategoryOf(vo2, ageYears, sex),
    );
  }
}

/// Loads the estimates and the profile, then draws the card.
class FitnessAgeSection extends StatefulWidget {
  const FitnessAgeSection({super.key});

  @override
  State<FitnessAgeSection> createState() => _FitnessAgeSectionState();
}

class _FitnessAgeSectionState extends State<FitnessAgeSection>
    with RevisionReload {
  FitnessAgeData? _data;

  @override
  void reload() => _load();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final repo = repoOf(context);
    if (repo == null) return;
    final token = beginRead(#fitnessAge);
    FitnessAgeData data;
    try {
      final chart = await repo.getChart('vo2max_estimate');
      // Garmin's value is optional: a failed read falls back to the runs.
      List<ChartPoint> garmin = const [];
      try {
        garmin = pointsOf(await repo.getChart('garmin_vo2max'));
      } catch (_) {}
      final profile = await repo.getProfile();
      data = FitnessAgeData.compute(
        pointsOf(chart),
        garmin: garmin,
        nowSec: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ageYears: (profile['age'] as num?)?.round(),
        sex: (profile['sex'] as String?)?.toLowerCase(),
      );
    } catch (_) {
      data = const FitnessAgeData();
    }
    if (!stillNewest(#fitnessAge, token)) return;
    setState(() => _data = data);
  }

  @override
  Widget build(BuildContext c) {
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    return FitnessAgeCard(data: d);
  }
}

class FitnessAgeCard extends StatelessWidget {
  final FitnessAgeData data;
  const FitnessAgeCard({super.key, required this.data});

  @override
  Widget build(BuildContext c) {
    final l = AppLocalizations.of(c) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(c);
    final d = data;
    final Widget child;
    if (d.vo2max == null) {
      child = _empty(c, l.fitnessAgeEmpty);
    } else {
      final vo2 = displayFixed(d.vo2max!, 1,
          locale: Localizations.localeOf(c).toString());
      child = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (d.fitnessAge != null && d.ageYears != null) ...[
          _headline(c, l.fitnessAgeLabel,
              l.fitnessAgeValue(d.fitnessAge!.round())),
          const SizedBox(height: S.x1),
          Text(l.fitnessAgeComparison(d.ageYears!),
              style: F.cap.copyWith(color: p.ink3)),
          if (d.fitnessAgeClamped) ...[
            const SizedBox(height: S.x1),
            Text(l.fitnessAgeClampedNote,
                style: F.cap.copyWith(color: p.ink3)),
          ],
        ] else
          Text(
              d.ageOutOfRange
                  ? l.fitnessAgeUnavailableForAge
                  : l.fitnessAgeNeedsProfile,
              style: F.body.copyWith(color: p.ink2)),
        Divider(color: p.line, height: S.x6),
        _headline(c, l.fitnessAgeVo2Label, l.fitnessAgeVo2Value(vo2)),
        const SizedBox(height: S.x1),
        Text(
            d.source == Vo2Source.garmin
                ? l.fitnessAgeSourceGarmin
                : l.fitnessAgeSourceRuns,
            key: const ValueKey('fitness-age-source'),
            style: F.cap.copyWith(color: p.ink2)),
        const SizedBox(height: S.x1),
        Text(
            d.source == Vo2Source.garmin
                ? l.fitnessAgeVo2HintGarmin
                : l.fitnessAgeVo2Hint,
            style: F.cap.copyWith(color: p.ink3)),
        if (d.category != null) ...[
          const SizedBox(height: S.x3),
          Vo2CategoryBar(category: d.category!),
        ],
        // The trend is labelled as run estimates, so it is drawn only for
        // them; Garmin's own values have their history in Garmin Connect.
        if (d.source == Vo2Source.ownRuns && d.estimates.length >= 2) ...[
          const SizedBox(height: S.x4),
          Text(l.fitnessAgeTrendLabel, style: F.cap.copyWith(color: p.ink2)),
          const SizedBox(height: S.x2),
          Semantics(
            label: l.fitnessAgeTrendLabel,
            child: SizedBox(
              height: S.x12,
              child: CustomPaint(
                painter: _TrendPainter(
                    [for (final e in d.estimates) e.v], C.domHealth, p.track),
                size: Size.infinite,
              ),
            ),
          ),
        ],
      ]);
    }
    return Section(l.fitnessAgeTitle, Surface(child: child));
  }

  Widget _empty(BuildContext c, String text) {
    final p = P.of(c);
    return Row(children: [
      Icon(LucideIcons.activity, color: p.ink3, size: S.x6),
      const SizedBox(width: S.x3),
      Expanded(child: Text(text, style: F.body.copyWith(color: p.ink2))),
    ]);
  }

  Widget _headline(BuildContext c, String label, String value) {
    final p = P.of(c);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.end,
      spacing: S.x2,
      children: [
        Text(label, style: F.subhead.copyWith(color: p.ink)),
        Text(value, style: F.n24.copyWith(color: p.ink)),
      ],
    );
  }
}

/// Five segments, the wearer's segment filled and labelled.
class Vo2CategoryBar extends StatelessWidget {
  final Vo2Category category;
  const Vo2CategoryBar({super.key, required this.category});

  // No alarm red: a low fitness band is a place on a scale, not a warning.
  static const _colors = [C.orange, C.yellow, C.teal, C.green, C.greenD];

  static String label(AppLocalizations l, Vo2Category c) => switch (c) {
        Vo2Category.veryPoor => l.fitnessAgeCatVeryPoor,
        Vo2Category.poor => l.fitnessAgeCatPoor,
        Vo2Category.fair => l.fitnessAgeCatFair,
        Vo2Category.good => l.fitnessAgeCatGood,
        Vo2Category.excellent => l.fitnessAgeCatExcellent,
      };

  @override
  Widget build(BuildContext c) {
    final l = AppLocalizations.of(c) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(c);
    final idx = category.index;
    return Semantics(
      label: label(l, category),
      excludeSemantics: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          for (var i = 0; i < _colors.length; i++) ...[
            if (i > 0) const SizedBox(width: S.x1),
            Expanded(
              child: Container(
                height: S.x2,
                decoration: BoxDecoration(
                  color: i == idx ? _colors[i] : p.track,
                  borderRadius: R.rPill,
                ),
              ),
            ),
          ],
        ]),
        const SizedBox(height: S.x1),
        Text(label(l, category),
            style: F.cap.copyWith(
                color: p.ink2, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

class _TrendPainter extends CustomPainter implements GuidePlot {
  @override
  Color get guideLineColor => color;

  final List<double> values;
  final Color color;
  final Color track;
  _TrendPainter(this.values, this.color, this.track);

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final lo = values.reduce(math.min);
    final hi = values.reduce(math.max);
    final span = math.max(hi - lo, 1.0);
    final line = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(0, size.height), Offset(size.width, size.height),
        Paint()..color = track);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - 4 - (size.height - 8) * (values[i] - lo) / span;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(_TrendPainter old) =>
      old.values != values || old.color != color || old.track != track;
}
