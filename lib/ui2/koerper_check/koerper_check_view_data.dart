// Körper-Check view model — a local mirror of the analytics engine output
// (`analytics/lib/src/garmin/koerper_check.dart`, `KoerperCheckDay`).
//
// The app pins analytics by SHA and the pinned commit does not carry the
// engine yet, so the UI is built against this shape and
// [koerperCheckViewDataFromEngine] reads the engine's `KoerperCheckHistory`
// behind an `Object?` entry point. When the pin moves, the integrator types
// that parameter and nothing else in the UI changes.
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

  /// Confounders present tonight (empty if none).
  final List<KoerperCauseView> confounders;

  /// True when [light] is one level below the signals' own verdict because a
  /// confounder explains it (engine `damped`).
  final bool damped;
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
    this.confounders = const [],
    this.damped = false,
    this.confidence = KoerperConfidenceView.none,
    this.learningNights = 0,
  });

  /// The cause to name next to a damped light, or null when not damped.
  KoerperCauseView? get dampedBy => !damped
      ? null
      : likelyCause ?? (confounders.isEmpty ? null : confounders.first);

  KoerperSignalView? signal(KoerperSignalKind k) {
    for (final s in signals) {
      if (s.signal == k) return s;
    }
    return null;
  }
}

/// Engine → view model.
///
/// Written against the engine on ps/koerper-check-engine (analytics 9282e1c):
/// [history] is a `KoerperCheckHistory` (`koerperCheckHistory(nights)`). The
/// app's analytics pin does not carry that type yet, so the entry point takes
/// `Object?` and reads the fields dynamically; once the pin moves, the
/// integrator changes the parameter type to `KoerperCheckHistory` and the
/// body compiles unchanged against the real fields:
///
/// * `history.latest` → `KoerperCheckDay` (null for an empty history)
/// * `day.signals[i]` → `KoerperSignalReading` (`signal`, `state`, `value`,
///   `baselineMedian`, `rangeLow`, `rangeHigh`, `z`, `outside`,
///   `baselineNights`)
/// * `day.reasons[i]` → `KoerperReason` (`signal`, `kind`, `delta`, `nights`)
/// * `history.trends[signal].points[i]` → `KoerperTrendPoint` (`date`, `value`)
///
/// Enums are matched by `.name`, so the engine's support signals (Body
/// Battery charge, sleep stress) fall out: they never change the light.
KoerperCheckViewData? koerperCheckViewDataFromEngine(Object? history) {
  if (history == null) return null;
  final dynamic h = history;
  final dynamic day = h.latest;
  if (day == null) return null;
  final date = day.date as String;
  final trends = <String, List<(String, double?)>>{};
  for (final dynamic e in (h.trends as Map).entries) {
    trends[(e.key as Enum).name] = [
      for (final dynamic p in e.value.points as List)
        (p.date as String, (p.value as num?)?.toDouble()),
    ];
  }
  final signals = <KoerperSignalView>[];
  final nights = <int>[];
  for (final dynamic r in day.signals as List) {
    final kind = _byName(KoerperSignalKind.values, (r.signal as Enum).name);
    if (kind == null) continue;
    nights.add(r.baselineNights as int);
    signals.add(KoerperSignalView(
      signal: kind,
      state: _byName(KoerperSignalStateView.values, (r.state as Enum).name) ??
          KoerperSignalStateView.missing,
      value: (r.value as num?)?.toDouble(),
      baseline: (r.baselineMedian as num?)?.toDouble(),
      rangeLow: (r.rangeLow as num?)?.toDouble(),
      rangeHigh: (r.rangeHigh as num?)?.toDouble(),
      deviation: (r.z as num?)?.toDouble(),
      outside: r.outside as bool,
      series: koerperSeriesFromPoints(trends[kind.name] ?? const [], date),
    ));
  }
  return KoerperCheckViewData(
    date: date,
    light: _byName(KoerperLightView.values, (day.light as Enum).name) ??
        KoerperLightView.noData,
    signals: [
      for (final k in KoerperSignalKind.values)
        signals.firstWhere((s) => s.signal == k,
            orElse: () => KoerperSignalView(
                signal: k, state: KoerperSignalStateView.missing)),
    ],
    reasons: [
      for (final dynamic r in day.reasons as List)
        if (_byName(KoerperSignalKind.values, (r.signal as Enum).name)
            case final kind?)
          KoerperReasonView(
            signal: kind,
            kind: _byName(KoerperReasonKindView.values, (r.kind as Enum).name) ??
                KoerperReasonKindView.outside,
            delta: (r.delta as num).toDouble(),
            nights: r.nights as int,
          ),
    ],
    likelyCause: day.likelyCause == null
        ? null
        : _byName(KoerperCauseView.values, (day.likelyCause as Enum).name),
    confounders: [
      for (final dynamic c in day.confounders as List)
        ?_byName(KoerperCauseView.values, (c as Enum).name),
    ],
    damped: day.damped as bool,
    confidence:
        _byName(KoerperConfidenceView.values, (day.confidence as Enum).name) ??
            KoerperConfidenceView.none,
    learningNights: koerperLearningNights(nights),
  );
}

T? _byName<T extends Enum>(List<T> values, String name) {
  for (final v in values) {
    if (v.name == name) return v;
  }
  return null;
}

/// Nights of history toward leaving `learning`: the SECOND-highest baseline
/// count over the core signals, because the engine needs two signals with a
/// ready baseline (`minReadySignals` 2, `minBaselineNights` 14).
int koerperLearningNights(List<int> baselineNights) {
  if (baselineNights.length < 2) return 0;
  final sorted = [...baselineNights]..sort((a, b) => b.compareTo(a));
  return sorted[1];
}

/// The [n] calendar nights ending at [endDate] (oldest first), filled from
/// trend points `(date, value)`; a night without a point is null, so a gap
/// stays a gap. Dates are `YYYY-MM-DD` labels; the arithmetic is on UTC
/// midnights so a DST night is still one night.
List<double?> koerperSeriesFromPoints(
    List<(String, double?)> points, String endDate,
    {int n = 14}) {
  final end = DateTime.tryParse('${endDate}T00:00:00Z');
  final out = List<double?>.filled(n, null);
  if (end == null) return out;
  for (final (date, value) in points) {
    final d = DateTime.tryParse('${date}T00:00:00Z');
    if (d == null || value == null || !value.isFinite) continue;
    final back = end.difference(d).inDays;
    if (back < 0 || back >= n) continue;
    out[n - 1 - back] = value;
  }
  return out;
}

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

/// The fire-once key to emit for tonight, or null when nothing may fire.
///
/// [fired] is the set of keys already emitted (the persistent fired-keys
/// guard). A second sync of the same night re-derives the same verdict
/// against the same earlier night, so [shouldPushKoerperAlert] says yes
/// again; the key for that night is already in [fired], so it stays silent.
String? koerperPushDecision({
  required String date,
  required KoerperLightView? previous,
  required KoerperLightView current,
  required Set<String> fired,
}) {
  if (!shouldPushKoerperAlert(previous: previous, current: current)) return null;
  final key = koerperPushKey(date);
  return fired.contains(key) ? null : key;
}

/// Fire-once key for the red push of the night [date] (`YYYY-MM-DD`).
String koerperPushKey(String date) => 'koerper_check_red:$date';
