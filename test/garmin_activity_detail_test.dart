// Garmin activity detail: parser (pure) and persistence (sqflite ffi).
// SYNTHETIC fixtures only — made-up coordinates around lat 10 / lng 20.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/integrations/garmin_activity_detail.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _t0 = 1700000000000;

/// Descriptors deliberately out of index order and shuffled in the list.
Map<String, dynamic> _outdoor({int rows = 5, bool withCoords = true}) {
  final keys = <String>[
    'directHeartRate',
    'directTimestamp',
    if (withCoords) 'directLongitude',
    'directSpeed',
    'directRunCadence',
    if (withCoords) 'directLatitude',
    'directElevation',
  ];
  final descs = [
    for (var i = 0; i < keys.length; i++)
      {'metricsIndex': i, 'key': keys[i]},
  ].reversed.toList();
  final metrics = <Map<String, dynamic>>[];
  for (var r = 0; r < rows; r++) {
    final v = <String, Object?>{
      'directHeartRate': 120 + r,
      'directTimestamp': _t0 + r * 1000,
      'directLongitude': 20.0 + r * 0.0001,
      'directSpeed': 2.5 + r * 0.1,
      'directRunCadence': 80 + r,
      'directLatitude': 10.0 + r * 0.0001,
      'directElevation': 100.0 + r,
    };
    metrics.add({
      'metrics': [for (final k in keys) v[k]],
    });
  }
  return {'metricDescriptors': descs, 'activityDetailMetrics': metrics};
}

Map<String, dynamic> _polyline(int n, {int stepMs = 1000}) => {
  'geoPolylineDTO': {
    'polyline': [
      for (var i = 0; i < n; i++)
        {
          'time': _t0 + i * stepMs,
          'lat': 10.0 + i * 0.0001,
          'lon': 20.0 + i * 0.0001,
          'altitude': 50.0 + i,
          'speed': 3.0,
        },
    ],
  },
};

void main() {
  group('parser', () {
    test('outdoor payload with shuffled descriptors', () {
      final d = GarminActivityDetail.fromGarmin(
        activityId: '42',
        details: _outdoor(),
      );
      expect(d.samples, hasLength(5));
      final s = d.samples.first;
      expect(s.tsMs, _t0);
      expect(s.lat, 10.0);
      expect(s.lng, 20.0);
      expect(s.speedMps, 2.5);
      expect(s.elevationM, 100.0);
      // Single-foot run cadence is doubled to Garmin Connect's steps/min.
      expect(s.cadence, 160);
      expect(s.hr, 120);
      expect(s.paceSecPerKm, closeTo(1000 / 2.5, 1e-9));
      expect(d.hasGps, isTrue);
      expect(d.hasPace && d.hasElevation && d.hasHr && d.hasCadence, isTrue);
    });

    test('run cadence prefers directDoubleCadence over directRunCadence', () {
      Map<String, dynamic> payload(List<Object?> dbl) => {
        'metricDescriptors': [
          {'metricsIndex': 0, 'key': 'directTimestamp'},
          {'metricsIndex': 1, 'key': 'directRunCadence'},
          {'metricsIndex': 2, 'key': 'directDoubleCadence'},
        ],
        'activityDetailMetrics': [
          for (var r = 0; r < dbl.length; r++)
            {
              'metrics': [_t0 + r * 1000, 85.0, dbl[r]],
            },
        ],
      };
      final both = GarminActivityDetail.fromGarmin(
        activityId: '7',
        details: payload([171.0, 172.0]),
      );
      expect([for (final s in both.samples) s.cadence], [171.0, 172.0]);
      // A row whose double cadence is missing falls back to 2 × run cadence.
      final gap = GarminActivityDetail.fromGarmin(
        activityId: '7',
        details: payload([171.0, null]),
      );
      expect([for (final s in gap.samples) s.cadence], [171.0, 170.0]);
    });

    test('bike cadence is kept as rpm', () {
      final d = GarminActivityDetail.fromGarmin(
        activityId: '8',
        details: {
          'metricDescriptors': [
            {'metricsIndex': 0, 'key': 'directTimestamp'},
            {'metricsIndex': 1, 'key': 'directBikeCadence'},
          ],
          'activityDetailMetrics': [
            {
              'metrics': [_t0, 90.0],
            },
          ],
        },
      );
      expect(d.samples.single.cadence, 90.0);
    });

    test('pace is null below the moving threshold', () {
      const slow = GarminActivitySample(tsMs: _t0, speedMps: 0.4);
      const none = GarminActivitySample(tsMs: _t0);
      expect(slow.paceSecPerKm, isNull);
      expect(none.paceSecPerKm, isNull);
    });

    test('indoor payload: no GPS, HR and cadence present', () {
      final d = GarminActivityDetail.fromGarmin(
        activityId: '1',
        details: _outdoor(withCoords: false),
      );
      expect(d.hasGps, isFalse);
      expect(d.samples.every((s) => s.lat == null && s.lng == null), isTrue);
      expect(d.hasHr, isTrue);
      expect(d.hasCadence, isTrue);
    });

    test('polyline-only fallback', () {
      final d = GarminActivityDetail.fromGarmin(
        activityId: '1',
        details: _polyline(4),
      );
      expect(d.samples, hasLength(4));
      expect(d.hasGps, isTrue);
      expect(d.samples.first.elevationM, 50.0);
      expect(d.samples.first.hr, isNull);
    });

    test('polyline positions merge into metrics without coordinates', () {
      final det = {..._outdoor(withCoords: false), ..._polyline(5)};
      final d = GarminActivityDetail.fromGarmin(activityId: '1', details: det);
      expect(d.samples, hasLength(5));
      expect(d.hasGps, isTrue);
      expect(d.samples[2].lat, closeTo(10.0002, 1e-9));
      expect(d.samples[2].hr, 122);
      // The metric elevation wins over the polyline altitude.
      expect(d.samples[2].elevationM, 102.0);
    });

    test('downsampling 5000 rows keeps exactly 1000, ends, order', () {
      final d = GarminActivityDetail.fromGarmin(
        activityId: '1',
        details: _outdoor(rows: 5000),
      );
      expect(d.samples, hasLength(kGarminDetailMaxPoints));
      expect(d.samples.first.tsMs, _t0);
      expect(d.samples.last.tsMs, _t0 + 4999 * 1000);
      for (var i = 1; i < d.samples.length; i++) {
        expect(d.samples[i].tsMs, greaterThan(d.samples[i - 1].tsMs));
      }
    });

    test('list fields mapped; missing fields stay null, never 0', () {
      final full = GarminActivityDetail.fromGarmin(
        activityId: '7',
        listItem: {
          'activityName': 'Synthetic run',
          'elevationGain': 123.4,
          'averageSpeed': 3.2,
          'aerobicTrainingEffect': 3.1,
          'anaerobicTrainingEffect': 1.2,
          'vO2MaxValue': 52,
        },
      );
      expect(full.name, 'Synthetic run');
      expect(full.elevationGainM, 123.4);
      expect(full.avgSpeedMps, 3.2);
      expect(full.avgPaceSecPerKm, closeTo(312.5, 1e-9));
      expect(full.aerobicTrainingEffect, 3.1);
      expect(full.anaerobicTrainingEffect, 1.2);
      expect(full.vo2max, 52);
      expect(full.samples, isEmpty);

      final empty = GarminActivityDetail.fromGarmin(
        activityId: '7',
        listItem: const {},
      );
      expect(empty.name, isNull);
      expect(empty.elevationGainM, isNull);
      expect(empty.avgSpeedMps, isNull);
      expect(empty.avgPaceSecPerKm, isNull);
      expect(empty.aerobicTrainingEffect, isNull);
      expect(empty.anaerobicTrainingEffect, isNull);
      expect(empty.vo2max, isNull);
      expect(empty.hasGps, isFalse);
    });

    test('invalid values are dropped', () {
      final det = {
        'metricDescriptors': [
          {'metricsIndex': 0, 'key': 'directTimestamp'},
          {'metricsIndex': 1, 'key': 'directHeartRate'},
          {'metricsIndex': 2, 'key': 'directLatitude'},
          {'metricsIndex': 3, 'key': 'directLongitude'},
        ],
        'activityDetailMetrics': [
          {
            'metrics': [_t0, 0, 0.0, 0.0],
          },
          {
            'metrics': [_t0 + 1000, 300, 95.0, 20.0],
          },
          {
            'metrics': [null, 120, 10.0, 20.0],
          },
        ],
      };
      final d = GarminActivityDetail.fromGarmin(activityId: '1', details: det);
      expect(d.samples, hasLength(2)); // row without timestamp dropped
      expect(d.samples.every((s) => s.hr == null), isTrue);
      expect(d.samples.every((s) => !s.hasPosition), isTrue);
      expect(d.hasGps, isFalse);
    });

    test('toJson/fromJson round-trip', () {
      final d = GarminActivityDetail.fromGarmin(
        activityId: '99',
        listItem: {'activityName': 'Synthetic', 'averageSpeed': 2.0},
        details: _outdoor(),
      );
      final back = GarminActivityDetail.fromJson(
        jsonDecode(jsonEncode(d.toJson())),
      )!;
      expect(back.activityId, '99');
      expect(back.name, 'Synthetic');
      expect(back.avgSpeedMps, 2.0);
      expect(back.vo2max, isNull);
      expect(back.samples, hasLength(d.samples.length));
      for (var i = 0; i < d.samples.length; i++) {
        expect(back.samples[i].toJson(), d.samples[i].toJson());
      }
      expect(GarminActivityDetail.fromJson('garbage'), isNull);
      expect(GarminActivityDetail.fromJson({'samples': []}), isNull);
    });
  });

  group('persistence', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDb.dbName = 'openstrap_garmin_activity_detail_test.db';
      final dir = await databaseFactory.getDatabasesPath();
      await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
    });

    tearDownAll(() async {
      await LocalDb.close();
      final dir = await databaseFactory.getDatabasesPath();
      await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
    });

    test('put/get round-trip and route rows from GPS samples', () async {
      const sid = 'garmin_123';
      expect(await LocalDb.garminActivityDetail(sid), isNull);
      final d = GarminActivityDetail.fromGarmin(
        activityId: '123',
        listItem: {'activityName': 'Synthetic run'},
        details: _outdoor(),
      );
      await LocalDb.putGarminActivityDetail(sid, d);
      final back = await LocalDb.garminActivityDetail(sid);
      expect(back, isNotNull);
      expect(back!.name, 'Synthetic run');
      expect(back.samples, hasLength(5));

      var route = await LocalDb.routePoints(sid);
      expect(route, hasLength(5));
      expect(route.first['seq'], 0);
      expect(route.first['lat'], 10.0);
      expect(route.first['alt'], 100.0);
      expect(route.first['speed'], 2.5);
      expect(route.first['accuracy'], isNull);

      // Replacing with a shorter track rewrites, never appends.
      await LocalDb.putGarminActivityDetail(
        sid,
        GarminActivityDetail.fromGarmin(
          activityId: '123',
          details: _outdoor(rows: 3),
        ),
      );
      route = await LocalDb.routePoints(sid);
      expect(route, hasLength(3));

      // An indoor detail leaves the route alone.
      await LocalDb.putGarminActivityDetail(
        'garmin_indoor',
        GarminActivityDetail.fromGarmin(
          activityId: 'indoor',
          details: _outdoor(withCoords: false),
        ),
      );
      expect(await LocalDb.routePoints('garmin_indoor'), isEmpty);
      expect(await LocalDb.garminActivityDetail('garmin_indoor'), isNotNull);
    });

    test('garbage JSON reads as null', () async {
      final db = await LocalDb.instance;
      await db.insert('garmin_activity_detail', {
        'session_id': 'garmin_bad',
        'activity_id': 'bad',
        'detail_json': '{not json',
        'updated_at': 1,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      expect(await LocalDb.garminActivityDetail('garmin_bad'), isNull);
    });

    test('deleteSession removes the detail', () async {
      await LocalDb.deleteSession('garmin_123');
      expect(await LocalDb.garminActivityDetail('garmin_123'), isNull);
      expect(await LocalDb.routePoints('garmin_123'), isEmpty);
    });

    test('schema is at v64 and reopening is idempotent', () async {
      expect(LocalDb.schemaVersion, 64);
      await LocalDb.close();
      final db = await LocalDb.instance;
      final t = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' "
        "AND name='garmin_activity_detail'",
      );
      expect(t, hasLength(1));
      expect(await LocalDb.garminActivityDetail('garmin_indoor'), isNotNull);
    });
  });
}
