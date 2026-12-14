// This fork reads a Garmin watch by default (WearablePreferences starts at
// WearableSourceMode.garmin). Tests written for the WHOOP band's own flow —
// pairing cards, band copy, band-derived nights — pin the band source so they
// keep testing that flow instead of whichever source happens to be default.
// Garmin-mode behaviour has its own tests (garmin_*_test.dart).

import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pins the WHOOP band as the data source for the rest of this test file.
/// Call from `setUpAll`, before anything reads [WearablePreferences].
Future<void> pinWhoopSource() async {
  SharedPreferences.setMockInitialValues({'wearable_source_mode': WearableSourceMode.whoop.name});
  await WearablePreferences.instance.setSource(WearableSourceMode.whoop);
}
