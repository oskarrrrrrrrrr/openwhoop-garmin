// PS-15 review fixes: "reset all data" during a running Garmin sync.
//
//  * A token refresh that finishes after sign-out (or reset) never stores its
//    tokens, not even when the keychain write was already under way.
//  * Every Garmin sync path counts as running work from its START, so the
//    reset waits for the fetch too, not only for the ingest.
//  * The reset asks Garmin work to stop BEFORE it raises ResetGate, waits, and
//    aborts before the gate if something is still running. Nothing past the
//    gate can abort.
//
// Synthetic tokens and days only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/compute/derivation_engine.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/data/local_repository.dart';
import 'package:openstrap_edge/import/garmin_ingest.dart';
import 'package:openstrap_edge/integrations/garmin_connect.dart';
import 'package:openstrap_edge/sync/garmin_cloud_background.dart';
import 'package:openstrap_edge/sync/garmin_post_sync.dart';
import 'package:openstrap_edge/sync/reset_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repo extends LocalRepository {}

/// Expired synthetic tokens: the next API call refreshes first.
const _expired = GarminTokens(
  diToken: 'synthetic_access_old',
  diRefreshToken: 'synthetic_refresh_old',
  diClientId: 'SYNTHETIC_CID',
  expiresAtSec: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('token saves after sign-out', () {
    test('a refresh whose keychain write is under way at sign-out is '
        'dropped: nothing stays stored, the client is signed out', () async {
      String? keychain = jsonEncode(_expired.toJson());
      final writeStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      final client = GarminConnectClient.forTest(
        MockClient((req) async {
          if (req.url.host == 'diauth.garmin.com') {
            return http.Response(
              jsonEncode({
                'access_token': 'synthetic_access_new',
                'refresh_token': 'synthetic_refresh_new',
                'expires_in': 3600,
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'displayName': 'synthetic'}), 200);
        }),
        initialTokens: _expired,
      );
      client.debugWriteTokens = (value) async {
        if (value != null && !writeStarted.isCompleted) {
          writeStarted.complete();
          await releaseWrite.future;
        }
        keychain = value;
      };

      final meta = client.fetchUserMeta(strictAuth: true);
      await writeStarted.future;
      // "Reset all data" signs out while the refreshed token is being written.
      final signOut = client.signOut();
      releaseWrite.complete();
      await expectLater(meta, throwsA(isA<GarminAuthException>()));
      await signOut;

      expect(keychain, isNull, reason: 'the delete ran after the late write');
      expect(client.signedIn, isFalse);
    });

    test('a refresh that answers after sign-out writes nothing at all',
        () async {
      final writes = <String?>[];
      final answer = Completer<http.Response>();
      final refreshSent = Completer<void>();
      final client = GarminConnectClient.forTest(
        MockClient((req) async {
          if (req.url.host == 'diauth.garmin.com') {
            refreshSent.complete();
            return answer.future;
          }
          return http.Response(jsonEncode({'displayName': 'synthetic'}), 200);
        }),
        initialTokens: _expired,
      );
      client.debugWriteTokens = (value) async => writes.add(value);

      final epoch = client.debugSessionEpoch;
      final meta = client.fetchUserMeta(strictAuth: true);
      await refreshSent.future;
      await client.signOut();
      expect(client.debugSessionEpoch, isNot(epoch));
      answer.complete(http.Response(
        jsonEncode({
          'access_token': 'synthetic_access_new',
          'refresh_token': 'synthetic_refresh_new',
          'expires_in': 3600,
        }),
        200,
      ));
      await expectLater(meta, throwsA(isA<GarminAuthException>()));
      expect(writes, [null], reason: 'only the sign-out delete');
      expect(client.signedIn, isFalse);
    });
  });

  group('reset and a running Garmin sync', () {
    late int fetches;
    late int ingests;
    late Completer<void> releaseFetch;
    late Completer<void> fetchStarted;

    Future<GarminIngestResult?> background() =>
        GarminCloudSync.backgroundIfDue(
          profile: const Profile(),
          engine: DerivationEngine(log: (_) {}, background: true),
          days: 2,
          budget: const Duration(seconds: 5),
        );

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      fetches = 0;
      ingests = 0;
      releaseFetch = Completer<void>();
      fetchStarted = Completer<void>();
      GarminCloudSync.repoFor = (_) => _Repo();
      GarminPostSync.refreshWidget = (_) async {};
      GarminPostSync.notifyRecoveryReady = () async => false;
      GarminPostSync.notifyKoerperRed = () async => false;
      GarminCloudSync.debugDue = () async => true;
      GarminCloudSync.debugFetchDays = (_) async {
        fetches++;
        fetchStarted.complete();
        await releaseFetch.future;
        return const [];
      };
      GarminCloudSync.debugIngest = (_) async {
        ingests++;
        return const GarminIngestResult(
          daysWritten: 1,
          workoutsWritten: 0,
          monthsCovered: 0,
          yearsCovered: 0,
        );
      };
    });
    tearDown(() {
      while (GarminIngest.shouldStop) {
        GarminIngest.releaseStopForReset();
      }
      GarminPostSync.resetForTest();
      GarminCloudSync.debugDue = null;
      GarminCloudSync.debugFetchDays = null;
      GarminCloudSync.debugIngest = null;
      ResetGate.resetForTest();
    });

    test('the reset waits for a fetch, not only for an ingest; the stopped '
        'sync ingests nothing', () async {
      final sync = background();
      await fetchStarted.future;
      expect(GarminIngest.ingestRunning, isTrue,
          reason: 'counted while it only fetches');

      GarminIngest.requestStopForReset();
      expect(
        await GarminIngest.waitForIngestsToStop(
          timeout: const Duration(milliseconds: 50),
        ),
        isFalse,
        reason: 'the fetch is still running',
      );
      // No new wake starts while the reset is stopping Garmin work.
      expect(await background(), isNull);
      expect(fetches, 1);

      releaseFetch.complete();
      expect(await GarminIngest.waitForIngestsToStop(), isTrue);
      expect(await sync, isNull);
      expect(ingests, 0, reason: 'asked to stop: nothing is written');
      expect(GarminIngest.ingestRunning, isFalse);
    });

    test('a timeout leaves the gate down: nothing is refused afterwards',
        () async {
      final generation = ResetGate.generation;
      final sync = background();
      await fetchStarted.future;

      // resetAllData's order: stop request, bounded wait, abort before the
      // gate when something is still running.
      GarminIngest.requestStopForReset();
      final drained = await GarminIngest.waitForIngestsToStop(
        timeout: const Duration(milliseconds: 20),
      );
      expect(drained, isFalse);
      GarminIngest.releaseStopForReset();

      expect(ResetGate.generation, generation,
          reason: 'an aborted reset never moved the gate');
      expect(ResetGate.active, isFalse);
      expect(GarminIngest.shouldStop, isFalse);
      expect(GarminIngest.refusesWrites(generation), isFalse,
          reason: 'sessions that captured the generation keep committing');
      releaseFetch.complete();
      await sync;
      expect(GarminIngest.ingestRunning, isFalse);
    });

    test('an ingest asked to stop writes no row, even with the gate down',
        () async {
      GarminIngest.requestStopForReset();
      final res = await GarminIngest.ingestDays(
        [
          GarminDayInput(date: '2026-09-01', restingHr: 52, steps: 9000),
        ],
        profile: const Profile(),
      );
      expect(res.cancelled, isTrue);
      expect(res.daysWritten, 0);
      expect(GarminIngest.tryBeginWork(), isFalse,
          reason: 'no new Garmin work while a reset is stopping it');
    });
  });

  group('resetAllData order (structural)', () {
    // resetAllData needs the whole plugin stack; the order is pinned on the
    // source, like reset_quiesces_ingest_test.dart.
    final src = File('lib/state/app_state.dart').readAsStringSync();
    final body =
        src.substring(src.indexOf('Future<String?> resetAllData() async'));

    test('Garmin work is stopped and waited for BEFORE the gate rises, and '
        'a timeout throws there', () {
      final stop = body.indexOf('GarminIngest.requestStopForReset();');
      final wait = body.indexOf('GarminIngest.waitForIngestsToStop()');
      final abort = body.indexOf('throw StateError(', wait);
      final gate = body.indexOf('ResetGate.enter();');
      expect(stop, greaterThanOrEqualTo(0));
      expect(stop, lessThan(wait));
      expect(wait, lessThan(abort));
      expect(abort, lessThan(gate), reason: 'no abort after the gate');
      // Before the throw: the stop request and the derive latch are released.
      final abortBlock = body.substring(wait, abort);
      expect(abortBlock, contains('GarminIngest.releaseStopForReset();'));
      expect(abortBlock, contains('DerivationEngine.releaseForReset();'));
      // After the gate, no Garmin wait and no Garmin abort remain.
      expect(body.indexOf('waitForIngestsToStop', gate), -1);
    });

    test('the stop request is released in the finally that lowers the gate',
        () {
      final gate = body.indexOf('ResetGate.enter();');
      final fin = body.indexOf('} finally {', gate);
      final release = body.indexOf('GarminIngest.releaseStopForReset();', fin);
      final lower = body.indexOf('ResetGate.leave();', fin);
      expect(fin, greaterThan(gate));
      expect(release, greaterThan(fin));
      expect(release, lessThan(lower));
    });

    test('every Garmin sync path is counted from its start', () {
      String fn(String sig) {
        final at = src.indexOf(sig);
        expect(at, greaterThanOrEqualTo(0), reason: sig);
        return src.substring(at, src.indexOf('\n  }\n', at));
      }

      for (final sig in [
        'Future<GarminIngestResult> syncGarmin({',
        'Future<GarminIngestResult> reprojectGarminDays() async {',
        'Future<GarminIngestResult> importGarminGdprZip(',
      ]) {
        final f = fn(sig);
        final begin = f.indexOf('GarminIngest.tryBeginWork()');
        expect(begin, greaterThanOrEqualTo(0), reason: sig);
        expect(begin, lessThan(f.indexOf('await ')),
            reason: '$sig: counted before its first await');
        expect(f, contains('GarminIngest.endWork();'), reason: sig);
      }
      final bg = File('lib/sync/garmin_cloud_background.dart')
          .readAsStringSync();
      final b = bg.substring(bg.indexOf('backgroundIfDue({'));
      expect(b.indexOf('GarminIngest.tryBeginWork()'),
          lessThan(b.indexOf('await ')));
      expect(b, contains('GarminIngest.endWork();'));
    });
  });
}
