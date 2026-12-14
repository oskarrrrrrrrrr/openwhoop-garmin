// Körper-Check card for "Heute": a large traffic light, one sentence built
// from the reasons, and five compact signal rows.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../grammar.dart' show Surface;
import '../theme.dart';
import 'koerper_check_detail.dart';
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

class KoerperCheckCard extends StatelessWidget {
  final KoerperCheckViewData data;

  /// Overrides the default push to [KoerperCheckDetail].
  final VoidCallback? onOpen;

  const KoerperCheckCard({super.key, required this.data, this.onOpen});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    final p = P.of(context);
    final sentence = koerperSentence(l, data);
    return Surface(
      elevation: 0,
      pad: const EdgeInsets.all(S.x5),
      semanticLabel: '${l.koerperTitle}. '
          '${l.koerperLightSemantics(koerperLightName(l, data.light))}. $sentence'
          '${data.dampedBy == null ? '' : '. ${l.koerperDamped(koerperCauseName(l, data.dampedBy!))}'}'
          '. ${l.koerperDisclaimerShort}',
      onTap: onOpen ??
          () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => KoerperCheckDetail(data: data),
              )),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ExcludeSemantics(
                  child: KoerperTrafficLight(light: data.light, damped: data.damped)),
              const SizedBox(width: S.x5),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.koerperTitle.toUpperCase(),
                          style: F.over.copyWith(color: p.ink3)),
                      const SizedBox(height: S.x1),
                      Text(sentence,
                          key: const ValueKey('koerper-sentence'),
                          style: F.t2.copyWith(color: p.ink)),
                      if (data.dampedBy case final cause?) ...[
                        const SizedBox(height: S.x1),
                        Text(l.koerperDamped(koerperCauseName(l, cause)),
                            key: const ValueKey('koerper-damped'),
                            style: F.body.copyWith(color: p.ink2)),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (data.light == KoerperLightView.learning) ...[
            const SizedBox(height: S.x4),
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
          const SizedBox(height: S.x4),
          for (final k in KoerperSignalKind.values)
            KoerperSignalRow(kind: k, signal: data.signal(k)),
          const SizedBox(height: S.x3),
          ExcludeSemantics(
            child: Text(l.koerperDisclaimerShort,
                key: const ValueKey('koerper-disclaimer-short'),
                style: F.cap.copyWith(color: p.ink3)),
          ),
        ],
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
