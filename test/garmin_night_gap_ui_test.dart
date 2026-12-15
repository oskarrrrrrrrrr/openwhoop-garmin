// PS-18: Today says why a Garmin night is missing (the sleep detail is
// covered in ui2_sleep_detail_test.dart).
// Synthetic dates only.
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/import/garmin_night_gaps.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart'
    show staleOvernightNote;
import 'package:shared_preferences/shared_preferences.dart';

/// `getToday` holding last night over: today has no night of its own.
const _held = {
  'status': {
    'showing_prior_overnight': true,
    'overnight_day': '2026-01-01',
    'overnight_state': 'none',
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WearablePreferences.instance.setSource(WearableSourceMode.garmin);
  });
  tearDown(() async {
    GarminNightGaps.debugSet(const {});
    await WearablePreferences.instance.setSource(WearableSourceMode.whoop);
  });

  test('Today: retrying, given up, and unknown read differently', () {
    final today = todayLabel();
    for (final code in ['en', 'de', 'ru']) {
      final l = lookupAppLocalizations(Locale(code));
      GarminNightGaps.debugSet({today: NightGapState.retrying});
      expect(staleOvernightNote(_held, l), l.homeNightGapRetrying);
      GarminNightGaps.debugSet({today: NightGapState.exhausted});
      expect(staleOvernightNote(_held, l), l.homeNightGapExhausted);
      GarminNightGaps.debugSet(const {});
      expect(staleOvernightNote(_held, l), l.homeNoNightRecorded);
    }
    final en = lookupAppLocalizations(const Locale('en'));
    expect(en.homeNightGapRetrying, 'Night not at Garmin yet, retrying.');
    expect(en.homeNightGapExhausted, 'No night data from Garmin.');
    final de = lookupAppLocalizations(const Locale('de'));
    expect(de.garminNightGapRetryingTitle, 'Nacht noch nicht bei Garmin');
    expect(de.garminNightGapExhaustedTitle, 'Keine Nachtdaten von Garmin');
  });

  test('Today: a gap of another day does not change today', () {
    final l = lookupAppLocalizations(const Locale('en'));
    GarminNightGaps.debugSet({'2026-01-01': NightGapState.retrying});
    expect(staleOvernightNote(_held, l), l.homeNoNightRecorded);
  });
}
