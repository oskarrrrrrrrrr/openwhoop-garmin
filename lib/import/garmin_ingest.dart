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

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_analytics/onehz.dart' show Sex;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../compute/derivation_engine.dart' show DerivationEngine, kAlgoVersion;
import '../compute/profile.dart';
import '../data/db.dart';
import '../state/wearable_preferences.dart';

class GarminIngestResult {
  final int daysWritten;
  final int daysSkippedMeasured;
  final int workoutsWritten;
  final int monthsCovered;
  final int yearsCovered;
  final String? latestDate;

  const GarminIngestResult({
    required this.daysWritten,
    this.daysSkippedMeasured = 0,
    required this.workoutsWritten,
    required this.monthsCovered,
    required this.yearsCovered,
    this.latestDate,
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
  static Future<GarminIngestResult> ingestDays(
    List<GarminDayInput> rawDays, {
    required Profile profile,
    DerivationEngine? engine,
    GarminReadinessMode? readinessMode,
    bool? preserveMeasuredBandDays,
    bool mergeWithLocalCache = false,
    Set<String>? onlyWriteDates,
    void Function(int written, int total)? onProgress,
  }) async {
    final nonEmpty = [
      for (final d in rawDays)
        if (_hasUsableData(d)) d,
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
    final keepMeasured =
        preserveMeasuredBandDays ?? prefs.preserveMeasuredBandDays;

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
      allDays = merged.values.toList()..sort((a, b) => a.date.compareTo(b.date));
      writeFilter ??= incomingDates;
      await _saveCachedDays(allDays);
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
    final computed = await Isolate.run(() {
      final report = evaluateGarminHistory(allDays, profile: gProfile);
      final latestIsToday = allDays.last.date == todayStr;
      final latestSnap = evaluateGarminToday(
        allDays.last,
        baselines: report.baselinesBeforeLastDay,
        profile: gProfile,
        elapsedDayMinutes: latestIsToday ? elapsedTodayMin : 1440,
      );
      return (report: report, latestSnap: latestSnap);
    });

    final report = computed.report;
    final latestSnap = computed.latestSnap;
    final byDate = {for (final d in allDays) d.date: d};

    var daysWritten = 0;
    var daysSkippedMeasured = 0;
    var workoutsWritten = 0;
    final totalToProcess = writeFilter?.length ?? report.days.length;

    for (var i = 0; i < report.days.length; i++) {
      final ev = report.days[i];
      if (writeFilter != null && !writeFilter.contains(ev.date)) continue;

      if (keepMeasured && await LocalDb.isMeasuredDay(ev.date)) {
        daysSkippedMeasured++;
        onProgress?.call(daysWritten + daysSkippedMeasured, totalToProcess);
        continue;
      }

      final inp = byDate[ev.date]!;
      final isLatest = i == report.days.length - 1;
      await _writeDay(
        input: inp,
        eval: ev,
        latestSnapshot: isLatest ? latestSnap : null,
        finalized: ev.date != todayStr,
        readinessMode: effReadinessMode,
      );
      daysWritten++;

      for (var wi = 0; wi < ev.workouts.length; wi++) {
        final w = ev.workouts[wi];
        final rawW = wi < inp.workouts.length ? inp.workouts[wi] : null;
        if (await _writeWorkout(ev.date, wi, w, rawW)) {
          workoutsWritten++;
        }
      }
      onProgress?.call(daysWritten + daysSkippedMeasured, totalToProcess);
    }

    if (daysWritten > 0 && engine != null) {
      await engine.finalizeImport(profile);
    }

    return GarminIngestResult(
      daysWritten: daysWritten,
      daysSkippedMeasured: daysSkippedMeasured,
      workoutsWritten: workoutsWritten,
      monthsCovered: report.monthlySummaries.length,
      yearsCovered: report.yearlySummaries.length,
      latestDate: allDays.last.date,
    );
  }

  /// Re-project all locally cached Garmin days immediately when the user
  /// switches Readiness display mode in Settings (zero network requests).
  static Future<GarminIngestResult> reprojectCachedDays({
    required Profile profile,
    DerivationEngine? engine,
  }) async {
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
    );
  }

  /// Stream-decode an official Garmin Account Data Export ZIP ("GDPR export")
  /// inside a background isolate so multi-GB exports never OOM mobile devices.
  static Future<GarminIngestResult> importGdprZip(
    String zipPath, {
    required Profile profile,
    DerivationEngine? engine,
    bool? strictNocturnalOnly,
    void Function(int written, int total)? onProgress,
  }) async {
    final prefs = WearablePreferences.instance;
    await prefs.load();
    final strict = strictNocturnalOnly ?? prefs.strictNocturnalOnly;

    final parsedDays = await Isolate.run(() {
      final input = InputFileStream(zipPath);
      try {
        final archive = ZipDecoder().decodeStream(input);
        final uds = <Map<String, dynamic>>[];
        final sleep = <Map<String, dynamic>>[];
        final hrv = <Map<String, dynamic>>[];
        final acts = <Map<String, dynamic>>[];

        for (final entry in archive) {
          if (!entry.isFile) continue;
          final lower = entry.name.toLowerCase();
          if (!lower.endsWith('.json')) continue;
          final baseName = lower.split('/').last;
          List<Map<String, dynamic>>? target;
          if (baseName.startsWith('udsfile')) {
            target = uds;
          } else if (baseName.contains('sleepdata')) {
            target = sleep;
          } else if (baseName.contains('hrv')) {
            target = hrv;
          } else if (baseName.contains('summarizedactivities')) {
            target = acts;
          }
          if (target == null) continue;

          try {
            final text = utf8.decode(entry.content as List<int>);
            final decoded = jsonDecode(text);
            if (decoded is List) {
              for (final item in decoded) {
                if (item is Map<String, dynamic>) target.add(item);
              }
            } else if (decoded is Map<String, dynamic>) {
              target.add(decoded);
            }
          } catch (_) {}
        }

        return parseGarminGdprExport(
          udsRecords: uds,
          sleepRecords: sleep,
          hrvRecords: hrv,
          activityRecords: acts,
          strictNocturnalOnly: strict,
        );
      } finally {
        input.closeSync();
      }
    });

    return ingestDays(
      parsedDays,
      profile: profile,
      engine: engine,
      mergeWithLocalCache: true,
      onlyWriteDates: {for (final d in parsedDays) d.date},
      onProgress: onProgress,
    );
  }

  /// Return existing Garmin workout IDs already stored in SQLite so live sync
  /// skips redundant `/activity/{id}/details` network requests.
  static Future<Set<String>> existingGarminActivityIds() async {
    final db = await LocalDb.instance;
    final rows = await db.query(
      'sessions',
      columns: ['id'],
      where: 'source = ? AND id LIKE ?',
      whereArgs: [sourceTag, '$workoutIdPrefix%'],
    );
    return {
      for (final r in rows)
        if (r['id'] is String)
          (r['id'] as String).substring(workoutIdPrefix.length),
    };
  }

  static bool _hasUsableData(GarminDayInput d) =>
      d.restingHr != null ||
      d.hrvNightlyMs != null ||
      d.hrv5MinSeries.isNotEmpty ||
      d.hrSeries.isNotEmpty ||
      d.respRate != null ||
      d.skinTempDeltaC != null ||
      d.garminSleepScore != null ||
      d.garminTrainingReadiness != null ||
      (d.sleep?.effectiveSleepSec ?? 0) > 0 ||
      d.workouts.isNotEmpty ||
      (d.steps != null && d.steps! > 0);

  static GarminDayInput _mergeDay(GarminDayInput? old, GarminDayInput fresh) {
    if (old == null) return fresh;
    return GarminDayInput(
      date: fresh.date,
      restingHr: fresh.restingHr ?? old.restingHr,
      hrvNightlyMs: fresh.hrvNightlyMs ?? old.hrvNightlyMs,
      hrv5MinSeries:
          fresh.hrv5MinSeries.isNotEmpty ? fresh.hrv5MinSeries : old.hrv5MinSeries,
      hrSeries: fresh.hrSeries.isNotEmpty ? fresh.hrSeries : old.hrSeries,
      respRate: fresh.respRate ?? old.respRate,
      skinTempDeltaC: fresh.skinTempDeltaC ?? old.skinTempDeltaC,
      skinTempSeriesC: fresh.skinTempSeriesC.isNotEmpty
          ? fresh.skinTempSeriesC
          : old.skinTempSeriesC,
      spo2Avg: fresh.spo2Avg ?? old.spo2Avg,
      garminSleepScore: fresh.garminSleepScore ?? old.garminSleepScore,
      garminTrainingReadiness:
          fresh.garminTrainingReadiness ?? old.garminTrainingReadiness,
      stressAvg: fresh.stressAvg ?? old.stressAvg,
      bodyBatteryMin: fresh.bodyBatteryMin ?? old.bodyBatteryMin,
      bodyBatteryMax: fresh.bodyBatteryMax ?? old.bodyBatteryMax,
      steps: fresh.steps ?? old.steps,
      sleep: (fresh.sleep?.effectiveSleepSec ?? 0) > 0
          ? fresh.sleep
          : old.sleep,
      naps: fresh.naps.isNotEmpty ? fresh.naps : old.naps,
      workouts: fresh.workouts.isNotEmpty ? fresh.workouts : old.workouts,
      lutealPhase: fresh.lutealPhase ?? old.lutealPhase,
      journalTags: {...old.journalTags, ...fresh.journalTags},
    );
  }

  static Future<void> _writeDay({
    required GarminDayInput input,
    required GarminDayEvaluation eval,
    required GarminIntradaySnapshot? latestSnapshot,
    required bool finalized,
    required GarminReadinessMode readinessMode,
  }) async {
    final rhr = eval.nightly.rhr;
    final rmssd = eval.nightly.rmssd;
    final openstrapReadiness = eval.readiness.value?.score;
    final double? readinessScore = switch (readinessMode) {
      GarminReadinessMode.openstrap => openstrapReadiness,
      GarminReadinessMode.garminTrainingReadiness =>
        input.garminTrainingReadiness,
      GarminReadinessMode.garminBodyBattery => input.bodyBatteryMax,
    };
    final strainScore = eval.strainScore.value;
    final trimp = eval.dailyTrimp.value;
    final resp = eval.nightly.respRate;
    final dipPct = eval.hrDip.value?.dipPct;
    final hrvCv = eval.readinessLnRmssd.value?.cvPct;
    final hyp = eval.sleep.value;
    final hasSleep = hyp != null && hyp.tstS > 0;
    final hasStageBreakdown = (input.sleep?.stages.isNotEmpty ?? false) ||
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
    putSeries('garmin_training_readiness', input.garminTrainingReadiness);
    putSeries('body_battery_max', input.bodyBatteryMax);
    putSeries('body_battery_min', input.bodyBatteryMin);

    final bundle = <String, dynamic>{
      'date': eval.date,
      'imported': true,
      'source': sourceTag,
      'device_family': kGarminDeviceFamily,
      'readiness_scale': readinessMode.wire,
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
      'series': {
        'hr_curve': hrCurve,
        'strain_curve': strainCurve,
        'hrv_timeline': hrvTimeline,
        'hypnogram': hypnogram,
      },
      'scalars': {
        ...seriesMap,
        'rhr_nocturnal': rhr,
        'readiness_z': eval.readiness.value?.compositeZ,
      },
    };

    await LocalDb.putDayResult(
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
    );
  }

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
        : '$workoutIdPrefix${date}_$index';

    // Update an existing Garmin workout only if the new ingest brings richer
    // HR-zone data that wasn't stored before (e.g. live API enriching GDPR).
    final existing = await LocalDb.session(id);
    if (existing != null && existing['zone_min_json'] != null) return false;

    final zones = w.timeInZone;
    await LocalDb.putSession({
      'id': id,
      'start_ts': startSec,
      'end_ts': endSec > startSec ? endSec : startSec + 60,
      'type': _mapGarminSport(w.sport),
      'status': 'done',
      'source': sourceTag,
      if (w.avgHr != null && w.avgHr! > 0) 'avg_hr': w.avgHr!.round(),
      if (w.maxHr != null && w.maxHr! > 0) 'max_hr': w.maxHr!.round(),
      'calories': w.estimatedKcal ?? raw?.garminCaloriesKcal,
      'duration_min': w.durationMin.round(),
      if (w.hrRecovery.value != null) 'hrr_bpm': w.hrRecovery.value!.dropBpm,
      if (zones != null)
        'zone_min_json': jsonEncode([
          for (final s in zones.seconds) s / 60.0,
        ]),
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
    return true;
  }

  static Future<File?> _cacheFile() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File(p.join(dir.path, _cacheFileName));
    } catch (_) {
      return null;
    }
  }

  static Future<List<GarminDayInput>> _loadCachedDays() async {
    try {
      final f = await _cacheFile();
      if (f == null || !await f.exists()) return const [];
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is Map<String, dynamic>) _dayFromCacheJson(item),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<void> _saveCachedDays(List<GarminDayInput> days) async {
    try {
      final f = await _cacheFile();
      if (f == null) return;
      final payload = jsonEncode([for (final d in days) _dayToCacheJson(d)]);
      await f.writeAsString(payload);
    } catch (_) {}
  }

  static Map<String, dynamic> _dayToCacheJson(GarminDayInput d) => {
        'date': d.date,
        'rhr': ?d.restingHr,
        'hrv': ?d.hrvNightlyMs,
        'resp': ?d.respRate,
        'skin_temp_delta_c': ?d.skinTempDeltaC,
        'spo2': ?d.spo2Avg,
        'g_sleep_score': ?d.garminSleepScore,
        'g_tr': ?d.garminTrainingReadiness,
        'stress': ?d.stressAvg,
        'bb_min': ?d.bodyBatteryMin,
        'bb_max': ?d.bodyBatteryMax,
        'steps': ?d.steps,
        if (d.sleep != null)
          'sleep': {
            'start_ms': ?d.sleep!.startMs,
            'end_ms': ?d.sleep!.endMs,
            'total_sec': ?d.sleep!.totalSleepSec,
            'deep_sec': ?d.sleep!.deepSec,
            'light_sec': ?d.sleep!.lightSec,
            'rem_sec': ?d.sleep!.remSec,
            'awake_sec': ?d.sleep!.awakeSec,
            'utc_offset': d.sleep!.utcOffsetMinutes,
          },
      };

  static GarminDayInput _dayFromCacheJson(Map<String, dynamic> m) {
    final sl = m['sleep'] is Map<String, dynamic>
        ? m['sleep'] as Map<String, dynamic>
        : null;
    return GarminDayInput(
      date: m['date'].toString(),
      restingHr: (m['rhr'] as num?)?.toDouble(),
      hrvNightlyMs: (m['hrv'] as num?)?.toDouble(),
      respRate: (m['resp'] as num?)?.toDouble(),
      skinTempDeltaC: (m['skin_temp_delta_c'] as num?)?.toDouble(),
      spo2Avg: (m['spo2'] as num?)?.toDouble(),
      garminSleepScore: (m['g_sleep_score'] as num?)?.toDouble(),
      garminTrainingReadiness: (m['g_tr'] as num?)?.toDouble(),
      stressAvg: (m['stress'] as num?)?.toDouble(),
      bodyBatteryMin: (m['bb_min'] as num?)?.toDouble(),
      bodyBatteryMax: (m['bb_max'] as num?)?.toDouble(),
      steps: (m['steps'] as num?)?.toInt(),
      sleep: sl != null
          ? GarminSleepInput(
              startMs: (sl['start_ms'] as num?)?.toInt(),
              endMs: (sl['end_ms'] as num?)?.toInt(),
              totalSleepSec: (sl['total_sec'] as num?)?.toInt(),
              deepSec: (sl['deep_sec'] as num?)?.toInt(),
              lightSec: (sl['light_sec'] as num?)?.toInt(),
              remSec: (sl['rem_sec'] as num?)?.toInt(),
              awakeSec: (sl['awake_sec'] as num?)?.toInt(),
              utcOffsetMinutes: (sl['utc_offset'] as num?)?.toInt() ?? 0,
            )
          : null,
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
