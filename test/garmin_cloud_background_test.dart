import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:openstrap_edge/sync/garmin_cloud_background.dart';

void main() {
  const hour = 3600 * 1000;
  const now = 1000 * hour;

  bool due({
    bool signedIn = true,
    bool authFailed = false,
    WearableSourceMode source = WearableSourceMode.garmin,
    int? last,
  }) =>
      garminBackgroundDue(
        signedIn: signedIn,
        authFailed: authFailed,
        source: source,
        lastSyncMs: last,
        nowMs: now,
      );

  test('a background wake pulls only when signed in, Garmin-sourced and stale', () {
    expect(due(), isTrue, reason: 'never synced');
    expect(due(last: now - 3 * hour), isTrue);
    expect(due(last: now - 2 * hour), isTrue, reason: 'exactly the gap');
    expect(due(last: now - hour), isFalse, reason: 'synced an hour ago');
    expect(due(signedIn: false), isFalse);
    expect(due(authFailed: true), isFalse, reason: 'a dead login waits for the user');
    expect(due(source: WearableSourceMode.whoop), isFalse);
    expect(due(source: WearableSourceMode.both), isTrue);
  });

  test('foreground and background share one ingest lock', () {
    expect(GarminCloudSync.inFlight, isFalse);
    expect(GarminCloudSync.tryLock(), isTrue);
    expect(GarminCloudSync.inFlight, isTrue);
    expect(GarminCloudSync.tryLock(), isFalse, reason: 'second ingest refused');
    GarminCloudSync.unlock();
    expect(GarminCloudSync.tryLock(), isTrue);
    GarminCloudSync.unlock();
  });
}
