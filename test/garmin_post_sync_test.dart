// Pure Garmin mode (no band): a Garmin Connect sync never runs the derive pass
// that refreshes the widget and asks for the "recovery ready" push, so neither
// happened after a Garmin sync. GarminPostSync is the hook every Garmin ingest
// (foreground, pull-to-refresh, app start/resume, background wake) now ends in.
//
// The push half runs the real maybeNotifyRecoveryReady against a throwaway
// database, with the OS notification sink faked (RecoverySink); the widget
// half is a fake WidgetService.refresh.

import 'package:flutter_test/flutter_test.dart';

import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/local_repository.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart'
    show GarminIngestResult;
import 'package:openstrap_edge/notify/notification_center.dart';
import 'package:openstrap_edge/state/app_state.dart';
import 'package:openstrap_edge/state/koerper_alert.dart';
import 'package:openstrap_edge/sync/garmin_post_sync.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_view_data.dart'
    show koerperPushKey;

import 'support/app_state_derive_harness.dart';

const _db = 'openstrap_garmin_post_sync.db';

GarminIngestResult _res({
  int days = 1,
  int workouts = 0,
  bool cancelled = false,
}) => GarminIngestResult(
  daysWritten: days,
  workoutsWritten: workouts,
  monthsCovered: 0,
  yearsCovered: 0,
  cancelled: cancelled,
);

/// Today's Garmin Connect day as GarminIngest writes it: a closed night that
/// ended [wokeAgo] ago, and the watch's own data edge stamped on the row.
Future<void> _putGarminToday({
  Duration wokeAgo = const Duration(hours: 3),
  bool stampEdge = true,
}) {
  final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final offsetMs = (nowSec - wokeAgo.inSeconds) * 1000;
  final edge = stampEdge ? ',"data_edge_sec":$nowSec' : '';
  return putTodayReadiness(
    payloadJson:
        '{"device_family":"garmin","imported":true$edge,'
        '"sleep":{"window":{"value":{"offset_ms":$offsetMs}}}}',
  );
}

/// A night's stored Körper-Check light, as GarminIngest writes it
/// (green 0, yellow 1, red 2, learning -2, no data -1).
Future<void> _putLight(String date, double v) async {
  final db = await LocalDb.instance;
  await db.delete('metric_series',
      where: 'date = ? AND key = ?', whereArgs: [date, 'koerper_light']);
  await db.insert(
      'metric_series', {'date': date, 'key': 'koerper_light', 'value': v});
}

String _daysAgo(int n, [DateTime? from]) {
  final t = from ?? DateTime.now();
  return dayLabelOf(DateTime(t.year, t.month, t.day - n));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => deriveDbSetUp(_db));
  tearDownAll(() => deriveDbTearDown(_db));
  setUp(() async {
    await deriveDbReset();
    await (await LocalDb.instance).delete('metric_series');
  });
  tearDown(GarminPostSync.resetForTest);

  group('hook wiring (fake widget + fake push)', () {
    late List<LocalRepository?> widgetRefreshes;
    late int pushChecks;
    late int koerperChecks;
    setUp(() {
      widgetRefreshes = [];
      pushChecks = 0;
      koerperChecks = 0;
      GarminPostSync.refreshWidget = (repo) async => widgetRefreshes.add(repo);
      GarminPostSync.notifyRecoveryReady = () async {
        pushChecks++;
        return true;
      };
      GarminPostSync.notifyKoerperRed = () async {
        koerperChecks++;
        return false;
      };
    });

    test(
      'a sync that wrote days refreshes the widget and checks the push',
      () async {
        final repo = RescoreRepo();
        await GarminPostSync.afterSync(_res(days: 3), repo: repo);
        expect(widgetRefreshes, [same(repo)]);
        expect(pushChecks, 1);
        expect(koerperChecks, 1, reason: 'the Körper-Check push is checked');
      },
    );

    test('a sync that only wrote a workout still refreshes', () async {
      await GarminPostSync.afterSync(_res(days: 0, workouts: 1), repo: null);
      expect(widgetRefreshes, hasLength(1));
    });

    test('no new data: no widget refresh, no push', () async {
      await GarminPostSync.afterSync(_res(days: 0), repo: null);
      await GarminPostSync.afterSync(_res(cancelled: true), repo: null);
      expect(widgetRefreshes, isEmpty);
      expect(pushChecks, 0);
      expect(koerperChecks, 0);
    });

    test('a re-projection (readiness mode changed) refreshes the widget, '
        'no push', () async {
      await GarminPostSync.afterSync(_res(), repo: null, notify: false);
      expect(widgetRefreshes, hasLength(1));
      expect(pushChecks, 0);
      expect(koerperChecks, 0);
    });

    test('a failing widget refresh does not stop the push or throw', () async {
      GarminPostSync.refreshWidget = (_) async => throw StateError('no group');
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(pushChecks, 1);
    });

    test('a failing recovery push does not stop the Körper-Check push',
        () async {
      GarminPostSync.notifyRecoveryReady = () async => throw StateError('x');
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(koerperChecks, 1);
    });
  });

  group('recovery push (real guard, fake OS sink)', () {
    late RecoverySink sink;
    late int widgetRefreshes;
    setUp(() {
      sink = RecoverySink();
      addTearDown(sink.restore);
      widgetRefreshes = 0;
      GarminPostSync.refreshWidget = (_) async => widgetRefreshes++;
    });

    test('a Garmin night that landed fires the push once', () async {
      await _putGarminToday();
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(sink.shown, [sink.todayKey]);
      expect(widgetRefreshes, 1);
    });

    test('a Garmin sync never asks for notification permission', () async {
      final prompts = <bool>[];
      NotificationCenter.instance.presentSink =
          (e, {bool allowPermissionPrompt = true}) async {
            prompts.add(allowPermissionPrompt);
            return true;
          };
      await _putGarminToday();
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(prompts, [false]);
    });

    test('a second sync the same morning does not push again', () async {
      await _putGarminToday();
      await GarminPostSync.afterSync(_res(), repo: null);
      await GarminPostSync.afterSync(_res(days: 2), repo: null);
      expect(sink.shown, hasLength(1));
      expect(widgetRefreshes, 2, reason: 'the widget still follows new data');
    });

    test('no new data: no push even with a settled night on disk', () async {
      await _putGarminToday();
      await GarminPostSync.afterSync(_res(days: 0), repo: null);
      expect(sink.shown, isEmpty);
    });

    test('no recovery computed: no push', () async {
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(sink.shown, isEmpty);
    });

    test(
      'the Garmin row\'s own data edge settles the night (no band edge)',
      () async {
        // Before the fix the gate read only the band/paired-wearable edge,
        // which is 0 in pure Garmin mode: the night "settled" only through
        // the 12 h give-up, so the morning push never came.
        await _putGarminToday(stampEdge: false);
        await GarminPostSync.afterSync(_res(), repo: null);
        expect(sink.shown, isEmpty, reason: 'no edge: held, as before');

        await deriveDbReset();
        sink.restore();
        sink = RecoverySink();
        await _putGarminToday();
        await GarminPostSync.afterSync(_res(), repo: null);
        expect(sink.shown, [sink.todayKey]);
      },
    );

    test('band and Garmin both active: the band\'s pass and a Garmin sync '
        'the same morning present it once', () async {
      await _putGarminToday();
      final app = AppState.forTesting();
      addTearDown(() async {
        app.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      app.debugDeriveRun = deriveHook();
      await app.debugAfterDrain();
      await until(() => sink.shown.isNotEmpty, what: 'band pass announced');
      await GarminPostSync.afterSync(_res(), repo: null);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(sink.shown, hasLength(1));
    });
  });

  group('Körper-Check red push (real store, fake OS sink)', () {
    late RecoverySink sink;
    setUp(() {
      sink = RecoverySink();
      addTearDown(sink.restore);
      GarminPostSync.refreshWidget = (_) async {};
      GarminPostSync.notifyRecoveryReady = () async => false;
    });

    List<String> koerperShown() =>
        [for (final k in sink.shown) if (k.startsWith('koerper_check_red:')) k];

    test('a night that turns red fires once, without a permission prompt',
        () async {
      final prompts = <bool>[];
      NotificationCenter.instance.presentSink =
          (e, {bool allowPermissionPrompt = true}) async {
            prompts.add(allowPermissionPrompt);
            sink.shown.add(e.dedupeKey);
            return true;
          };
      await _putLight(_daysAgo(1), 0);
      await _putLight(_daysAgo(0), 2);
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(koerperShown(), [koerperPushKey(_daysAgo(0))]);
      expect(prompts, [false]);
    });

    test('a re-sync of the same night does not fire again', () async {
      await _putLight(_daysAgo(1), 0);
      await _putLight(_daysAgo(0), 2);
      await GarminPostSync.afterSync(_res(), repo: null);
      await GarminPostSync.afterSync(_res(days: 2), repo: null);
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(koerperShown(), hasLength(1));
    });

    test('yellow never fires', () async {
      await _putLight(_daysAgo(1), 0);
      await _putLight(_daysAgo(0), 1);
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(koerperShown(), isEmpty);
    });

    test('red after red stays silent; learning and no data never fire',
        () async {
      await _putLight(_daysAgo(2), 2);
      await _putLight(_daysAgo(1), -1); // a night without measurements
      await _putLight(_daysAgo(0), 2);
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(koerperShown(), isEmpty, reason: 'still red, no new change');

      await (await LocalDb.instance).delete('metric_series');
      await _putLight(_daysAgo(0), -2);
      await GarminPostSync.afterSync(_res(), repo: null);
      await _putLight(_daysAgo(0), -1);
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(koerperShown(), isEmpty);
    });

    test('green → red → yellow → red on different days fires twice', () async {
      final today = DateTime.now();
      final nights = [(3, 0.0), (2, 2.0), (1, 1.0), (0, 2.0)];
      for (final (ago, light) in nights) {
        final date = _daysAgo(ago, today);
        await _putLight(date, light);
        final morning = DateTime.parse(date).add(const Duration(hours: 8));
        // Each morning is synced twice, as a re-sync would.
        for (var i = 0; i < 2; i++) {
          await maybeNotifyKoerperRed(now: morning);
        }
      }
      expect(koerperShown(), [
        koerperPushKey(_daysAgo(2, today)),
        koerperPushKey(_daysAgo(0, today)),
      ]);
    });

    test('an old red night (an imported export) is never announced',
        () async {
      await _putLight(_daysAgo(11), 0);
      await _putLight(_daysAgo(10), 2);
      await GarminPostSync.afterSync(_res(), repo: null);
      expect(koerperShown(), isEmpty);
    });

    test('the stored encoding maps back to the light', () {
      expect(koerperLightFromStored(-2)?.name, 'learning');
      expect(koerperLightFromStored(-1)?.name, 'noData');
      expect(koerperLightFromStored(0)?.name, 'green');
      expect(koerperLightFromStored(1)?.name, 'yellow');
      expect(koerperLightFromStored(2)?.name, 'red');
      expect(koerperLightFromStored(7), isNull);
    });
  });
}
