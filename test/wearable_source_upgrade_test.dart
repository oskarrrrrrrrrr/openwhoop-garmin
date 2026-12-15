// Review P1-1: an install that predates the source switch has no stored
// `wearable_source_mode`. It must NOT land in this fork's Garmin default when
// it is an existing band install — the band would silently stop syncing and
// Home would show "Set up Garmin Connect".

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<WearableSourceMode> loadWith(Map<String, Object> stored) async {
  SharedPreferences.setMockInitialValues(stored);
  WearablePreferences.instance.debugResetForTest();
  await WearablePreferences.instance.load();
  return WearablePreferences.instance.source;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => WearablePreferences.instance.debugResetForTest());

  test('a paired band with no stored source is a band user, and it is persisted',
      () async {
    expect(await loadWith({'paired_remote_id': 'AA:BB:CC:DD:EE:FF'}),
        WearableSourceMode.whoop);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('wearable_source_mode'), 'whoop');
  });

  test('a finished onboarding without a band (imported history) stays on the band flow',
      () async {
    expect(await loadWith({'onboarding_choice': 'imported'}),
        WearableSourceMode.whoop);
  });

  test('a paired band that also synced Garmin keeps both', () async {
    expect(
        await loadWith({
          'paired_remote_id': 'AA:BB:CC:DD:EE:FF',
          'garmin_last_sync_ms': 1765700000000,
        }),
        WearableSourceMode.both);
  });

  test('only a Garmin sync on record is a Garmin user', () async {
    expect(
        await loadWith({
          'onboarding_choice': 'new',
          'garmin_last_sync_ms': 1765700000000,
        }),
        WearableSourceMode.garmin);
  });

  test('a fresh install keeps the Garmin default, decided once', () async {
    expect(await loadWith({}), WearableSourceMode.garmin);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('wearable_source_mode'), 'garmin');
    // A later import or pairing does not re-infer: the choice is on record.
    await prefs.setString('onboarding_choice', 'imported');
    WearablePreferences.instance.debugResetForTest();
    await WearablePreferences.instance.load();
    expect(WearablePreferences.instance.source, WearableSourceMode.garmin);
  });

  test('a stored choice always wins over inference', () async {
    expect(
        await loadWith({
          'wearable_source_mode': 'garmin',
          'paired_remote_id': 'AA:BB:CC:DD:EE:FF',
        }),
        WearableSourceMode.garmin);
  });
}
