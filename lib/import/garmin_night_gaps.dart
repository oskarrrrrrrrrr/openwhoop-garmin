// PS-18: closing missing Garmin nights.
//
// A cached Garmin day can carry the day (steps, HR, stress, Body Battery) but
// no night: the watch was worn, the night simply had not reached Garmin when
// the day was fetched. The incremental sync never fetches a cached day again,
// so such a night stayed missing for good. These are the pure rules: which
// day is a gap, which gaps a sync retries, and when a gap is given up. The
// file work (ledger next to the day cache, reset fencing) is in
// `GarminIngest.closeNightGaps`.

import 'package:flutter/foundation.dart'
    show ValueNotifier, immutable, visibleForTesting;
import 'package:openstrap_analytics/garmin.dart' show GarminDayInput;

/// Gaps are looked for in today and this many days before it. Older gaps are
/// given up ([NightGapState.exhausted]).
const int kNightGapLookbackDays = 30;

/// At most this many gap days are fetched again per sync (rate budget).
const int kNightGapRefetchPerSync = 3;

/// After this many fetches that still brought no night, a day is given up.
const int kNightGapMaxAttempts = 4;

/// Wait after the n-th attempt (fruitless or cut short by an endpoint
/// error) before the next one; the last entry repeats.
const List<Duration> kNightGapBackoff = [
  Duration(hours: 6),
  Duration(hours: 24),
];

/// The foreground sync spends at most this long fetching missing nights
/// after its own result is out.
const Duration kNightGapForegroundBudget = Duration(seconds: 30);

/// The overnight window of a day's date: from local midnight to this hour.
/// A watch worn that night has HR samples in it.
const int kOvernightWindowEndHour = 6;

/// What the night values of a day are: an HRV night value or HRV readings,
/// sleep respiration, Garmin's sleep score, or any scored sleep. Resting HR
/// does not count: Garmin also reports it for a day without a night.
bool hasNightValues(GarminDayInput d) =>
    d.hrvNightlyMs != null ||
    d.hrv5MinSeries.isNotEmpty ||
    d.respRate != null ||
    d.garminSleepScore != null ||
    (d.sleep?.effectiveSleepSec ?? 0) > 0;

/// Daytime data: steps, an HR series, stress or Body Battery.
bool hasDaytimeData(GarminDayInput d) =>
    (d.steps ?? 0) > 0 ||
    d.hrSeries.isNotEmpty ||
    d.stressAvg != null ||
    d.bodyBatteryMin != null ||
    d.bodyBatteryMax != null;

/// The gap rule: the watch was worn that day, but the day has no night.
bool isNightGap(GarminDayInput d) => hasDaytimeData(d) && !hasNightValues(d);

/// Whether the watch was off overnight: the day's HR series has samples, but
/// none between local midnight and [kOvernightWindowEndHour] of its date.
/// Garmin uploads samples in time order, so a series with daytime samples
/// but no overnight ones means nobody wore the watch that night: fetching
/// the night again cannot bring it. False without an HR series (nothing to
/// judge by) or for a malformed date. A night slept entirely outside the
/// window (shift work) reads as "off" too; such a day is shown as having no
/// night data, which is what Garmin has for it.
bool watchOffOvernight(GarminDayInput d) {
  if (d.hrSeries.isEmpty || d.date.length != 10) return false;
  final day = DateTime.tryParse(d.date);
  if (day == null) return false;
  final start = DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
  final end = DateTime(
    day.year,
    day.month,
    day.day,
    kOvernightWindowEndHour,
  ).millisecondsSinceEpoch;
  return !d.hrSeries.any((s) => s.tsMs >= start && s.tsMs < end);
}

/// What the UI says about a missing night.
enum NightGapState {
  /// "Night not at Garmin yet, retrying."
  retrying,

  /// "No night data from Garmin": attempts used up, too old, or the watch
  /// was off overnight ([watchOffOvernight]).
  exhausted,
}

/// Retry memory for one gap day.
@immutable
class NightGapEntry {
  const NightGapEntry({
    this.tries = 0,
    this.errors = 0,
    this.lastTriedMs,
    this.partial = false,
    this.unworn = false,
  });

  /// Fetches Garmin fully answered, still without a night. These count
  /// toward giving up ([kNightGapMaxAttempts]).
  final int tries;

  /// Fetches an endpoint error (5xx, timeout) cut short. They set the
  /// backoff but never count toward giving up: Garmin did not say "no night".
  final int errors;

  /// When the last attempt of either kind ran.
  final int? lastTriedMs;

  /// The night came back, but an endpoint failed on the way: the day has a
  /// night in the cache (no gap for the UI) and is fetched again until every
  /// endpoint answered once.
  final bool partial;

  /// The cached HR series shows the watch was off overnight: given up
  /// without a request.
  final bool unworn;

  /// Attempts of both kinds; the backoff steps on these.
  int get attempts => tries + errors;

  /// A fetch Garmin fully answered without a night.
  NightGapEntry tried(DateTime now) => NightGapEntry(
    tries: tries + 1,
    errors: errors,
    lastTriedMs: now.millisecondsSinceEpoch,
  );

  /// A fetch an endpoint error cut short. [partial]: a night came back anyway.
  NightGapEntry erred(DateTime now, {required bool partial}) => NightGapEntry(
    tries: tries,
    errors: errors + 1,
    lastTriedMs: now.millisecondsSinceEpoch,
    partial: partial,
  );

  NightGapEntry withUnworn(bool value) => NightGapEntry(
    tries: tries,
    errors: errors,
    lastTriedMs: lastTriedMs,
    partial: partial,
    unworn: value,
  );

  Map<String, dynamic> toJson() => {
    'tries': tries,
    if (errors > 0) 'errors': errors,
    'last_ms': ?lastTriedMs,
    if (partial) 'partial': true,
    if (unworn) 'unworn': true,
  };

  static NightGapEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    int count(Object? v) => v is num ? v.toInt().clamp(0, 1 << 20) : 0;
    final last = raw['last_ms'];
    return NightGapEntry(
      tries: count(raw['tries']),
      errors: count(raw['errors']),
      lastTriedMs: last is num ? last.toInt() : null,
      partial: raw['partial'] == true,
      unworn: raw['unworn'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NightGapEntry &&
      other.tries == tries &&
      other.errors == errors &&
      other.lastTriedMs == lastTriedMs &&
      other.partial == partial &&
      other.unworn == unworn;

  @override
  int get hashCode => Object.hash(tries, errors, lastTriedMs, partial, unworn);

  @override
  String toString() =>
      'NightGapEntry($tries, errors: $errors, $lastTriedMs'
      '${partial ? ', partial' : ''}${unworn ? ', unworn' : ''})';
}

/// Whole days from [date] (`yyyy-mm-dd`) to [now]'s local date; null for a
/// malformed date.
int? nightGapAgeDays(String date, DateTime now) {
  final d = DateTime.tryParse(date);
  if (d == null || date.length != 10) return null;
  final today = DateTime.utc(now.year, now.month, now.day);
  return today.difference(DateTime.utc(d.year, d.month, d.day)).inDays;
}

/// The dates a sync window of [days] covers, today included (the same days
/// `GarminConnectClient.fetchRecentDays` asks for).
Set<String> nightGapWindowDates(int days, {DateTime? now}) {
  final today = now ?? DateTime.now();
  String fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
  return {
    for (var i = 0; i < days; i++)
      fmt(DateTime.utc(today.year, today.month, today.day - i)),
  };
}

/// The UI state of a gap day with this [entry].
NightGapState nightGapStateOf(String date, NightGapEntry entry, DateTime now) {
  final age = nightGapAgeDays(date, now);
  if (entry.unworn ||
      entry.tries >= kNightGapMaxAttempts ||
      age == null ||
      age > kNightGapLookbackDays) {
    return NightGapState.exhausted;
  }
  return NightGapState.retrying;
}

/// Whether the backoff after the last attempt has run out. A last attempt
/// in the future (the clock was ahead then) counts as run out, so a clock
/// set back never blocks retries.
bool nightRetryDue(NightGapEntry entry, DateTime now) {
  final last = entry.lastTriedMs;
  final attempts = entry.attempts;
  if (attempts <= 0 || last == null) return true;
  final nowMs = now.millisecondsSinceEpoch;
  if (last > nowMs) return true;
  final wait =
      kNightGapBackoff[(attempts - 1).clamp(0, kNightGapBackoff.length - 1)];
  return nowMs - last >= wait.inMilliseconds;
}

/// The result of [planNightGaps].
class NightGapPlan {
  const NightGapPlan({required this.ledger, required this.refetch});

  /// The retry memory after this sync's detection.
  final Map<String, NightGapEntry> ledger;

  /// Gap days to fetch again now, newest first.
  final List<String> refetch;
}

/// One sync's look at the cache.
///
/// * Every cached gap day of today and the [kNightGapLookbackDays] before it
///   gets an entry; a day that now has its night loses it, unless its night
///   came back incomplete ([NightGapEntry.partial]): that one is fetched
///   again until every endpoint answered.
/// * A past gap day whose cached HR series shows the watch was off overnight
///   ([watchOffOvernight]) is given up at once, without a request.
/// * A gap day this sync already fetched in its normal window ([justFetched])
///   counts as one attempt when its backoff had run out (today never does:
///   its night is still arriving, and every sync fetches today anyway).
/// * Up to [limit] other days whose backoff ran out and that are not given
///   up are returned to fetch again, newest first, never today.
/// * Entries older than twice the look-back are dropped.
NightGapPlan planNightGaps({
  required List<GarminDayInput> cached,
  required Map<String, NightGapEntry> ledger,
  required DateTime now,
  Set<String> justFetched = const {},
  int limit = kNightGapRefetchPerSync,
}) {
  final out = <String, NightGapEntry>{};
  for (final e in ledger.entries) {
    final age = nightGapAgeDays(e.key, now);
    if (age != null && age <= 2 * kNightGapLookbackDays) out[e.key] = e.value;
  }
  final candidates = <String>[];
  for (final d in cached) {
    final age = nightGapAgeDays(d.date, now);
    if (age == null || age < 0) continue;
    final known = out[d.date];
    if (!isNightGap(d)) {
      // The night is there. Only an incomplete one stays, to be completed
      // within the look-back; the window fetches its own days in full.
      if (known != null &&
          known.partial &&
          age >= 1 &&
          age <= kNightGapLookbackDays) {
        if (!justFetched.contains(d.date) && nightRetryDue(known, now)) {
          candidates.add(d.date);
        }
      } else {
        out.remove(d.date);
      }
      continue;
    }
    if (age > kNightGapLookbackDays) continue;
    var entry = known ?? const NightGapEntry();
    if (age >= 1) {
      final off = watchOffOvernight(d);
      if (off != entry.unworn) entry = entry.withUnworn(off);
    }
    out[d.date] = entry;
    if (age == 0) continue;
    if (nightGapStateOf(d.date, entry, now) == NightGapState.exhausted) {
      continue;
    }
    if (!nightRetryDue(entry, now)) continue;
    if (justFetched.contains(d.date)) {
      out[d.date] = entry.tried(now);
    } else {
      candidates.add(d.date);
    }
  }
  candidates.sort((a, b) => b.compareTo(a));
  return NightGapPlan(
    ledger: out,
    refetch: candidates.take(limit < 0 ? 0 : limit).toList(),
  );
}

/// The ledger after a refetch.
///
/// * A day where an endpoint failed ([errored]) keeps its entry with the
///   next backoff, without counting toward giving up; when its night came
///   back anyway ([filled]) it is marked [NightGapEntry.partial].
/// * A filled day every endpoint answered leaves the ledger.
/// * A fully answered day without a night counts one more attempt.
/// * Days in neither set (the fetch stopped before them) stay as they were.
Map<String, NightGapEntry> recordNightRefetch(
  Map<String, NightGapEntry> ledger, {
  required Set<String> tried,
  required Set<String> filled,
  Set<String> errored = const {},
  required DateTime now,
}) {
  final out = {...ledger};
  for (final date in {...tried, ...errored}) {
    final entry = out[date] ?? const NightGapEntry();
    if (errored.contains(date)) {
      out[date] = entry.erred(
        now,
        partial: filled.contains(date) || entry.partial,
      );
    } else if (filled.contains(date)) {
      out.remove(date);
    } else {
      out[date] = entry.tried(now);
    }
  }
  return out;
}

/// The UI state of every gap day in [ledger]. Left out: an incomplete night
/// ([NightGapEntry.partial]: the day has a night), and today, whose night is
/// still open (the UI keeps its usual "not worn or not at Garmin yet" copy).
Map<String, NightGapState> nightGapStates(
  Map<String, NightGapEntry> ledger,
  DateTime now,
) => {
  for (final e in ledger.entries)
    if (!e.value.partial && (nightGapAgeDays(e.key, now) ?? 1) >= 1)
      e.key: nightGapStateOf(e.key, e.value, now),
};

/// What one fetch of gap days brought: the parsed days, the dates Garmin
/// answered at least in part (an attempt), the dates where an endpoint
/// failed (5xx, timeout, bad payload; possibly all of them), and whether a
/// rate limit, an auth error, a lost connection or the time budget cut the
/// pass short.
typedef NightFetchResult = ({
  List<GarminDayInput> days,
  Set<String> tried,
  Set<String> errored,
  bool interrupted,
});

/// What a refetch pass did, for logs and tests.
class NightGapOutcome {
  const NightGapOutcome({
    this.requested = const [],
    this.filled = const {},
    this.empty = const {},
    this.errored = const {},
    this.interrupted = false,
    this.cancelled = false,
    this.daysWritten = 0,
  });

  /// Dates the pass asked Garmin for, newest first.
  final List<String> requested;
  final Set<String> filled;
  final Set<String> empty;

  /// Dates where an endpoint failed: kept with backoff, not counted.
  final Set<String> errored;

  /// A rate limit, auth error or the time budget stopped the pass; the
  /// sync itself stands.
  final bool interrupted;

  /// A reset ran: nothing was written.
  final bool cancelled;
  final int daysWritten;
}

/// The gap states the UI reads synchronously (Today, sleep detail). Filled
/// from the ledger at start, after each sync, and emptied by a reset.
abstract final class GarminNightGaps {
  static final ValueNotifier<Map<String, NightGapState>> states = ValueNotifier(
    const {},
  );

  /// The state of [date]'s missing night, or null when it is not a known gap.
  static NightGapState? stateFor(String? date) =>
      date == null ? null : states.value[date];

  @visibleForTesting
  static void debugSet(Map<String, NightGapState> s) => states.value = s;
}
