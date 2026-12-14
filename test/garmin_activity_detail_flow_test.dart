// Garmin activity detail across syncs: what is fetched, stored, skipped and
// retried. SYNTHETIC fixtures only — made-up coordinates around lat 10/lng 20.
//
// The network half is modelled by the two seams the client really uses:
// `existingGarminActivityIds()` (the skip set handed to fetchRecentDays) and
// `GarminConnectClient.activityDetailFromResponse` (what a /details response
// turns into). `_sync` below mirrors fetchRecentDays' per-activity loop.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/derivation_engine.dart' show kAlgoVersion;
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/integrations/garmin_activity_detail.dart';
import 'package:openstrap_edge/integrations/garmin_connect.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _profile = Profile(ageYears: 30, weightKg: 70, heightCm: 175, sex: 'm');

Map<String, dynamic> _details(int startMs, {int rows = 30}) => {
  'metricDescriptors': [
    {'metricsIndex': 0, 'key': 'directTimestamp'},
    {'metricsIndex': 1, 'key': 'directLatitude'},
    {'metricsIndex': 2, 'key': 'directLongitude'},
    {'metricsIndex': 3, 'key': 'directSpeed'},
    {'metricsIndex': 4, 'key': 'directHeartRate'},
  ],
  'activityDetailMetrics': [
    for (var r = 0; r < rows; r++)
      {
        'metrics': [
          startMs + r * 60000,
          10.0 + r * 0.0001,
          20.0 + r * 0.0001,
          3.0,
          140 + r % 10,
        ],
      },
  ],
};

GarminDayInput _day(String date, String actId, int startMs) => GarminDayInput(
  date: date,
  restingHr: 55,
  workouts: [
    GarminWorkoutInput(
      id: actId,
      sport: 'running',
      startMs: startMs,
      endMs: startMs + 30 * 60000,
      hrSeries: [
        for (var s = 0; s < 1800; s += 5)
          GarminTimedValue(startMs + s * 1000, 150.0),
      ],
      avgHr: 150,
      maxHr: 165,
    ),
  ],
);

/// One sync: the client skips ids from [GarminIngest.existingGarminActivityIds],
/// asks [respond] for the others' /details, keeps what
/// [GarminConnectClient.activityDetailFromResponse] keeps, then ingests.
/// Returns the activity ids whose details were requested.
Future<List<String>> _sync(
  List<GarminDayInput> days,
  Object? Function(String actId) respond,
) async {
  final skip = await GarminIngest.existingGarminActivityIds();
  final requested = <String>[];
  final details = <String, GarminActivityDetail>{};
  for (final d in days) {
    for (final w in d.workouts) {
      final id = w.id!;
      if (skip.contains(id)) continue;
      requested.add(id);
      final kept = GarminConnectClient.activityDetailFromResponse(id, {
        'activityName': 'Synthetic run',
      }, respond(id));
      if (kept != null) details[id] = kept;
    }
  }
  await GarminIngest.ingestDays(
    days,
    profile: _profile,
    activityDetails: details,
  );
  return requested;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'openstrap_garmin_detail_flow_test.db';
    await LocalDb.close();
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
    final tmp = await Directory.systemTemp.createTemp('garmin-flow-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => tmp.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await tmp.delete(recursive: true);
    });
  });

  tearDownAll(() async {
    await LocalDb.close();
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
  });

  final start = DateTime(2026, 11, 10, 8).millisecondsSinceEpoch;
  final days = [_day('2026-11-10', '501', start)];

  test('first sync stores the detail, second sync skips it', () async {
    final first = await _sync(days, (_) => _details(start));
    expect(first, ['501']);
    final stored = await LocalDb.garminActivityDetail('garmin_501');
    expect(stored, isNotNull);
    expect(stored!.samples, hasLength(30));
    expect(await LocalDb.routePoints('garmin_501'), hasLength(30));

    final second = await _sync(days, (_) => fail('must not be requested'));
    expect(second, isEmpty);
  });

  test('a session synced before v64 is fetched exactly once', () async {
    // Old sync: workout written, no detail map at all (pre-v64 client).
    await GarminIngest.ingestDays(days, profile: _profile);
    expect(await LocalDb.session('garmin_501'), isNotNull);
    expect(await LocalDb.garminActivityDetail('garmin_501'), isNull);

    expect(await _sync(days, (_) => _details(start)), ['501']);
    expect(await LocalDb.garminActivityDetail('garmin_501'), isNotNull);
    expect(await _sync(days, (_) => fail('fetched twice')), isEmpty);
  });

  test('a failed or empty detail overwrites nothing and is retried', () async {
    // A failed request (null), then an empty payload: nothing stored, and
    // each following sync asks again.
    expect(await _sync(days, (_) => null), ['501']);
    expect(await LocalDb.garminActivityDetail('garmin_501'), isNull);
    expect(
      await _sync(days, (_) => <String, dynamic>{
        'metricDescriptors': [],
        'activityDetailMetrics': [],
      }),
      ['501'],
    );
    expect(await LocalDb.garminActivityDetail('garmin_501'), isNull);

    // Retry succeeds and is stored.
    expect(await _sync(days, (_) => _details(start)), ['501']);
    final good = await LocalDb.garminActivityDetail('garmin_501');
    expect(good!.samples, hasLength(30));

    // An empty detail reaching the DB directly replaces nothing either.
    await LocalDb.putGarminActivityDetail(
      'garmin_501',
      const GarminActivityDetail(activityId: '501'),
    );
    expect(
      (await LocalDb.garminActivityDetail('garmin_501'))!.samples,
      hasLength(30),
    );
    expect(await LocalDb.routePoints('garmin_501'), hasLength(30));
  });

  test('a band-measured day does not refetch its details every sync', () async {
    // The band measured this day: the import may not overwrite it, so its
    // workout is never written.
    await LocalDb.putDayResult(
      dayId: '2026-11-10',
      algoVersion: kAlgoVersion,
      payloadJson: jsonEncode({'date': '2026-11-10'}),
      windowJson: '{}',
      finalized: true,
      rhr: 50,
    );
    expect(await LocalDb.isMeasuredDay('2026-11-10'), isTrue);

    expect(await _sync(days, (_) => _details(start)), ['501']);
    expect(await LocalDb.session('garmin_501'), isNull);
    expect(await LocalDb.garminActivityDetail('garmin_501'), isNull);
    expect(await _sync(days, (_) => fail('refetched')), isEmpty);

    // A failed fetch on such a day is still retried.
    final other = [_day('2026-11-10', '502', start + 3600000)];
    expect(await _sync(other, (_) => null), ['502']);
    expect(await _sync(other, (_) => _details(start)), ['502']);
    expect(await _sync(other, (_) => fail('refetched')), isEmpty);

    // Clearing the Garmin history forgets the list.
    await GarminIngest.clearHistory();
    expect(await GarminIngest.existingGarminActivityIds(), isEmpty);
  });
}
