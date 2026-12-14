import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/integrations/garmin_connect.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:openstrap_edge/ui2/profile/garmin_connect_screen.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart'
    show syncedThroughLine;
import 'package:openstrap_edge/ui2/screens/long_term_rollups_screen.dart';
import 'package:openstrap_edge/ui2/theme.dart';
import 'package:openstrap_edge/ui2/guides/help_screen.dart';
import 'package:openstrap_edge/ui2/onboarding/welcome.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child, {Locale locale = const Locale('de')}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    theme: buildTheme(Brightness.light),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WearablePreferences.instance.load();
    await WearablePreferences.instance.setSource(WearableSourceMode.garmin);
  });

  testWidgets('Garmin can be chosen without entering BLE pairing', (
    tester,
  ) async {
    var garmin = false;
    await tester.pumpWidget(
      _wrap(
        WelcomeView(
          onGarmin: () => garmin = true,
          onNew: () => fail('BLE'),
          onImport: () {},
        ),
      ),
    );
    await tester.tap(find.text('Garmin Connect'));
    expect(garmin, isTrue);
  });

  testWidgets('Garmin help offers sync instructions and hides band alarm', (tester) async {
    await tester.pumpWidget(_wrap(const HelpScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Garmin Connect'), findsOneWidget);
    expect(find.byKey(HelpScreen.guideRowKey('alarm-schedule')), findsNothing);
  });

  group('GarminConnectScreen widget tests', () {
    testWidgets(
      'shows all 3 ingestion paths, diagnostics card, and reversible settings when disconnected',
      (tester) async {
        final client = GarminConnectClient.forTest(
          MockClient((_) async => http.Response('{}', 200)),
        );
        const stats = GarminLocalStats(
          garminDays: 45,
          bandDays: 12,
          garminWorkouts: 18,
          earliestDate: '2026-10-31',
          latestDate: '2026-12-14',
          monthsCovered: 2,
          yearsCovered: 1,
        );

        await tester.pumpWidget(
          _wrap(GarminConnectScreen(client: client, initialStats: stats)),
        );
        await tester.pumpAndSettle();

        // Way 1 & 2: Live login & Token JSON fallback
        expect(find.text('Mit Garmin Connect anmelden'), findsOneWidget);
        expect(
          find.text('2 · Token-JSON importieren (Fallback)'),
          findsOneWidget,
        );

        // Scroll to inspect Way 3, Diagnostics card, and Settings
        await tester.scrollUntilVisible(
          find.text('Garmin-Datenexport (ZIP) importieren'),
          200,
        );
        expect(
          find.text('Garmin-Datenexport (ZIP) importieren'),
          findsOneWidget,
        );

        await tester.scrollUntilVisible(
          find.text('45 Garmin-Tage · 18 Workouts'),
          200,
        );
        expect(find.text('45 Garmin-Tage · 18 Workouts'), findsOneWidget);
        expect(
          find.textContaining('12 1-Hz-Band-Tage geschützt'),
          findsOneWidget,
        );
        expect(find.text('Monate & Jahre vergleichen'), findsOneWidget);
        expect(
          find.text('Anonymisierte Sync-Diagnose kopieren'),
          findsOneWidget,
        );

        await tester.scrollUntilVisible(find.text('Primäre Datenquelle'), 200);
        expect(find.text('Primäre Datenquelle'), findsOneWidget);
        expect(find.text('Erholungs-Skala (Readiness)'), findsOneWidget);
        expect(find.text('Strikter Nacht-Filter'), findsOneWidget);
      },
    );

    testWidgets(
      'copies strictly anonymized diagnostics without tokens or user identifiers',
      (tester) async {
        String? copiedText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        final client = GarminConnectClient.forTest(
          MockClient((_) async => http.Response('{}', 200)),
          initialTokens: const GarminTokens(
            diToken: 'top_secret_token_999',
            diRefreshToken: 'top_secret_refresh_999',
            diClientId: 'CID',
            displayName: 'private_display_name',
          ),
        );
        await client.recordSyncSuccess(
          watchModel: 'Forerunner 265',
          diagnostics: GarminSyncDiagnostics(
            syncedAtMs: DateTime(2026, 12, 14, 8, 30).millisecondsSinceEpoch,
            daysRequested: 7,
            daysReceived: 7,
            fromDate: '2026-12-08',
            toDate: '2026-12-14',
            sleepDays: 7,
            hrvDays: 6,
            hrDays: 7,
            respDays: 6,
            trDays: 7,
            workoutsFetched: 3,
            partialErrors: const ['hrv@2026-12-10:timeout'],
          ),
        );

        await tester.pumpWidget(
          _wrap(
            GarminConnectScreen(
              client: client,
              initialStats: const GarminLocalStats(
                garminDays: 7,
                bandDays: 0,
                garminWorkouts: 3,
                earliestDate: '2026-12-08',
                latestDate: '2026-12-14',
                monthsCovered: 1,
                yearsCovered: 1,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Forerunner 265'), findsOneWidget);
        final copyFinder = find.text('Anonymisierte Sync-Diagnose kopieren');
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
        await tester.pumpAndSettle();
        await tester.ensureVisible(copyFinder);
        await tester.pumpAndSettle();
        expect(find.text('Schlaf: 7'), findsOneWidget);
        expect(find.text('HRV: 6'), findsOneWidget);

        await tester.tap(copyFinder);
        await tester.pump();

        expect(copiedText, isNotNull);
        expect(copiedText!, contains('Schlaf=7'));
        expect(copiedText!, contains('hrv@2026-12-10:timeout'));
        expect(copiedText!.contains('top_secret'), isFalse);
        expect(copiedText!.contains('private_display_name'), isFalse);
      },
    );
  });

  group('LongTermRollupsScreen widget tests', () {
    GarminMetricDistribution dist(double med) => GarminMetricDistribution(
      count: 25,
      median: med,
      mean: med,
      p10: med - 5,
      p90: med + 5,
      min: med - 8,
      max: med + 8,
    );

    testWidgets(
      'renders monthly & yearly rollups and switches tabs & metrics cleanly',
      (tester) async {
        final data = (
          monthly: [
            GarminPeriodSummary(
              period: '2026-11',
              daysObserved: 30,
              hrvMs: dist(55),
              rhrBpm: dist(54),
              readinessScore: dist(62),
              strainScore: dist(11.4),
              sleepHours: dist(7.3),
              ctl: dist(48),
              totalTrimp: 1200,
              workoutCount: 12,
              totalWorkoutMin: 540,
              illnessRedDays: 0,
              anomalyFlaggedDays: 1,
            ),
            GarminPeriodSummary(
              period: '2026-12',
              daysObserved: 14,
              hrvMs: dist(61),
              rhrBpm: dist(52),
              readinessScore: dist(71),
              strainScore: dist(12.2),
              sleepHours: dist(7.6),
              ctl: dist(54),
              totalTrimp: 680,
              workoutCount: 7,
              totalWorkoutMin: 315,
              illnessRedDays: 0,
              anomalyFlaggedDays: 0,
            ),
          ],
          yearly: [
            GarminPeriodSummary(
              period: '2026',
              daysObserved: 44,
              hrvMs: dist(57),
              rhrBpm: dist(53),
              readinessScore: dist(65),
              strainScore: dist(11.7),
              sleepHours: dist(7.4),
              ctl: dist(50),
              totalTrimp: 1880,
              workoutCount: 19,
              totalWorkoutMin: 855,
              illnessRedDays: 0,
              anomalyFlaggedDays: 1,
            ),
          ],
          totalDays: 44,
        );

        await tester.pumpWidget(
          _wrap(LongTermRollupsScreen(initialData: data)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Monate & Jahre'), findsOneWidget);
        expect(find.text('Dezember 2026'), findsOneWidget);
        expect(find.text('November 2026'), findsOneWidget);
        expect(find.text('2 Monate · 44 Tage ausgewertet'), findsOneWidget);

        // Switch to HRV metric chip
        await tester.tap(find.text('HRV').first);
        await tester.pumpAndSettle();
        expect(find.text('HRV (Median, ms)'), findsOneWidget);

        // Switch to Jahre tab
        await tester.tap(find.text('Jahre'));
        await tester.pumpAndSettle();
        expect(find.text('1 Jahr · 44 Tage ausgewertet'), findsOneWidget);
        expect(find.text('2026'), findsWidgets);
      },
    );

    testWidgets('shows helpful Garmin empty state when no history exists', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          const LongTermRollupsScreen(
            initialData: (monthly: [], yearly: [], totalDays: 0),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Noch keine Langzeitdaten'), findsOneWidget);
      expect(find.text('Garmin Connect öffnen'), findsOneWidget);
    });
  });

  group('Home Garmin status line', () {
    testWidgets(
      'shows Garmin status instead of "No band data yet" in Garmin mode',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            Scaffold(
              body: Builder(builder: (c) => syncedThroughLine(c, '2026-12-14')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Garmin'), findsOneWidget);
        expect(find.text('No band data yet'), findsNothing);

        // Switching back to WHOOP restores standard band status line.
        await tester.runAsync(
          () =>
              WearablePreferences.instance.setSource(WearableSourceMode.whoop),
        );
        await tester.pumpWidget(
          _wrap(
            Scaffold(
              body: Builder(builder: (c) => syncedThroughLine(c, '2026-12-14')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('No band data yet'), findsOneWidget);
      },
    );
  });
}
