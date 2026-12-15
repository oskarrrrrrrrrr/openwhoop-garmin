// Persisted user-configurable settings for wearable source switching
// (Garmin / WHOOP / Both) and Garmin score/sync preferences.
//
// Everything stays reversible at any time right inside the app's Settings:
// switching back to WHOOP BLE or changing how Readiness is surfaced never
// deletes existing local history or overwrites measured 1-Hz WHOOP band days.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum WearableSourceMode {
  garmin,
  whoop,
  both;

  String get labelDe => switch (this) {
        garmin => 'Garmin',
        whoop => 'WHOOP / BLE-Band',
        both => 'Beide (Auto)',
      };

  String get subtitleDe => switch (this) {
        garmin => 'Garmin Connect Live-Sync & Datenexport als Hauptquelle',
        whoop => 'WHOOP 4.0 / 5.0 / MG über Bluetooth (1-Hz-Rohdaten)',
        both => '1-Hz-Band wo vorhanden, Garmin für alle übrigen Tage',
      };

  static WearableSourceMode parse(String? raw) => switch (raw) {
        'whoop' => whoop,
        'both' => both,
        _ => garmin,
      };
}

enum GarminReadinessMode {
  openstrap,
  garminTrainingReadiness,
  garminBodyBattery;

  String get labelDe => switch (this) {
        openstrap => 'OpenStrap Autonom (Mitte 50)',
        garminTrainingReadiness => 'Garmin Training Readiness',
        garminBodyBattery => 'Garmin Body Battery',
      };

  String get subtitleDe => switch (this) {
        openstrap => 'Transparente HRV-, RHR- & Atemfrequenz-Treiber (0–100)',
        garminTrainingReadiness =>
          'Garmins morgendliche Trainingsbereitschaft (inkl. Schlafdauer)',
        garminBodyBattery => 'Höchster erfasster Body-Battery-Wert des Tages',
      };

  static GarminReadinessMode parse(String? raw) => switch (raw) {
        'garmin_tr' => garminTrainingReadiness,
        'garmin_bb' => garminBodyBattery,
        _ => openstrap,
      };

  String get wire => switch (this) {
        openstrap => 'openstrap',
        garminTrainingReadiness => 'garmin_tr',
        garminBodyBattery => 'garmin_bb',
      };
}

enum GarminSleepScoreMode {
  openstrap,
  garminSleepScore;

  String get labelDe => switch (this) {
        openstrap => 'OpenStrap Schlaf-Effizienz',
        garminSleepScore => 'Garmin Sleep Score (0–100)',
      };

  static GarminSleepScoreMode parse(String? raw) =>
      raw == 'garmin_sleep_score' ? garminSleepScore : openstrap;

  String get wire =>
      this == garminSleepScore ? 'garmin_sleep_score' : 'openstrap';
}

class WearablePreferences extends ChangeNotifier {
  static final WearablePreferences instance = WearablePreferences._();
  WearablePreferences._();

  static const _kSource = 'wearable_source_mode';
  static const _kReadiness = 'garmin_readiness_mode';
  static const _kSleepScore = 'garmin_sleep_score_mode';
  static const _kSyncDays = 'garmin_sync_window_days';
  static const _kAutoSync = 'garmin_auto_sync_on_open';
  static const _kStrictNocturnal = 'garmin_strict_nocturnal_only';

  WearableSourceMode _source = WearableSourceMode.garmin;
  GarminReadinessMode _readinessMode = GarminReadinessMode.openstrap;
  GarminSleepScoreMode _sleepScoreMode = GarminSleepScoreMode.openstrap;
  int _syncWindowDays = 14;
  bool _autoSyncOnOpen = true;
  bool _strictNocturnalOnly = true;
  Future<void>? _loadFuture;

  WearableSourceMode get source => _source;
  GarminReadinessMode get readinessMode => _readinessMode;
  GarminSleepScoreMode get sleepScoreMode => _sleepScoreMode;
  int get syncWindowDays => _syncWindowDays;
  bool get autoSyncOnOpen => _autoSyncOnOpen;
  bool get strictNocturnalOnly => _strictNocturnalOnly;

  /// Always preserve real 1-Hz WHOOP band days by default so a Garmin sync can
  /// never irreversibly destroy measured 1-Hz raw history.
  bool get preserveMeasuredBandDays => true;

  /// Race-free cached load: concurrent callers await the same Future.
  Future<void> load() => _loadFuture ??= _doLoad();

  Future<void> _doLoad() async {
    final prefs = await SharedPreferences.getInstance();
    final storedSource = prefs.getString(_kSource);
    if (storedSource == null) {
      // No choice on record: an install that predates the source switch (a
      // band user updating from `main`), or a fresh install. Decide ONCE and
      // persist it, so later onboarding/import steps never re-infer it.
      _source = inferLegacySource(prefs);
      await prefs.setString(_kSource, _source.name);
    } else {
      _source = WearableSourceMode.parse(storedSource);
    }
    _readinessMode = GarminReadinessMode.parse(prefs.getString(_kReadiness));
    _sleepScoreMode =
        GarminSleepScoreMode.parse(prefs.getString(_kSleepScore));
    _syncWindowDays = prefs.getInt(_kSyncDays) ?? 14;
    _autoSyncOnOpen = prefs.getBool(_kAutoSync) ?? true;
    _strictNocturnalOnly = prefs.getBool(_kStrictNocturnal) ?? true;
    notifyListeners();
  }

  /// Prefs keys owned elsewhere, read here only to infer a missing source:
  /// `PairedDevice._kRemoteId` (the paired band's prefs mirror),
  /// `AppState._kOnboard` (set once the welcome screen was answered) and
  /// `GarminConnectClient._kLastSyncPref` (a Garmin sync ever completed).
  static const legacyPairedRemoteIdKey = 'paired_remote_id';
  static const legacyOnboardChoiceKey = 'onboarding_choice';
  static const legacyGarminLastSyncKey = 'garmin_last_sync_ms';

  /// The source for an install with no stored `wearable_source_mode`.
  ///
  /// The source switch shipped with the Garmin fork; before it every install
  /// was a band install. So a paired band, or a finished onboarding, means
  /// an existing band user who must keep syncing their band after the
  /// update — not land in Garmin mode. A paired band that also has a Garmin
  /// sync on record keeps both. Only an install with neither (a fresh one,
  /// still before the welcome screen) gets this fork's Garmin default.
  static WearableSourceMode inferLegacySource(SharedPreferences prefs) {
    final pairedId = prefs.getString(legacyPairedRemoteIdKey);
    final paired = pairedId != null && pairedId.isNotEmpty;
    final garminSynced = prefs.getInt(legacyGarminLastSyncKey) != null;
    if (paired) {
      return garminSynced ? WearableSourceMode.both : WearableSourceMode.whoop;
    }
    if (garminSynced) return WearableSourceMode.garmin;
    if (prefs.getString(legacyOnboardChoiceKey) != null) {
      return WearableSourceMode.whoop;
    }
    return WearableSourceMode.garmin;
  }

  /// Test seam: forget the cached load so the next [load] re-reads prefs.
  @visibleForTesting
  void debugResetForTest() {
    _loadFuture = null;
    _source = WearableSourceMode.garmin;
    _readinessMode = GarminReadinessMode.openstrap;
    _sleepScoreMode = GarminSleepScoreMode.openstrap;
    _syncWindowDays = 14;
    _autoSyncOnOpen = true;
    _strictNocturnalOnly = true;
  }

  Future<void> setSource(WearableSourceMode mode) async {
    await load();
    _source = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSource, mode.name);
    notifyListeners();
  }

  Future<void> setReadinessMode(GarminReadinessMode mode) async {
    await load();
    _readinessMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kReadiness, mode.wire);
    notifyListeners();
  }

  Future<void> setSleepScoreMode(GarminSleepScoreMode mode) async {
    await load();
    _sleepScoreMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSleepScore, mode.wire);
    notifyListeners();
  }

  Future<void> setSyncWindowDays(int days) async {
    await load();
    _syncWindowDays = days.clamp(3, 90);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kSyncDays, _syncWindowDays);
    notifyListeners();
  }

  Future<void> setAutoSyncOnOpen(bool enabled) async {
    await load();
    _autoSyncOnOpen = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoSync, enabled);
    notifyListeners();
  }

  Future<void> setStrictNocturnalOnly(bool enabled) async {
    await load();
    _strictNocturnalOnly = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kStrictNocturnal, enabled);
    notifyListeners();
  }
}
