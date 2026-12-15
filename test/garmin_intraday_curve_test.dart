// PS-17 (app half): Garmin's intraday Body Battery and stress curves.
//
//  * `dailyStress` is fetched for today and yesterday only, however long the
//    sync window; a failed or missing response never fails the day or sync.
//  * A reset that lands during that request stops the fetch: nothing is
//    returned, so nothing is written.
//  * The curves survive the local day cache and reach the day payload the
//    Today card reads; a later sync without a curve keeps the cached one.
//  * The Body Battery card draws the curve with its gaps as breaks, the
//    stress lane, "as of", and a VoiceOver summary in en and de; without a
//    curve it stays as it was.
//
// Synthetic tokens, days and curves only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/integrations/garmin_connect.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/screens/garmin_today_cards.dart';
import 'package:openstrap_edge/ui2/ui2.dart' show buildTheme;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _tokens = GarminTokens(
  diToken: 'synthetic_access',
  diRefreshToken: 'synthetic_refresh',
  diClientId: 'SYNTHETIC_CID',
  displayName: 'synthetic_user',
);

String _fmt(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// A synthetic `dailyStress` payload: 3-min samples from local midnight of
/// [date], positional columns, with an off-wrist stretch (`-1`) in stress.
Map<String, dynamic> _dailyStress(String date, {int samples = 40}) {
  final parts = date.split('-').map(int.parse).toList();
  final start = DateTime(parts[0], parts[1], parts[2]).millisecondsSinceEpoch;
  const step = 3 * 60 * 1000;
  return {
    'calendarDate': date,
    'bodyBatteryValuesArray': [
      for (var i = 0; i < samples; i++)
        [start + i * step, 'MEASURED', 80 - i ~/ 4, 2.0],
    ],
    'stressValuesArray': [
      for (var i = 0; i < samples; i++) [start + i * step, i < 5 ? -1 : 25],
    ],
  };
}

/// Answers every endpoint with a small synthetic day; [dailyStress] decides
/// the `dailyStress` answer per date.
MockClient _garmin(
  List<String> paths,
  Future<http.Response> Function(String date) dailyStress,
) =>
    MockClient((req) async {
      final path = req.url.path;
      paths.add(path);
      if (path.endsWith('/socialProfile')) {
        return http.Response(jsonEncode({'displayName': 'synthetic_user'}), 200);
      }
      if (path.contains('/activities/search/activities')) {
        return http.Response('[]', 200);
      }
      if (path.contains('/usersummary/daily/')) {
        return http.Response(
          jsonEncode({'restingHeartRate': 52, 'totalSteps': 9000}),
          200,
        );
      }
      if (path.contains('/wellness/dailyStress/')) {
        return dailyStress(path.split('/').last);
      }
      return http.Response('', 404);
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('dailyStress fetch', () {
    test('only today and yesterday, however long the window', () async {
      final paths = <String>[];
      final client = GarminConnectClient.forTest(
        _garmin(paths, (d) async => http.Response(jsonEncode(_dailyStress(d)), 200)),
        initialTokens: _tokens,
      );
      final res = await client.fetchRecentDays(days: 5);

      final now = DateTime.now();
      final today = _fmt(DateTime(now.year, now.month, now.day));
      final yesterday = _fmt(DateTime(now.year, now.month, now.day - 1));
      final asked = [
        for (final path in paths)
          if (path.contains('/dailyStress/')) path.split('/').last,
      ];
      expect(asked, [yesterday, today]);
      expect(res.days, hasLength(5));
      for (final d in res.days) {
        final expectCurve = d.date == today || d.date == yesterday;
        expect(d.intraday != null, expectCurve, reason: d.date);
      }
      final t = res.days.firstWhere((d) => d.date == today).intraday!;
      // 40 samples at 3 min = 2 h = 8 buckets of 15 min.
      expect(t.bodyBattery, hasLength(8));
      expect(t.stressUnmeasuredCount, 5);
      expect(res.diagnostics.partialErrors.where((e) => e.contains('daily_stress')),
          isEmpty);
    });

    test('a failed or missing response fails neither the day nor the sync',
        () async {
      for (final answer in <Future<http.Response> Function()>[
        () async => http.Response('Internal Server Error', 500),
        () async => http.Response('', 404),
        () async => http.Response('not json', 200),
        () async => throw TimeoutException('slow'),
      ]) {
        final client = GarminConnectClient.forTest(
          _garmin([], (_) => answer()),
          initialTokens: _tokens,
        );
        final res = await client.fetchRecentDays(days: 3);
        expect(res.days, hasLength(3));
        expect(res.days.every((d) => d.intraday == null), isTrue);
        expect(res.days.every((d) => d.steps == 9000), isTrue);
      }
    });

    test('a 429 aborts the fetch like on every other endpoint', () async {
      final client = GarminConnectClient.forTest(
        _garmin([], (_) async => http.Response('', 429)),
        initialTokens: _tokens,
      );
      await expectLater(
        client.fetchRecentDays(days: 3),
        throwsA(isA<GarminAuthException>()
            .having((e) => e.isRateLimit, 'isRateLimit', isTrue)),
      );
    });

    test('a payload for another calendar day is not attached', () async {
      final client = GarminConnectClient.forTest(
        _garmin([], (_) async =>
            http.Response(jsonEncode(_dailyStress('2001-01-01')), 200)),
        initialTokens: _tokens,
      );
      final res = await client.fetchRecentDays(days: 2);
      expect(res.days.every((d) => d.intraday == null), isTrue);
    });

    test('a reset during the request stops the fetch: nothing comes back to '
        'be written', () async {
      var stop = false;
      final arrived = Completer<void>();
      final release = Completer<http.Response>();
      final client = GarminConnectClient.forTest(
        _garmin([], (d) {
          if (!arrived.isCompleted) arrived.complete();
          return release.future;
        }),
        initialTokens: _tokens,
      );
      final fetch = client.fetchRecentDays(days: 3, shouldStop: () => stop);
      await arrived.future;
      stop = true;
      release.complete(http.Response(jsonEncode(_dailyStress('2001-01-01')), 200));
      await expectLater(fetch, throwsA(isA<GarminAuthException>()));
    });
  });

  group('day cache and payload', () {
    late Directory docs;
    late String dbDir;
    const profile = Profile(ageYears: 30, weightKg: 75, heightCm: 180, sex: 'm');

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      LocalDb.dbName = 'garmin_intraday_curve_test.db';
      dbDir = await databaseFactory.getDatabasesPath();
      await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
      docs = await Directory.systemTemp.createTemp('garmin-intraday-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => docs.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await LocalDb.close();
        await databaseFactory.deleteDatabase(p.join(dbDir, LocalDb.dbName));
        await docs.delete(recursive: true);
      });
    });

    GarminDayInput day(String date, {bool curve = true, int samples = 40}) {
      final start = DateTime.parse('${date}T00:00:00Z').millisecondsSinceEpoch;
      return GarminDayInput.fromGarminConnectJson(
        date: date,
        summary: {'restingHeartRate': 52, 'bodyBatteryHighestValue': 80},
        dailyStress: curve ? _dailyStress(date, samples: samples) : null,
      ).withHr(start);
    }

    test('the curves round-trip through the cache and reach the payload',
        () async {
      const d = '2026-11-03';
      await GarminIngest.ingestDays(
        [day('2026-11-01', curve: false), day('2026-11-02'), day(d)],
        profile: profile,
        mergeWithLocalCache: true,
      );
      final cacheFile = File(p.join(docs.path, 'garmin_day_history_cache.json'));
      final rows = (jsonDecode(await cacheFile.readAsString()) as List)
          .cast<Map<String, dynamic>>();
      final byDate = {for (final r in rows) r['date']: r};
      expect(byDate['2026-11-01']!.containsKey('intraday'), isFalse,
          reason: 'only days that have a curve carry one');
      final cached = GarminIntraday.fromJson(byDate[d]!['intraday'] as Map)!;
      expect(cached.bodyBattery, day(d).intraday!.bodyBattery);
      expect(cached.stress, day(d).intraday!.stress);
      expect(cached.stressUnmeasuredCount, 5);
      // Size: at most one point per 15 min and curve.
      expect((byDate[d]!['intraday']['body_battery'] as List).length,
          lessThanOrEqualTo(96));

      // A later sync of the day without a curve keeps the cached one, and
      // rebuilding from the cache alone brings it back to the payload.
      await GarminIngest.ingestDays([day(d, curve: false)],
          profile: profile, mergeWithLocalCache: true);
      final db = await LocalDb.instance;
      await db.delete('day_result', where: 'day_id = ?', whereArgs: [d]);
      await GarminIngest.reprojectCachedDays(profile: profile);

      final t = await GarminTodayData.load(d);
      final want = day(d).intraday!;
      expect(t.bodyBattery.curve, [
        for (final pt in want.bodyBattery) (pt.tMs ~/ 1000, pt.level.toDouble()),
      ]);
      expect(t.bodyBattery.stressCurve, hasLength(want.stress.length));
      expect(t.bodyBattery.current, want.bodyBattery.last.level);
    });

    test('a later, longer curve replaces a shorter cached one', () async {
      const d = '2026-11-03';
      await GarminIngest.ingestDays([day(d, samples: 20)],
          profile: profile, mergeWithLocalCache: true);
      await GarminIngest.ingestDays([day(d, samples: 60)],
          profile: profile, mergeWithLocalCache: true);
      final t = await GarminTodayData.load(d);
      expect(t.bodyBattery.curve.length,
          day(d, samples: 60).intraday!.bodyBattery.length);
    });
  });

  group('BodyBatteryCard with the intraday curve', () {
    // 09:00 local, then 15-min buckets; buckets 6 and 7 are missing (gap).
    final start = DateTime(2026, 12, 14, 9).millisecondsSinceEpoch ~/ 1000;
    const b = BodyBatteryView.bucketSec;
    final curve = <(int, double)>[
      for (var i = 0; i < 6; i++) (start + i * b, 70.0 - i),
      for (var i = 8; i < 14; i++) (start + i * b, 60.0 - i),
    ];
    final last = DateTime.fromMillisecondsSinceEpoch(curve.last.$1 * 1000);
    final view = BodyBatteryView(
      max: 70, min: 47, charged: 40, drained: 32, curve: curve,
      stressCurve: [for (final (t, _) in curve) (t, 30.0)],
    );

    Future<void> pump(WidgetTester t, Widget child, String locale) async {
      await t.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: Locale(locale),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MediaQuery(
          data: const MediaQueryData(alwaysUse24HourFormat: true),
          child: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      ));
      await t.pump();
    }

    RenderObject curveBox(WidgetTester t) => t.renderObject(find.descendant(
        of: find.byKey(const ValueKey('body-battery-curve')),
        matching: find.byType(CustomPaint)));

    for (final (locale, summary) in [
      ('en', 'Body Battery 47, charged 40, drained 32, as of 12:15'),
      ('de', 'Body Battery 47, aufgeladen 40, verbraucht 32, Stand 12:15'),
    ]) {
      testWidgets('draws the curve with its gap as a break, says it ($locale)',
          (t) async {
        final handle = t.ensureSemantics();
        await pump(
            t,
            BodyBatteryCard(data: view, now: last.add(const Duration(hours: 2))),
            locale);
        expect(find.byKey(const ValueKey('body-battery-curve')), findsOneWidget);
        // Two runs: two lines, never one line bridging the gap.
        expect(view.curveSegments, hasLength(2));
        expect(curveBox(t), paintsExactlyCountTimes(#drawPath, 2));
        // The stress lane: one bar per stress point.
        expect(curveBox(t), paintsExactlyCountTimes(#drawRect, curve.length));
        expect(find.byKey(const ValueKey('body-battery-as-of')), findsOneWidget);
        expect(find.text('47'), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('^${RegExp.escape(summary)}\\. ')),
            findsOneWidget);
        expect(t.takeException(), isNull);
        handle.dispose();
      });
    }

    testWidgets('a fresh reading still names its time under the chart',
        (t) async {
      await pump(
          t,
          BodyBatteryCard(data: view, now: last.add(const Duration(minutes: 5))),
          'en');
      expect(find.text('Now'), findsOneWidget);
      expect(find.text('As of 12:15'), findsOneWidget);
    });

    testWidgets('without Garmin totals the summary omits them', (t) async {
      final handle = t.ensureSemantics();
      await pump(
          t,
          BodyBatteryCard(
              data: BodyBatteryView(curve: curve.sublist(0, 6)),
              now: last),
          'en');
      expect(find.bySemanticsLabel('Body Battery 65, as of 10:15'),
          findsOneWidget);
      expect(curveBox(t), paintsExactlyCountTimes(#drawPath, 1));
      expect(curveBox(t), paintsExactlyCountTimes(#drawRect, 0));
      handle.dispose();
    });

    testWidgets('without a curve the card stays as it was', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, const BodyBatteryCard(
          data: BodyBatteryView(max: 80, min: 15, charged: 40, drained: 32)),
          'en');
      expect(find.byKey(const ValueKey('body-battery-curve')), findsNothing);
      expect(find.byKey(const ValueKey('body-battery-as-of')), findsNothing);
      expect(find.text('Peak today'), findsOneWidget);
      expect(
          find.bySemanticsLabel(
              'Body Battery: Peak today 80, Charged +40, Drained −32, Low 15'),
          findsOneWidget);
      handle.dispose();
    });
  });
}

extension on GarminDayInput {
  /// Adds a synthetic overnight HR series so the day counts as observed.
  GarminDayInput withHr(int startMs) => GarminDayInput(
        date: date,
        restingHr: restingHr,
        bodyBatteryMax: bodyBatteryMax,
        steps: steps,
        dailyDetails: dailyDetails,
        intraday: intraday,
        hrSeries: [
          for (var m = 0; m < 420; m += 5)
            GarminTimedValue(startMs + m * 60000, 52.0),
        ],
      );
}
