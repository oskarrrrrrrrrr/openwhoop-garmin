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

/// Wait after the n-th fruitless fetch before the next one; the last entry
/// repeats.
const List<Duration> kNightGapBackoff = [
  Duration(hours: 6),
  Duration(hours: 24),
];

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

/// What the UI says about a missing night.
enum NightGapState {
  /// "Night not at Garmin yet, retrying."
  retrying,

  /// "No night data from Garmin": attempts used up or too old.
  exhausted,
}

/// Retry memory for one gap day: fetches that brought no night, and when the
/// last one ran.
@immutable
class NightGapEntry {
  const NightGapEntry({this.tries = 0, this.lastTriedMs});

  final int tries;
  final int? lastTriedMs;

  NightGapEntry tried(DateTime now) =>
      NightGapEntry(tries: tries + 1, lastTriedMs: now.millisecondsSinceEpoch);

  Map<String, dynamic> toJson() => {'tries': tries, 'last_ms': ?lastTriedMs};

  static NightGapEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final tries = raw['tries'];
    final last = raw['last_ms'];
    return NightGapEntry(
      tries: tries is num ? tries.toInt().clamp(0, 1 << 20) : 0,
      lastTriedMs: last is num ? last.toInt() : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NightGapEntry &&
      other.tries == tries &&
      other.lastTriedMs == lastTriedMs;

  @override
  int get hashCode => Object.hash(tries, lastTriedMs);

  @override
  String toString() => 'NightGapEntry($tries, $lastTriedMs)';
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
  if (entry.tries >= kNightGapMaxAttempts ||
      age == null ||
      age > kNightGapLookbackDays) {
    return NightGapState.exhausted;
  }
  return NightGapState.retrying;
}

/// Whether the backoff after the last fruitless fetch has run out.
bool nightRetryDue(NightGapEntry entry, DateTime now) {
  final last = entry.lastTriedMs;
  if (entry.tries <= 0 || last == null) return true;
  final wait =
      kNightGapBackoff[(entry.tries - 1).clamp(0, kNightGapBackoff.length - 1)];
  return now.millisecondsSinceEpoch - last >= wait.inMilliseconds;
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
///   gets an entry; a day that now has its night loses it.
/// * A gap day this sync already fetched in its normal window ([justFetched])
///   counts as one attempt when its backoff had run out (today never does:
///   its night is still arriving, and every sync fetches today anyway).
/// * Up to [limit] other gap days whose backoff ran out and that are not
///   given up are returned to fetch again, newest first, never today.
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
    if (age == null || age < 0 || age > kNightGapLookbackDays) continue;
    if (!isNightGap(d)) {
      out.remove(d.date);
      continue;
    }
    final entry = out[d.date] ?? const NightGapEntry();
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

/// The ledger after a refetch: a filled day leaves it, a fetched day without
/// a night counts one more attempt. Days not in [tried] (the fetch stopped
/// before them) stay as they were.
Map<String, NightGapEntry> recordNightRefetch(
  Map<String, NightGapEntry> ledger, {
  required Set<String> tried,
  required Set<String> filled,
  required DateTime now,
}) {
  final out = {...ledger};
  for (final date in tried) {
    if (filled.contains(date)) {
      out.remove(date);
    } else {
      out[date] = (out[date] ?? const NightGapEntry()).tried(now);
    }
  }
  return out;
}

/// The UI state of every gap day in [ledger].
Map<String, NightGapState> nightGapStates(
  Map<String, NightGapEntry> ledger,
  DateTime now,
) => {
  for (final e in ledger.entries) e.key: nightGapStateOf(e.key, e.value, now),
};

/// What one fetch of gap days brought: the parsed days, the dates that were
/// actually answered (an attempt), and whether a rate limit, an auth error
/// or a lost connection cut it short.
typedef NightFetchResult = ({
  List<GarminDayInput> days,
  Set<String> tried,
  bool interrupted,
});

/// What a refetch pass did, for logs and tests.
class NightGapOutcome {
  const NightGapOutcome({
    this.requested = const [],
    this.filled = const {},
    this.empty = const {},
    this.interrupted = false,
    this.cancelled = false,
    this.daysWritten = 0,
  });

  /// Dates the pass asked Garmin for, newest first.
  final List<String> requested;
  final Set<String> filled;
  final Set<String> empty;

  /// A rate limit or auth error stopped the pass; the sync itself stands.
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
