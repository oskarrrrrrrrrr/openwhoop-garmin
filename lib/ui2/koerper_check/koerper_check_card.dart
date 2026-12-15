// Körper-Check card for "Heute": a slim row (status dot, sentence, chips for
// the notable signals) that expands in place into the five signals with
// range and deviation, the feedback chips and the link to the detail page.
// The traffic light and the signal row below are shared with the detail page.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_localizations.dart';
import '../../state/app_state.dart';
import '../grammar.dart' show HealthIcon, Pressable, Surface;
import '../theme.dart';
import 'koerper_check_detail.dart';
import 'koerper_check_feedback.dart';
import 'koerper_check_view_data.dart';

/// The accent for a light. Learning/noData are neutral, never green.
Color koerperLightColor(KoerperLightView l, P p) => switch (l) {
      KoerperLightView.green => C.green,
      KoerperLightView.yellow => C.yellow,
      KoerperLightView.red => C.red,
      _ => p.ink3,
    };

String koerperLightName(AppLocalizations l, KoerperLightView v) => switch (v) {
      KoerperLightView.learning => l.koerperLightLearning,
      KoerperLightView.noData => l.koerperLightNoData,
      KoerperLightView.green => l.koerperLightGreen,
      KoerperLightView.yellow => l.koerperLightYellow,
      KoerperLightView.red => l.koerperLightRed,
    };

/// Tonight's value in the signal's unit, or "—".
String koerperValueText(BuildContext context, KoerperSignalKind s, double? v) {
  if (v == null || !v.isFinite) return '—';
  return '${koerperNumber(context, s, v)} ${koerperUnit(s)}'.trim();
}

String koerperNumber(BuildContext context, KoerperSignalKind s, double v) {
  final locale = Localizations.localeOf(context).toLanguageTag();
  final digits = switch (s) {
    KoerperSignalKind.respRate || KoerperSignalKind.skinTemp => 1,
    _ => 0,
  };
  final f = NumberFormat.decimalPatternDigits(locale: locale, decimalDigits: digits);
  final text = f.format(v);
  return s == KoerperSignalKind.skinTemp && v > 0 ? '+$text' : text;
}

String koerperUnit(KoerperSignalKind s) => switch (s) {
      KoerperSignalKind.respRate => '/min',
      KoerperSignalKind.restingHr => 'bpm',
      KoerperSignalKind.skinTemp => '°C',
      KoerperSignalKind.hrv => 'ms',
      KoerperSignalKind.spo2 => '%',
    };

/// "+6", "−0,4": a signed distance in the signal's precision, with the unit
/// when [unit] is true. Never called without a measured delta.
String koerperDeltaText(BuildContext context, KoerperSignalKind s, double delta,
    {bool unit = false}) {
  final locale = Localizations.localeOf(context).toLanguageTag();
  final digits = switch (s) {
    KoerperSignalKind.respRate || KoerperSignalKind.skinTemp => 1,
    _ => 0,
  };
  final f = NumberFormat.decimalPatternDigits(locale: locale, decimalDigits: digits);
  final magnitude = f.format(delta.abs());
  // A delta that rounds to zero carries no sign.
  final zero = f.format(0) == magnitude;
  final sign = zero ? '' : (delta < 0 ? '−' : '+');
  final text = '$sign$magnitude';
  return unit ? '$text ${koerperUnit(s)}' : text;
}

/// The signals that make a yellow or red night notable, in reason order, each
/// with its distance from the baseline (null when that distance is not known;
/// the chip then shows only the name). Green, learning and noData: none.
///
/// A core reason carries the engine's own delta; a signal flagged `outside`
/// without a reason falls back to tonight's value minus the baseline, and only
/// when both are measured.
List<(KoerperSignalKind, double?)> koerperFlaggedSignals(KoerperCheckViewData d) {
  if (d.light != KoerperLightView.yellow && d.light != KoerperLightView.red) {
    return const [];
  }
  final out = <KoerperSignalKind, double?>{};
  for (final r in d.reasons) {
    if (r.kind == KoerperReasonKindView.supporting || out.containsKey(r.signal)) continue;
    out[r.signal] = r.delta.isFinite ? r.delta : null;
  }
  for (final s in d.signals) {
    if (!s.outside || out.containsKey(s.signal)) continue;
    final v = s.value, b = s.baseline;
    out[s.signal] = v != null && b != null && v.isFinite && b.isFinite ? v - b : null;
  }
  return [for (final e in out.entries) (e.key, e.value)];
}

/// The compact row's sentence: "Körper-Check: alles im normalen Bereich".
String koerperCompactLine(AppLocalizations l, KoerperCheckViewData d) {
  final state = switch (d.light) {
    KoerperLightView.green => l.koerperCompactNormal,
    KoerperLightView.yellow => l.koerperCompactMild,
    KoerperLightView.red => l.koerperCompactStrong,
    KoerperLightView.learning => l.koerperLearning(
        d.learningNights.clamp(0, KoerperCheckViewData.learningTarget),
        KoerperCheckViewData.learningTarget),
    KoerperLightView.noData => l.koerperNoData,
  };
  return l.koerperCompactLine(l.koerperTitle, state);
}

/// The second line under the compact sentence: why (the reason phrase) and
/// what explains it (damped by, or the likely cause), or null when there is
/// nothing to add.
String? koerperCompactDetail(AppLocalizations l, KoerperCheckViewData d) {
  final notable = d.light == KoerperLightView.yellow || d.light == KoerperLightView.red;
  final parts = <String>[
    if (notable) ?koerperReasonPhrase(l, d.reasons),
    if (d.dampedBy case final cause?)
      l.koerperDamped(koerperCauseName(l, cause))
    else if (notable && d.likelyCause != null)
      l.koerperLikelyCause(koerperCauseName(l, d.likelyCause!)),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Körper-Check on "Heute": one slim row (status dot, sentence, chips for the
/// notable signals, chevron) that expands in place into the five signals, the
/// feedback chips and the link to [KoerperCheckDetail].
///
/// The expanded state is a local display preference ([expandedPrefsKey]); collapsed
/// is the default.
class KoerperCheckCard extends StatefulWidget {
  final KoerperCheckViewData data;

  /// Overrides the default push to [KoerperCheckDetail].
  final VoidCallback? onOpen;

  /// Fixes the starting state and skips the stored preference (gallery,
  /// tests). Null: read the preference.
  final bool? initiallyExpanded;

  /// SharedPreferences key of the expanded state.
  static const expandedPrefsKey = 'koerper_check.card_expanded';

  const KoerperCheckCard(
      {super.key, required this.data, this.onOpen, this.initiallyExpanded});

  @override
  State<KoerperCheckCard> createState() => _KoerperCheckCardState();
}

class _KoerperCheckCardState extends State<KoerperCheckCard> {
  late bool _expanded = widget.initiallyExpanded ?? false;

  /// False until the user toggles: the stored state arriving after the first
  /// frame must not play the expand animation on every launch.
  bool _animate = false;

  @override
  void initState() {
    super.initState();
    if (widget.initiallyExpanded == null) _restore();
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getBool(KoerperCheckCard.expandedPrefsKey);
      // A tap that landed before the read wins over the stored value.
      if (stored != null && mounted && !_animate && stored != _expanded) {
        setState(() => _expanded = stored);
      }
    } catch (_) {
      // No preferences plugin (a test host) or an unreadable store: collapsed.
    }
  }

  Future<void> _toggle() async {
    setState(() {
      _expanded = !_expanded;
      _animate = true;
    });
    if (widget.initiallyExpanded != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(KoerperCheckCard.expandedPrefsKey, _expanded);
    } catch (_) {
      // Not persisted; the row still toggles for this session.
    }
  }

  void _open() {
    final open = widget.onOpen;
    if (open != null) return open();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => KoerperCheckDetail(data: widget.data),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(context);
    final data = widget.data;
    final line = koerperCompactLine(l, data);
    final detail = koerperCompactDetail(l, data);
    final flagged = koerperFlaggedSignals(data);
    String chipText((KoerperSignalKind, double?) f) {
      final name = koerperSignalName(l, f.$1);
      return f.$2 == null ? name : '$name ${koerperDeltaText(context, f.$1, f.$2!)}';
    }

    final chips = [for (final f in flagged) chipText(f)];
    final semantics = [
      l.koerperTitle,
      l.koerperLightSemantics(koerperLightName(l, data.light)),
      line,
      ?detail,
      if (chips.isNotEmpty) l.koerperFlagged(chips.join(', ')),
      _expanded ? l.koerperStateExpanded : l.koerperStateCollapsed,
    ].join('. ');
    final accent = koerperLightColor(data.light, p);
    final duration = _animate ? motion(context, Motion.base) : Duration.zero;

    final header = Semantics(
      container: true,
      expanded: _expanded,
      child: Pressable(
        key: const ValueKey('koerper-compact-toggle'),
        onTap: _toggle,
        semanticLabel: semantics,
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: S.x2),
            child: SizedBox(
              width: double.infinity,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    key: ValueKey('koerper-dot-${data.light.name}${data.damped ? '-damped' : ''}'),
                    width: S.x3,
                    height: S.x3,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: p.tile(accent).withValues(alpha: data.damped ? .5 : 1),
                      border: data.damped ? Border.all(color: p.tile(accent), width: 1.5) : null,
                    ),
                  ),
                  const SizedBox(width: S.x3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(line,
                            key: const ValueKey('koerper-sentence'),
                            style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600)),
                        if (detail != null) ...[
                          const SizedBox(height: S.x1 / 2),
                          Text(detail,
                              key: const ValueKey('koerper-detail'),
                              style: F.cap.copyWith(color: p.ink2)),
                        ],
                        if (chips.isNotEmpty) ...[
                          const SizedBox(height: S.x2),
                          Wrap(
                            spacing: S.x1 + S.x1 / 2,
                            runSpacing: S.x1 + S.x1 / 2,
                            children: [
                              for (var i = 0; i < chips.length; i++)
                                _Chip(
                                    key: ValueKey('koerper-chip-${flagged[i].$1.name}'),
                                    text: chips[i],
                                    accent: accent),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: S.x2),
                  AnimatedRotation(
                    turns: _expanded ? .5 : 0,
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    child: HealthIcon(LucideIcons.chevronDown, size: 16, color: p.chevron),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final body = _expanded
        ? _ExpandedBody(data: data, onOpen: _open)
        : const SizedBox(width: double.infinity);
    return Surface(
      elevation: 0,
      pad: const EdgeInsets.symmetric(horizontal: S.x4, vertical: S.x1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          // Reduced motion (and the restored state) jump: a zero-length
          // AnimatedSize completes inside its own layout, which Flutter
          // rejects, so it is only mounted when there is something to animate.
          if (duration == Duration.zero)
            body
          else
            AnimatedSize(
              duration: duration,
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: body,
            ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String text;
  final Color accent;
  const _Chip({super.key, required this.text, required this.accent});

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: S.x2, vertical: S.x1 / 2),
      decoration: BoxDecoration(
        color: p.wash(accent, strength: 1),
        borderRadius: R.rPill,
        border: Border.all(color: p.tile(accent).withValues(alpha: .45), width: 1),
      ),
      child: Text(text, style: F.cap.copyWith(color: p.ink)),
    );
  }
}

/// The expanded part: learning progress, the five signals (value, range,
/// deviation), the feedback chips, the link to the detail page and the short
/// disclaimer.
class _ExpandedBody extends StatelessWidget {
  final KoerperCheckViewData data;
  final VoidCallback onOpen;
  const _ExpandedBody({required this.data, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(context);
    return Padding(
      key: const ValueKey('koerper-expanded'),
      padding: const EdgeInsets.only(bottom: S.x3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Divider(height: S.x2, thickness: .5, color: p.line),
          if (data.light == KoerperLightView.learning) ...[
            const SizedBox(height: S.x2),
            ExcludeSemantics(
              child: ClipRRect(
                borderRadius: R.rPill,
                child: LinearProgressIndicator(
                  value: data.learningNights.clamp(0, KoerperCheckViewData.learningTarget) /
                      KoerperCheckViewData.learningTarget,
                  minHeight: S.x2,
                  backgroundColor: p.track,
                  color: p.ink2,
                ),
              ),
            ),
          ],
          for (final k in KoerperSignalKind.values)
            _SignalLine(kind: k, signal: data.signal(k)),
          if (context.read<AppState?>() != null)
            KoerperCheckFeedback(key: ValueKey(data.date), data: data),
          const SizedBox(height: S.x2),
          Pressable(
            key: const ValueKey('koerper-open-detail'),
            onTap: onOpen,
            semanticLabel: l.koerperOpenDetail,
            child: ExcludeSemantics(
              child: SizedBox(
                width: double.infinity,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(l.koerperOpenDetail,
                          style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: S.x2),
                    HealthIcon(LucideIcons.chevronRight, size: 14, color: p.chevron),
                  ],
                ),
              ),
            ),
          ),
          Text(l.koerperDisclaimerShort,
              key: const ValueKey('koerper-disclaimer-short'),
              style: F.cap.copyWith(color: p.ink3)),
        ],
      ),
    );
  }
}

/// "● Ruhepuls  61 bpm" over "dein Bereich: 48–56 · Abweichung +9 bpm".
/// Missing reads "—" and "Nicht gemessen"; a signal still learning its range
/// shows no deviation.
class _SignalLine extends StatelessWidget {
  final KoerperSignalKind kind;
  final KoerperSignalView? signal;
  const _SignalLine({required this.kind, this.signal});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(context);
    final s = signal;
    final measured = s != null && s.value != null && s.value!.isFinite &&
        s.state != KoerperSignalStateView.missing;
    final evaluated = measured && s.state == KoerperSignalStateView.evaluated;
    final dotColor = !evaluated
        ? p.ink3
        : s.outside
            ? C.orange
            : C.green;
    final range = !measured
        ? l.koerperNoMeasurement
        : evaluated && s.hasRange
            ? l.koerperYourRange(koerperNumber(context, kind, s.rangeLow!),
                koerperNumber(context, kind, s.rangeHigh!))
            : l.koerperRangeLearning;
    final baseline = s?.baseline;
    final deviation = evaluated && baseline != null && baseline.isFinite
        ? l.koerperDeviation(koerperDeltaText(context, kind, s.value! - baseline, unit: true))
        : null;
    final name = koerperSignalName(l, kind);
    final value = koerperValueText(context, kind, measured ? s.value : null);
    final status = evaluated ? (s.outside ? l.koerperSignalOutside : l.koerperSignalInside) : null;
    return Semantics(
      container: true,
      label: [name, value, range, ?deviation, ?status].join(', '),
      child: ExcludeSemantics(
        child: Padding(
          key: ValueKey('koerper-row-${kind.name}'),
          padding: const EdgeInsets.symmetric(vertical: S.x2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: S.x1 + S.x1 / 2),
                child: Container(
                  width: S.x2 + S.x1 / 2,
                  height: S.x2 + S.x1 / 2,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: measured ? p.tile(dotColor) : null,
                    border: measured ? null : Border.all(color: p.ink3, width: 1.5),
                  ),
                ),
              ),
              const SizedBox(width: S.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: S.x2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(name, style: F.body.copyWith(color: p.ink)),
                        Text(value, style: F.body.copyWith(color: p.ink2)),
                      ],
                    ),
                    Text(
                      [range, ?deviation].join(' · '),
                      style: F.cap.copyWith(color: p.ink3),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Three stacked lamps; the active one is lit and glows. Learning and noData
/// light no lamp. A [damped] light (a confounder explains the signals) is lit
/// at half strength, without the glow.
class KoerperTrafficLight extends StatelessWidget {
  final KoerperLightView light;
  final bool damped;
  final double lamp;
  const KoerperTrafficLight(
      {super.key, required this.light, this.damped = false, this.lamp = S.x8});

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final duration = motion(context, Motion.base);
    Widget bulb(Color c, bool on) => AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          width: lamp,
          height: lamp,
          margin: EdgeInsets.all(lamp * .14),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: on
                ? p.tile(c).withValues(alpha: damped ? .5 : 1)
                : p.tile(c).withValues(alpha: p.dark ? .14 : .16),
            border: on && damped ? Border.all(color: p.tile(c), width: 2) : null,
            boxShadow: [
              if (on && !damped)
                BoxShadow(
                    color: c.withValues(alpha: .55),
                    blurRadius: lamp * .9,
                    spreadRadius: lamp * .05),
            ],
          ),
        );
    // Fallback for gallery/sweep pumps without a localizations delegate.
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    return Semantics(
      label: l.koerperLightSemantics(koerperLightName(l, light)),
      child: Container(
        key: ValueKey('koerper-light-${light.name}${damped ? '-damped' : ''}'),
        padding: EdgeInsets.all(lamp * .18),
        decoration: BoxDecoration(
          color: p.inset,
          borderRadius: R.rPill,
          border: Border.all(color: p.cardEdge),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            bulb(C.red, light == KoerperLightView.red),
            bulb(C.yellow, light == KoerperLightView.yellow),
            bulb(C.green, light == KoerperLightView.green),
          ],
        ),
      ),
    );
  }
}

/// "● Ruhepuls   52 bpm   dein Bereich: 48–55".
class KoerperSignalRow extends StatelessWidget {
  final KoerperSignalKind kind;
  final KoerperSignalView? signal;
  const KoerperSignalRow({super.key, required this.kind, this.signal});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(context);
    final s = signal;
    final measured = s != null && s.value != null && s.state != KoerperSignalStateView.missing;
    final evaluated = measured && s.state == KoerperSignalStateView.evaluated;
    final dotColor = !evaluated
        ? p.ink3
        : s.outside
            ? C.orange
            : C.green;
    final range = !measured
        ? l.koerperNoMeasurement
        : evaluated && s.hasRange
            ? l.koerperYourRange(koerperNumber(context, kind, s.rangeLow!),
                koerperNumber(context, kind, s.rangeHigh!))
            : l.koerperRangeLearning;
    final name = koerperSignalName(l, kind);
    final value = koerperValueText(context, kind, measured ? s.value : null);
    final status = evaluated ? (s.outside ? l.koerperSignalOutside : l.koerperSignalInside) : '';
    return Semantics(
      container: true,
      label: [name, value, range, if (status.isNotEmpty) status].join(', '),
      child: ExcludeSemantics(
        child: Padding(
          key: ValueKey('koerper-row-${kind.name}'),
          padding: const EdgeInsets.symmetric(vertical: S.x2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: S.x3,
                height: S.x3,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: measured ? p.tile(dotColor) : null,
                  border: measured ? null : Border.all(color: p.ink3, width: 1.5),
                ),
              ),
              const SizedBox(width: S.x3),
              Expanded(
                child: Wrap(
                  spacing: S.x2,
                  runSpacing: S.x1,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(name, style: F.body.copyWith(color: p.ink)),
                    Text(value, style: F.body.copyWith(color: p.ink2)),
                    Text(range, style: F.cap.copyWith(color: p.ink3)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
