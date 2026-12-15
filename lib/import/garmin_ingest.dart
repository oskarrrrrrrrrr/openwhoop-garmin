// Garmin -> OpenStrap Edge SQLite ingest bridge.
//
// Evaluates Garmin days (from live Garmin Connect sync OR official Garmin GDPR
// ZIP exports) through `package:openstrap_analytics/garmin.dart` inside a
// background Isolate and writes canonical OpenStrap `day_result`,
// `metric_series`, `v_series`, `v_hypnogram`, and `sessions` rows.
//
// Hardening (post Opus 5.5 review):
//   * NEVER overwrites real 1-Hz WHOOP measured days (`LocalDb.isMeasuredDay`).
//   * NEVER writes empty days or `null` metric_series keys (preserves existing
//     local history).
//   * Single-pass evaluation inside `Isolate.run` (uses `baselinesBeforeLastDay`
//     instead of computing history twice).
//   * Streaming GDPR ZIP decoding (`InputFileStream` + `ZipDecoder().decodeStream`)
//     so multi-GB Garmin exports don't OOM iOS.
//   * Persists a lightweight local Garmin day cache so incremental 7-day syncs
//     keep full multi-month/multi-year rolling baselines instead of cold-starting.
//   * Calls `DerivationEngine.finalizeImport(profile)` after ingest so
//     `v_baselines`, cross-day rollups, insights, and `compute_freshness` update.
//   * Keeps `efficiency` strictly as sleep efficiency % (never conflated with
//     `garmin_sleep_score`).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_analytics/onehz.dart'
    show IllnessState, RrSeries, Sex;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../compute/crossday_pipeline.dart' show sanitizeForJson;
import '../compute/derivation_engine.dart'
    show DerivationEngine, kAlgoVersion, kOvernightGiveUpSec;
import '../compute/profile.dart';
import '../data/db.dart';
import '../data/private_files.dart';
import '../integrations/garmin_activity_detail.dart';
import 'garmin_night_gaps.dart';
import '../state/wearable_preferences.dart';
import '../sync/reset_gate.dart';
import '../ai/morning_briefing.dart' show MorningFacts;

class GarminCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class GarminLocalStats {
  final int garminDays;
  final int bandDays;
  final int garminWorkouts;
  final String? earliestDate;
  final String? latestDate;
  final int monthsCovered;
  final int yearsCovered;

  const GarminLocalStats({
    required this.garminDays,
    required this.bandDays,
    required this.garminWorkouts,
    this.earliestDate,
    this.latestDate,
    required this.monthsCovered,
    required this.yearsCovered,
  });

  String get dateRangeLabel => (earliestDate != null && latestDate != null)
      ? '$earliestDate – $latestDate'
      : '—';
}

class GarminIngestResult {
  final int daysWritten;
  final int daysSkippedMeasured;
  final int workoutsWritten;
  final int monthsCovered;
  final int yearsCovered;
  final String? latestDate;
  final int filesParsed;
  final int filesSkippedCorrupt;
  final List<String> corruptFileNames;
  final bool cancelled;

  /// Compact facts for the morning briefing (latest day + baselines), built
  /// from `exportGarminHistoryForCoach`. Null when nothing was evaluated.
  final MorningFacts? briefingFacts;

  const GarminIngestResult({
    required this.daysWritten,
    this.daysSkippedMeasured = 0,
    required this.workoutsWritten,
    required this.monthsCovered,
    required this.yearsCovered,
    this.latestDate,
    this.filesParsed = 0,
    this.filesSkippedCorrupt = 0,
    this.corruptFileNames = const [],
    this.cancelled = false,
    this.briefingFacts,
  });
}

class GarminIngest {
  static const String sourceTag = 'garmin';
  static const String workoutIdPrefix = 'garmin_';
  static const String _cacheFileName = 'garmin_day_history_cache.json';

  /// Convert OpenStrap's [Profile] into a [GarminProfile] for `analytics-garmin`.
  static GarminProfile toGarminProfile(Profile p) {
    final s = workoutSex(p.sex);
    final sex = s == 'female' ? Sex.female : Sex.male;
    return GarminProfile(
      sex: sex,
      age: p.ageYears?.toDouble(),
      weightKg: p.weightKg,
      heightCm: p.heightCm,
    );
  }

  /// Evaluate [rawDays] (merged with any cached local Garmin history when
  /// [mergeWithLocalCache] is true) inside a background isolate and persist
  /// updated days + workouts into OpenStrap's SQLite database.
  ///
  /// [resetGeneration] is the [ResetGate.generation] the caller read when its
  /// sync started (before any network fetch); it defaults to the value now.
  /// Once a reset has run since, the ingest writes nothing more: no day row,
  /// no cache, no insights (see [_ingestsRunning] for how reset waits).
  static Future<GarminIngestResult> ingestDays(
    List<GarminDayInput> rawDays, {
    required Profile profile,
    DerivationEngine? engine,
    GarminReadinessMode? readinessMode,
    bool mergeWithLocalCache = false,
    Set<String>? onlyWriteDates,
    GarminCancelToken? cancelToken,
    void Function(int written, int total)? onProgress,
    Map<String, GarminActivityDetail> activityDetails = const {},
    int? resetGeneration,
  }) async {
    final generation = resetGeneration ?? ResetGate.generation;
    return trackWork(() => _ingestDays(
          rawDays,
          profile: profile,
          engine: engine,
          readinessMode: readinessMode,
          mergeWithLocalCache: mergeWithLocalCache,
          onlyWriteDates: onlyWriteDates,
          cancelToken: cancelToken,
          onProgress: onProgress,
          activityDetails: activityDetails,
          generation: generation,
        ));
  }

  // RESET DURING A RUNNING SYNC (PS-15). Three mechanisms, on purpose:
  //
  // 1. Every Garmin sync path counts as running work FROM ITS START, not
  //    only while it ingests: the foreground sync (fetch, token refresh,
  //    profile seed, ingest), the reprojection, the GDPR import and the
  //    background wake all run inside [trackWork] / [tryBeginWork].
  // 2. "Reset all data" first raises a stop request ([requestStopForReset])
  //    BEFORE it raises [ResetGate]. From then on no new Garmin work starts,
  //    the fetch stops between requests ([shouldStop]) and every ingest
  //    treats the request like a reset: no further day row, cache, insights
  //    file or finalizeImport. The reset then waits ([waitForIngestsToStop])
  //    for the count to reach zero. Still running after the timeout, the
  //    reset gives up HERE, before the gate moved, and nothing was deleted.
  //    After the gate there is no abort.
  // 3. A generation check. Every ingest also carries the [ResetGate.generation]
  //    its sync started under and drops all further writes once a reset has
  //    moved it. The file writes re-check it INSIDE [_withFileLock], the same
  //    lock [clearHistory] deletes under, so a write is either finished before
  //    the delete or refused after it, whatever the timing.
  static int _ingestsRunning = 0;
  static Completer<void>? _idle;
  static int _stopHolds = 0;

  /// Whether any Garmin work is running right now (any path: foreground
  /// sync including its fetch, background sync, reprojection, GDPR import).
  static bool get ingestRunning => _ingestsRunning > 0;

  /// True while a reset asked every Garmin sync to stop. New work is refused
  /// and running work stops at its next check.
  static bool get shouldStop => _stopHolds > 0;

  /// Raised by "reset all data" before [ResetGate.enter]. Pair every call
  /// with [releaseStopForReset].
  static void requestStopForReset() => _stopHolds++;

  static void releaseStopForReset() {
    if (_stopHolds > 0) _stopHolds--;
  }

  /// Counts the caller as running Garmin work, unless a reset asked all
  /// Garmin work to stop (then false and nothing is counted). Call before
  /// the first await of the sync and pair a true result with [endWork].
  static bool tryBeginWork() {
    if (shouldStop) return false;
    _ingestsRunning++;
    return true;
  }

  static void endWork() {
    if (_ingestsRunning > 0) _ingestsRunning--;
    if (_ingestsRunning == 0) {
      final idle = _idle;
      _idle = null;
      idle?.complete();
    }
  }

  /// Runs [body] counted as Garmin work. Nested calls (a sync that ingests)
  /// count twice and end twice. Unlike [tryBeginWork] it never refuses: the
  /// ingest itself sees [shouldStop] and writes nothing.
  static Future<T> trackWork<T>(Future<T> Function() body) async {
    _ingestsRunning++;
    try {
      return await body();
    } finally {
      endWork();
    }
  }

  /// Whether work that started under [generation] must write nothing more:
  /// a reset ran since, or one is asking every sync to stop.
  static bool refusesWrites(int generation) =>
      shouldStop || ResetGate.changedSince(generation);

  /// Resolves true once no Garmin work is running, false after [timeout].
  /// Called by "reset all data" after [requestStopForReset] and BEFORE
  /// [ResetGate.enter], so a false result can still abort the reset.
  static Future<bool> waitForIngestsToStop({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (_ingestsRunning == 0) return true;
    final idle = _idle ??= Completer<void>();
    try {
      await idle.future.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  static Future<GarminIngestResult> _ingestDays(
    List<GarminDayInput> rawDays, {
    required Profile profile,
    required DerivationEngine? engine,
    required GarminReadinessMode? readinessMode,
    required bool mergeWithLocalCache,
    required Set<String>? onlyWriteDates,
    required GarminCancelToken? cancelToken,
    required void Function(int written, int total)? onProgress,
    required Map<String, GarminActivityDetail> activityDetails,
    required int generation,
  }) async {
    bool resetSince() => refusesWrites(generation);
    if (cancelToken?.isCancelled == true || resetSince()) {
      return const GarminIngestResult(
        daysWritten: 0,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
        cancelled: true,
      );
    }
    final nonEmpty = [
      for (final d in rawDays)
        if (d.hasObservations) d,
    ];
    if (nonEmpty.isEmpty) {
      return const GarminIngestResult(
        daysWritten: 0,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
      );
    }

    final prefs = WearablePreferences.instance;
    await prefs.load();
    final effReadinessMode = readinessMode ?? prefs.readinessMode;

    // Merge incoming days into persistent local Garmin history cache so a
    // 7-day incremental sync preserves full multi-month/multi-year baselines.
    var allDays = nonEmpty;
    Set<String>? writeFilter = onlyWriteDates;
    if (mergeWithLocalCache) {
      final cached = await _loadCachedDays();
      final merged = <String, GarminDayInput>{
        for (final d in cached) d.date: d,
      };
      final incomingDates = <String>{};
      for (final d in nonEmpty) {
        merged[d.date] = _mergeDay(merged[d.date], d);
        incomingDates.add(d.date);
      }
      allDays = merged.values.toList()
        ..sort((a, b) => a.date.compareTo(b.date));
      writeFilter ??= incomingDates;
    } else {
      allDays = [...nonEmpty]..sort((a, b) => a.date.compareTo(b.date));
    }

    final gProfile = toGarminProfile(profile);
    final now = DateTime.now();
    final todayStr =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final elapsedTodayMin = (now.hour * 60 + now.minute).clamp(1, 1440);

    // Single-pass analytics computation off the UI isolate.
    final context = await _checkContext();
    final computed = await Isolate.run(() {
      final report = evaluateGarminHistory(allDays, profile: gProfile);
      final latestIsToday = allDays.last.date == todayStr;
      final latestSnap = evaluateGarminToday(
        allDays.last,
        baselines: report.baselinesBeforeLastDay,
        profile: gProfile,
        elapsedDayMinutes: latestIsToday ? elapsedTodayMin : 1440,
      );
      // Morning-briefing context: export only the latest two raw days (the
      // export walks report.days but adds series only where a raw day is
      // given), then keep just the latest day's rows + baselines.
      final tail = allDays.length > 2
          ? allDays.sublist(allDays.length - 2)
          : allDays;
      final export =
          exportGarminHistoryForCoach(rawDays: tail, report: report);
      // Körper-Check (PS-03) over the whole merged history: one verdict per
      // night. The stored light is the single source for the rollups, the
      // red push and the briefing.
      final koerper = koerperCheckSeries(koerperNightsOf(allDays, tags: context.tags), falseAlarms: context.alarms);
      final koerperByDate = {for (final k in koerper) k.date: k};
      final facts = MorningFacts.fromCoachExport(
        export,
        date: allDays.last.date,
        bodyCheckFlag: MorningFacts.bodyCheckFlagFor(
          koerperByDate[allDays.last.date]?.light.name,
        ),
      );
      return (
        report: report,
        latestSnap: latestSnap,
        facts: facts,
        koerper: koerperByDate,
      );
    });

    final report = computed.report;
    final latestSnap = computed.latestSnap;
    final koerperByDate = computed.koerper;
    final byDate = {for (final d in allDays) d.date: d};

    var daysWritten = 0;
    var daysSkippedMeasured = 0;
    var workoutsWritten = 0;
    var cancelled = false;
    final totalToProcess = writeFilter?.length ?? report.days.length;

    for (var i = 0; i < report.days.length; i++) {
      if (cancelToken?.isCancelled == true || resetSince()) {
        cancelled = true;
        break;
      }
      final ev = report.days[i];
      if (writeFilter != null && !writeFilter.contains(ev.date)) continue;

      if (await LocalDb.isMeasuredDay(ev.date)) {
        if (resetSince()) break;
        await _rememberSkippedDetails(byDate[ev.date], activityDetails);
        daysSkippedMeasured++;
        onProgress?.call(daysWritten + daysSkippedMeasured, totalToProcess);
        continue;
      }

      if (resetSince()) break;
      final inp = byDate[ev.date]!;
      final isLatest = i == report.days.length - 1;
      try {
        await _writeDay(
          input: inp,
          eval: ev,
          latestSnapshot: isLatest ? latestSnap : null,
          finalized: ev.date != todayStr,
          readinessMode: effReadinessMode,
          koerper: koerperByDate[ev.date],
        );
      } on MeasuredDayConflict {
        await _rememberSkippedDetails(inp, activityDetails);
        daysSkippedMeasured++;
        onProgress?.call(daysWritten + daysSkippedMeasured, totalToProcess);
        continue;
      }
      daysWritten++;

      for (var wi = 0; wi < ev.workouts.length; wi++) {
        if (resetSince()) break;
        final w = ev.workouts[wi];
        final rawW = wi < inp.workouts.length ? inp.workouts[wi] : null;
        if (await _writeWorkout(ev.date, wi, w, rawW)) {
          workoutsWritten++;
        }
        final rawId = w.id ?? rawW?.id;
        final detail = rawId == null ? null : activityDetails[rawId];
        // Never store a detail without samples: it would mark the activity
        // as fetched and its series would never be retried.
        if (!resetSince() && detail != null && detail.samples.isNotEmpty) {
          // Best effort: a detail that fails to store never fails the day.
          try {
            await LocalDb.putGarminActivityDetail(
              '$workoutIdPrefix$rawId',
              detail,
            );
          } catch (e) {
            debugPrint('[garmin] activity detail not stored');
          }
        }
      }
      onProgress?.call(daysWritten + daysSkippedMeasured, totalToProcess);
    }

    if (resetSince()) cancelled = true;
    if (mergeWithLocalCache && !cancelled) {
      await _saveCachedDays(allDays, generation: generation);
    }
    if (!cancelled) {
      await _saveHistoryInsights({
        'latest_date': allDays.last.date,
        'sleep_long_term': report.sleepLongTerm.toJson(),
        'change_points': report.changePoints.toJson(),
      }, generation: generation);
    }
    if (daysWritten > 0 && engine != null && !resetSince()) {
      await engine.finalizeImport(profile);
    }

    return GarminIngestResult(
      daysWritten: daysWritten,
      daysSkippedMeasured: daysSkippedMeasured,
      workoutsWritten: workoutsWritten,
      monthsCovered: report.monthlySummaries.length,
      yearsCovered: report.yearlySummaries.length,
      latestDate: allDays.last.date,
      cancelled: cancelled,
      briefingFacts: computed.facts,
    );
  }

  /// Re-project all locally cached Garmin days immediately when the user
  /// switches Readiness display mode in Settings (zero network requests).
  static Future<GarminIngestResult> reprojectCachedDays({
    required Profile profile,
    DerivationEngine? engine,
    int? resetGeneration,
  }) async {
    final generation = resetGeneration ?? ResetGate.generation;
    final cached = await _loadCachedDays();
    if (cached.isEmpty) {
      return const GarminIngestResult(
        daysWritten: 0,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
      );
    }
    return ingestDays(
      cached,
      profile: profile,
      engine: engine,
      mergeWithLocalCache: false,
      resetGeneration: generation,
    );
  }

  /// Stream-decode an official Garmin Account Data Export ZIP ("GDPR export")
  /// inside a background isolate so multi-GB exports never OOM mobile devices.
  ///
  /// Tolerates slightly varying directory names and skips individual corrupt
  /// JSON files instead of aborting the whole import, reporting exact counts.
  static Future<GarminIngestResult> importGdprZip(
    String zipPath, {
    required Profile profile,
    DerivationEngine? engine,
    bool? strictNocturnalOnly,
    GarminCancelToken? cancelToken,
    void Function(int written, int total)? onProgress,
    int? resetGeneration,
  }) async {
    // Read before the (long) parse: a reset during it must stop the ingest.
    final generation = resetGeneration ?? ResetGate.generation;
    if (cancelToken?.isCancelled == true) {
      return const GarminIngestResult(
        daysWritten: 0,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
        cancelled: true,
      );
    }
    final prefs = WearablePreferences.instance;
    await prefs.load();
    final strict = strictNocturnalOnly ?? prefs.strictNocturnalOnly;

    final parsed = await Isolate.run(() {
      const maxSingleEntryBytes = 128 * 1024 * 1024;
      final input = InputFileStream(zipPath);
      try {
        final archive = ZipDecoder().decodeStream(input);
        final uds = <Map<String, dynamic>>[];
        final sleep = <Map<String, dynamic>>[];
        final hrv = <Map<String, dynamic>>[];
        final acts = <Map<String, dynamic>>[];
        var filesParsed = 0;
        var filesSkippedCorrupt = 0;
        final corruptNames = <String>[];

        for (final entry in archive) {
          if (!entry.isFile) continue;
          final normalized = entry.name.replaceAll('\\', '/').toLowerCase();
          if (!normalized.endsWith('.json')) continue;
          final baseName = normalized.split('/').last;
          // Ignore macOS AppleDouble metadata files (`._*.json`).
          if (baseName.startsWith('._')) continue;

          List<Map<String, dynamic>>? target;
          if (baseName.startsWith('udsfile') ||
              baseName.startsWith('uds_file')) {
            target = uds;
          } else if (baseName.contains('sleepdata') ||
              baseName.contains('sleep_data')) {
            target = sleep;
          } else if (baseName.contains('hrv')) {
            target = hrv;
          } else if (baseName.contains('summarizedactivities') ||
              baseName.contains('summarized_activities')) {
            target = acts;
          }
          if (target == null) continue;

          if (entry.size > maxSingleEntryBytes) {
            filesSkippedCorrupt++;
            if (corruptNames.length < 10) corruptNames.add(baseName);
            continue;
          }

          try {
            final bytes = entry.content as List<int>;
            final text = utf8.decode(bytes, allowMalformed: false);
            final decoded = jsonDecode(text);
            if (decoded is List) {
              for (final item in decoded) {
                if (item is Map<String, dynamic>) target.add(item);
              }
              filesParsed++;
            } else if (decoded is Map<String, dynamic>) {
              target.add(decoded);
              filesParsed++;
            } else {
              filesSkippedCorrupt++;
              if (corruptNames.length < 10) corruptNames.add(baseName);
            }
          } catch (_) {
            filesSkippedCorrupt++;
            if (corruptNames.length < 10) corruptNames.add(baseName);
          }
        }

        final days = parseGarminGdprExport(
          udsRecords: uds,
          sleepRecords: sleep,
          hrvRecords: hrv,
          activityRecords: acts,
          strictNocturnalOnly: strict,
        );
        return (
          days: days,
          filesParsed: filesParsed,
          filesSkippedCorrupt: filesSkippedCorrupt,
          corruptNames: corruptNames,
        );
      } finally {
        input.closeSync();
      }
    });

    if (cancelToken?.isCancelled == true) {
      return GarminIngestResult(
        daysWritten: 0,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
        filesParsed: parsed.filesParsed,
        filesSkippedCorrupt: parsed.filesSkippedCorrupt,
        corruptFileNames: parsed.corruptNames,
        cancelled: true,
      );
    }

    final res = await ingestDays(
      parsed.days,
      profile: profile,
      engine: engine,
      mergeWithLocalCache: true,
      onlyWriteDates: {for (final d in parsed.days) d.date},
      cancelToken: cancelToken,
      onProgress: onProgress,
      resetGeneration: generation,
    );
    return GarminIngestResult(
      daysWritten: res.daysWritten,
      daysSkippedMeasured: res.daysSkippedMeasured,
      workoutsWritten: res.workoutsWritten,
      monthsCovered: res.monthsCovered,
      yearsCovered: res.yearsCovered,
      latestDate: res.latestDate,
      filesParsed: parsed.filesParsed,
      filesSkippedCorrupt: parsed.filesSkippedCorrupt,
      corruptFileNames: parsed.corruptNames,
      cancelled: res.cancelled,
    );
  }

  /// Query local SQLite counts & date bounds for Garmin vs. 1-Hz band days
  /// (strictly anonymized metadata, zero PII).
  static Future<GarminLocalStats> loadLocalStats() async {
    final db = await LocalDb.instance;
    final dayRows = await db.rawQuery(
      '''
      SELECT day_id,
             json_extract(payload_json, '\$.source') AS src,
             json_extract(payload_json, '\$.device_family') AS fam
      FROM day_result AS d
      WHERE d.algo_version = (
        SELECT MAX(v.algo_version) FROM day_result AS v
        WHERE v.day_id = d.day_id AND v.algo_version <= ?
      )
    ''',
      [kAlgoVersion],
    );
    var garminDays = 0;
    var bandDays = 0;
    String? earliest;
    String? latest;
    final months = <String>{};
    final years = <String>{};
    for (final r in dayRows) {
      final d = r['day_id']?.toString() ?? '';
      final src = r['src']?.toString() ?? '';
      final fam = r['fam']?.toString() ?? '';
      if (src == sourceTag || fam == kGarminDeviceFamily) {
        garminDays++;
        if (d.length >= 10) {
          if (earliest == null || d.compareTo(earliest) < 0) earliest = d;
          if (latest == null || d.compareTo(latest) > 0) latest = d;
          months.add(d.substring(0, 7));
          years.add(d.substring(0, 4));
        }
      } else if (src == 'band' || src.isEmpty) {
        bandDays++;
      }
    }
    final wRows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM sessions WHERE source = ?',
      [sourceTag],
    );
    final workouts = (wRows.firstOrNull?['c'] as num?)?.toInt() ?? 0;
    return GarminLocalStats(
      garminDays: garminDays,
      bandDays: bandDays,
      garminWorkouts: workouts,
      earliestDate: earliest,
      latestDate: latest,
      monthsCovered: months.length,
      yearsCovered: years.length,
    );
  }

  /// Build monthly (`YYYY-MM`) and yearly (`YYYY`) rollups over all stored
  /// local days (works across months & years of Garmin Connect, GDPR-ZIP,
  /// and 1-Hz WHOOP history).
  static Future<
    ({
      List<GarminPeriodSummary> monthly,
      List<GarminPeriodSummary> yearly,
      int totalDays,
    })
  >
  loadPeriodRollups() async {
    final db = await LocalDb.instance;
    final metricRows = await db.rawQuery('''
      SELECT date, key, value FROM metric_series
      WHERE key IN (
        'rhr', 'rmssd', 'resp_rate', 'readiness', 'strain', 'trimp',
        'tst_min', 'efficiency', 'ctl', 'steps', 'koerper_light',
        'anomaly_flag'
      )
      ORDER BY date ASC
    ''');
    final sessionRows = await db.rawQuery('''
      SELECT date(start_ts, 'unixepoch', 'localtime') AS d, duration_min
      FROM sessions
      WHERE status = 'done'
    ''');

    final byDate = <String, Map<String, double>>{};
    for (final r in metricRows) {
      final date = r['date']?.toString();
      final key = r['key']?.toString();
      final val = (r['value'] as num?)?.toDouble();
      if (date == null || key == null || val == null || !val.isFinite) continue;
      (byDate[date] ??= <String, double>{})[key] = val;
    }

    final workoutCountByDate = <String, int>{};
    final workoutMinByDate = <String, double>{};
    for (final s in sessionRows) {
      final d = s['d']?.toString();
      if (d == null || d.length < 10) continue;
      byDate.putIfAbsent(d, () => <String, double>{});
      workoutCountByDate[d] = (workoutCountByDate[d] ?? 0) + 1;
      final mins = (s['duration_min'] as num?)?.toDouble() ?? 0.0;
      if (mins.isFinite && mins > 0) {
        workoutMinByDate[d] = (workoutMinByDate[d] ?? 0.0) + mins;
      }
    }

    List<GarminPeriodSummary> aggregate(int prefixLen) {
      final grouped = <String, List<String>>{};
      for (final d in byDate.keys) {
        if (d.length < prefixLen) continue;
        (grouped[d.substring(0, prefixLen)] ??= <String>[]).add(d);
      }
      final keys = grouped.keys.toList()..sort();
      return [
        for (final k in keys)
          _summarizeGroup(
            k,
            grouped[k]!,
            byDate,
            workoutCountByDate,
            workoutMinByDate,
          ),
      ];
    }

    return (
      monthly: aggregate(7),
      yearly: aggregate(4),
      totalDays: byDate.length,
    );
  }

  static GarminPeriodSummary _summarizeGroup(
    String period,
    List<String> dates,
    Map<String, Map<String, double>> byDate,
    Map<String, int> workoutCountByDate,
    Map<String, double> workoutMinByDate,
  ) {
    final hrvs = <double>[];
    final rhrs = <double>[];
    final resps = <double>[];
    final readiness = <double>[];
    final strains = <double>[];
    final sleepH = <double>[];
    final sleepEff = <double>[];
    final ctls = <double>[];
    final steps = <double>[];
    var totalTrimp = 0.0;
    var workoutCount = 0;
    var totalWorkoutMin = 0.0;
    var illnessRedDays = 0;
    var anomalyFlaggedDays = 0;

    for (final d in dates) {
      final m = byDate[d]!;
      // One source for the verdict (PS-03): the stored Körper-Check light,
      // red = 2 (see koerperLightValue). Learning/no-data nights are
      // negative and band days carry no row, so neither counts here.
      // `illness_state` stays an engine input, not a verdict.
      if ((m['koerper_light'] ?? 0) >= 2) illnessRedDays++;
      if ((m['anomaly_flag'] ?? 0) >= 1) anomalyFlaggedDays++;
      if (m['rmssd'] != null) hrvs.add(m['rmssd']!);
      if (m['rhr'] != null) rhrs.add(m['rhr']!);
      if (m['resp_rate'] != null) resps.add(m['resp_rate']!);
      if (m['readiness'] != null) readiness.add(m['readiness']!);
      if (m['strain'] != null) strains.add(m['strain']!);
      if (m['tst_min'] != null && m['tst_min']! > 0) {
        sleepH.add(m['tst_min']! / 60.0);
      }
      if (m['efficiency'] != null) sleepEff.add(m['efficiency']!);
      if (m['ctl'] != null) ctls.add(m['ctl']!);
      if (m['steps'] != null && m['steps']! >= 0) steps.add(m['steps']!);
      if (m['trimp'] != null && m['trimp']! >= 0) totalTrimp += m['trimp']!;
      workoutCount += workoutCountByDate[d] ?? 0;
      totalWorkoutMin += workoutMinByDate[d] ?? 0.0;
    }

    return GarminPeriodSummary(
      period: period,
      daysObserved: dates.length,
      hrvMs: GarminMetricDistribution.fromValues(hrvs),
      rhrBpm: GarminMetricDistribution.fromValues(rhrs),
      respRate: GarminMetricDistribution.fromValues(resps),
      readinessScore: GarminMetricDistribution.fromValues(readiness),
      strainScore: GarminMetricDistribution.fromValues(strains),
      sleepHours: GarminMetricDistribution.fromValues(sleepH),
      sleepEfficiencyPct: GarminMetricDistribution.fromValues(sleepEff),
      ctl: GarminMetricDistribution.fromValues(ctls),
      steps: GarminMetricDistribution.fromValues(steps),
      totalTrimp: totalTrimp,
      workoutCount: workoutCount,
      totalWorkoutMin: totalWorkoutMin,
      illnessRedDays: illnessRedDays,
      anomalyFlaggedDays: anomalyFlaggedDays,
    );
  }

  /// Return Garmin activity IDs whose details need no new
  /// `/activity/{id}/details` request: a workout stored with HR zones AND a
  /// stored detail series, or one on a locally measured day whose details
  /// were fetched once already ([_kSkippedDetailIdsPref]). A workout synced
  /// before schema v64, or whose detail request failed or came back empty,
  /// has no detail row and is fetched again on the next sync.
  static Future<Set<String>> existingGarminActivityIds() async {
    final db = await LocalDb.instance;
    final rows = await db.query(
      'sessions',
      columns: ['id'],
      where: 'source = ? AND id LIKE ? AND zone_min_json IS NOT NULL '
          'AND EXISTS (SELECT 1 FROM garmin_activity_detail g '
          'WHERE g.session_id = sessions.id)',
      whereArgs: [sourceTag, '$workoutIdPrefix%'],
    );
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final r in rows)
        if (r['id'] is String)
          (r['id'] as String).substring(workoutIdPrefix.length),
      ...?prefs.getStringList(_kSkippedDetailIdsPref),
    };
  }

  /// Activity IDs on days a Garmin import may not overwrite (the band
  /// measured them). Their workouts are never written, so without this list
  /// every sync would fetch their details again. IDs only, no health data;
  /// capped so it cannot grow for ever.
  static const _kSkippedDetailIdsPref = 'garmin_detail_skipped_ids';
  static const _kSkippedDetailIdsCap = 500;

  static Future<void> _rememberSkippedDetails(
    GarminDayInput? day,
    Map<String, GarminActivityDetail> activityDetails,
  ) async {
    if (day == null || activityDetails.isEmpty) return;
    final ids = [
      for (final w in day.workouts)
        if (w.id != null &&
            (activityDetails[w.id!]?.samples.isNotEmpty ?? false))
          w.id!,
    ];
    if (ids.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final known = prefs.getStringList(_kSkippedDetailIdsPref) ?? const [];
      final merged = [
        ...known.where((k) => !ids.contains(k)),
        ...ids,
      ];
      final capped = merged.length > _kSkippedDetailIdsCap
          ? merged.sublist(merged.length - _kSkippedDetailIdsCap)
          : merged;
      await prefs.setStringList(_kSkippedDetailIdsPref, capped);
    } catch (e) {
      debugPrint('[garmin] skipped-detail ledger not updated');
    }
  }

  static List<GarminTimedValue> _mergeSamples(
    List<GarminTimedValue> old,
    List<GarminTimedValue> fresh,
  ) {
    if (fresh.isEmpty) return old;
    final byTime = {
      for (final p in old) p.tsMs: p,
      for (final p in fresh) p.tsMs: p,
    };
    return byTime.values.toList()..sort((a, b) => a.tsMs.compareTo(b.tsMs));
  }

  static GarminDayInput _mergeDay(GarminDayInput? old, GarminDayInput fresh) {
    if (old == null) return fresh;
    return GarminDayInput(
      date: fresh.date,
      restingHr: fresh.restingHr ?? old.restingHr,
      hrvNightlyMs: fresh.hrvNightlyMs ?? old.hrvNightlyMs,
      hrv5MinSeries: _mergeSamples(old.hrv5MinSeries, fresh.hrv5MinSeries),
      hrSeries: _mergeSamples(old.hrSeries, fresh.hrSeries),
      respRate: fresh.respRate ?? old.respRate,
      skinTempDeltaC: fresh.skinTempDeltaC ?? old.skinTempDeltaC,
      skinTempSeriesC: fresh.skinTempSeriesC.isNotEmpty
          ? fresh.skinTempSeriesC
          : old.skinTempSeriesC,
      spo2Avg: fresh.spo2Avg ?? old.spo2Avg,
      garminSleepScore: fresh.garminSleepScore ?? old.garminSleepScore,
      garminSleepNeedMin: fresh.garminSleepNeedMin ?? old.garminSleepNeedMin,
      garminTrainingReadiness:
          fresh.garminTrainingReadiness ?? old.garminTrainingReadiness,
      stressAvg: fresh.stressAvg ?? old.stressAvg,
      bodyBatteryMin: fresh.bodyBatteryMin ?? old.bodyBatteryMin,
      bodyBatteryMax: fresh.bodyBatteryMax ?? old.bodyBatteryMax,
      steps: fresh.steps ?? old.steps,
      // Field-wise: the fresh sync wins, its gaps are filled from the cache.
      hrvDetails: fresh.hrvDetails?.mergedWith(old.hrvDetails) ?? old.hrvDetails,
      sleepDetails:
          fresh.sleepDetails?.mergedWith(old.sleepDetails) ?? old.sleepDetails,
      dailyDetails:
          fresh.dailyDetails?.mergedWith(old.dailyDetails) ?? old.dailyDetails,
      // Per curve, the copy that reaches later in the day wins (a midday sync
      // must not cut off an evening one); days outside today/yesterday get no
      // fresh curve and keep the cached one.
      intraday: fresh.intraday?.mergedWith(old.intraday) ?? old.intraday,
      sleep: (fresh.sleep?.effectiveSleepSec ?? 0) > 0
          ? fresh.sleep
          : old.sleep,
      naps: fresh.naps.isNotEmpty ? fresh.naps : old.naps,
      workouts: _mergeWorkouts(old.workouts, fresh.workouts),
      lutealPhase: fresh.lutealPhase ?? old.lutealPhase,
      journalTags: {...old.journalTags, ...fresh.journalTags},
    );
  }

  /// Merge workouts by Garmin activity ID (or start timestamp), preserving
  /// high-res 1-Hz HR streams from earlier syncs when `skipActivityIds` skipped
  /// re-fetching `/activity/{id}/details`, while adding newly synced workouts.
  static List<GarminWorkoutInput> _mergeWorkouts(
    List<GarminWorkoutInput> oldList,
    List<GarminWorkoutInput> freshList,
  ) {
    if (oldList.isEmpty) return freshList;
    if (freshList.isEmpty) return oldList;
    String keyOf(GarminWorkoutInput w) =>
        (w.id != null && w.id!.isNotEmpty) ? 'id:${w.id}' : 'ts:${w.startMs}';
    final merged = <String, GarminWorkoutInput>{
      for (final w in oldList) keyOf(w): w,
    };
    for (final w in freshList) {
      final k = keyOf(w);
      final prev = merged[k];
      if (prev == null) {
        merged[k] = w;
      } else {
        merged[k] = GarminWorkoutInput(
          id: w.id ?? prev.id,
          sport: w.sport.isNotEmpty ? w.sport : prev.sport,
          startMs: w.startMs > 0 ? w.startMs : prev.startMs,
          endMs: w.endMs > w.startMs ? w.endMs : prev.endMs,
          hrSeries: w.hrSeries.isNotEmpty ? w.hrSeries : prev.hrSeries,
          recoveryHrTail: w.recoveryHrTail.isNotEmpty
              ? w.recoveryHrTail
              : prev.recoveryHrTail,
          rrSeries: w.rrSeries ?? prev.rrSeries,
          garminCaloriesKcal: w.garminCaloriesKcal ?? prev.garminCaloriesKcal,
          distanceMeters: w.distanceMeters ?? prev.distanceMeters,
          avgHr: w.avgHr ?? prev.avgHr,
          maxHr: w.maxHr ?? prev.maxHr,
          // In memory only: the name is never cached or stored.
          activityName: w.activityName ?? prev.activityName,
          elevationGainM: w.elevationGainM ?? prev.elevationGainM,
          averageSpeedMps: w.averageSpeedMps ?? prev.averageSpeedMps,
          aerobicTrainingEffect:
              w.aerobicTrainingEffect ?? prev.aerobicTrainingEffect,
          anaerobicTrainingEffect:
              w.anaerobicTrainingEffect ?? prev.anaerobicTrainingEffect,
          vo2MaxValue: w.vo2MaxValue ?? prev.vo2MaxValue,
        );
      }
    }
    final out = merged.values.toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    return out;
  }

  static Future<void> _writeDay({
    required GarminDayInput input,
    required GarminDayEvaluation eval,
    required GarminIntradaySnapshot? latestSnapshot,
    required bool finalized,
    required GarminReadinessMode readinessMode,
    KoerperCheckDay? koerper,
  }) async {
    final rhr = eval.nightly.rhr;
    final rmssd = eval.nightly.rmssd;
    final openstrapReadiness = eval.readiness.value?.score;
    // Garmin keeps reporting the last Training Readiness after a night the
    // watch was not worn (often a stale 90+). Only trust it for a day that
    // actually has an overnight measurement.
    final hadNight = (input.sleep?.effectiveSleepSec ?? 0) >= 1800;
    final garminTr = hadNight ? input.garminTrainingReadiness : null;
    final readinessPick = pickGarminReadiness(
      mode: readinessMode,
      openstrap: openstrapReadiness,
      garminTrainingReadiness: garminTr,
      bodyBatteryMax: input.bodyBatteryMax,
    );
    final double? readinessScore = readinessPick.score;
    final baselineNeed = parseNeedBaselineNote(eval.readiness.note);
    final strainScore = eval.strainScore.value;
    final trimp = eval.dailyTrimp.value;
    final resp = eval.nightly.respRate;
    final dipPct = eval.hrDip.value?.dipPct;
    final hrvCv = eval.readinessLnRmssd.value?.cvPct;
    final hyp = eval.sleep.value;
    final hasSleep = hyp != null && hyp.tstS > 0;
    final hasStageBreakdown =
        (input.sleep?.stages.isNotEmpty ?? false) ||
        input.sleep?.deepSec != null ||
        input.sleep?.remSec != null ||
        input.sleep?.lightSec != null;

    final sleepStartMs = input.sleep?.startMs;
    final sleepEndMs = input.sleep?.endMs;
    final Map<String, dynamic>? win = hasSleep
        ? {
            'onset_ms': ?sleepStartMs,
            'offset_ms': ?sleepEndMs,
            'spt_sec': hyp.sptS,
          }
        : null;

    final Map<String, dynamic>? acct = hasSleep
        ? {
            'tst_sec': hyp.tstS,
            'in_bed_sec': hyp.tibS,
            'waso_sec': hyp.wasoS,
            'efficiency_pct': hyp.efficiency * 100.0,
            if (hasStageBreakdown) ...{
              'light_sec': (hyp.lightMin * 60.0).round(),
              'deep_sec': (hyp.deepMin * 60.0).round(),
              'rem_sec': (hyp.remMin * 60.0).round(),
              'nrem_sec': ((hyp.lightMin + hyp.deepMin) * 60.0).round(),
            },
            'wake_sec': hyp.wasoS,
            'deep_low_confidence': true,
            'imported': true,
          }
        : null;

    final hrCurve = [
      for (final p in input.hrSeries)
        if (p.value.isFinite && p.value > 0)
          {'t': (p.tsMs / 1000.0).round(), 'v': p.value},
    ];
    final strainCurve = [
      if (latestSnapshot != null)
        for (final p in latestSnapshot.strainCurve)
          if (p.value.isFinite) {'t': (p.tsMs / 1000.0).round(), 'v': p.value},
    ];
    final hrvTimeline = [
      for (final p in input.hrv5MinSeries)
        if (p.value.isFinite && p.value > 0)
          {'t': (p.tsMs / 1000.0).round(), 'v': p.value},
    ];
    // Garmin's intraday curves for the Body Battery card (PS-17), Garmin's
    // values passed through for display. Same `{t: epochSeconds, v}` shape as
    // the other curves; the points sit on 15-min buckets, so a missing bucket
    // is a gap the card draws as a break.
    final intraday = eval.intraday ?? input.intraday;
    List<Map<String, num>> levelCurve(List<GarminLevelPoint>? pts) => [
      for (final p in pts ?? const <GarminLevelPoint>[])
        {'t': p.tMs ~/ 1000, 'v': p.level},
    ];
    final bodyBatteryCurve = levelCurve(intraday?.bodyBattery);
    final stressCurve = levelCurve(intraday?.stress);
    final hypnogram = [
      for (final s in input.sleep?.stages ?? const <GarminSleepStage>[])
        if (s.endMs > s.startMs)
          {
            'start': (s.startMs / 1000.0).round(),
            'end': (s.endMs / 1000.0).round(),
            'stage': s.stage,
          },
    ];

    final tstMin = hasSleep ? hyp.tstS / 60.0 : null;
    // Always store true sleep efficiency % under `efficiency` — Garmin's native
    // Sleep Score stays cleanly in `garmin_sleep_score`.
    final effPct = hasSleep ? hyp.efficiency * 100.0 : null;
    final napSec = input.naps.fold<int>(
      0,
      (sum, nap) => sum + (nap.effectiveSleepSec ?? 0),
    );
    final napMin = napSec > 0 ? napSec / 60.0 : null;
    final activeKcal = latestSnapshot?.energy?.activeKcal;
    final totalKcal = latestSnapshot?.energy?.totalKcal;
    final wornMin = latestSnapshot?.hrStats?.coveredWakingMinutes.toDouble();

    // Non-null metric_series map: never overwrite existing good keys with null.
    final seriesMap = <String, double?>{};
    void putSeries(String k, double? v) {
      if (v != null && v.isFinite) seriesMap[k] = v;
    }

    putSeries('rhr', rhr);
    putSeries('rmssd', rmssd);
    putSeries('readiness', readinessScore);
    putSeries('openstrap_readiness', openstrapReadiness);
    putSeries('strain', strainScore);
    putSeries('trimp', trimp);
    putSeries('resp_rate', resp);
    putSeries('dip_pct', dipPct);
    putSeries('hrv_cv', hrvCv);
    putSeries('stress', input.stressAvg);
    putSeries('spo2', input.spo2Avg);
    putSeries('steps', input.steps?.toDouble());
    putSeries('calories', activeKcal);
    putSeries('calories_total', totalKcal);
    putSeries('tst_min', tstMin);
    if (hasStageBreakdown && hasSleep) {
      putSeries('rem_min', hyp.remMin);
      putSeries('deep_min', hyp.deepMin);
      putSeries('light_min', hyp.lightMin);
    }
    putSeries('efficiency', effPct);
    putSeries('nap_min', napMin);
    putSeries('worn_min', wornMin);
    putSeries('ctl', eval.trainingLoad.value?.ctl);
    putSeries('atl', eval.trainingLoad.value?.atl);
    putSeries('tsb', eval.trainingLoad.value?.tsb);
    putSeries('garmin_sleep_score', input.garminSleepScore);
    putSeries('garmin_sleep_need_min', input.garminSleepNeedMin);
    putSeries('garmin_training_readiness', garminTr);
    putSeries('body_battery_max', input.bodyBatteryMax);
    putSeries('body_battery_min', input.bodyBatteryMin);
    // Garmin's own detail readings for the Today cards (PS-05), keys as in
    // `GarminTodayKeys`. All of them are Garmin's values passed through, not
    // computed here, so they follow the raw-reading rule: written only when
    // present, never cleared by a sync that lacks them (see
    // [garminDetailSeriesKeys]). The de-duplicated groups come from [eval].
    final daily = eval.dailyDetails;
    putSeries('body_battery_charged', daily?.bodyBatteryCharged);
    putSeries('body_battery_drained', daily?.bodyBatteryDrained);
    putSeries('body_battery_at_wake', daily?.bodyBatteryAtWake);
    putSeries('stress_rest_sec', daily?.stressRestSec?.toDouble());
    putSeries('stress_low_sec', daily?.stressLowSec?.toDouble());
    putSeries('stress_medium_sec', daily?.stressMediumSec?.toDouble());
    putSeries('stress_high_sec', daily?.stressHighSec?.toDouble());
    final hrvD = eval.hrvDetails;
    // Garmin's `lastNightAvg` as reported, not the derived `rmssd` fallback.
    putSeries('hrv_last_night', input.hrvNightlyMs);
    putSeries('hrv_weekly_avg', hrvD?.weeklyAvgMs);
    // poor 0, low 1, unbalanced 2, balanced 3 (analytics `statusCode`).
    putSeries('hrv_status', hrvD?.statusCode?.toDouble());
    putSeries('hrv_baseline_low_upper', hrvD?.baselineLowUpperMs);
    putSeries('hrv_baseline_balanced_low', hrvD?.baselineBalancedLowMs);
    putSeries('hrv_baseline_balanced_upper', hrvD?.baselineBalancedUpperMs);
    // Evaluations the analytics already computes for every day (PS-01). The
    // early-warning, Today cards and rollups read them from here. A check
    // that had no baseline yet writes nothing, so "not evaluated" never reads
    // as "healthy"; [garminEvalSeriesKeys] are cleared when absent, so a
    // re-sync that no longer produces a value drops the old one.
    putSeries('skin_temp_delta', input.skinTempDeltaC);
    if (eval.illness.cusum != null) {
      putSeries('illness_state', illnessStateValue(eval.illness.state));
      putSeries('illness_z', eval.illness.z);
    }
    if (eval.anomaly.mahalanobis != null) {
      putSeries('anomaly_flag', eval.anomaly.flagged ? 1.0 : 0.0);
      putSeries('anomaly_distance', eval.anomaly.mahalanobis);
    }
    if (eval.tempIllness.z != null) {
      putSeries('temp_illness_flag', tempFlagValue(eval.tempIllness.flag.name));
      putSeries('temp_illness_z', eval.tempIllness.z);
    }
    // The Körper-Check light, only for a night the engine gave a verdict.
    if (koerper != null) {
      putSeries('koerper_light', koerperLightValue(koerper.light));
    }
    final needSec = eval.sleepNeed.value?.needSec;
    // Not `sleep_need_min`: the cross-day pass owns that key.
    putSeries('sleep_need_eval_min', needSec == null ? null : needSec / 60.0);
    putSeries('sleep_performance_pct', eval.sleepPerformance.value?.pct);
    putSeries('strain_target_min', eval.strainTarget.value?.targetMin);
    putSeries('strain_target_max', eval.strainTarget.value?.targetMax);

    final bundle = <String, dynamic>{
      'date': eval.date,
      'imported': true,
      'source': sourceTag,
      'device_family': kGarminDeviceFamily,
      // Data edge for the overnight-settled gate (db.dart). A BLE band's
      // night is only final once its drain runs past the wake; Garmin hands
      // over a sleep record only after the watch has closed the night, so a
      // delivered wake time is already final. Without this stamp the gate
      // fell back to the (absent) band edge and Home showed "Sleeping…" all
      // morning after a Garmin sync.
      'data_edge_sec': ?_garminDataEdgeSec(input),
      'readiness_scale': readinessMode.wire,
      'readiness_source': ?readinessPick.source,
      if (readinessPick.isFallback && baselineNeed != null)
        'readiness_baseline': {
          'have': baselineNeed.have,
          'need': baselineNeed.need,
        },
      'day_confidence': eval.readiness.confidence,
      'clinical': {
        if (rmssd != null)
          'hrv_time': {
            'value': {'rmssd': rmssd},
            'confidence': 0.8,
            'tier': 'HIGH',
            'inputs_used': const ['garmin_hrv'],
          },
        if (eval.nocturnalRhr.present)
          'resting_hr': eval.nocturnalRhr.toJson((v) => v.toJson())
        else if (rhr != null)
          'resting_hr': {
            'value': {'low30_mean_bpm': rhr},
            'confidence': 0.8,
            'tier': 'HIGH',
            'inputs_used': const ['garmin_rhr'],
          },
        'hr_dip': eval.hrDip.toJson((v) => v.toJson()),
        'readiness_lnrmssd': eval.readinessLnRmssd.toJson((v) => v.toJson()),
        'readiness_composite': eval.readiness.toJson((v) => v.toJson()),
        'strain': eval.strainScore.toJson(),
        'trimp': eval.dailyTrimp.toJson(),
      },
      if (acct != null)
        'sleep': {
          'window': {
            'value': win,
            'confidence': 0.8,
            'tier': 'HIGH',
            'inputs_used': const ['garmin_sleep'],
          },
          'accounting': {
            'value': acct,
            'confidence': hasStageBreakdown ? 0.65 : 0.45,
            'tier': 'ESTIMATE',
            'inputs_used': hasStageBreakdown
                ? const ['garmin_sleep_stages']
                : const ['garmin_sleep_summary'],
          },
        },
      'garmin_eval': sanitizeForJson({
        'illness': eval.illness.toJson(),
        'anomaly': eval.anomaly.toJson(),
        'temp_illness': eval.tempIllness.toJson(),
        'percentiles': eval.percentiles.toJson(),
        'sleep_need': eval.sleepNeed.toJson((v) => v.toJson()),
        'sleep_performance': eval.sleepPerformance.toJson((v) => v.toJson()),
        'strain_target': eval.strainTarget.toJson((v) => v.toJson()),
        'koerper_check': ?koerper?.toJson(),
      }, <String>[]),
      'series': {
        'hr_curve': hrCurve,
        'strain_curve': strainCurve,
        'hrv_timeline': hrvTimeline,
        'hypnogram': hypnogram,
        if (bodyBatteryCurve.isNotEmpty) 'body_battery_curve': bodyBatteryCurve,
        if (stressCurve.isNotEmpty) 'stress_curve': stressCurve,
      },
      'scalars': {
        ...seriesMap,
        'rhr_nocturnal': rhr,
        'readiness_z': eval.readiness.value?.compositeZ,
      },
    };

    await LocalDb.putDayResult(
      protectMeasuredDay: true,
      dayId: eval.date,
      algoVersion: kAlgoVersion,
      payloadJson: jsonEncode(bundle),
      windowJson: jsonEncode(win ?? const {}),
      finalized: finalized,
      source: sourceTag,
      deviceFamily: kGarminDeviceFamily,
      rhr: rhr,
      rmssd: rmssd,
      readiness: readinessScore,
      series: seriesMap,
      clearIfAbsent: garminEvalSeriesKeys,
    );
  }

  /// Series keys the per-day Garmin evaluation owns. They are recomputed from
  /// the whole history on every ingest, so a key missing from a write means
  /// "no longer", unlike raw readings, which are never cleared by a gap.
  static const Set<String> garminEvalSeriesKeys = {
    'illness_state',
    'illness_z',
    'anomaly_flag',
    'anomaly_distance',
    'temp_illness_flag',
    'temp_illness_z',
    'koerper_light',
    'sleep_need_eval_min',
    'sleep_performance_pct',
    'strain_target_min',
    'strain_target_max',
  };

  /// Garmin detail readings written for the Today cards and Trends (PS-05).
  /// Deliberately NOT in [garminEvalSeriesKeys]: each is Garmin's own value
  /// (including `hrv_status` and the baseline edges, which Garmin computes,
  /// not this app), so an incremental sync whose payload lacks one must not
  /// erase the stored reading. None of them is derived here.
  static const Set<String> garminDetailSeriesKeys = {
    'body_battery_charged',
    'body_battery_drained',
    'body_battery_at_wake',
    'stress_rest_sec',
    'stress_low_sec',
    'stress_medium_sec',
    'stress_high_sec',
    'hrv_last_night',
    'hrv_weekly_avg',
    'hrv_status',
    'hrv_baseline_low_upper',
    'hrv_baseline_balanced_low',
    'hrv_baseline_balanced_upper',
  };

  /// Stored `illness_state`: green 0, yellow 1, red 2. Explicit, so a
  /// reordered enum upstream cannot shift what a stored row means.
  @visibleForTesting
  static double illnessStateValue(IllnessState s) => switch (s) {
    IllnessState.green => 0.0,
    IllnessState.yellow => 1.0,
    IllnessState.red => 2.0,
  };

  /// Stored `koerper_light`: learning -2, noData -1, green 0, yellow 1,
  /// red 2. Explicit, so a reordered engine enum cannot shift what a stored
  /// row means, and `>= 1` / `>= 2` never count a night without a verdict.
  static double koerperLightValue(KoerperLight light) => switch (light) {
    KoerperLight.learning => -2.0,
    KoerperLight.noData => -1.0,
    KoerperLight.green => 0.0,
    KoerperLight.yellow => 1.0,
    KoerperLight.red => 2.0,
  };

  // Feedback stays outside the journal, exports and coach queries. It shares
  // the insights prefix so reset also removes interrupted writes.
  //
  // What stays out of backups and exports is ONLY the raw answers in this
  // file ("I am sick" / "false alarm" per night). The day verdicts derived
  // with them (the `koerper_light` series and the day's `koerper_check`
  // with its causes) are ordinary day data and do travel with backups and
  // exports.
  static Future<File?> _feedbackFile() async {
    final insights = await _insightsFile();
    return insights == null ? null : File('${insights.path}.feedback');
  }

  /// The stored answers. A file that does not parse (a crash mid-write on an
  /// older build, a hand edit) must not block every sync and the Today card:
  /// it is moved aside as `.corrupt-<ms>` (kept, never deleted) and read as
  /// empty.
  static Future<Map<String, dynamic>> _feedback() async {
    final file = await _feedbackFile();
    if (file == null || !await file.exists()) return {};
    try {
      final raw = jsonDecode(await file.readAsString());
      if (raw is Map<String, dynamic>) return raw;
      throw const FormatException('feedback is not an object');
    } on FormatException {
      await _quarantineFeedback(file);
    } on TypeError {
      await _quarantineFeedback(file);
    }
    return {};
  }

  static Future<void> _quarantineFeedback(File file) async {
    debugPrint('[garmin] unreadable check feedback moved aside');
    try {
      await file.rename(
        '${file.path}.corrupt-${DateTime.now().millisecondsSinceEpoch}',
      );
    } catch (_) {
      // Left in place: read as empty again next time, which is still safe.
    }
    _koerperMemo = null;
  }

  /// null removes a previous answer. A second answer replaces the first.
  static Future<void> recordCheckFeedback(String date, bool? sick,
      {Set<String> signals = const {}}) async {
    final generation = ResetGate.generation;
    await _withFileLock(() async {
      final file = await _feedbackFile();
      if (file == null || refusesWrites(generation)) {
        throw StateError('Storage unavailable');
      }
      final values = await _feedback();
      if (sick == null) {
        values.remove(date);
      } else {
        values[date] = sick ? 'sick' : [
          for (final s in KoerperSignal.values)
            if (signals.contains(s.name)) s.name,
        ];
      }
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(values), flush: true);
      await tmp.rename(file.path);
      _koerperMemo = null;
    });
  }

  static Future<bool?> checkFeedback(String date) async {
    final value = (await _feedback())[date];
    return value == null ? null : value == 'sick';
  }

  /// The journal tags [koerperNightsOf] reads. Only these enter the memo
  /// fingerprint, so an unrelated tag does not re-run the engine.
  static const Set<String> _contextTags = {'sick', 'alcohol', 'vaccination'};

  /// A cheap, order-independent key of what [_checkContext] returned, for
  /// the [loadKoerperCheckHistory] memo: a journal tag or a feedback answer
  /// that changed changes the key, the cache file alone does not.
  static String _contextFingerprint(
    ({Map<String, Set<String>> tags, Map<String, Set<KoerperSignal>> alarms})
    context,
  ) {
    final parts = <String>[
      for (final e in context.tags.entries)
        for (final t in e.value)
          if (_contextTags.contains(t)) '${e.key}|t|$t',
      for (final e in context.alarms.entries)
        for (final s in e.value) '${e.key}|a|${s.name}',
    ]..sort();
    return parts.join(';');
  }

  static Future<({Map<String, Set<String>> tags,
    Map<String, Set<KoerperSignal>> alarms})> _checkContext() async {
    final tags = <String, Set<String>>{};
    final alarms = <String, Set<KoerperSignal>>{};
    for (final row in await LocalDb.journalRows()) {
      try {
        final raw = jsonDecode(row['tags_json'] as String);
        if (raw is List) tags[row['date'] as String] = raw.whereType<String>().toSet();
      } on FormatException {
        // Ignore one invalid legacy tag list.
      }
    }
    for (final e in (await LocalDb.journalMetricsByDay()).entries) {
      if ((e.value['alcohol_units']?.value ?? 0) > 0) {
        (tags[e.key] ??= {}).add('alcohol');
      }
    }
    for (final e in (await _feedback()).entries) {
      if (e.value == 'sick') {
        (tags[e.key] ??= {}).add('sick');
      } else if (e.value is List) {
        alarms[e.key] = {for (final s in KoerperSignal.values)
          if ((e.value as List).contains(s.name)) s};
      }
    }
    return (tags: tags, alarms: alarms);
  }

  static List<KoerperNight> koerperNightsOf(List<GarminDayInput> days,
      {Map<String, Set<String>> tags = const {}}) {
    final history = {for (final d in days) d.date: d};
    return days.map((d) {
      final prior = DateTime.parse('${d.date}T00:00:00Z')
          .subtract(const Duration(days: 1)).toIso8601String().substring(0, 10);
      final yesterday = history[prior];
      final previous = tags[prior] ?? const <String>{};
      final current = tags[d.date] ?? const <String>{};
      final sleep = d.sleep;
      final offset = sleep?.utcOffsetMinutes;
      final before = yesterday?.sleep?.utcOffsetMinutes;
      final start = sleep?.startMs;
      final hour = start == null ? null :
          ((start ~/ 60000 + (offset ?? 0)) % 1440) ~/ 60;
      // Use recorded workout energy only, never infer load from missing days.
      final kcal = yesterday?.workouts.map((w) => w.garminCaloriesKcal)
          .whereType<double>().where((v) => v.isFinite && v > 0).toList();
      // A rest day is a known load of 0 (the engine compares a session with
      // the training days and needs the rest days as history): yesterday is
      // in the history, the watch was worn and no workout was recorded. A
      // missing day, a day without daytime data or workouts without energy
      // stay null (unknown).
      final restDay = yesterday != null &&
          yesterday.workouts.isEmpty &&
          hasDaytimeData(yesterday);
      final double? priorLoad = kcal != null && kcal.isNotEmpty
          ? kcal.reduce((a, b) => a + b)
          : (restDay ? 0.0 : null);
      return KoerperNight.fromGarminDay(d,
        markedSick: current.contains('sick'),
        alcohol: previous.contains('alcohol'),
        vaccination: previous.contains('vaccination') || current.contains('vaccination'),
        priorDayTrainingLoad: priorLoad,
        timeZoneChange: offset != null && before != null && (offset-before).abs() >= 120,
        lateBedtime: hour != null && hour >= 2 && hour < 6,
      );
    }).toList();
  }
  /// Stored `temp_illness_flag`: normal 0, elevated 1. A rise the luteal
  /// phase explains is -1, so a `>= 1` check never counts it as a warning.
  @visibleForTesting
  static double tempFlagValue(String flagName) => switch (flagName) {
    'elevated' => 1.0,
    'lutealConfound' => -1.0,
    _ => 0.0,
  };

  static Future<bool> _writeWorkout(
    String date,
    int index,
    GarminWorkoutSummary w,
    GarminWorkoutInput? raw,
  ) async {
    final startSec = (w.startMs / 1000.0).round();
    final endSec = (w.endMs / 1000.0).round();
    if (startSec <= 0) return false;
    final id = w.id != null && w.id!.isNotEmpty
        ? '$workoutIdPrefix${w.id}'
        : '$workoutIdPrefix${date}_$startSec';

    final zones = w.timeInZone;
    final newZoneJson = zones != null
        ? jsonEncode([for (final s in zones.seconds) s / 60.0])
        : null;
    final newEndSec = endSec > startSec ? endSec : startSec + 60;
    final newDurationMin = w.durationMin.round();
    final newAvgHr = (w.avgHr != null && w.avgHr! > 0)
        ? w.avgHr!.round()
        : null;
    final newMaxHr = (w.maxHr != null && w.maxHr! > 0)
        ? w.maxHr!.round()
        : null;
    final newCalories = w.estimatedKcal ?? raw?.garminCaloriesKcal;
    final newType = _mapGarminSport(w.sport);

    // Idempotent update: preserve existing HR zones if a re-sync skipped details,
    // and skip redundant DB writes when nothing changed.
    final existing = await LocalDb.session(id);
    final mergedZoneJson = newZoneJson ?? existing?['zone_min_json'] as String?;
    final mergedAvgHr = newAvgHr ?? (existing?['avg_hr'] as num?)?.toInt();
    final mergedMaxHr = newMaxHr ?? (existing?['max_hr'] as num?)?.toInt();
    final mergedCalories =
        newCalories ?? (existing?['calories'] as num?)?.toDouble();
    // Garmin's activity extras (PS-01/PS-12), one column each. A re-sync
    // without them keeps the stored value. Never the activity name.
    final extras = <String, double?>{
      for (final e in garminSessionExtraColumns(w, raw).entries)
        e.key: e.value ?? (existing?[e.key] as num?)?.toDouble(),
    };

    if (existing != null &&
        existing['start_ts'] == startSec &&
        existing['calories'] == mergedCalories &&
        existing['end_ts'] == newEndSec &&
        existing['type'] == newType &&
        existing['duration_min'] == newDurationMin &&
        existing['avg_hr'] == mergedAvgHr &&
        existing['max_hr'] == mergedMaxHr &&
        existing['zone_min_json'] == mergedZoneJson &&
        extras.entries.every((e) => existing[e.key] == e.value)) {
      return false;
    }

    await LocalDb.putSession({
      ...?existing,
      'id': id,
      'start_ts': startSec,
      'end_ts': newEndSec,
      'type': newType,
      'status': 'done',
      'source': sourceTag,
      if (mergedAvgHr != null) 'avg_hr': mergedAvgHr,
      if (mergedMaxHr != null) 'max_hr': mergedMaxHr,
      'calories': mergedCalories,
      'duration_min': newDurationMin,
      if (w.hrRecovery.value != null) 'hrr_bpm': w.hrRecovery.value!.dropBpm,
      if (mergedZoneJson != null) 'zone_min_json': mergedZoneJson,
      for (final e in extras.entries) e.key: ?e.value,
      'created_at':
          (existing?['created_at'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    });
    return true;
  }

  /// `sessions` columns for Garmin's activity extras, from the evaluated
  /// summary [w] or, failing that, the raw workout [raw]. Implausible values
  /// were already dropped by the analytics parser.
  @visibleForTesting
  static Map<String, double?> garminSessionExtraColumns(
    GarminWorkoutSummary w,
    GarminWorkoutInput? raw,
  ) => {
    'elevation_gain_m': w.elevationGainM ?? raw?.elevationGainM,
    'average_speed_mps': w.averageSpeedMps ?? raw?.averageSpeedMps,
    'aerobic_te': w.aerobicTrainingEffect ?? raw?.aerobicTrainingEffect,
    'anaerobic_te': w.anaerobicTrainingEffect ?? raw?.anaerobicTrainingEffect,
    'garmin_vo2max': w.vo2MaxValue ?? raw?.vo2MaxValue,
  };

  /// Deletes the day cache (in Application Support AND any copy still in
  /// Documents from before PS-15), its temp files, the insights and the
  /// missing-night retry memory (PS-18). Runs
  /// under [_withFileLock]: a cache or insights write that started first
  /// finishes first and is deleted here; one that comes after sees the reset
  /// generation moved and writes nothing (see [ingestDays]).
  static Future<void> clearHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kSkippedDetailIdsPref);
    } catch (_) {}
    final file = await _cacheFilePath();
    final legacy = await _legacyCacheFile();
    final insights = await _insightsFile();
    final gaps = await _nightGapFile();
    await _withFileLock(() async {
      for (final f in [file, legacy, gaps]) {
        if (f == null) continue;
        for (final item in [f, File('${f.path}.tmp'), File('${f.path}.moving')]) {
          if (await item.exists()) await item.delete();
        }
      }
      GarminNightGaps.states.value = const {};
      if (insights == null) return;
      final dir = insights.parent;
      if (!await dir.exists()) return;
      await for (final e in dir.list()) {
        final name = p.basename(e.path);
        if (e is File && name.startsWith(_insightsFileName)) await e.delete();
      }
    });
    _koerperMemo = null;
  }

  /// Serializes every write and delete of the cache and insights files.
  /// Never call [_cacheFile] (it takes this lock to move the legacy file)
  /// from inside it.
  static Future<void> _fileOps = Future<void>.value();
  static Future<T> _withFileLock<T>(Future<T> Function() body) {
    final previous = _fileOps;
    final released = Completer<void>();
    _fileOps = released.future;
    return previous.then((_) => body()).whenComplete(released.complete);
  }

  static const String _insightsFileName = 'garmin_history_insights.json';

  /// History-wide evaluations of the last ingest: long-term sleep
  /// (regularity, debt, social jetlag, chronotype) and the trend breaks per
  /// signal. Null before the first Garmin ingest or after a reset.
  static Future<Map<String, dynamic>?> loadHistoryInsights() async {
    try {
      final file = await _insightsFile();
      if (file == null || !await file.exists()) return null;
      final raw = jsonDecode(await file.readAsString());
      return raw is Map<String, dynamic> ? raw : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _saveHistoryInsights(
    Map<String, dynamic> data, {
    required int generation,
  }) async {
    try {
      final file = await _insightsFile();
      if (file == null) return;
      await _withFileLock(() async {
        if (refusesWrites(generation)) return;
        await file.parent.create(recursive: true);
        // One temp name per write: a sync and a reprojection may overlap.
        final tmp = File(
          '${file.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp',
        );
        await tmp.writeAsString(
          jsonEncode(sanitizeForJson(data, <String>[])),
          flush: true,
        );
        await tmp.rename(file.path);
      });
    } catch (_) {
      // Insights are derived; the next ingest writes them again.
    }
  }

  /// Application Support, not Documents: Documents is visible in the Files
  /// app (UIFileSharingEnabled), and these are health evaluations.
  static Future<File?> _insightsFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File(p.join(dir.path, _insightsFileName));
    } catch (_) {
      return null;
    }
  }

  /// The day cache. Application Support since PS-15, like the insights: it
  /// holds every night's health values. The first access per location moves
  /// a copy left in Documents by an older build (see [_moveLegacyCache]).
  static Future<void> migrateHistory() async {
    await _cacheFile();
  }

  static Future<File?> _cacheFile() async {
    final file = await _cacheFilePath();
    if (file != null) await _moveLegacyCache(file);
    return file;
  }

  static Future<File?> _cacheFilePath() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File(p.join(dir.path, _cacheFileName));
    } catch (_) {
      return null;
    }
  }

  /// Where builds before PS-15 kept the cache: Documents, visible in the
  /// Files app. Read only to move it out and to delete it.
  static Future<File?> _legacyCacheFile() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File(p.join(dir.path, _cacheFileName));
    } catch (_) {
      return null;
    }
  }

  static String? _legacyMoveFor;
  static Future<void>? _legacyMove;

  /// Once per process and target path: move the Documents copy to [target]
  /// (rename; copy then delete if the rename fails), so the history is kept
  /// and not fetched again. Left-over temp files in Documents go too. When
  /// both exist, [target] wins: it is only ever written after this move, so
  /// the Documents copy is the older one.
  static Future<void> _moveLegacyCache(File target) {
    if (_legacyMoveFor == target.path) {
      return _legacyMove ?? Future<void>.value();
    }
    _legacyMoveFor = target.path;
    return _legacyMove = _withFileLock(() async {
      final legacy = await _legacyCacheFile();
      if (legacy == null || p.equals(legacy.path, target.path)) return;
      try {
        await moveLegacyFile(legacy, target);
        final legacyTmp = File('${legacy.path}.tmp');
        if (await legacyTmp.exists()) await legacyTmp.delete();
      } catch (e) {
        // Whatever stayed in Documents is tried again on the next access;
        // reset deletes it either way.
        _legacyMoveFor = null;
        throw const FileSystemException('Garmin cache migration incomplete');
      }
    });
  }

  // MISSING NIGHTS (PS-18). The retry memory lives next to the day cache in
  // Application Support, written under the same [_withFileLock] with the
  // same generation check, and [clearHistory] deletes it with the cache.
  static const String _nightGapFileName = 'garmin_night_gaps.json';

  static Future<File?> _nightGapFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File(p.join(dir.path, _nightGapFileName));
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, NightGapEntry>> _loadNightGapLedger() async {
    try {
      final file = await _nightGapFile();
      if (file == null || !await file.exists()) return {};
      final raw = jsonDecode(await file.readAsString());
      final dates = raw is Map ? raw['dates'] : null;
      if (dates is! Map) return {};
      return {
        for (final e in dates.entries)
          e.key.toString(): ?NightGapEntry.fromJson(e.value),
      };
    } catch (_) {
      // Unreadable: start over. The worst case is a few extra fetches.
      return {};
    }
  }

  /// Writes [ledger] unless a reset ran since [generation]; true when written.
  static Future<bool> _saveNightGapLedger(
    Map<String, NightGapEntry> ledger, {
    required int generation,
    DateTime? now,
  }) async {
    final file = await _nightGapFile();
    if (file == null) return !refusesWrites(generation);
    return _withFileLock(() async {
      if (refusesWrites(generation)) return false;
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'version': 1,
          'dates': {for (final e in ledger.entries) e.key: e.value.toJson()},
        }),
        flush: true,
      );
      await tmp.rename(file.path);
      GarminNightGaps.states.value =
          nightGapStates(ledger, now ?? DateTime.now());
      return true;
    });
  }

  /// Reads the retry memory into [GarminNightGaps.states] for the UI.
  static Future<void> loadNightGapStates({DateTime? now}) async {
    final ledger = await _loadNightGapLedger();
    GarminNightGaps.states.value = nightGapStates(ledger, now ?? DateTime.now());
  }

  /// Test seam: the retry memory as stored.
  @visibleForTesting
  static Future<Map<String, NightGapEntry>> debugNightGapLedger() =>
      _loadNightGapLedger();

  /// Fetches missing nights again (PS-18). Run after a sync's own window was
  /// ingested, inside that sync's [trackWork] / [tryBeginWork].
  ///
  /// Looks at the cached days ([planNightGaps]), fetches at most [limit] gap
  /// days through [fetch], newest first, and ingests the nights that came
  /// back through [ingestDays], merged with the cache, so they get the same
  /// evaluation as a fresh day. A fetch without a night counts an attempt
  /// with backoff; one an endpoint error cut short only sets the backoff,
  /// and a night that came back incomplete is fetched again
  /// ([recordNightRefetch]).
  ///
  /// Never throws: a rate limit or auth error ends the pass
  /// ([NightGapOutcome.interrupted]) and the sync stands. After a reset (or
  /// while one asks Garmin work to stop) nothing is written: no ledger, no
  /// day, no cache.
  static Future<NightGapOutcome> closeNightGaps({
    required Future<NightFetchResult> Function(List<String> dates) fetch,
    required Profile profile,
    DerivationEngine? engine,
    Set<String> justFetched = const {},
    required int resetGeneration,
    DateTime? now,
    int limit = kNightGapRefetchPerSync,
  }) async {
    final generation = resetGeneration;
    const cancelled = NightGapOutcome(cancelled: true);
    if (refusesWrites(generation)) return cancelled;
    final at = now ?? DateTime.now();
    try {
      final cached = await _loadCachedDays();
      final plan = planNightGaps(
        cached: cached,
        ledger: await _loadNightGapLedger(),
        now: at,
        justFetched: justFetched,
        limit: limit,
      );
      if (!await _saveNightGapLedger(plan.ledger,
          generation: generation, now: at)) {
        return cancelled;
      }
      if (plan.refetch.isEmpty) return const NightGapOutcome();

      NightFetchResult fetched;
      try {
        fetched = await fetch(plan.refetch);
      } catch (_) {
        if (refusesWrites(generation)) return cancelled;
        return NightGapOutcome(requested: plan.refetch, interrupted: true);
      }
      if (refusesWrites(generation)) return cancelled;

      final asked = plan.refetch.toSet();
      final tried = fetched.tried.intersection(asked);
      final errored = fetched.errored.intersection(asked);
      final filledDays = [
        for (final d in fetched.days)
          if (tried.contains(d.date) && hasNightValues(d)) d,
      ];
      final filled = {for (final d in filledDays) d.date};
      var written = 0;
      if (filledDays.isNotEmpty) {
        final res = await ingestDays(
          filledDays,
          profile: profile,
          engine: engine,
          mergeWithLocalCache: true,
          resetGeneration: generation,
        );
        if (res.cancelled || refusesWrites(generation)) return cancelled;
        written = res.daysWritten;
      }
      final ledger = recordNightRefetch(
        plan.ledger,
        tried: tried,
        filled: filled,
        errored: errored,
        now: at,
      );
      if (!await _saveNightGapLedger(ledger, generation: generation, now: at)) {
        return cancelled;
      }
      return NightGapOutcome(
        requested: plan.refetch,
        filled: filled,
        empty: tried.difference(filled).difference(errored),
        errored: errored,
        interrupted: fetched.interrupted,
        daysWritten: written,
      );
    } catch (e) {
      debugPrint('[garmin] missing nights not retried');
      return refusesWrites(generation)
          ? cancelled
          : const NightGapOutcome(interrupted: true);
    }
  }

  /// Days to fetch so the local history covers enough nights for OpenStrap's
  /// own Recovery baseline (~14 measured nights; with typical wear that needs
  /// several weeks). Returns [kGarminBackfillDays] when the cached history is
  /// empty or starts less than [kGarminBackfillMinSpanDays] days ago, else
  /// [requested].
  static Future<int> effectiveSyncWindow(int requested, {DateTime? now}) async {
    if (requested >= kGarminBackfillDays) return requested;
    final cached = await _loadCachedDays();
    final today = now ?? DateTime.now();
    final earliest = cached.isEmpty ? null : DateTime.tryParse(cached.first.date);
    final span = earliest == null
        ? 0
        : DateTime(today.year, today.month, today.day)
            .difference(DateTime(earliest.year, earliest.month, earliest.day))
            .inDays;
    return span < kGarminBackfillMinSpanDays ? kGarminBackfillDays : requested;
  }

  static Future<List<GarminDayInput>> _loadCachedDays() async {
    final f = await _cacheFile();
    if (f == null || !await f.exists()) return const [];
    final path = f.path;
    return Isolate.run(() {
      final rows = jsonDecode(File(path).readAsStringSync()) as List;
      return [
        for (final row in rows) _dayFromCacheJson(row as Map<String, dynamic>),
      ];
    });
  }

  static ({
    String path,
    DateTime modified,
    int size,
    String context,
    KoerperCheckHistory? h,
  })?
  _koerperMemo;

  /// The Körper-Check for Today: the cached merged Garmin history (the same
  /// days the last ingest evaluated and stored) through the engine, off the
  /// UI isolate. Trimmed to the latest verdict plus the per-signal trends,
  /// which is all the card and the detail page read. Null without a cache
  /// or without any verdict. Re-run only when the cache file or the check
  /// context (journal tags such as sick or alcohol, feedback answers)
  /// changed: the memo key carries a fingerprint of both.
  static Future<KoerperCheckHistory?> loadKoerperCheckHistory() async {
    final f = await _cacheFile();
    if (f == null || !await f.exists()) return null;
    final path = f.path;
    final stat = await f.stat();
    final context = await _checkContext();
    final fingerprint = _contextFingerprint(context);
    final memo = _koerperMemo;
    if (memo != null &&
        memo.path == path &&
        memo.modified == stat.modified &&
        memo.size == stat.size &&
        memo.context == fingerprint) {
      return memo.h;
    }
    final h = await Isolate.run(() {
      final rows = jsonDecode(File(path).readAsStringSync()) as List;
      final days = [
        for (final row in rows) _dayFromCacheJson(row as Map<String, dynamic>),
      ];
      final full = koerperCheckHistory(koerperNightsOf(days, tags: context.tags), falseAlarms: context.alarms);
      final latest = full.latest;
      if (latest == null) return null;
      return KoerperCheckHistory(days: [latest], trends: full.trends);
    });
    _koerperMemo = (
      path: path,
      modified: stat.modified,
      size: stat.size,
      context: fingerprint,
      h: h,
    );
    return h;
  }

  static Future<void> _saveCachedDays(
    List<GarminDayInput> days, {
    required int generation,
  }) async {
    final f = await _cacheFile();
    if (f == null) return;
    final path = f.path;
    await _withFileLock(() async {
      if (refusesWrites(generation)) return;
      await f.parent.create(recursive: true);
      await Isolate.run(() {
        final tmp = File('$path.tmp');
        tmp.writeAsStringSync(
          jsonEncode(days.map(_dayToCacheJson).toList()),
          flush: true,
        );
        tmp.renameSync(path);
      });
    });
  }

  static Map<String, dynamic> _dayToCacheJson(GarminDayInput d) => {
    'date': d.date,
    'rhr': ?d.restingHr,
    'hrv': ?d.hrvNightlyMs,
    'resp': ?d.respRate,
    'skin_temp_delta_c': ?d.skinTempDeltaC,
    'spo2': ?d.spo2Avg,
    'g_sleep_score': ?d.garminSleepScore,
    'g_sleep_need': ?d.garminSleepNeedMin,
    'g_tr': ?d.garminTrainingReadiness,
    'stress': ?d.stressAvg,
    'bb_min': ?d.bodyBatteryMin,
    'bb_max': ?d.bodyBatteryMax,
    'steps': ?d.steps,
    'hrv_details': ?d.hrvDetails?.toJson(),
    'sleep_details': ?d.sleepDetails?.toJson(),
    'daily_details': ?d.dailyDetails?.toJson(),
    // PS-17, display-only: at most 96 points per curve (15-min buckets), and
    // only on days that were fetched as today or yesterday.
    'intraday': ?d.intraday?.toJson(),
    'hr': _points(d.hrSeries),
    'hrv5': _points(d.hrv5MinSeries),
    'temp': _points(d.skinTempSeriesC),
    'luteal': ?d.lutealPhase,
    'tags': d.journalTags.toList(),
    if (d.sleep != null) 'sleep': _sleepJson(d.sleep!),
    'naps': d.naps.map(_sleepJson).toList(),
    'workouts': [
      for (final w in d.workouts)
        {
          'id': ?w.id,
          'sport': w.sport,
          'start': w.startMs,
          'end': w.endMs,
          'hr': _points(w.hrSeries),
          'tail': _points(w.recoveryHrTail),
          'rrTimes': ?w.rrSeries?.tsMs,
          'rr': ?w.rrSeries?.rrMs,
          'kcal': ?w.garminCaloriesKcal,
          'distance': ?w.distanceMeters,
          'avg': ?w.avgHr,
          'max': ?w.maxHr,
          // Never `activityName`: Garmin's auto-names reveal the home city.
          'elev_gain_m': ?w.elevationGainM,
          'avg_speed_mps': ?w.averageSpeedMps,
          'aero_te': ?w.aerobicTrainingEffect,
          'anaero_te': ?w.anaerobicTrainingEffect,
          'vo2max': ?w.vo2MaxValue,
        },
    ],
  };

  static List<List<num>> _points(List<GarminTimedValue> values) => [
    for (final v in values) [v.tsMs, v.value],
  ];

  static List<GarminTimedValue> _readPoints(Object? points) => [
    for (final p in (points as List? ?? const []))
      GarminTimedValue(p[0] as int, (p[1] as num).toDouble()),
  ];

  static Map<String, dynamic> _sleepJson(GarminSleepInput s) => {
    'start_ms': ?s.startMs,
    'end_ms': ?s.endMs,
    'total_sec': ?s.totalSleepSec,
    'deep_sec': ?s.deepSec,
    'light_sec': ?s.lightSec,
    'rem_sec': ?s.remSec,
    'awake_sec': ?s.awakeSec,
    'utc_offset': s.utcOffsetMinutes,
    'free': ?s.isFreeNight,
    'stages': [
      for (final v in s.stages) [v.startMs, v.endMs, v.stage],
    ],
  };

  static GarminSleepInput _readSleep(Map<String, dynamic> s) =>
      GarminSleepInput(
        startMs: s['start_ms'],
        endMs: s['end_ms'],
        totalSleepSec: s['total_sec'],
        deepSec: s['deep_sec'],
        lightSec: s['light_sec'],
        remSec: s['rem_sec'],
        awakeSec: s['awake_sec'],
        utcOffsetMinutes: s['utc_offset'] ?? 0,
        isFreeNight: s['free'],
        stages: [
          for (final v in (s['stages'] as List? ?? const []))
            GarminSleepStage(startMs: v[0], endMs: v[1], stage: v[2]),
        ],
      );

  static GarminDayInput _dayFromCacheJson(Map<String, dynamic> m) {
    return GarminDayInput(
      date: m['date'].toString(),
      restingHr: (m['rhr'] as num?)?.toDouble(),
      hrvNightlyMs: (m['hrv'] as num?)?.toDouble(),
      respRate: (m['resp'] as num?)?.toDouble(),
      skinTempDeltaC: (m['skin_temp_delta_c'] as num?)?.toDouble(),
      spo2Avg: (m['spo2'] as num?)?.toDouble(),
      garminSleepScore: (m['g_sleep_score'] as num?)?.toDouble(),
      garminSleepNeedMin: (m['g_sleep_need'] as num?)?.toDouble(),
      garminTrainingReadiness: (m['g_tr'] as num?)?.toDouble(),
      stressAvg: (m['stress'] as num?)?.toDouble(),
      bodyBatteryMin: (m['bb_min'] as num?)?.toDouble(),
      bodyBatteryMax: (m['bb_max'] as num?)?.toDouble(),
      steps: (m['steps'] as num?)?.toInt(),
      hrvDetails: GarminHrvDetails.fromJson(m['hrv_details'] as Map?),
      sleepDetails: GarminSleepDetails.fromJson(m['sleep_details'] as Map?),
      dailyDetails: GarminDailyDetails.fromJson(m['daily_details'] as Map?),
      intraday: GarminIntraday.fromJson(m['intraday'] as Map?),
      hrSeries: _readPoints(m['hr']),
      hrv5MinSeries: _readPoints(m['hrv5']),
      skinTempSeriesC: _readPoints(m['temp']),
      lutealPhase: m['luteal'],
      journalTags: (m['tags'] as List? ?? const []).cast<String>().toSet(),
      sleep: m['sleep'] == null ? null : _readSleep(m['sleep']),
      naps: [for (final n in (m['naps'] as List? ?? const [])) _readSleep(n)],
      workouts: [
        for (final w in (m['workouts'] as List? ?? const []))
          GarminWorkoutInput(
            id: w['id'],
            sport: w['sport'],
            startMs: w['start'],
            endMs: w['end'],
            hrSeries: _readPoints(w['hr']),
            recoveryHrTail: _readPoints(w['tail']),
            rrSeries: w['rr'] == null
                ? null
                : RrSeries(
                    (w['rrTimes'] as List).cast<double>(),
                    (w['rr'] as List).cast<double>(),
                  ),
            garminCaloriesKcal: w['kcal'],
            distanceMeters: w['distance'],
            avgHr: w['avg'],
            maxHr: w['max'],
            elevationGainM: (w['elev_gain_m'] as num?)?.toDouble(),
            averageSpeedMps: (w['avg_speed_mps'] as num?)?.toDouble(),
            aerobicTrainingEffect: (w['aero_te'] as num?)?.toDouble(),
            anaerobicTrainingEffect: (w['anaero_te'] as num?)?.toDouble(),
            vo2MaxValue: (w['vo2max'] as num?)?.toDouble(),
          ),
      ],
    );
  }

  static String _mapGarminSport(String raw) {
    final s = raw.toLowerCase();
    if (s.contains('run') || s.contains('trail')) return 'running';
    if (s.contains('cycl') || s.contains('bik')) return 'cycling';
    if (s.contains('swim')) return 'swimming';
    if (s.contains('strength') || s.contains('weight')) return 'weightlifting';
    if (s.contains('walk') || s.contains('hik')) return 'walking';
    if (s.contains('yoga')) return 'yoga';
    if (s.contains('hiit') || s.contains('cardio')) return 'hiit';
    if (s.contains('row')) return 'rowing';
    return 'other';
  }
}

/// See `data_edge_sec` in `_writeDay`: newest Garmin sample, or — when Garmin
/// delivered a closed night — far enough past the wake that the night counts
/// as settled immediately.
int? _garminDataEdgeSec(GarminDayInput input) {
  var edgeMs = 0;
  for (final p in input.hrSeries) {
    if (p.tsMs > edgeMs) edgeMs = p.tsMs;
  }
  final end = input.sleep?.endMs;
  if (end != null && (input.sleep?.effectiveSleepSec ?? 0) >= 1800) {
    final closed = end + kOvernightGiveUpSec * 1000;
    if (closed > edgeMs) edgeMs = closed;
  }
  return edgeMs > 0 ? edgeMs ~/ 1000 : null;
}

/// History length fetched once when the local Garmin cache is too short.
const int kGarminBackfillDays = 90;

/// Below this many days of cached history a sync backfills [kGarminBackfillDays].
const int kGarminBackfillMinSpanDays = 60;

/// Which number fills the Recovery slot for one Garmin day.
///
/// In OpenStrap mode the app's own composite needs ~14 measured nights of
/// personal baseline. Until then Garmin's own Training Readiness (only from a
/// night that was actually measured) stands in, clearly labelled as Garmin's
/// value, so a fresh install does not show an empty Recovery for two weeks.
@visibleForTesting
({double? score, String? source, bool isFallback}) pickGarminReadiness({
  required GarminReadinessMode mode,
  required double? openstrap,
  required double? garminTrainingReadiness,
  required double? bodyBatteryMax,
}) {
  bool ok(double? v) => v != null && v.isFinite;
  switch (mode) {
    case GarminReadinessMode.openstrap:
      if (ok(openstrap)) {
        return (score: openstrap, source: 'openstrap', isFallback: false);
      }
      if (ok(garminTrainingReadiness)) {
        return (
          score: garminTrainingReadiness,
          source: 'garmin_training_readiness',
          isFallback: true,
        );
      }
      return (score: null, source: null, isFallback: false);
    case GarminReadinessMode.garminTrainingReadiness:
      return ok(garminTrainingReadiness)
          ? (
              score: garminTrainingReadiness,
              source: 'garmin_training_readiness',
              isFallback: false,
            )
          : (score: null, source: null, isFallback: false);
    case GarminReadinessMode.garminBodyBattery:
      return ok(bodyBatteryMax)
          ? (score: bodyBatteryMax, source: 'garmin_body_battery', isFallback: false)
          : (score: null, source: null, isFallback: false);
  }
}

/// `need_baseline:have=7,need=14…` → (have: 7, need: 14), else null.
@visibleForTesting
({int have, int need})? parseNeedBaselineNote(String? note) {
  if (note == null) return null;
  final m = RegExp(r'need_baseline:have=(\d+),need=(\d+)').firstMatch(note);
  if (m == null) return null;
  return (have: int.parse(m.group(1)!), need: int.parse(m.group(2)!));
}
