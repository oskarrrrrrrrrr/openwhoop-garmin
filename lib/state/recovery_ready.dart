// "Your recovery is ready": the one place the push is decided.
//
// Moved out of AppState so every path that lands a night can call it: the
// band's derive pass (DeriveCoordinator), a foreground Garmin Connect sync and
// the iOS background wake (GarminPostSync). The once-per-day guard is one
// prefs key plus NotificationCenter's dedupe claim, so a band and Garmin both
// landing the same morning still present it once.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../compute/derivation_engine.dart' show overnightSettled;
import '../compute/inputs/canonical.dart' show wearableLastTs;
import '../compute/inputs/garmin_inputs.dart' show isWearableFamily;
import '../data/day_label.dart';
import '../data/db.dart';
import '../data/series_codec.dart';
import '../notify/notification_center.dart';
import '../notify/notification_event.dart';
import '../notify/tap_router.dart' show kRouteRecovery;

/// Whether [dayId]'s night is settled enough to announce its recovery: today's
/// row goes through the same [overnightSettled] gate Home uses (#448), older
/// rows are past it.
@visibleForTesting
bool recoveryNightSettled({
  required String dayId,
  required Map<String, dynamic>? payload,
  required int dataEdgeSec,
  required int nowSec,
}) {
  if (dayId != todayLabel()) return true;
  // A no-sleep window's `value` is the string '—', not a Map.
  final sleep = payload?['sleep'];
  final window = sleep is Map ? sleep['window'] : null;
  final value = window is Map ? window['value'] : null;
  final offsetMs = value is Map ? value['offset_ms'] : null;
  return overnightSettled(
    sleepOffsetSec: offsetMs is num ? offsetMs ~/ 1000 : null,
    dataEdgeSec: dataEdgeSec,
    nowSec: nowSec,
  );
}

/// Local push when a NEW physiological day's recovery lands (sleep window
/// closed + recovery computed). Best-effort; fires at most once per day_id —
/// the last-notified day is persisted so a relaunch/re-derive never re-fires.
///
/// This is the user-need cadence hook from the derive-completion path: you
/// wake into a new day and your recovery is ready.
const String kLastRecoveryNotifDay = 'last_recovery_notif_day';

/// Returns whether the push was presented.
///
/// [allowPermissionPrompt] false never raises the OS "allow notifications?"
/// dialog: a Garmin sync runs mid sign-in flow or in a background wake with no
/// UI, so without permission the push is simply not shown (and its guard is
/// not spent).
Future<bool> maybeNotifyRecoveryReady({
  void Function(String line)? log,
  bool allowPermissionPrompt = true,
}) async {
  final say = log ?? debugPrint;
  try {
    final row = await LocalDb.latestDayResult();
    if (row == null) return false;
    final dayId = (row['day_id'] ?? row['date'])?.toString();
    if (dayId == null || dayId.isEmpty) return false;
    // The pinned headline wins, same as Home: a later re-derive can move
    // day_result's readiness off the number every other surface shows.
    final score =
        await LocalDb.headlinePinFor(dayId) ??
        (row['readiness'] as num?)?.round();
    if (score == null) {
      return false; // recovery not computed (no nocturnal HRV) → no fire
    }
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(kLastRecoveryNotifDay) == dayId) {
      return false; // already fired
    }
    final payload = SeriesCodec.decodePayloadJson(
      (row['payload_json'] ?? '{}').toString(),
    );
    // Home holds a partial night back; announcing it would also spend the
    // day's guard before the real recovery lands.
    if (!recoveryNightSettled(
      dayId: dayId,
      payload: payload,
      // The edge the row was derived against, as Home reads it
      // (`data_edge_sec`): a Garmin Connect day stamps the watch's own edge,
      // and without it a cloud-only night (no band, no paired wearable) read
      // edge 0 and settled only through the 12 h give-up, long after the
      // morning. Legacy rows without the stamp fall back to the device edge.
      // The edge of the device the night came off: the active wearable's
      // for a wearable night (the band's is 0 there, so it settled only
      // through the 12 h give-up), the band's otherwise. Never the larger
      // of the two: a wearable synced to 08:00 would certify a band night
      // whose own data stops at its 06:00 wake.
      dataEdgeSec:
          (payload?['data_edge_sec'] as num?)?.toInt() ??
          (isWearableFamily(payload?['device_family'] as String?)
              ? await wearableLastTs() ?? 0
              : await LocalDb.lastDecodedRecTs() ?? 0),
      nowSec: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    )) {
      return false;
    }

    // Sleep hours from the day's bundle accounting (tst), for the body copy.
    String slept = '';
    try {
      if (payload != null) {
        final acct = ((payload['sleep'] as Map?)?['accounting'] as Map?);
        final tstSec = ((acct?['value'] as Map?)?['tst_sec'] as num?)
            ?.toDouble();
        if (tstSec != null && tstSec > 0) {
          final m = (tstSec / 60).round();
          slept = ', slept ${m ~/ 60}h ${m % 60}m';
        }
      }
    } catch (_) {
      /* body just omits the slept-for clause */
    }

    // GUARD AFTER PRESENT. Writing kLastRecoveryNotifDay before the emit
    // burned the once-per-day guard on an event that never reached the user:
    // a band syncing at 06:40 lands the new day's recovery inside the DEFAULT
    // 22:00–07:00 quiet window, emit drops it, and the guard then blocked
    // every retry for the rest of the day. emitOncePerDay consumes the guard
    // only on a real present, so the next derive pass after 07:00 fires it.
    final fired = await NotificationCenter.instance.emitOncePerDay(
      allowPermissionPrompt: allowPermissionPrompt,
      prefsKey: kLastRecoveryNotifDay,
      dayId: dayId,
      e: NotificationEvent(
        dedupeKey: '$dayId:recovery_ready',
        category: NotifCategory.recovery,
        priority: NotifPriority.normal,
        title: 'Your recovery is ready',
        body: 'Recovery $score$slept.',
        date: dayId,
        // kRouteRecovery, NOT the bare /today: this event sat dead for
        // months because the recovery channel was one `classOf` dropped —
        // it is the route that re-sanctions it as a prompt (and
        // recoveryEnabled that mutes it).
        route: kRouteRecovery,
      ),
    );
    if (fired) {
      say('[notify] recovery-ready fired for $dayId (score=$score)');
    }
    return fired;
  } catch (e) {
    say('[notify] recovery-ready skipped: $e');
    return false;
  }
}
