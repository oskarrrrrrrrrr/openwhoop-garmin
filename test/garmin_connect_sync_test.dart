import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/integrations/garmin_connect.dart';
import 'package:openstrap_edge/state/wearable_preferences.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'openstrap_garmin_sync_resilience_test.db';
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
  });

  tearDownAll(() async {
    await LocalDb.close();
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase(p.join(dir, LocalDb.dbName));
  });

  group('GarminConnectClient mock-HTTP resilience & privacy', () {
    test(
      'tolerates partial endpoint failure (HRV 500 + respiration timeout) while completing HR/sleep/workouts',
      () async {
        final client = GarminConnectClient.forTest(
          MockClient((req) async {
            final path = req.url.path;
            if (path.endsWith('/socialProfile')) {
              return http.Response(
                jsonEncode({'displayName': 'secret_user_42'}),
                200,
              );
            }
            if (path.endsWith('/user-settings')) {
              return http.Response(
                jsonEncode({
                  'userData': {
                    'gender': 'MALE',
                    'weight': 80000,
                    'height': 185,
                  },
                }),
                200,
              );
            }
            if (path.endsWith('/devices')) {
              return http.Response(
                jsonEncode([
                  {'productDisplayName': 'Forerunner 265'},
                ]),
                200,
              );
            }
            if (path.contains('/activities/search/activities')) {
              return http.Response(jsonEncode([]), 200);
            }
            if (path.contains('/usersummary/daily/')) {
              return http.Response(
                jsonEncode({'restingHeartRate': 52, 'totalSteps': 9500}),
                200,
              );
            }
            if (path.contains('/dailyHeartRate/')) {
              return http.Response(
                jsonEncode({
                  'heartRateValues': [
                    [1768460400000, 68],
                    [1768460520000, 72],
                  ],
                }),
                200,
              );
            }
            if (path.contains('/hrv-service/hrv/')) {
              // Transient server failure on HRV only
              return http.Response('Internal Server Error', 500);
            }
            if (path.contains('/dailySleepData/')) {
              return http.Response(
                jsonEncode({
                  'dailySleepDTO': {
                    'sleepStartTimestampGMT': 1768431600000,
                    'sleepEndTimestampGMT': 1768460400000,
                    'sleepTimeSeconds': 27000,
                    'deepSleepSeconds': 5400,
                    'lightSleepSeconds': 15600,
                    'remSleepSeconds': 6000,
                    'sleepScores': {
                      'overall': {'value': 84},
                    },
                  },
                }),
                200,
              );
            }
            if (path.contains('/daily/respiration/')) {
              throw TimeoutException('respiration slow');
            }
            if (path.contains('/trainingreadiness/')) {
              return http.Response('', 404);
            }
            return http.Response('{}', 200);
          }),
          initialTokens: const GarminTokens(
            diToken: 'super_secret_access_tok',
            diRefreshToken: 'super_secret_refresh_tok',
            diClientId: 'GARMIN_CONNECT_MOBILE_ANDROID_DI_2025Q2',
            displayName: 'secret_user_42',
          ),
        );

        final res = await client.fetchRecentDays(days: 1);
        expect(client.lastSyncMs, isNull);
        expect(res.days.length, 1);
        expect(res.days.first.restingHr, 52.0);
        expect(res.days.first.hrSeries.length, 2);
        expect(res.days.first.garminSleepScore, 84.0);
        expect(res.days.first.hrvNightlyMs, isNull);
        expect(res.meta.watchModel, 'Forerunner 265');

        // Diagnostics report records exact partial failures with ZERO PII/tokens!
        expect(res.diagnostics.sleepDays, 1);
        expect(res.diagnostics.hrDays, 1);
        expect(res.diagnostics.hrvDays, 0);
        expect(
          res.diagnostics.partialErrors.any(
            (e) => e.contains('hrv') && e.contains('http_500'),
          ),
          isTrue,
        );
        expect(
          res.diagnostics.partialErrors.any(
            (e) => e.contains('respiration') && e.contains('timeout'),
          ),
          isTrue,
        );

        final textReport = res.diagnostics.toAnonymizedReport();
        expect(textReport.contains('secret_user_42'), isFalse);
        expect(textReport.contains('super_secret'), isFalse);
      },
    );

    test(
      'retries transient 429 and refreshes expired token once on 401',
      () async {
        var rateLimitHits = 0;
        var refreshHits = 0;
        var authChecks = 0;

        final client = GarminConnectClient.forTest(
          MockClient((req) async {
            if (req.url.host == 'diauth.garmin.com') {
              refreshHits++;
              return http.Response(
                jsonEncode({
                  'access_token': 'refreshed_token_xyz',
                  'refresh_token': 'rotated_refresh_xyz',
                  'expires_in': 3600,
                }),
                200,
              );
            }
            if (req.url.path.endsWith('/socialProfile')) {
              authChecks++;
              if (authChecks == 1) return http.Response('Unauthorized', 401);
              if (rateLimitHits == 0) {
                rateLimitHits++;
                return http.Response(
                  'Too Many Requests',
                  429,
                  headers: {'retry-after': '1'},
                );
              }
              expect(
                req.headers['Authorization'],
                'Bearer refreshed_token_xyz',
              );
              return http.Response(jsonEncode({'displayName': 'u_ok'}), 200);
            }
            return http.Response('{}', 200);
          }),
          initialTokens: const GarminTokens(
            diToken: 'expired_tok',
            diRefreshToken: 'old_ref',
            diClientId: 'CID',
          ),
        );

        final meta = await client.fetchUserMeta(strictAuth: true);
        expect(meta.displayName, 'u_ok');
        expect(refreshHits, 1);
        expect(rateLimitHits, 1);
        expect(client.authFailed, isFalse);
      },
    );

    test(
      'fails fast with clear German message when offline (SocketException) and redacts secrets',
      () async {
        final client = GarminConnectClient.forTest(
          MockClient(
            (_) async => throw const SocketException('Failed host lookup'),
          ),
          initialTokens: const GarminTokens(
            diToken: 'tok_abc_123',
            diRefreshToken: 'ref_abc_123',
            diClientId: 'CID',
            displayName: 'alice_private',
          ),
        );

        await expectLater(
          () => client.fetchRecentDays(days: 1),
          throwsA(
            isA<GarminAuthException>()
                .having((e) => e.isOffline, 'isOffline', isTrue)
                .having(
                  (e) => e.message,
                  'message',
                  contains('Keine Internetverbindung'),
                ),
          ),
        );

        final redacted = GarminConnectClient.redactSensitive(
          'Failed for alice_private user@example.com Bearer eyJhbGciOi.123.456 di_token=secret123',
          displayName: 'alice_private',
        );
        expect(redacted.contains('alice_private'), isFalse);
        expect(redacted.contains('user@example.com'), isFalse);
        expect(redacted.contains('eyJhbGciOi'), isFalse);
        expect(redacted.contains('secret123'), isFalse);
      },
    );

    test(
      'failed token verification leaves the previous session intact',
      () async {
        final client = GarminConnectClient.forTest(
          MockClient((req) async => http.Response('{}', 200)),
          initialTokens: const GarminTokens(
            diToken: 'fixture',
            diRefreshToken: 'fixture',
            diClientId: 'CID',
            displayName: 'previous_fixture',
          ),
        );
        await expectLater(
          client.importTokenJson(
            '{"di_token":"candidate","di_refresh_token":"candidate","di_client_id":"CID"}',
          ),
          throwsA(isA<GarminAuthException>()),
        );
        expect(client.displayName, 'previous_fixture');
        expect(client.authFailed, isFalse);
        expect(client.lastSyncMs, isNull);
      },
    );

    test(
      'empty days are diagnosed without reporting a successful import',
      () async {
        final client = GarminConnectClient.forTest(
          MockClient(
            (req) async => req.url.path.endsWith('/socialProfile')
                ? http.Response('{"displayName":"fixture_user"}', 200)
                : http.Response('', 404),
          ),
          initialTokens: const GarminTokens(
            diToken: 'fixture',
            diRefreshToken: 'fixture',
            diClientId: 'CID',
          ),
        );
        final result = await client.fetchRecentDays(days: 1);
        expect(result.days, isEmpty);
        expect(result.diagnostics.daysReceived, 0);
        expect(result.diagnostics.partialErrors, hasLength(6));
        expect(client.lastSyncMs, isNull);
      },
    );

    test('handles MFA login challenge and completes token exchange', () async {
      final client = GarminConnectClient.forTest(
        MockClient((req) async {
          if (req.url.path.contains('/mobile/sso/')) {
            return http.Response(
              '<html>login</html>',
              200,
              headers: {'set-cookie': 'SESSION=abc123; Path=/'},
            );
          }
          if (req.url.path.contains('/mobile/api/login')) {
            return http.Response(
              jsonEncode({
                'responseStatus': {'type': 'MFA_REQUIRED'},
              }),
              200,
            );
          }
          if (req.url.path.contains('/mobile/api/mfa/verifyCode')) {
            final payload = jsonDecode(req.body) as Map<String, dynamic>;
            if (payload['mfaVerificationCode'] != '654321') {
              return http.Response(jsonEncode({'serviceTicketId': null}), 400);
            }
            return http.Response(
              jsonEncode({'serviceTicketId': 'ST-999'}),
              200,
            );
          }
          if (req.url.host == 'diauth.garmin.com') {
            return http.Response(
              jsonEncode({
                'access_token': 'mfa_tok_1',
                'refresh_token': 'mfa_ref_1',
                'expires_in': 3600,
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/socialProfile')) {
            return http.Response(jsonEncode({'displayName': 'mfa_user'}), 200);
          }
          return http.Response('{}', 200);
        }),
      );

      await expectLater(
        () => client.signIn('test@example.com', 'pw'),
        throwsA(isA<GarminMfaRequired>()),
      );
      expect(client.awaitingMfa, isTrue);

      // Wrong code fails cleanly but keeps MFA session open for retry.
      await expectLater(
        () => client.submitMfa('000000', mfaMethod: 'email'),
        throwsA(
          isA<GarminAuthException>().having(
            (e) => e.isInvalidCredentials,
            'isInvalidCredentials',
            isTrue,
          ),
        ),
      );
      expect(client.awaitingMfa, isTrue);

      // Correct code succeeds.
      final meta = await client.submitMfa('654321', mfaMethod: 'email');
      expect(meta.displayName, 'mfa_user');
      expect(client.signedIn, isTrue);
      expect(client.awaitingMfa, isFalse);
    });
  });

  group('GarminIngest idempotency, GDPR-ZIP resilience & rollups', () {
    const profile = Profile(
      ageYears: 25,
      weightKg: 80,
      heightCm: 184,
      sex: 'm',
    );

    test(
      'repeated syncs and late-arriving workouts stay idempotent with zero duplicates',
      () async {
        final sleepStart = DateTime.utc(
          2026,
          10,
          10,
          23,
          0,
        ).millisecondsSinceEpoch;
        final sleepEnd = sleepStart + 7 * 3600 * 1000;
        final wStart = sleepEnd + 3600 * 1000;

        final firstSyncDay = GarminDayInput(
          date: '2026-10-11',
          restingHr: 54,
          hrvNightlyMs: 60,
          sleep: GarminSleepInput(
            startMs: sleepStart,
            endMs: sleepEnd,
            totalSleepSec: 25200,
          ),
        );

        final r1 = await GarminIngest.ingestDays([
          firstSyncDay,
        ], profile: profile);
        expect(r1.daysWritten, 1);
        expect(r1.workoutsWritten, 0);

        // Second sync of same day brings corrected sleep + newly arrived workout.
        final updatedDay = GarminDayInput(
          date: '2026-10-11',
          restingHr: 53,
          hrvNightlyMs: 62,
          sleep: GarminSleepInput(
            startMs: sleepStart,
            endMs: sleepEnd + 1800 * 1000,
            totalSleepSec: 27000,
          ),
          workouts: [
            GarminWorkoutInput(
              id: 'w_idemp_1',
              sport: 'running',
              startMs: wStart,
              endMs: wStart + 1800 * 1000,
              avgHr: 155,
              maxHr: 174,
              garminCaloriesKcal: 390,
            ),
          ],
        );

        final r2 = await GarminIngest.ingestDays([
          updatedDay,
        ], profile: profile);
        expect(r2.daysWritten, 1);
        expect(r2.workoutsWritten, 1);

        // Third identical sync writes 0 duplicate workouts.
        final r3 = await GarminIngest.ingestDays([
          updatedDay,
        ], profile: profile);
        expect(r3.workoutsWritten, 0);

        final db = await LocalDb.instance;
        final rows = await db.rawQuery(
          "SELECT id, duration_min FROM sessions WHERE id = 'garmin_w_idemp_1'",
        );
        expect(rows.length, 1);
        expect(rows.first['duration_min'], 30);

        final stats = await GarminIngest.loadLocalStats();
        expect(stats.garminDays, greaterThanOrEqualTo(1));
        expect(stats.garminWorkouts, greaterThanOrEqualTo(1));

        final rollups = await GarminIngest.loadPeriodRollups();
        expect(rollups.monthly.any((m) => m.period == '2026-10'), isTrue);
        expect(rollups.yearly.any((y) => y.period == '2026'), isTrue);
      },
    );

    test(
      'GDPR ZIP import skips corrupt JSON files, imports valid days, and respects cancelToken',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp(
          'garmin_gdpr_test_',
        );
        try {
          final zipPath = p.join(tmpDir.path, 'export.zip');
          final archive = Archive();

          void addFile(String name, String content) {
            final bytes = utf8.encode(content);
            archive.addFile(ArchiveFile(name, bytes.length, bytes));
          }

          // Valid UDS + sleep + HRV across 2 months
          addFile(
            'DI_CONNECT/DI-Connect-Aggregator/UDSFile_2025.json',
            jsonEncode([
              {
                'calendarDate': '2025-12-31',
                'restingHeartRate': 52,
                'totalSteps': 10200,
              },
              {
                'calendarDate': '2026-01-01',
                'restingHeartRate': 51,
                'totalSteps': 8400,
              },
            ]),
          );
          addFile(
            'DI_CONNECT/DI-Connect-Wellness/2026_sleepData.json',
            jsonEncode([
              {
                'calendarDate': '2025-12-31',
                'sleepStartTimestampGMT': '2025-12-30T23:00:00.0',
                'sleepEndTimestampGMT': '2025-12-31T07:00:00.0',
                'deepSleepSeconds': 5400,
                'lightSleepSeconds': 16200,
                'remSleepSeconds': 7200,
                'sleepScores': {
                  'overall': {'value': 81},
                },
              },
              {
                'calendarDate': '2026-01-01',
                'sleepStartTimestampGMT': '2025-12-31T23:30:00.0',
                'sleepEndTimestampGMT': '2026-01-01T07:30:00.0',
                'deepSleepSeconds': 5400,
                'lightSleepSeconds': 16200,
                'remSleepSeconds': 7200,
              },
            ]),
          );
          // Deliberately corrupt HRV file -> must be skipped, NOT crash import!
          addFile(
            'DI_CONNECT/DI-Connect-Wellness/corrupt_hrv.json',
            '{broken json!!!',
          );
          // macOS AppleDouble junk -> must be ignored silently
          addFile(
            'DI_CONNECT/DI-Connect-Wellness/._2026_sleepData.json',
            'junk',
          );

          final zipBytes = ZipEncoder().encode(archive);
          await File(zipPath).writeAsBytes(zipBytes);

          // 1. Pre-cancelled token aborts cleanly with 0 written.
          final cancelledToken = GarminCancelToken()..cancel();
          final cancelledRes = await GarminIngest.importGdprZip(
            zipPath,
            profile: profile,
            cancelToken: cancelledToken,
          );
          expect(cancelledRes.cancelled, isTrue);
          expect(cancelledRes.daysWritten, 0);

          // 2. Active import succeeds despite corrupt_hrv.json!
          final res = await GarminIngest.importGdprZip(
            zipPath,
            profile: profile,
          );
          expect(res.cancelled, isFalse);
          expect(res.daysWritten, 2);
          expect(res.filesParsed, 2);
          expect(res.filesSkippedCorrupt, 1);
          expect(res.corruptFileNames, contains('corrupt_hrv.json'));
          expect(res.yearsCovered, greaterThanOrEqualTo(2));
        } finally {
          await tmpDir.delete(recursive: true);
        }
      },
    );

    test('WearablePreferences persists source mode switches cleanly', () async {
      final prefs = WearablePreferences.instance;
      await prefs.load();
      await prefs.setSource(WearableSourceMode.both);
      expect(prefs.source, WearableSourceMode.both);
      expect(prefs.preserveMeasuredBandDays, isTrue);

      await prefs.setSource(WearableSourceMode.whoop);
      expect(prefs.source, WearableSourceMode.whoop);
      await prefs.setSource(WearableSourceMode.garmin);
      expect(prefs.source, WearableSourceMode.garmin);
    });
  });
}
