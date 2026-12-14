// Körper-Check view model — a local mirror of the analytics engine output
// (`analytics/lib/src/garmin/koerper_check.dart`, `KoerperCheckDay`).
//
// The app pins analytics by SHA and the pinned commit does not carry the
// engine yet, so the UI is built against this shape. When the pin moves, the
// integrator fills [koerperCheckViewDataFromEngine] (see the mapping table
// there) and nothing else in the UI changes.
//
// HONESTY. Every field that can be absent is nullable and the UI renders it
// as "—". `learning` and `noData` are never shown as green.

import '../../l10n/app_localizations.dart';

/// The night's verdict. Mirrors engine `KoerperLight`.
enum KoerperLightView { learning, noData, green, yellow, red }

/// Mirrors engine `KoerperConfidence`.
enum KoerperConfidenceView { none, low, medium, high }

/// The five core signals, in display order. Mirrors the first five values of
/// engine `KoerperSignal`; the support signals (Body Battery charge, sleep
/// stress) never change the light and are not shown on the card.
enum KoerperSignalKind {
  respRate,
  restingHr,
  skinTemp,
  hrv,
  spo2;

  /// The illness direction: true when a rise is the warning sign.
  bool get risesWhenIll => switch (this) {
        hrv || spo2 => false,
        _ => true,
      };
}

/// Mirrors engine `KoerperSignalState`.
enum KoerperSignalStateView { missing, learning, evaluated }

/// Mirrors engine `KoerperReasonKind`.
enum KoerperReasonKindView { outside, strongSingle, slowRise, supporting }

/// Mirrors engine `KoerperCause`.
enum KoerperCauseView {
  trainingLoad,
  alcohol,
  vaccination,
  timeZoneChange,
  lateBedtime,
}

/// One signal, one night.
class KoerperSignalView {
  final KoerperSignalKind signal;
  final KoerperSignalStateView state;

  /// Tonight's value; null when not measured.
  final double? value;

  /// Personal baseline (median of the baseline window).
  final double? baseline;

  /// Typical range ("dein Bereich").
  final double? rangeLow;
  final double? rangeHigh;

  /// Robust z-score in the illness direction; null when not evaluated.
  final double? deviation;

  /// Outside the typical range in the illness direction.
  final bool outside;

  /// The last 14 nights, oldest first; null where no value was measured.
  final List<double?> series;

  const KoerperSignalView({
    required this.signal,
    required this.state,
    this.value,
    this.baseline,
    this.rangeLow,
    this.rangeHigh,
    this.deviation,
    this.outside = false,
    this.series = const [],
  });

  bool get hasRange => rangeLow != null && rangeHigh != null;
}

/// Why the light is not green.
class KoerperReasonView {
  final KoerperSignalKind signal;
  final KoerperReasonKindView kind;

  /// Distance from the baseline, in the signal's unit (signed).
  final double delta;

  /// Consecutive nights the signal has been outside.
  final int nights;

  const KoerperReasonView({
    required this.signal,
    required this.kind,
    required this.delta,
    this.nights = 1,
  });
}

/// Everything the card and the detail screen render.
class KoerperCheckViewData {
  /// Wake-day label `YYYY-MM-DD`.
  final String date;
  final KoerperLightView light;

  /// Always the five core signals in [KoerperSignalKind] order (missing ones
  /// carry `state: missing`).
  final List<KoerperSignalView> signals;
  final List<KoerperReasonView> reasons;
  final KoerperCauseView? likelyCause;
  final KoerperConfidenceView confidence;

  /// Nights with usable history so far, for the learning state.
  final int learningNights;
  static const learningTarget = 14;

  const KoerperCheckViewData({
    required this.date,
    required this.light,
    required this.signals,
    this.reasons = const [],
    this.likelyCause,
    this.confidence = KoerperConfidenceView.none,
    this.learningNights = 0,
  });

  KoerperSignalView? signal(KoerperSignalKind k) {
    for (final s in signals) {
      if (s.signal == k) return s;
    }
    return null;
  }
}

/// Engine → view model. STUB: the pinned analytics commit does not carry the
/// Körper-Check yet. Once it does, replace the body with:
///
/// ```dart
/// KoerperCheckViewData fromEngine(KoerperCheckDay d,
///     List<KoerperCheckDay> last14, int learningNights) =>
///   KoerperCheckViewData(
///     date: d.date,
///     light: KoerperLightView.values.byName(d.light.name),
///     signals: [
///       for (final r in d.signals)
///         if (r.signal.index < KoerperSignalKind.values.length)
///           KoerperSignalView(
///             signal: KoerperSignalKind.values.byName(r.signal.name),
///             state: KoerperSignalStateView.values.byName(r.state.name),
///             value: r.value, baseline: r.baselineMedian,
///             rangeLow: r.rangeLow, rangeHigh: r.rangeHigh,
///             deviation: r.z, outside: r.outside,
///             series: [for (final n in last14) n.signals
///                 .firstWhere((x) => x.signal == r.signal).value],
///           ),
///     ],
///     reasons: [
///       for (final r in d.reasons)
///         if (r.signal.index < KoerperSignalKind.values.length)
///           KoerperReasonView(
///             signal: KoerperSignalKind.values.byName(r.signal.name),
///             kind: KoerperReasonKindView.values.byName(r.kind.name),
///             delta: r.delta, nights: r.nights),
///     ],
///     likelyCause: d.likelyCause == null
///         ? null : KoerperCauseView.values.byName(d.likelyCause!.name),
///     confidence: KoerperConfidenceView.values.byName(d.confidence.name),
///     learningNights: learningNights,
///   );
/// ```
///
/// `learningNights` is the largest `baselineNights` over the core signals.
KoerperCheckViewData? koerperCheckViewDataFromEngine(Object? engineDay) => null;

// ---------------------------------------------------------------------------
// Sentence
// ---------------------------------------------------------------------------

/// The one-line summary on the card, built from the reasons.
///
/// red    → "Dein Körper kämpft gegen etwas: Atemfrequenz und Ruhepuls seit
///           2 Nächten erhöht"
/// yellow → "Leicht auffällig: Ruhepuls erhöht"
/// green  → "Alles im grünen Bereich"
String koerperSentence(AppLocalizations l, KoerperCheckViewData d) {
  switch (d.light) {
    case KoerperLightView.learning:
      return l.koerperLearning(
          d.learningNights.clamp(0, KoerperCheckViewData.learningTarget),
          KoerperCheckViewData.learningTarget);
    case KoerperLightView.noData:
      return l.koerperNoData;
    case KoerperLightView.green:
      return l.koerperGreen;
    case KoerperLightView.yellow:
    case KoerperLightView.red:
      final detail = koerperReasonPhrase(l, d.reasons);
      final red = d.light == KoerperLightView.red;
      if (detail == null) return red ? l.koerperRedPlain : l.koerperYellowPlain;
      return red ? l.koerperRedSentence(detail) : l.koerperYellowSentence(detail);
  }
}

/// "Atemfrequenz und Ruhepuls seit 2 Nächten erhöht, HRV gesunken", or null
/// when no core-signal reason is present. Supporting reasons are left out.
String? koerperReasonPhrase(AppLocalizations l, List<KoerperReasonView> reasons) {
  final up = <KoerperSignalKind>[];
  final down = <KoerperSignalKind>[];
  var nights = 0;
  for (final r in reasons) {
    if (r.kind == KoerperReasonKindView.supporting) continue;
    final list = r.signal.risesWhenIll ? up : down;
    if (list.contains(r.signal)) continue;
    list.add(r.signal);
    if (r.nights > nights) nights = r.nights;
  }
  if (up.isEmpty && down.isEmpty) return null;
  final since = nights >= 2 ? l.koerperSinceNights(nights) : null;
  String group(List<KoerperSignalKind> g, bool rising) {
    final names = joinAnd(l, [for (final s in g) koerperSignalName(l, s)]);
    return rising
        ? l.koerperRaised(names, since ?? '')
        : l.koerperLowered(names, since ?? '');
  }

  final parts = [
    if (up.isNotEmpty) group(up, true),
    if (down.isNotEmpty) group(down, false),
  ];
  // Collapse the doubled space an empty "since" leaves behind.
  return parts.join(', ').replaceAll(RegExp(r' {2,}'), ' ').trim();
}

/// "A", "A und B", "A, B und C".
String joinAnd(AppLocalizations l, List<String> items) {
  if (items.length <= 1) return items.join();
  return '${items.sublist(0, items.length - 1).join(', ')} ${l.koerperAnd} ${items.last}';
}

String koerperSignalName(AppLocalizations l, KoerperSignalKind s) => switch (s) {
      KoerperSignalKind.respRate => l.koerperSignalRespRate,
      KoerperSignalKind.restingHr => l.koerperSignalRestingHr,
      KoerperSignalKind.skinTemp => l.koerperSignalSkinTemp,
      KoerperSignalKind.hrv => l.koerperSignalHrv,
      KoerperSignalKind.spo2 => l.koerperSignalSpo2,
    };

String koerperCauseName(AppLocalizations l, KoerperCauseView c) => switch (c) {
      KoerperCauseView.trainingLoad => l.koerperCauseTrainingLoad,
      KoerperCauseView.alcohol => l.koerperCauseAlcohol,
      KoerperCauseView.vaccination => l.koerperCauseVaccination,
      KoerperCauseView.timeZoneChange => l.koerperCauseTimeZone,
      KoerperCauseView.lateBedtime => l.koerperCauseLateBedtime,
    };

// ---------------------------------------------------------------------------
// Push trigger
// ---------------------------------------------------------------------------

/// Whether tonight's verdict should push a notification.
///
/// Product rule: only a CHANGE to red pushes. Yellow is passive, a red that
/// was already red yesterday stays silent, and learning/noData never push.
/// [previous] is the light of the most recent earlier evaluated night (null
/// when there is none).
///
/// The integrator emits through `NotificationCenter.emit` with
/// [koerperPushKey] as the fire-once key, so a re-derivation of the same
/// night cannot fire twice.
bool shouldPushKoerperAlert({
  required KoerperLightView? previous,
  required KoerperLightView current,
}) =>
    current == KoerperLightView.red && previous != KoerperLightView.red;

/// Fire-once key for the red push of the night [date] (`YYYY-MM-DD`).
String koerperPushKey(String date) => 'koerper_check_red:$date';
