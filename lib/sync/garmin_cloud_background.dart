// Garmin Connect sync from an iOS background wake.
//
// The cloud sync used to run only in the foreground (app start / resume), so a
// night's sleep and recovery appeared only after the app was opened. The
// BGAppRefreshTask / BGProcessingTask wakes already run (ios_bg_task.dart);
// this piggybacks a short, bounded Garmin Connect pull on them.
//
// One lock for the foreground and the background path: two concurrent ingests
// would race on the same cache file and day rows.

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
  static Future<void> Function(int generation)? debugCloseNightGaps;

  /// Called after a background pull wrote days, so a live UI can reload.
  static VoidCallback? onBackgroundSynced;

  /// Pulls the last [days] days when due. Never throws; returns the result
  /// or null when skipped or failed. [budget] bounds the network part so the
  /// OS wake is not overrun (a cut-off pull writes nothing; the next wake or
  /// the foreground catches up).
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
        Future<void> Function()? closeNightGaps;
        var activityDetails = const <String, GarminActivityDetail>{};
        final fake = debugFetchDays;
        if (fake != null) {
          fetchedDays = await fake(days).timeout(budget);
        } else {
          final existing = await GarminIngest.existingGarminActivityIds();
          final fetched = await client
              .fetchRecentDays(
                days: days,
                strictNocturnalOnly: prefs.strictNocturnalOnly,
                skipActivityIds: existing,
                shouldStop: stopped,
              )
              .timeout(budget);
          fetchedDays = fetched.days;
          activityDetails = fetched.activityDetails;
          recordSuccess = () => client.recordSyncSuccess(
            watchModel: fetched.meta.watchModel,
            diagnostics: fetched.diagnostics,
          );
          // PS-18: a few missing nights again, only in a long wake (a
          // refresh wake has no room for a second pull and ingest) and
          // within half its budget. A cut-off pass writes nothing; the next
          // sync retries.
          if (budget >= kGarminNightGapMinBudget) {
            closeNightGaps = () => GarminIngest.closeNightGaps(
              fetch: (dates) => client
                  .fetchNightDays(
                    dates: dates,
                    displayName: fetched.meta.displayName,
                    strictNocturnalOnly: prefs.strictNocturnalOnly,
                    shouldStop: stopped,
                  )
                  .timeout(budget ~/ 2),
              profile: profile,
              engine: engine,
              justFetched: nightGapWindowDates(days),
              resetGeneration: generation,
            );
          }
        }
        final gapSeam = debugCloseNightGaps;
        if (gapSeam != null) closeNightGaps = () => gapSeam(generation);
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
          await closeNightGaps?.call();
          if (stopped()) return null;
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
