// Review P1-3 / P1-4: Trends reads the same values the detail charts and the
// ring serve.
//  - a day whose `metric_method.class` is `estimated` / `unavailable` is not
//    a measured point (getChart drops it via `metricNotOursDates`);
//  - today's readiness is the frozen morning pin, or absent while the night
//    is held back — never the raw `metric_series` row a later derive rewrote.

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/ui2/screens/trends/trends_source.dart';

void main() {
  final today = todayLabel();
  final yesterday = dayLabelBefore(today, 1)!;
  final twoAgo = dayLabelBefore(today, 2)!;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'trends_source_served_values_test.db';
    await databaseFactory.deleteDatabase(
      p.join(await databaseFactory.getDatabasesPath(), LocalDb.dbName),
    );
  });

  tearDownAll(() async {
    await LocalDb.close();
    await databaseFactory.deleteDatabase(
      p.join(await databaseFactory.getDatabasesPath(), LocalDb.dbName),
    );
  });

  setUp(() async {
    final db = await LocalDb.instance;
    await db.delete('metric_series');
    await db.delete('metric_method');
    for (final (date, key, value) in [
      (twoAgo, 'readiness', 61.0),
      (yesterday, 'readiness', 55.0),
      (today, 'readiness', 69.0),
      (yesterday, 'rmssd', 48.0),
      (twoAgo, 'rmssd', 51.0),
    ]) {
      await db.insert('metric_series', {'date': date, 'key': key, 'value': value});
    }
  });

  Future<({String day, int? pin, bool held})> Function() serve(
          {int? pin, bool held = false}) =>
      () async => (day: today, pin: pin, held: held);

  test('estimated and unavailable days are not Trends points (P1-3)', () async {
    final db = await LocalDb.instance;
    await db.insert('metric_method', {
      'date': yesterday,
      'key': 'readiness',
      'method': 'provisional',
      'family': 'readiness',
      'class': 'estimated',
    });
    await db.insert('metric_method', {
      'date': twoAgo,
      'key': 'rmssd',
      'method': 'none',
      'family': 'hrv',
      'class': 'unavailable',
    });
    final data =
        await LocalTrendsSource(readinessToday: serve()).load(today);
    expect(data.values['readiness']!.containsKey(yesterday), isFalse);
    expect(data.values['readiness']![twoAgo], 61.0);
    expect(data.values['rmssd']!.containsKey(twoAgo), isFalse);
    expect(data.values['rmssd']![yesterday], 48.0);
  });

  test("today's readiness is the ring's frozen pin, not the re-derived row (P1-4)",
      () async {
    final data =
        await LocalTrendsSource(readinessToday: serve(pin: 74)).load(today);
    expect(data.values['readiness']![today], 74.0);
  });

  test('a held-back night leaves today out of Trends (P1-4)', () async {
    final data =
        await LocalTrendsSource(readinessToday: serve(held: true)).load(today);
    expect(data.values['readiness']!.containsKey(today), isFalse);
    expect(data.values['readiness']![twoAgo], 61.0);
  });

  test('the production rule reads the stored pin', () async {
    final wake = DateTime.now().subtract(const Duration(hours: 13));
    await LocalDb.setFrozenHeadline(today, 74,
        wakeSec: wake.millisecondsSinceEpoch ~/ 1000);
    final pin = await LocalDb.headlinePinFor(today);
    final data = await const LocalTrendsSource().load(today);
    // The pin is trusted only for a daytime wake (kMinPinWakeHour); whatever
    // the clock, Trends shows exactly what the ring's rule serves.
    expect(data.values['readiness']![today], pin?.toDouble() ?? 69.0);
  });
}
