// Körper-Check: the one push it may send (PS-03).
//
// Product rule (BACKLOG PS-03 point 4): only a CHANGE to red pushes. Yellow
// lives in the app only; in the validation (PS-06) yellow sits barely above
// chance, red clearly above it. The light is read from storage
// (`koerper_light`, written per Garmin day by GarminIngest), so the push, the
// Today card and the rollups share one verdict.
//
// Every Garmin ingest ends in GarminPostSync.afterSync (foreground sync,
// pull-to-refresh, app start/resume, the iOS background wake), and that calls
// this. Never prompts for permission. At most once per night: the emit's
// dedupe key is [koerperPushKey] of the night, claimed in NotificationCenter's
// persistent fired-key store only on a real present, so a re-sync of the same
// night stays silent and a push held back by quiet hours is retried by the
// next sync.

import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';

import '../data/day_label.dart';
import '../data/db.dart';
import '../l10n/app_localizations.dart';
import '../notify/notification_center.dart';
import '../notify/notification_event.dart';
import '../ui2/koerper_check/koerper_check_view_data.dart'
    show KoerperLightView, koerperPushKey, shouldPushKoerperAlert;
import 'locale_controller.dart';

/// The stored `koerper_light` value as a light, or null for an unknown value.
/// See `GarminIngest.koerperLightValue` for the fixed encoding.
@visibleForTesting
KoerperLightView? koerperLightFromStored(double v) => switch (v.round()) {
      -2 => KoerperLightView.learning,
      -1 => KoerperLightView.noData,
      0 => KoerperLightView.green,
      1 => KoerperLightView.yellow,
      2 => KoerperLightView.red,
      _ => null,
    };

/// Push the red Körper-Check of the newest stored night, if it just turned
/// red. Returns whether a notification was presented. Never throws.
///
/// The night must be today's or yesterday's (relative to [now]): importing an
/// old Garmin export must not announce a red night from last year. The
/// comparison night is the most recent EARLIER night with a verdict (green,
/// yellow or red); learning and no-data nights are skipped, so a night
/// without measurements between two red nights does not re-arm the push.
Future<bool> maybeNotifyKoerperRed({
  bool allowPermissionPrompt = false,
  DateTime? now,
  void Function(String line)? log,
}) async {
  final say = log ?? debugPrint;
  try {
    final db = await LocalDb.instance;
    final rows = await db.rawQuery(
      "SELECT date, value FROM metric_series WHERE key = 'koerper_light' "
      'ORDER BY date DESC LIMIT 60',
    );
    if (rows.isEmpty) return false;
    final date = rows.first['date']?.toString();
    final value = (rows.first['value'] as num?)?.toDouble();
    if (date == null || value == null) return false;
    final current = koerperLightFromStored(value);
    if (current == null) return false;
    final t = now ?? DateTime.now();
    final yesterday = dayLabelOf(DateTime(t.year, t.month, t.day - 1));
    if (date.compareTo(yesterday) < 0) return false;

    KoerperLightView? previous;
    for (final r in rows.skip(1)) {
      final v = (r['value'] as num?)?.toDouble();
      final light = v == null ? null : koerperLightFromStored(v);
      if (light == KoerperLightView.green ||
          light == KoerperLightView.yellow ||
          light == KoerperLightView.red) {
        previous = light;
        break;
      }
    }
    if (!shouldPushKoerperAlert(previous: previous, current: current)) {
      return false;
    }

    final l = lookupAppLocalizations(
      Locale(await LocaleController.presentationLanguageCode()),
    );
    final fired = await NotificationCenter.instance.emit(
      NotificationEvent(
        dedupeKey: koerperPushKey(date),
        category: NotifCategory.health,
        priority: NotifPriority.normal,
        title: l.koerperPushTitle,
        body: l.koerperPushBody,
        date: date,
        route: '/today',
      ),
      allowPermissionPrompt: allowPermissionPrompt,
    );
    if (fired) say('[notify] koerper-check red fired for $date');
    return fired;
  } catch (e) {
    say('[notify] koerper-check push skipped: $e');
    return false;
  }
}
