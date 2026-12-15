// What a Garmin Connect sync owes the surfaces outside the app.
//
// A band's drain lands its data through a derive pass, and DeriveCoordinator
// then refreshes the widget snapshot and asks for the "recovery ready" push.
// A Garmin Connect sync writes its days through GarminIngest instead and never
// runs that pass, so in pure Garmin mode (no band) the home/lock-screen widget
// and the morning push never heard about a new night. Every Garmin ingest —
// foreground sync, pull-to-refresh, app start/resume, the iOS background wake
// — ends here instead.
//
// Both the band and Garmin active: the widget write is fingerprint-deduped in
// WidgetService.push, and the push shares one once-per-day guard (prefs key +
// NotificationCenter's dedupe claim) with the band's path, so the second
// source landing the same morning does not present it again.
//
// The Körper-Check red push (PS-03) hangs off the same hook: after the
// recovery push, the newest stored light is compared with the night before
// (koerper_alert.dart). Red only, once per night, never a permission prompt.

import 'package:flutter/foundation.dart';

import '../data/local_repository.dart';
import '../import/garmin_ingest.dart' show GarminIngestResult;
import '../state/koerper_alert.dart';
import '../state/recovery_ready.dart';
import '../widget/widget_service.dart';

class GarminPostSync {
  GarminPostSync._();

  /// Seams for tests; the real widget refresh and recovery push by default.
  @visibleForTesting
  static Future<void> Function(LocalRepository? repo) refreshWidget =
      WidgetService.refresh;
  // Production default too, not only after [resetForTest]: the push must never
  // raise the permission prompt from a Garmin sync (see [recoveryReadyNoPrompt]).
  @visibleForTesting
  static Future<bool> Function() notifyRecoveryReady = recoveryReadyNoPrompt;
  @visibleForTesting
  static Future<bool> Function() notifyKoerperRed = _koerperNoPrompt;

  @visibleForTesting
  static void resetForTest() {
    refreshWidget = WidgetService.refresh;
    notifyRecoveryReady = recoveryReadyNoPrompt;
    notifyKoerperRed = _koerperNoPrompt;
  }

  static Future<bool> _koerperNoPrompt() =>
      maybeNotifyKoerperRed(allowPermissionPrompt: false);

  // Never prompts for permission: a Garmin sync runs inside the connect flow
  // or in a background wake, neither a moment to ask.
  @visibleForTesting
  static Future<bool> recoveryReadyNoPrompt() =>
      maybeNotifyRecoveryReady(allowPermissionPrompt: false);

  /// Whether [res] wrote anything a surface could show. A sync that only
  /// skipped days (the band already measured them) or was cancelled changed
  /// nothing the band's own pass has not already published.
  static bool hasNewData(GarminIngestResult res) =>
      !res.cancelled && (res.daysWritten > 0 || res.workoutsWritten > 0);

  /// Widget refresh, then the recovery push (its own guard decides whether a
  /// night is settled and not yet announced), then the Körper-Check red push.
  /// [notify] false skips both pushes: a re-projection after a Settings
  /// change is not a new night. Never throws.
  static Future<void> afterSync(
    GarminIngestResult res, {
    required LocalRepository? repo,
    bool notify = true,
  }) async {
    if (!hasNewData(res)) return;
    try {
      await refreshWidget(repo);
    } catch (e) {
      debugPrint('[garmin-post] widget refresh failed: $e');
    }
    if (!notify) return;
    try {
      await notifyRecoveryReady();
    } catch (e) {
      debugPrint('[garmin-post] recovery push failed: $e');
    }
    try {
      await notifyKoerperRed();
    } catch (e) {
      debugPrint('[garmin-post] koerper-check push failed: $e');
    }
  }
}
