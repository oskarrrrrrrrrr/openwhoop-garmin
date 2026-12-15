// Garmin Connect sync from an iOS background wake.
//
// The cloud sync used to run only in the foreground (app start / resume), so a
// night's sleep and recovery appeared only after the app was opened. The
// BGAppRefreshTask / BGProcessingTask wakes already run (ios_bg_task.dart);
// this piggybacks a short, bounded Garmin Connect pull on them.
//
// One lock for the foreground and the background path: two concurrent ingests
// would race on the same cache file and day rows.

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:openstrap_analytics/garmin.dart' show GarminDayInput;

import '../compute/derivation_engine.dart';
import '../compute/profile.dart';
import '../data/local_repository.dart';
import '../data/local_repository_impl.dart';
import '../import/garmin_ingest.dart';
import '../import/garmin_night_gaps.dart' show nightGapWindowDates;
import '../integrations/garmin_activity_detail.dart' show GarminActivityDetail;
import '../integrations/garmin_connect.dart';
import '../state/wearable_preferences.dart';
import 'garmin_post_sync.dart';
import 'reset_gate.dart';

/// Minimum gap between two background pulls. Garmin rarely has anything new
/// sooner, and every pull spends the user's Garmin rate budget.
const kGarminBackgroundMinGap = Duration(hours: 2);

/// A background wake fetches missing nights again (PS-18) only with at
/// least this budget: the processing wake, not the short refresh wake.
const kGarminNightGapMinBudget = Duration(seconds: 60);

/// The missing-night pass starts only when at least this much of the wake
/// is left before its own deadline (see [kGarminNightGapIngestReserve]).
const kGarminNightGapMinRemaining = Duration(seconds: 20);

/// Kept free at the end of the wake for ingesting the nights that came back:
/// the night fetch stops this long before the wake's deadline.
const kGarminNightGapIngestReserve = Duration(seconds: 10);

/// Whether a background wake should pull from Garmin Connect now.
@visibleForTesting
bool garminBackgroundDue({
  required bool signedIn,
  required bool authFailed,
  required WearableSourceMode source,
  required int? lastSyncMs,
  required int nowMs,
}) {
  if (!signedIn || authFailed) return false;
  if (source == WearableSourceMode.whoop) return false;
  if (lastSyncMs == null) return true;
  return nowMs - lastSyncMs >= kGarminBackgroundMinGap.inMilliseconds;
}

class GarminCloudSync {
  GarminCloudSync._();

  static bool _inFlight = false;

  /// True while any Garmin Connect ingest (foreground or background) runs.
  static bool get inFlight => _inFlight;

  /// Takes the shared lock; false when another ingest holds it.
  static bool tryLock() {
    if (_inFlight) return false;
    _inFlight = true;
    return true;
  }

  static void unlock() => _inFlight = false;

  /// The read seam a background wake hands the widget refresh (no AppState).
  @visibleForTesting
  static LocalRepository Function(Profile profile) repoFor = (profile) =>
      LocalRepositoryImpl(getProfileMap: () => profile.toMap());

  /// Test seams: the due check, the Garmin Connect fetch and the ingest.
  /// Null (the default) runs the real ones.
  @visibleForTesting
  static Future<bool> Function()? debugDue;
  @visibleForTesting
  static Future<List<GarminDayInput>> Function(int days)? debugFetchDays;
  @visibleForTesting
  static Future<GarminIngestResult> Function(List<GarminDayInput> days)?
  debugIngest;

  /// Test seam: the missing-night pass after the pull (PS-18). Null runs
  /// the real one, except with [debugFetchDays] set (a fake pull has no
  /// Garmin client to fetch nights from), where it is skipped.
  @visibleForTesting
  static Future<void> Function(int generation, DateTime deadline)?
  debugCloseNightGaps;

  /// Test seam: the wake's clock (deadline and remaining budget).
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// Waits for [work] at most [backstop], but on a timeout keeps waiting
  /// until [work] has really ended before it throws the [TimeoutException]:
  /// the caller's lock and work counter must not be released while requests
  /// still run (a reset would not wait for them, a foreground sync could
  /// overlap). [work] must stop on its own soon (a cooperative deadline
  /// checked between requests); the backstop only marks its result as late,
  /// so nothing from it is written.
  @visibleForTesting
  static Future<T> holdUntilStopped<T>(
    Future<T> work,
    Duration backstop,
  ) async {
    try {
      return await work.timeout(backstop);
    } on TimeoutException {
      try {
        await work;
      } catch (_) {
        // Late either way: the result is dropped.
      }
      rethrow;
    }
  }

  /// Called after a background pull wrote days, so a live UI can reload.
  static VoidCallback? onBackgroundSynced;

  /// Pulls the last [days] days when due. Never throws; returns the result
  /// or null when skipped or failed. [budget] bounds the network part so the
  /// OS wake is not overrun (a cut-off pull writes nothing; the next wake or
  /// the foreground catches up). One deadline from the start of the wake
  /// covers the pull and the missing-night pass (PS-18).
  static Future<GarminIngestResult?> backgroundIfDue({
    required Profile profile,
    required DerivationEngine engine,
    required int days,
    required Duration budget,
  }) async {
    if (ResetGate.active) return null;
    // Counted as running Garmin work from here, before the first await, so
    // "reset all data" waits for the due check, the fetch and any token
    // refresh too, and starts no new wake while it stops them (PS-15).
    if (!GarminIngest.tryBeginWork()) return null;
    // One deadline for the whole wake: the pull, the ingest and the
    // missing-night pass all fit before it.
    final wakeDeadline = clock().add(budget);
    final generation = ResetGate.generation;
    bool stopped() => GarminIngest.refusesWrites(generation);
    try {
      final prefs = WearablePreferences.instance;
      await prefs.load();
      final client = GarminConnectClient.instance;
      final due = debugDue != null
          ? await debugDue!()
          : await () async {
              await client.load();
              return garminBackgroundDue(
                signedIn: client.signedIn,
                authFailed: client.authFailed,
                source: prefs.source,
                lastSyncMs: client.lastSyncMs,
                nowMs: DateTime.now().millisecondsSinceEpoch,
              );
            }();
      if (!due) return null;
      if (!tryLock()) return null;
      try {
        final List<GarminDayInput> fetchedDays;
        Future<void> Function()? recordSuccess;
        Future<void> Function(DateTime deadline)? closeNightGaps;
        var activityDetails = const <String, GarminActivityDetail>{};
        final fake = debugFetchDays;
        // PS-19: a plain `.timeout` only stopped the waiting, not the
        // requests, so a cut-off pull ran on after the lock and the work
        // counter were released. The pull now stops itself between
        // requests at the wake's deadline, and [holdUntilStopped] keeps
        // the lock and the counter until it has really ended (its late
        // result is dropped).
        if (fake != null) {
          fetchedDays = await holdUntilStopped(fake(days), budget);
        } else {
          final existing = await GarminIngest.existingGarminActivityIds();
          final fetched = await holdUntilStopped(
            client.fetchRecentDays(
              days: days,
              strictNocturnalOnly: prefs.strictNocturnalOnly,
              skipActivityIds: existing,
              shouldStop: () => stopped() || clock().isAfter(wakeDeadline),
            ),
            _nonNegative(wakeDeadline.difference(clock())),
          );
          fetchedDays = fetched.days;
          activityDetails = fetched.activityDetails;
          recordSuccess = () => client.recordSyncSuccess(
            watchModel: fetched.meta.watchModel,
            diagnostics: fetched.diagnostics,
          );
          // PS-18: a few missing nights again (gated below). The fetch
          // stops itself between requests at [deadline]; the backstop at
          // the wake's deadline only drops a late result and still waits
          // for the fetch to end. A cut-off pass writes nothing; the next
          // sync retries.
          closeNightGaps = (deadline) => GarminIngest.closeNightGaps(
            fetch: (dates) => holdUntilStopped(
              client.fetchNightDays(
                dates: dates,
                displayName: fetched.meta.displayName,
                strictNocturnalOnly: prefs.strictNocturnalOnly,
                shouldStop: stopped,
                outOfTime: () => clock().isAfter(deadline),
              ),
              _nonNegative(wakeDeadline.difference(clock())),
            ),
            profile: profile,
            engine: engine,
            justFetched: nightGapWindowDates(days),
            resetGeneration: generation,
          );
        }
        final gapSeam = debugCloseNightGaps;
        if (gapSeam != null) {
          closeNightGaps = (deadline) => gapSeam(generation, deadline);
        }
        if (stopped()) return null;
        final res =
            await (debugIngest?.call(fetchedDays) ??
                GarminIngest.ingestDays(
                  fetchedDays,
                  profile: profile,
                  engine: engine,
                  mergeWithLocalCache: true,
                  activityDetails: activityDetails,
                  // A reset during the ingest stops its writes (PS-15).
                  resetGeneration: generation,
                ));
        if (stopped()) return null;
        if (res.daysWritten + res.daysSkippedMeasured > 0) {
          await recordSuccess?.call();
          // Only in a long wake (a refresh wake has no room for a second
          // pull and ingest), and only with enough of it left after the
          // main pull: the pass fetches until [nightDeadline] and keeps the
          // reserve for its ingest.
          final nightDeadline = wakeDeadline.subtract(
            kGarminNightGapIngestReserve,
          );
          final pass = closeNightGaps;
          if (pass != null &&
              budget >= kGarminNightGapMinBudget &&
              nightDeadline.difference(clock()) >=
                  kGarminNightGapMinRemaining) {
            await pass(nightDeadline);
            if (stopped()) return null;
          }
          onBackgroundSynced?.call();
        }
        // The night landed without the app open: widget + "recovery ready"
        // push now, not at the next foreground (no derive pass carries them
        // for a Garmin day). Same guard as the foreground path.
        await GarminPostSync.afterSync(res, repo: repoFor(profile));
        debugPrint('[garmin-bg] wrote ${res.daysWritten} day(s)');
        return res;
      } finally {
        unlock();
      }
    } catch (e) {
      debugPrint('[garmin-bg] sync skipped');
      return null;
    } finally {
      GarminIngest.endWork();
    }
  }
}

Duration _nonNegative(Duration d) => d.isNegative ? Duration.zero : d;
