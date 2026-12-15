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

  test('Today keeps the usual copy for its open night, whatever the ledger '
      'says: the watch may not have been worn', () {
    final today = todayLabel();
    for (final code in ['en', 'de', 'ru']) {
      final l = lookupAppLocalizations(Locale(code));
      for (final state in [
        NightGapState.retrying,
        NightGapState.exhausted,
        null,
      ]) {
        GarminNightGaps.debugSet({today: ?state});
        expect(staleOvernightNote(_held, l), l.homeNoNightRecorded);
      }
    }
    final en = lookupAppLocalizations(const Locale('en'));
    expect(en.homeNoNightRecorded, contains('not worn'));
    final de = lookupAppLocalizations(const Locale('de'));
    expect(de.garminNightGapRetryingTitle, 'Nacht noch nicht bei Garmin');
    expect(de.garminNightGapExhaustedTitle, 'Keine Nachtdaten von Garmin');
  });

  test('the retrying and given-up copy say the watch may not have been worn',
      () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(en.garminNightGapRetryingBody, contains('not worn'));
    expect(en.garminNightGapRetryingBody, contains('tries again on its own'));
    expect(en.garminNightGapExhaustedBody, contains('not worn'));
    final de = lookupAppLocalizations(const Locale('de'));
    expect(de.garminNightGapRetryingBody, contains('nicht getragen'));
    expect(de.garminNightGapExhaustedBody, contains('nicht getragen'));
  });

  test('Today: a gap of another day does not change today', () {
    final l = lookupAppLocalizations(const Locale('en'));
    GarminNightGaps.debugSet({'2026-01-01': NightGapState.retrying});
    expect(staleOvernightNote(_held, l), l.homeNoNightRecorded);
  });
}
