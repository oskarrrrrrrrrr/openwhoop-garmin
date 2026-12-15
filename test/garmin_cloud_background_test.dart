import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:openstrap_edge/compute/derivation_engine.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/local_repository.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart'
    show GarminIngest, GarminIngestResult;
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:openstrap_edge/sync/garmin_cloud_background.dart';
import 'package:openstrap_edge/sync/garmin_post_sync.dart';
import 'package:openstrap_edge/sync/reset_gate.dart';

class _Repo extends LocalRepository {}

void main() {
  const hour = 3600 * 1000;
  const now = 1000 * hour;

  bool due({
    bool signedIn = true,
    bool authFailed = false,
    WearableSourceMode source = WearableSourceMode.garmin,
    int? last,
  }) => garminBackgroundDue(
    signedIn: signedIn,
    authFailed: authFailed,
    source: source,
    lastSyncMs: last,
    nowMs: now,
  );

  test(
    'a background wake pulls only when signed in, Garmin-sourced and stale',
    () {
      expect(due(), isTrue, reason: 'never synced');
      expect(due(last: now - 3 * hour), isTrue);
      expect(due(last: now - 2 * hour), isTrue, reason: 'exactly the gap');
      expect(due(last: now - hour), isFalse, reason: 'synced an hour ago');
      expect(due(signedIn: false), isFalse);
      expect(
        due(authFailed: true),
        isFalse,
        reason: 'a dead login waits for the user',
      );
      expect(due(source: WearableSourceMode.whoop), isFalse);
      expect(due(source: WearableSourceMode.both), isTrue);
    },
  );

  test('foreground and background share one ingest lock', () {
    expect(GarminCloudSync.inFlight, isFalse);
    expect(GarminCloudSync.tryLock(), isTrue);
    expect(GarminCloudSync.inFlight, isTrue);
    expect(GarminCloudSync.tryLock(), isFalse, reason: 'second ingest refused');
    GarminCloudSync.unlock();
    expect(GarminCloudSync.tryLock(), isTrue);
    GarminCloudSync.unlock();
  });

  group('backgroundIfDue hands a pull to GarminPostSync', () {
    late int widgetRefreshes;
    late int pushChecks;
    late int koerperChecks;
    late int fetches;
    late bool due;
    final repo = _Repo();

    Future<GarminIngestResult?> run() => GarminCloudSync.backgroundIfDue(
      profile: const Profile(),
      engine: DerivationEngine(log: (_) {}, background: true),
      days: 2,
      budget: const Duration(seconds: 5),
    );

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      widgetRefreshes = 0;
      pushChecks = 0;
      koerperChecks = 0;
      fetches = 0;
      due = true;
      GarminPostSync.refreshWidget = (r) async {
        expect(r, same(repo));
        widgetRefreshes++;
      };
      GarminPostSync.notifyRecoveryReady = () async {
        pushChecks++;
        return true;
      };
      GarminPostSync.notifyKoerperRed = () async {
        koerperChecks++;
        return false;
      };
      GarminCloudSync.repoFor = (_) => repo;
      GarminCloudSync.debugDue = () async => due;
      GarminCloudSync.debugFetchDays = (_) async {
        fetches++;
        return const [];
      };
      GarminCloudSync.debugIngest = (_) async => const GarminIngestResult(
        daysWritten: 2,
        workoutsWritten: 0,
        monthsCovered: 0,
        yearsCovered: 0,
      );
    });
    tearDown(() {
      GarminPostSync.resetForTest();
      GarminCloudSync.debugDue = null;
      GarminCloudSync.debugFetchDays = null;
      GarminCloudSync.debugIngest = null;
      ResetGate.resetForTest();
    });

    test(
      'a pull that wrote days runs the widget refresh and the push',
      () async {
        final res = await run();
        expect(res?.daysWritten, 2);
        expect(widgetRefreshes, 1);
        expect(pushChecks, 1);
        expect(
          koerperChecks,
          1,
          reason: 'a background wake checks the Körper-Check red push too',
        );
      },
    );

    test('not due: skipped, no post-sync', () async {
      due = false;
      expect(await run(), isNull);
      expect(fetches, 0);
      expect(widgetRefreshes, 0);
      expect(pushChecks, 0);
      expect(koerperChecks, 0);
    });

    test('lock held by the foreground: skipped, no post-sync', () async {
      expect(GarminCloudSync.tryLock(), isTrue);
      try {
        expect(await run(), isNull);
      } finally {
        GarminCloudSync.unlock();
      }
      expect(fetches, 0);
      expect(widgetRefreshes + pushChecks, 0);
    });

    test('a reset running: skipped, no post-sync', () async {
      ResetGate.enter();
      try {
        expect(await run(), isNull);
      } finally {
        ResetGate.leave();
      }
      expect(fetches, 0);
      expect(widgetRefreshes + pushChecks, 0);
    });

    test('a reset during the fetch: nothing ingested, no post-sync', () async {
      var ingested = false;
      GarminCloudSync.debugFetchDays = (_) async {
        fetches++;
        ResetGate.enter();
        ResetGate.leave();
        return const [];
      };
      GarminCloudSync.debugIngest = (_) async {
        ingested = true;
        throw StateError('must not ingest');
      };
      expect(await run(), isNull);
      expect(fetches, 1);
      expect(ingested, isFalse);
      expect(widgetRefreshes + pushChecks, 0);
    });

    test('a pull past the budget keeps the lock and the work count until it '
        'ends, then writes nothing (PS-19)', () async {
      final release = Completer<void>();
      var ingested = false;
      GarminCloudSync.debugFetchDays = (_) async {
        fetches++;
        await release.future;
        return const [];
      };
      GarminCloudSync.debugIngest = (_) async {
        ingested = true;
        throw StateError('must not ingest a late pull');
      };
      var done = false;
      final wake = GarminCloudSync.backgroundIfDue(
        profile: const Profile(),
        engine: DerivationEngine(log: (_) {}, background: true),
        days: 2,
        budget: const Duration(milliseconds: 20),
      ).whenComplete(() => done = true);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fetches, 1);
      expect(done, isFalse, reason: 'the cut-off pull still runs');
      expect(
        GarminCloudSync.inFlight,
        isTrue,
        reason: 'no foreground sync may overlap the running pull',
      );
      expect(
        GarminIngest.ingestRunning,
        isTrue,
        reason: 'a reset must wait for the running pull',
      );
      release.complete();
      expect(await wake, isNull);
      expect(ingested, isFalse);
      expect(widgetRefreshes + pushChecks, 0);
      expect(GarminCloudSync.inFlight, isFalse);
      expect(GarminIngest.ingestRunning, isFalse);
    });

    test('a failed fetch: skipped, no post-sync, lock released', () async {
      GarminCloudSync.debugFetchDays = (_) async => throw StateError('net');
      expect(await run(), isNull);
      expect(widgetRefreshes + pushChecks, 0);
      expect(GarminCloudSync.inFlight, isFalse);
    });
  });
}
