// Review P2-7: in "both" mode pull-to-refresh synced only Garmin once Garmin
// was signed in, so the band's backlog stayed on the band.

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart' show pullSyncPlan;

void main() {
  test('both: Garmin and the band', () {
    final p = pullSyncPlan(WearableSourceMode.both,
        garminReady: true, bandSource: true);
    expect(p.garmin, isTrue);
    expect(p.band, isTrue);
  });

  test('both without a band: Garmin only; without Garmin: band only', () {
    expect(
        pullSyncPlan(WearableSourceMode.both,
            garminReady: true, bandSource: false),
        (garmin: true, band: false));
    expect(
        pullSyncPlan(WearableSourceMode.both,
            garminReady: false, bandSource: true),
        (garmin: false, band: true));
  });

  test('single-source modes never touch the other source', () {
    expect(
        pullSyncPlan(WearableSourceMode.whoop,
            garminReady: true, bandSource: true),
        (garmin: false, band: true));
    expect(
        pullSyncPlan(WearableSourceMode.garmin,
            garminReady: true, bandSource: true),
        (garmin: true, band: false));
  });
}
