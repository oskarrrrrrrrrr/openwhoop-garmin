// Pure-Dart Garmin Connect mobile client (DI OAuth2 + Bearer refresh).
//
// Runs 100 % on-device (iOS / Android / macOS) with zero backend server:
//   1. Sign in via Garmin's mobile SSO endpoint (with 2FA/MFA support) and
//      exchange the CAS service ticket on `diauth.garmin.com` for DI OAuth2
//      access + refresh tokens, OR import a `garmin_tokens.json` directly.
//   2. Persist tokens in platform Keychain / Keystore via FlutterSecureStorage
//      (`first_unlock_this_device` on Apple, encrypted SharedPreferences on
//      Android).
//   3. Single-flight proactive & reactive DI token refresh (`grant_type=refresh_token`).
//   4. Fetch daily summaries, 2-min HR, 5-min overnight HRV, sleep stages +
//      overnight HR, respiration, Training Readiness, and workouts (+ 1 Hz HR
//      streams) directly from `connectapi.garmin.com` into [GarminDayInput].
//
// Hardening:
//   * Auth (401/403), rate-limit (429), and server (5xx) errors are NEVER
//     swallowed during sync — they abort cleanly so no empty day ever overwrites
//     good local data.
//   * Error strings strip user identifiers (`displayName`) before surfacing.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:openstrap_analytics/garmin.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../import/garmin_night_gaps.dart'
    show NightFetchResult, hasNightValues;
import 'garmin_activity_detail.dart';

/// [GarminConnectClient.fetchNightDays] ran out of its time budget.
class _NightPassOutOfTime implements Exception {
  const _NightPassOutOfTime();
}

class GarminAuthException implements Exception {
  final String message;
  final int? statusCode;
  final bool isRateLimit;
  final bool isServerError;
  final bool isOffline;
  final bool isTimeout;
  final bool isInvalidCredentials;
  const GarminAuthException(
    this.message, {
    this.statusCode,
    this.isRateLimit = false,
    this.isServerError = false,
    this.isOffline = false,
    this.isTimeout = false,
    this.isInvalidCredentials = false,
  });
  static String userMessage(Object error) => error is GarminAuthException
      ? error.message
      : 'Garmin-Daten konnten nicht verarbeitet werden. Bitte erneut versuchen.';

  @override
  String toString() => message;
}

/// Strictly anonymized summary of the most recent Garmin Connect sync.
/// Contains ONLY counts, date bounds, stream presence counters, and anonymized
/// endpoint error codes — NEVER tokens, cookies, emails, or display names.
class GarminSyncDiagnostics {
  final int syncedAtMs;
  final int daysRequested;
  final int daysReceived;
  final String? fromDate;
  final String? toDate;
  final int sleepDays;
  final int hrvDays;
  final int hrDays;
  final int respDays;
  final int trDays;
  final int workoutsFetched;
  final List<String> partialErrors;

  const GarminSyncDiagnostics({
    required this.syncedAtMs,
    required this.daysRequested,
    required this.daysReceived,
    this.fromDate,
    this.toDate,
    required this.sleepDays,
    required this.hrvDays,
    required this.hrDays,
    required this.respDays,
    required this.trDays,
    required this.workoutsFetched,
    this.partialErrors = const [],
  });

  bool get hasPartialErrors => partialErrors.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'synced_at_ms': syncedAtMs,
    'days_requested': daysRequested,
    'days_received': daysReceived,
    if (fromDate != null) 'from_date': fromDate,
    if (toDate != null) 'to_date': toDate,
    'sleep_days': sleepDays,
    'hrv_days': hrvDays,
    'hr_days': hrDays,
    'resp_days': respDays,
    'tr_days': trDays,
    'workouts_fetched': workoutsFetched,
    'partial_errors': partialErrors,
  };

  static GarminSyncDiagnostics? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map<String, dynamic>) return null;
      return GarminSyncDiagnostics(
        syncedAtMs: (j['synced_at_ms'] as num?)?.toInt() ?? 0,
        daysRequested: (j['days_requested'] as num?)?.toInt() ?? 0,
        daysReceived: (j['days_received'] as num?)?.toInt() ?? 0,
        fromDate: j['from_date'] as String?,
        toDate: j['to_date'] as String?,
        sleepDays: (j['sleep_days'] as num?)?.toInt() ?? 0,
        hrvDays: (j['hrv_days'] as num?)?.toInt() ?? 0,
        hrDays: (j['hr_days'] as num?)?.toInt() ?? 0,
        respDays: (j['resp_days'] as num?)?.toInt() ?? 0,
        trDays: (j['tr_days'] as num?)?.toInt() ?? 0,
        workoutsFetched: (j['workouts_fetched'] as num?)?.toInt() ?? 0,
        partialErrors: [
          if (j['partial_errors'] is List)
            for (final e in j['partial_errors'] as List) e.toString(),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  /// Human-readable anonymized text report safe to copy/share for debugging.
  String toAnonymizedReport({
    int? localGarminDays,
    int? localWorkouts,
    String? localDateRange,
    String? sourceMode,
    String? readinessMode,
  }) {
    final dt = DateTime.fromMillisecondsSinceEpoch(
      syncedAtMs,
    ).toIso8601String();
    final buf = StringBuffer()
      ..writeln('OpenWhoop Garmin — Anonymisierte Sync-Diagnose')
      ..writeln('Zeitpunkt (lokal): $dt')
      ..writeln(
        'Datenquelle: ${sourceMode ?? 'garmin'} | Readiness: ${readinessMode ?? 'openstrap'}',
      )
      ..writeln(
        'Sync-Fenster: ${fromDate ?? '—'} .. ${toDate ?? '—'} ($daysReceived/$daysRequested Tage)',
      )
      ..writeln(
        'Empfangene Ströme: Schlaf=$sleepDays, HRV=$hrvDays, 2-Min-HR=$hrDays, '
        'Atmung=$respDays, TrainingReadiness=$trDays, Workouts=$workoutsFetched',
      );
    if (localGarminDays != null) {
      buf.writeln(
        'Lokaler Bestand: $localGarminDays Garmin-Tage, '
        '${localWorkouts ?? 0} Workouts (${localDateRange ?? '—'})',
      );
    }
    if (partialErrors.isEmpty) {
      buf.writeln('Teilfehler: keine');
    } else {
      buf.writeln(
        'Teilfehler (${partialErrors.length}): ${partialErrors.take(15).join(', ')}',
      );
    }
    return buf.toString().trimRight();
  }
}

class GarminMfaRequired implements Exception {
  final String message;
  const GarminMfaRequired([
    this.message = 'Garmin verlangt einen 2FA-Bestätigungscode.',
  ]);
  static String userMessage(Object error) => error is GarminAuthException
      ? error.message
      : 'Garmin-Daten konnten nicht verarbeitet werden. Bitte erneut versuchen.';

  @override
  String toString() => message;
}

class GarminTokens {
  final String diToken;
  final String diRefreshToken;
  final String diClientId;
  final String? displayName;

  /// Optional epoch-seconds expiry of [diToken] for proactive refresh.
  final int? expiresAtSec;

  const GarminTokens({
    required this.diToken,
    required this.diRefreshToken,
    required this.diClientId,
    this.displayName,
    this.expiresAtSec,
  });

  bool get isExpiringSoon {
    if (expiresAtSec == null) return false;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return nowSec >= (expiresAtSec! - 120);
  }

  GarminTokens copyWith({
    String? diToken,
    String? diRefreshToken,
    String? diClientId,
    String? displayName,
    int? expiresAtSec,
  }) => GarminTokens(
    diToken: diToken ?? this.diToken,
    diRefreshToken: diRefreshToken ?? this.diRefreshToken,
    diClientId: diClientId ?? this.diClientId,
    displayName: displayName ?? this.displayName,
    expiresAtSec: expiresAtSec ?? this.expiresAtSec,
  );

  Map<String, dynamic> toJson() => {
    'di_token': diToken,
    'di_refresh_token': diRefreshToken,
    'di_client_id': diClientId,
    'display_name': ?displayName,
    'expires_at_sec': ?expiresAtSec,
  };

  static GarminTokens? tryParse(String raw) {
    try {
      final j = jsonDecode(raw);
      if (j is! Map<String, dynamic>) return null;
      final t = j['di_token'] as String?;
      final r = j['di_refresh_token'] as String?;
      final c = j['di_client_id'] as String?;
      if (t == null ||
          t.isEmpty ||
          r == null ||
          r.isEmpty ||
          c == null ||
          c.isEmpty) {
        return null;
      }
      return GarminTokens(
        diToken: t,
        diRefreshToken: r,
        diClientId: c,
        displayName: j['display_name'] as String?,
        expiresAtSec: (j['expires_at_sec'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }
}

class GarminUserMeta {
  final String? displayName;
  final String? gender;
  final double? weightKg;
  final double? heightCm;
  final int? ageYears;
  final String? watchModel;

  const GarminUserMeta({
    this.displayName,
    this.gender,
    this.weightKg,
    this.heightCm,
    this.ageYears,
    this.watchModel,
  });
}

/// A token response that arrived after [GarminConnectClient.signOut]: the
/// session it belongs to was ended, so it is dropped, not stored.
class _SessionEnded extends GarminAuthException {
  const _SessionEnded() : super('Die Garmin-Sitzung wurde beendet.');
}

class _PendingMfaSession {
  final Map<String, String> cookies;
  final String referer;
  final String serviceUrl;
  final String clientId;
  final DateTime createdAt;

  const _PendingMfaSession({
    required this.cookies,
    required this.referer,
    required this.serviceUrl,
    required this.clientId,
    required this.createdAt,
  });

  bool get isExpired =>
      DateTime.now().difference(createdAt) > const Duration(minutes: 5);
}

class GarminConnectClient extends ChangeNotifier {
  static final GarminConnectClient instance = GarminConnectClient._();

  GarminConnectClient._({http.Client? client})
    : _http = client ?? http.Client(),
      _persistSecure = true,
      _retryDelay = _defaultDelay;

  // Token import must not replace a working session or persist rotated
  // credentials until the new account has actually been verified.
  GarminConnectClient._candidate(this._http, this._retryDelay, this._tokens)
    : _persistSecure = false;

  @visibleForTesting
  GarminConnectClient.forTest(
    this._http, {
    GarminTokens? initialTokens,
    Future<void> Function(Duration)? retryDelay,
  }) : _persistSecure = false,
       _retryDelay = retryDelay ?? _noopDelay,
       _tokens = initialTokens;

  static Future<void> _defaultDelay(Duration d) => Future<void>.delayed(d);
  static Future<void> _noopDelay(Duration _) async {}

  /// Strip bearer tokens, Basic auth headers, cookies, email addresses, and
  /// user display names before exposing any diagnostic or error text.
  static String redactSensitive(String raw, {String? displayName}) {
    var out = raw;
    if (displayName != null && displayName.isNotEmpty) {
      out = out.replaceAll(displayName, '<user>');
    }
    out = out.replaceAll(
      RegExp(r'Bearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false),
      'Bearer <redacted>',
    );
    out = out.replaceAll(
      RegExp(r'Basic\s+[A-Za-z0-9+/=]+', caseSensitive: false),
      'Basic <redacted>',
    );
    out = out.replaceAll(
      RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'),
      '<email>',
    );
    out = out.replaceAll(
      RegExp(
        r'(di_token|di_refresh_token|access_token|refresh_token|password|Cookie)["\s:=]+[^\s",;}]+',
        caseSensitive: false,
      ),
      r'$1=<redacted>',
    );
    return out;
  }

  static const _apple = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );
  static const _macos = MacOsOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );
  static const _android = AndroidOptions();

  static const _kTokensKey = 'garmin_connect_di_tokens';
  static const _kLastSyncPref = 'garmin_last_sync_ms';
  static const _kWatchNamePref = 'garmin_watch_model';
  static const _kLastDiagPref = 'garmin_last_sync_diag_json';

  static const _ssoHost = 'https://sso.garmin.com';
  static const _diTokenUrl =
      'https://diauth.garmin.com/di-oauth2-service/oauth/token';
  static const _connectApi = 'https://connectapi.garmin.com';
  static const _iosSsoClientId = 'GCM_IOS_DARK';
  static const _iosServiceUrl = 'https://mobile.integration.garmin.com/gcm/ios';
  static const _iosLoginUa =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148';
  static const _diGrantType =
      'https://connectapi.garmin.com/di-oauth2-service/oauth/grant/service_ticket';
  static const _diClientIds = [
    'GARMIN_CONNECT_MOBILE_ANDROID_DI_2025Q2',
    'GARMIN_CONNECT_MOBILE_ANDROID_DI_2024Q4',
    'GARMIN_CONNECT_MOBILE_ANDROID_DI',
    'GARMIN_CONNECT_MOBILE_IOS_DI',
  ];
  static const _timeout = Duration(seconds: 25);
  static const _maxRetries = 2;

  final http.Client _http;
  final bool _persistSecure;
  final Future<void> Function(Duration) _retryDelay;
  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  GarminTokens? _tokens;
  _PendingMfaSession? _pendingMfa;
  int? _lastSyncMs;
  String? _watchModel;
  GarminSyncDiagnostics? _lastDiagnostics;
  bool _authFailed = false;
  Future<void>? _loadFuture;
  Future<void>? _refreshInFlight;

  bool get signedIn => _tokens != null;
  bool get authFailed => _authFailed;
  bool get awaitingMfa => _pendingMfa != null && !_pendingMfa!.isExpired;
  String? get displayName => _tokens?.displayName;
  String? get watchModel => _watchModel;
  int? get lastSyncMs => _lastSyncMs;
  GarminSyncDiagnostics? get lastDiagnostics => _lastDiagnostics;

  Map<String, String> _nativeHeaders([Map<String, String>? extra]) => {
    'User-Agent': 'GCM-Android-5.23',
    'X-Garmin-User-Agent':
        'com.garmin.android.apps.connectmobile/5.23; ; '
        'Google/sdk_gphone64_arm64/google; Android/33; Dalvik/2.1.0',
    'X-Garmin-Paired-App-Version': '10861',
    'X-Garmin-Client-Platform': 'Android',
    'X-App-Ver': '10861',
    'X-Lang': 'de',
    'X-GCExperience': 'GC5',
    'Accept-Language': 'de-DE,de;q=0.9,en-US;q=0.8',
    ...?extra,
  };

  static String _basicAuth(String clientId) =>
      'Basic ${base64.encode(utf8.encode('$clientId:'))}';

  /// Race-free cached load.
  Future<void> load() => _loadFuture ??= _doLoad();

  Future<void> _doLoad() async {
    if (_persistSecure) {
      try {
        final raw = await _secure.read(
          key: _kTokensKey,
          iOptions: _apple,
          mOptions: _macos,
          aOptions: _android,
        );
        if (raw != null) _tokens = GarminTokens.tryParse(raw);
      } catch (_) {}
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastSyncMs = prefs.getInt(_kLastSyncPref);
      _watchModel = prefs.getString(_kWatchNamePref);
      _lastDiagnostics = GarminSyncDiagnostics.tryParse(
        prefs.getString(_kLastDiagPref),
      );
    } catch (_) {}
    notifyListeners();
  }

  /// Moves on every [signOut] (and so on every "reset all data"). A request
  /// captures it when it starts; a token it brings back after the epoch moved
  /// belongs to a session the user ended and is never stored (PS-15).
  int _sessionEpoch = 0;

  /// Serializes keychain writes and deletes of the tokens, so a save that is
  /// already writing finishes before [signOut] deletes, and one queued after
  /// sees the epoch moved.
  Future<void> _tokenOps = Future<void>.value();
  Future<T> _withTokenLock<T>(Future<T> Function() body) {
    final previous = _tokenOps;
    final released = Completer<void>();
    _tokenOps = released.future;
    return previous.then((_) => body()).whenComplete(released.complete);
  }

  /// Test seam: the keychain, so a test can hold a save mid-write. Called
  /// with the token JSON to store, or null to delete it.
  @visibleForTesting
  Future<void> Function(String? value)? debugWriteTokens;

  /// Test seam: the current [_sessionEpoch].
  @visibleForTesting
  int get debugSessionEpoch => _sessionEpoch;

  /// Stores [tokens], unless a sign-out (or reset) ran since [epoch] was read
  /// (default: now, for a fresh sign-in). Then it throws and nothing is kept,
  /// neither in the keychain nor in memory.
  Future<void> _saveTokens(GarminTokens tokens, {int? epoch}) {
    final startedAt = epoch ?? _sessionEpoch;
    return _withTokenLock(() async {
      if (startedAt != _sessionEpoch) throw const _SessionEnded();
      final value = jsonEncode(tokens.toJson());
      final write = debugWriteTokens;
      if (write != null) {
        await write(value);
      } else if (_persistSecure) {
        await _secure.write(
          key: _kTokensKey,
          value: value,
          iOptions: _apple,
          mOptions: _macos,
          aOptions: _android,
        );
      }
      if (startedAt != _sessionEpoch) throw const _SessionEnded();
      _tokens = tokens;
      _authFailed = false;
      notifyListeners();
    });
  }

  Future<void> recordSyncSuccess({
    String? watchModel,
    GarminSyncDiagnostics? diagnostics,
  }) async {
    _lastSyncMs = DateTime.now().millisecondsSinceEpoch;
    if (watchModel != null && watchModel.isNotEmpty) {
      _watchModel = watchModel;
    }
    if (diagnostics != null) {
      _lastDiagnostics = diagnostics;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kLastSyncPref, _lastSyncMs!);
      if (_watchModel != null) {
        await prefs.setString(_kWatchNamePref, _watchModel!);
      }
      if (_lastDiagnostics != null) {
        await prefs.setString(
          _kLastDiagPref,
          jsonEncode(_lastDiagnostics!.toJson()),
        );
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> signOut() async {
    // First and synchronously: a refresh or sign-in still waiting on Garmin
    // must not store its tokens after this (see [_saveTokens]).
    _sessionEpoch++;
    _tokens = null;
    _pendingMfa = null;
    _authFailed = false;
    _lastSyncMs = null;
    _watchModel = null;
    _lastDiagnostics = null;
    // Under the token lock: a save already writing the keychain finishes
    // first and is deleted here.
    await _withTokenLock(() async {
      final write = debugWriteTokens;
      if (write != null) return write(null);
      if (_persistSecure) {
        await _secure.delete(
          key: _kTokensKey,
          iOptions: _apple,
          mOptions: _macos,
          aOptions: _android,
        );
      }
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kLastSyncPref);
      await prefs.remove(_kWatchNamePref);
      await prefs.remove(_kLastDiagPref);
    } catch (_) {}
    notifyListeners();
  }

  /// Validate and import an existing `garmin_tokens.json` (`{di_token,
  /// di_refresh_token, di_client_id}`). Tokens are verified against Garmin's
  /// profile endpoint BEFORE being persisted.
  Future<GarminUserMeta> importTokenJson(String rawJson) async {
    final parsed = GarminTokens.tryParse(rawJson.trim());
    if (parsed == null) {
      throw const GarminAuthException(
        'Ungültiges Token-JSON. Erwartet: di_token, di_refresh_token und di_client_id.',
      );
    }
    final epoch = _sessionEpoch;
    final candidate = GarminConnectClient._candidate(
      _http,
      _retryDelay,
      parsed,
    );
    try {
      final meta = await candidate.fetchUserMeta(strictAuth: true);
      if (meta.displayName == null || meta.displayName!.trim().isEmpty) {
        throw const GarminAuthException(
          'Garmin konnte das Konto nicht bestätigen.',
        );
      }
      await _saveTokens(
        candidate._tokens!.copyWith(displayName: meta.displayName),
        epoch: epoch,
      );
      _watchModel = meta.watchModel;
      return meta;
    } finally {
      candidate.dispose();
    }
  }

  /// Sign in natively via Garmin's mobile SSO endpoint and exchange the CAS
  /// service ticket for persistent DI OAuth2 tokens.
  Future<GarminUserMeta> signIn(String email, String password) async {
    final epoch = _sessionEpoch;
    final cookies = <String, String>{};
    final signInUri = Uri.parse('$_ssoHost/mobile/sso/en_US/sign-in').replace(
      queryParameters: {'clientId': _iosSsoClientId, 'service': _iosServiceUrl},
    );

    final http.Response getRes;
    try {
      getRes = await _http
          .get(
            signInUri,
            headers: {
              'User-Agent': _iosLoginUa,
              'Accept':
                  'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              'Accept-Language': 'en-US,en;q=0.9',
            },
          )
          .timeout(_timeout);
    } catch (e) {
      throw _mapTransportError(e, context: 'Garmin Login');
    }
    _absorbCookies(cookies, getRes.headers);
    if (getRes.statusCode == 403 || getRes.statusCode == 429) {
      throw GarminAuthException(
        'Garmin SSO hat die Anfrage blockiert (HTTP ${getRes.statusCode}). '
        'Nutze alternativ „Token-JSON importieren“ oder versuche es später erneut.',
        statusCode: getRes.statusCode,
        isRateLimit: getRes.statusCode == 429,
      );
    }

    final loginUri = Uri.parse('$_ssoHost/mobile/api/login').replace(
      queryParameters: {'clientId': _iosSsoClientId, 'service': _iosServiceUrl},
    );
    final http.Response postRes;
    try {
      postRes = await _http
          .post(
            loginUri,
            headers: {
              'User-Agent': _iosLoginUa,
              'Accept': 'application/json, text/plain, */*',
              'Content-Type': 'application/json',
              'Origin': _ssoHost,
              'Referer': signInUri.toString(),
              if (cookies.isNotEmpty) 'Cookie': _cookieHeader(cookies),
            },
            body: jsonEncode({
              'username': email.trim(),
              'password': password,
              'rememberMe': true,
              'captchaToken': '',
            }),
          )
          .timeout(_timeout);
    } catch (e) {
      throw _mapTransportError(e, context: 'Garmin Login');
    }
    _absorbCookies(cookies, postRes.headers);

    if (postRes.statusCode == 403 || postRes.statusCode == 429) {
      throw GarminAuthException(
        'Garmin hat den Login temporär blockiert (HTTP ${postRes.statusCode}). '
        'Bitte später erneut versuchen oder Token-JSON importieren.',
        statusCode: postRes.statusCode,
        isRateLimit: postRes.statusCode == 429,
      );
    }
    if (postRes.statusCode >= 500) {
      throw GarminAuthException(
        'Garmin Login-Server vorübergehend nicht erreichbar (HTTP ${postRes.statusCode}).',
        statusCode: postRes.statusCode,
        isServerError: true,
      );
    }

    final body = _decodeJsonMap(postRes.body);
    final status = (body?['responseStatus'] as Map?)?['type']?.toString() ?? '';
    if (status == 'MFA_REQUIRED') {
      _pendingMfa = _PendingMfaSession(
        cookies: cookies,
        referer: signInUri.toString(),
        serviceUrl: _iosServiceUrl,
        clientId: _iosSsoClientId,
        createdAt: DateTime.now(),
      );
      notifyListeners();
      throw const GarminMfaRequired();
    }

    final ticket = body?['serviceTicketId']?.toString();
    if (ticket == null || ticket.isEmpty) {
      final isCredErr =
          postRes.statusCode == 401 || status == 'INVALID_CREDENTIALS';
      final msg = isCredErr
          ? 'E-Mail oder Passwort bei Garmin Connect nicht korrekt.'
          : 'Anmeldung fehlgeschlagen (HTTP ${postRes.statusCode}).';
      throw GarminAuthException(
        msg,
        statusCode: postRes.statusCode,
        isInvalidCredentials: isCredErr,
      );
    }

    await _exchangeServiceTicket(ticket, _iosServiceUrl, epoch: epoch);
    final meta = await fetchUserMeta(strictAuth: true);
    if (meta.displayName != null && _tokens != null) {
      await _saveTokens(
        _tokens!.copyWith(displayName: meta.displayName),
        epoch: epoch,
      );
    }
    return meta;
  }

  /// Complete a pending 2FA/MFA challenge after [GarminMfaRequired].
  /// [mfaMethod] is typically `'email'`, `'sms'`, or `'totp'`.
  Future<GarminUserMeta> submitMfa(
    String mfaCode, {
    String mfaMethod = 'email',
  }) async {
    final epoch = _sessionEpoch;
    final pending = _pendingMfa;
    if (pending == null || pending.isExpired) {
      _pendingMfa = null;
      notifyListeners();
      throw const GarminAuthException(
        'Die 2FA-Sitzung ist abgelaufen. Bitte erneut anmelden.',
      );
    }
    final mfaUri = Uri.parse('$_ssoHost/mobile/api/mfa/verifyCode').replace(
      queryParameters: {
        'clientId': pending.clientId,
        'service': pending.serviceUrl,
      },
    );
    final http.Response res;
    try {
      res = await _http
          .post(
            mfaUri,
            headers: {
              'User-Agent': _iosLoginUa,
              'Accept': 'application/json, text/plain, */*',
              'Content-Type': 'application/json',
              'Origin': _ssoHost,
              'Referer': pending.referer,
              if (pending.cookies.isNotEmpty)
                'Cookie': _cookieHeader(pending.cookies),
            },
            body: jsonEncode({
              'mfaMethod': mfaMethod,
              'mfaVerificationCode': mfaCode.trim(),
              'rememberMyBrowser': true,
              'reconsentList': const [],
              'mfaSetup': false,
            }),
          )
          .timeout(_timeout);
    } catch (e) {
      throw _mapTransportError(e, context: '2FA-Bestätigung');
    }

    if (res.statusCode == 429) {
      throw const GarminAuthException(
        'Zu viele 2FA-Versuche (HTTP 429). Bitte kurz warten und erneut versuchen.',
        statusCode: 429,
        isRateLimit: true,
      );
    }
    final body = _decodeJsonMap(res.body);
    final ticket = body?['serviceTicketId']?.toString();
    if (ticket == null || ticket.isEmpty) {
      throw GarminAuthException(
        '2FA-Code wurde nicht akzeptiert (HTTP ${res.statusCode}). Bitte Code & Methode prüfen.',
        statusCode: res.statusCode,
        isInvalidCredentials: true,
      );
    }
    _pendingMfa = null;
    await _exchangeServiceTicket(ticket, pending.serviceUrl, epoch: epoch);
    final meta = await fetchUserMeta(strictAuth: true);
    if (meta.displayName != null && _tokens != null) {
      await _saveTokens(
        _tokens!.copyWith(displayName: meta.displayName),
        epoch: epoch,
      );
    }
    return meta;
  }

  Future<void> _exchangeServiceTicket(
    String ticket,
    String serviceUrl, {
    required int epoch,
  }) async {
    for (final clientId in _diClientIds) {
      final http.Response res;
      try {
        res = await _http
            .post(
              Uri.parse(_diTokenUrl),
              headers: _nativeHeaders({
                'Authorization': _basicAuth(clientId),
                'Accept': 'application/json,text/html;q=0.9,*/*;q=0.8',
                'Content-Type': 'application/x-www-form-urlencoded',
                'Cache-Control': 'no-cache',
              }),
              body: {
                'client_id': clientId,
                'service_ticket': ticket,
                'grant_type': _diGrantType,
                'service_url': serviceUrl,
              },
            )
            .timeout(_timeout);
      } catch (e) {
        throw _mapTransportError(e);
      }
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final j = _decodeJsonMap(res.body);
        final access = j?['access_token']?.toString();
        final refresh = j?['refresh_token']?.toString();
        final expiresIn = _number(j?['expires_in'])?.toInt();
        final expSec = expiresIn != null
            ? (DateTime.now().millisecondsSinceEpoch ~/ 1000) + expiresIn
            : null;
        if (access != null &&
            access.isNotEmpty &&
            refresh != null &&
            refresh.isNotEmpty) {
          await _saveTokens(
            GarminTokens(
              diToken: access,
              diRefreshToken: refresh,
              diClientId: clientId,
              expiresAtSec: expSec,
            ),
            epoch: epoch,
          );
          return;
        }
      }
    }
    throw const GarminAuthException(
      'Garmin DI-Token-Austausch fehlgeschlagen.',
    );
  }

  /// Single-flight DI OAuth2 refresh so concurrent syncs never invalidate a
  /// rotating refresh token.
  Future<void> _refreshDiToken() {
    final existing = _refreshInFlight;
    if (existing != null) return existing;
    final fut = _doRefreshDiToken().whenComplete(() => _refreshInFlight = null);
    _refreshInFlight = fut;
    return fut;
  }

  Future<void> _doRefreshDiToken() async {
    final epoch = _sessionEpoch;
    final cur = _tokens;
    if (cur == null) {
      throw const GarminAuthException('Nicht bei Garmin Connect angemeldet.');
    }
    final http.Response res;
    try {
      res = await _http
          .post(
            Uri.parse(_diTokenUrl),
            headers: _nativeHeaders({
              'Authorization': _basicAuth(cur.diClientId),
              'Accept': 'application/json',
              'Content-Type': 'application/x-www-form-urlencoded',
              'Cache-Control': 'no-cache',
            }),
            body: {
              'grant_type': 'refresh_token',
              'client_id': cur.diClientId,
              'refresh_token': cur.diRefreshToken,
            },
          )
          .timeout(_timeout);
    } catch (e) {
      throw _mapTransportError(e);
    }
    if (!identical(cur, _tokens)) {
      throw const GarminAuthException('Garmin-Sitzung wurde gewechselt.');
    }
    if (res.statusCode == 429 || res.statusCode >= 500) {
      throw GarminAuthException(
        'Garmin kann die Sitzung gerade nicht verlängern. Bitte später erneut versuchen.',
        statusCode: res.statusCode,
        isRateLimit: res.statusCode == 429,
        isServerError: res.statusCode >= 500,
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      _authFailed = true;
      notifyListeners();
      throw GarminAuthException(
        'Garmin Sitzung abgelaufen (HTTP ${res.statusCode}). Bitte neu anmelden.',
        statusCode: res.statusCode,
      );
    }
    final j = _decodeJsonMap(res.body);
    final access = j?['access_token']?.toString();
    final refresh = j?['refresh_token']?.toString() ?? cur.diRefreshToken;
    final expiresIn = _number(j?['expires_in'])?.toInt();
    final expSec = expiresIn != null
        ? (DateTime.now().millisecondsSinceEpoch ~/ 1000) + expiresIn
        : cur.expiresAtSec;
    if (access == null || access.isEmpty) {
      _authFailed = true;
      notifyListeners();
      throw const GarminAuthException('Garmin Refresh lieferte kein Token.');
    }
    await _saveTokens(
      cur.copyWith(
        diToken: access,
        diRefreshToken: refresh,
        expiresAtSec: expSec,
      ),
      epoch: epoch,
    );
  }

  GarminAuthException _mapTransportError(
    Object error, {
    String context = 'Garmin Connect',
  }) {
    if (error is GarminAuthException) return error;
    if (error is TimeoutException) {
      return GarminAuthException(
        'Zeitüberschreitung bei $context. Bitte später erneut versuchen.',
        isTimeout: true,
      );
    }
    if (error is SocketException) {
      return const GarminAuthException(
        'Keine Internetverbindung — Garmin Connect ist offline.',
        isOffline: true,
      );
    }
    if (error is http.ClientException) {
      final msg = error.message.toLowerCase();
      if (msg.contains('socket') ||
          msg.contains('failed host lookup') ||
          msg.contains('network is unreachable') ||
          msg.contains('connection refused')) {
        return const GarminAuthException(
          'Keine Internetverbindung — Garmin Connect ist offline.',
          isOffline: true,
        );
      }
      return GarminAuthException('Netzwerkfehler bei $context.');
    }
    return GarminAuthException('Verbindungsfehler bei $context.');
  }

  Duration _retryWait(http.Response? res, int attempt) {
    final retryAfter = res?.headers['retry-after'];
    if (retryAfter != null) {
      final secs = int.tryParse(retryAfter.trim());
      if (secs != null && secs > 0) {
        return Duration(seconds: secs.clamp(1, 10));
      }
    }
    return Duration(milliseconds: 1200 * (attempt + 1));
  }

  Future<dynamic> _apiGet(
    String path, {
    Map<String, String>? query,
    bool allowRefresh = true,
  }) async {
    final cur = _tokens;
    if (cur == null) {
      throw const GarminAuthException('Nicht bei Garmin Connect angemeldet.');
    }
    if (allowRefresh && cur.isExpiringSoon) {
      await _refreshDiToken();
    }

    for (var attempt = 0; attempt <= _maxRetries; attempt++) {
      final active = _tokens;
      if (active == null) {
        throw const GarminAuthException('Nicht bei Garmin Connect angemeldet.');
      }
      final uri = Uri.parse(
        '$_connectApi$path',
      ).replace(queryParameters: query);
      final http.Response res;
      try {
        res = await _http
            .get(
              uri,
              headers: _nativeHeaders({
                'Authorization': 'Bearer ${active.diToken}',
                'Accept': 'application/json',
              }),
            )
            .timeout(_timeout);
      } on TimeoutException catch (e) {
        if (attempt < _maxRetries) {
          await _retryDelay(_retryWait(null, attempt));
          continue;
        }
        throw _mapTransportError(e);
      } catch (e) {
        // Offline / SocketException fails fast (no retry storm).
        throw _mapTransportError(e);
      }

      if (res.statusCode == 401 && allowRefresh) {
        await _refreshDiToken();
        return _apiGet(path, query: query, allowRefresh: false);
      }
      if (res.statusCode == 401 || res.statusCode == 403) {
        _authFailed = true;
        notifyListeners();
        throw GarminAuthException(
          'Garmin Authentifizierung fehlgeschlagen (HTTP ${res.statusCode}). Bitte neu anmelden.',
          statusCode: res.statusCode,
        );
      }
      if (res.statusCode == 429) {
        if (attempt < _maxRetries) {
          await _retryDelay(_retryWait(res, attempt));
          continue;
        }
        throw const GarminAuthException(
          'Garmin Rate-Limit erreicht (HTTP 429). Bitte in wenigen Minuten erneut synchronisieren.',
          statusCode: 429,
          isRateLimit: true,
        );
      }
      if (res.statusCode == 500 ||
          res.statusCode == 502 ||
          res.statusCode == 503 ||
          res.statusCode == 504) {
        if (attempt < _maxRetries) {
          await _retryDelay(_retryWait(res, attempt));
          continue;
        }
        throw GarminAuthException(
          'Garmin Server vorübergehend nicht erreichbar (HTTP ${res.statusCode}).',
          statusCode: res.statusCode,
          isServerError: true,
        );
      }
      if (res.statusCode >= 500) {
        throw GarminAuthException(
          'Garmin Serverfehler (HTTP ${res.statusCode}).',
          statusCode: res.statusCode,
          isServerError: true,
        );
      }
      if (res.statusCode == 204 || res.statusCode == 404) return null;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw GarminAuthException(
          'Garmin API Fehler ${res.statusCode}.',
          statusCode: res.statusCode,
        );
      }
      if (res.body.trim().isEmpty) return null;
      try {
        return jsonDecode(res.body);
      } on FormatException {
        throw const FormatException('Ungültige Antwort von Garmin Connect.');
      }
    }
    return null;
  }

  Future<String> _requireDisplayName() async {
    if (_tokens?.displayName != null && _tokens!.displayName!.isNotEmpty) {
      return _tokens!.displayName!;
    }
    final epoch = _sessionEpoch;
    final meta = await fetchUserMeta(strictAuth: true);
    if (meta.displayName == null || meta.displayName!.isEmpty) {
      throw const GarminAuthException(
        'Garmin Profil konnte nicht geladen werden.',
      );
    }
    if (_tokens != null) {
      await _saveTokens(
        _tokens!.copyWith(displayName: meta.displayName),
        epoch: epoch,
      );
    }
    return meta.displayName!;
  }

  Future<GarminUserMeta> fetchUserMeta({bool strictAuth = false}) async {
    String? displayName;
    String? gender;
    double? weightKg;
    double? heightCm;
    int? ageYears;
    String? watchModel;

    try {
      final social = await _apiGet('/userprofile-service/socialProfile');
      if (social is Map) {
        displayName = social['displayName']?.toString();
      }
    } on GarminAuthException {
      if (strictAuth) rethrow;
    } catch (_) {
      if (strictAuth) rethrow;
    }

    try {
      final settings = await _apiGet(
        '/userprofile-service/userprofile/user-settings',
      );
      if (settings is Map && settings['userData'] is Map) {
        final ud = settings['userData'] as Map;
        gender = ud['gender']?.toString().toLowerCase();
        final wg = (ud['weight'] as num?)?.toDouble();
        if (wg != null && wg > 0) weightKg = wg > 500 ? wg / 1000.0 : wg;
        final hc = (ud['height'] as num?)?.toDouble();
        if (hc != null && hc > 0) heightCm = hc;
        final birth = DateTime.tryParse(ud['birthDate']?.toString() ?? '');
        if (birth != null) {
          final now = DateTime.now();
          var age = now.year - birth.year;
          if (now.month < birth.month ||
              (now.month == birth.month && now.day < birth.day)) {
            age--;
          }
          if (age > 0 && age < 120) ageYears = age;
        }
      }
    } on GarminAuthException {
      if (strictAuth) rethrow;
    } catch (_) {}

    try {
      final devices = await _apiGet(
        '/device-service/deviceregistration/devices',
      );
      if (devices is List && devices.isNotEmpty && devices.first is Map) {
        watchModel = (devices.first as Map)['productDisplayName']?.toString();
      }
    } on GarminAuthException {
      if (strictAuth) rethrow;
    } catch (_) {}

    return GarminUserMeta(
      displayName: displayName,
      gender: gender,
      weightKg: weightKg,
      heightCm: heightCm,
      ageYears: ageYears,
      watchModel: watchModel,
    );
  }

  static double? _number(Object? raw) {
    final n = double.tryParse(raw?.toString() ?? '');
    return n != null && n.isFinite ? n : null;
  }

  /// Fetch the last [days] days of complete Garmin Connect data.
  ///
  /// Fatal auth (401/403), offline, and rate-limit (429) errors abort cleanly
  /// so no empty day ever overwrites good local data. Single-endpoint partial
  /// failures (e.g. missing HRV, respiration, or training readiness on one day)
  /// are tolerated and surfaced transparently in [GarminSyncDiagnostics].
  Future<
    ({
      List<GarminDayInput> days,
      GarminUserMeta meta,
      GarminSyncDiagnostics diagnostics,
      Map<String, GarminActivityDetail> activityDetails,
    })
  >
  fetchRecentDays({
    int days = 14,
    bool strictNocturnalOnly = true,
    Set<String> skipActivityIds = const {},
    void Function(int done, int total, String currentDate)? onProgress,
    bool Function()? shouldStop,
  }) async {
    // Checked between requests: "reset all data" waits for this fetch, and
    // must not wait for every remaining day of a long backfill.
    void stopIfAsked() {
      if (shouldStop?.call() == true) {
        throw const GarminAuthException('Garmin-Sync wurde abgebrochen.');
      }
    }

    await load();
    stopIfAsked();
    final meta = await fetchUserMeta(strictAuth: true);
    stopIfAsked();
    final dn = Uri.encodeComponent(
      meta.displayName ?? await _requireDisplayName(),
    );

    final today = DateTime.now();
    final start = DateTime.utc(today.year, today.month, today.day - days + 1);
    final startStr = _fmtDate(start);
    final endStr = _fmtDate(today);
    final partialErrors = <String>[];

    // 1. Fetch activities in the date range (+ 1-Hz HR streams for new ones).
    final workoutsByDate = <String, List<GarminWorkoutInput>>{};
    // Series + list fields per activityId. No entry for an id in
    // [skipActivityIds]: its stored series must not be replaced by an empty one.
    final activityDetails = <String, GarminActivityDetail>{};
    var workoutsFetched = 0;
    final rawActs = await _tolerantEndpoint(
      'activities',
      null,
      partialErrors,
      () => _apiGet(
        '/activitylist-service/activities/search/activities',
        query: {
          'startDate': startStr,
          'endDate': endStr,
          'start': '0',
          'limit': '100',
        },
      ),
    );
    if (rawActs is List) {
      for (final act in rawActs) {
        if (act is! Map) continue;
        final startLocal = act['startTimeLocal']?.toString() ?? '';
        if (startLocal.length < 10) continue;
        final dayKey = startLocal.substring(0, 10);
        if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dayKey)) continue;
        final actId = act['activityId']?.toString();
        final beginMs = _number(act['beginTimestamp'])?.round() ?? 0;
        final durSec = _number(act['duration']) ?? 0.0;
        if (beginMs <= 0 || durSec <= 0 || durSec > 86400 * 365) {
          partialErrors.add('activities@$dayKey:invalid');
          continue;
        }
        final hrSeries = <GarminTimedValue>[];
        if (actId != null && !skipActivityIds.contains(actId)) {
          stopIfAsked();
          final det = await _tolerantEndpoint(
            'activity_hr',
            dayKey,
            partialErrors,
            () => _apiGet(
              '/activity-service/activity/$actId/details',
              query: {'maxChartSize': '4000'},
            ),
          );
          if (det is Map<String, dynamic>) {
            hrSeries.addAll(_extractActivityHr(det));
          }
          // Only a detail with samples is kept: a failed or empty response
          // must not mark the activity as fetched (it is retried next sync)
          // nor replace a stored series.
          try {
            final d = activityDetailFromResponse(
              actId,
              act.cast<String, dynamic>(),
              det,
            );
            if (d != null) activityDetails[actId] = d;
          } catch (e) {
            partialErrors.add('activity_detail@$dayKey:parse');
          }
        }
        workoutsFetched++;
        (workoutsByDate[dayKey] ??= <GarminWorkoutInput>[]).add(
          GarminWorkoutInput(
            id: actId,
            sport:
                ((act['activityType'] is Map
                            ? act['activityType']['typeKey']
                            : null) ??
                        'other')
                    .toString(),
            startMs: beginMs,
            endMs: beginMs + (durSec * 1000.0).round(),
            hrSeries: hrSeries,
            garminCaloriesKcal: _number(act['calories']),
            distanceMeters: _number(act['distance']),
            avgHr: _number(act['averageHR']),
            maxHr: _number(act['maxHR']),
          ),
        );
      }
    }

    // 2. Fetch per-day wellness endpoints.
    // Auth/offline/429 abort immediately; single optional stream failures
    // (timeout/5xx on HRV, respiration, or training readiness) degrade cleanly
    // so core HR, sleep, and workouts still sync.
    final out = <GarminDayInput>[];
    // Intraday Body Battery / stress curves (PS-17): only today and
    // yesterday, so a sync costs two extra requests however long the window
    // (a 90-day backfill included). Display-only; never read by a metric.
    final intradayDates = {
      _fmtDate(DateTime(today.year, today.month, today.day)),
      _fmtDate(DateTime(today.year, today.month, today.day - 1)),
    };
    var sleepDays = 0;
    var hrvDays = 0;
    var hrDays = 0;
    var respDays = 0;
    var trDays = 0;

    for (var i = 0; i < days; i++) {
      final dateStr = _fmtDate(start.add(Duration(days: i)));
      onProgress?.call(i, days, dateStr);
      stopIfAsked();
      final dayErrStart = partialErrors.length;

      final summary = await _safeDayEndpoint(
        'summary',
        dateStr,
        partialErrors,
        () => _apiGet(
          '/usersummary-service/usersummary/daily/$dn',
          query: {'calendarDate': dateStr},
        ),
      );
      final heartRates = await _safeDayEndpoint(
        'hr',
        dateStr,
        partialErrors,
        () => _apiGet(
          '/wellness-service/wellness/dailyHeartRate/$dn',
          query: {'date': dateStr},
        ),
      );
      final hrv = await _safeDayEndpoint(
        'hrv',
        dateStr,
        partialErrors,
        () => _apiGet('/hrv-service/hrv/$dateStr'),
      );
      final sleep = await _safeDayEndpoint(
        'sleep',
        dateStr,
        partialErrors,
        () => _apiGet(
          '/wellness-service/wellness/dailySleepData/$dn',
          query: {'date': dateStr, 'nonSleepBufferMinutes': '60'},
        ),
      );
      final respiration = await _safeDayEndpoint(
        'respiration',
        dateStr,
        partialErrors,
        () => _apiGet('/wellness-service/wellness/daily/respiration/$dateStr'),
      );
      final rawTr = await _tolerantEndpoint(
        'training_readiness',
        dateStr,
        partialErrors,
        () => _apiGet('/metrics-service/metrics/trainingreadiness/$dateStr'),
      );
      final trainingReadiness = _pickTrainingReadiness(rawTr);

      // If ALL 6 endpoints for a day failed with errors, abort rather than
      // pretending the day was empty.
      final dayErrors = partialErrors.length - dayErrStart;
      if (dayErrors >= 6 &&
          summary == null &&
          heartRates == null &&
          sleep == null &&
          hrv == null) {
        throw const GarminAuthException(
          'Garmin Connect ist vorübergehend nicht erreichbar (alle Tages-Endpunkte fehlgeschlagen).',
          isServerError: true,
        );
      }

      // After the outage check: the curve is optional and must neither count
      // toward "every endpoint failed" nor fail the day.
      Map<String, dynamic>? dailyStress;
      if (intradayDates.contains(dateStr)) {
        stopIfAsked();
        dailyStress = await _fetchDailyStress(dateStr, partialErrors);
        stopIfAsked();
      }

      // A 404 or empty payload is missing data, not a transport outage.
      for (final entry in {
        'summary': summary,
        'hr': heartRates,
        'hrv': hrv,
        'sleep': sleep,
        'respiration': respiration,
        'training_readiness': trainingReadiness,
      }.entries) {
        final prefix = '${entry.key}@$dateStr:';
        if ((entry.value == null || entry.value!.isEmpty) &&
            !partialErrors.skip(dayErrStart).any((e) => e.startsWith(prefix))) {
          partialErrors.add('${prefix}empty');
        }
      }
      final dayInput = GarminDayInput.fromGarminConnectJson(
        date: dateStr,
        summary: summary,
        heartRates: heartRates,
        hrv: hrv,
        sleep: sleep,
        respiration: respiration,
        trainingReadiness: trainingReadiness,
        dailyStress: dailyStress,
        workouts: workoutsByDate[dateStr] ?? const [],
        strictNocturnalOnly: strictNocturnalOnly,
      );
      if ((dayInput.sleep?.effectiveSleepSec ?? 0) > 0) sleepDays++;
      if (dayInput.hrvNightlyMs != null || dayInput.hrv5MinSeries.isNotEmpty) {
        hrvDays++;
      }
      if (dayInput.hrSeries.isNotEmpty) hrDays++;
      if (dayInput.respRate != null) respDays++;
      if (dayInput.garminTrainingReadiness != null) trDays++;
      if (dayInput.hasObservations) out.add(dayInput);
    }
    onProgress?.call(days, days, endStr);
    final diag = GarminSyncDiagnostics(
      syncedAtMs: DateTime.now().millisecondsSinceEpoch,
      daysRequested: days,
      daysReceived: out.length,
      fromDate: startStr,
      toDate: endStr,
      sleepDays: sleepDays,
      hrvDays: hrvDays,
      hrDays: hrDays,
      respDays: respDays,
      trDays: trDays,
      workoutsFetched: workoutsFetched,
      partialErrors: List<String>.unmodifiable(partialErrors),
    );
    // AppState records success only after the local import completes.
    return (
      days: out,
      meta: meta,
      diagnostics: diag,
      activityDetails: activityDetails,
    );
  }

  /// The training-readiness entry of a day: the one after waking, else the
  /// first.
  static Map<String, dynamic>? _pickTrainingReadiness(Object? rawTr) {
    if (rawTr is List && rawTr.isNotEmpty) {
      final wake = rawTr.whereType<Map<String, dynamic>>().where(
        (m) => m['inputContext'] == 'AFTER_WAKEUP_RESET',
      );
      return wake.isNotEmpty
          ? wake.first
          : rawTr.whereType<Map<String, dynamic>>().firstOrNull;
    }
    return rawTr is Map<String, dynamic> ? rawTr : null;
  }

  /// Fetch the night of each of [dates] again (PS-18): sleep, HRV and sleep
  /// respiration. When a night came back, also the rest of that day as
  /// [fetchRecentDays] fetches it: the daily summary (resting HR, see
  /// [strictNocturnalOnly]), the daily HR series (the cached one predates
  /// the night and lacks its samples) and training readiness. Three or six
  /// requests per date, in order.
  ///
  /// A rate limit (429), an auth error (401/403) or a lost connection ends
  /// the pass quietly: the dates answered so far are returned with
  /// `interrupted: true`, the rest stay untried. A single endpoint failing
  /// (5xx, timeout, bad payload) is tolerated and the date is reported in
  /// `errored` (when every request of a date failed, only there, not in
  /// `tried`).
  ///
  /// Both checks run between requests: [shouldStop] (a reset) throws, like
  /// [fetchRecentDays]; [outOfTime] (the caller's time budget) ends the pass
  /// like a rate limit, dropping the date it was in the middle of.
  Future<NightFetchResult> fetchNightDays({
    required List<String> dates,
    String? displayName,
    bool strictNocturnalOnly = true,
    bool Function()? shouldStop,
    bool Function()? outOfTime,
  }) async {
    void stopIfAsked() {
      if (shouldStop?.call() == true) {
        throw const GarminAuthException('Garmin-Sync wurde abgebrochen.');
      }
    }

    final days = <GarminDayInput>[];
    final tried = <String>{};
    final errored = <String>{};
    NightFetchResult result({required bool interrupted}) => (
      days: days,
      tried: tried,
      errored: errored,
      interrupted: interrupted,
    );
    if (dates.isEmpty) return result(interrupted: false);
    await load();
    stopIfAsked();
    try {
      final name = displayName != null && displayName.isNotEmpty
          ? displayName
          : await _requireDisplayName();
      final dn = Uri.encodeComponent(name);
      for (final dateStr in dates) {
        final errors = <String>[];
        var requests = 0;
        Future<dynamic> ask(String stream, Future<dynamic> Function() call) {
          stopIfAsked();
          if (outOfTime?.call() == true) throw const _NightPassOutOfTime();
          requests++;
          return _tolerantEndpoint(stream, dateStr, errors, call);
        }

        Map<String, dynamic>? map(Object? raw) =>
            raw is Map<String, dynamic> ? raw : null;

        final sleep = map(
          await ask(
            'sleep',
            () => _apiGet(
              '/wellness-service/wellness/dailySleepData/$dn',
              query: {'date': dateStr, 'nonSleepBufferMinutes': '60'},
            ),
          ),
        );
        final hrv = map(
          await ask('hrv', () => _apiGet('/hrv-service/hrv/$dateStr')),
        );
        final respiration = map(
          await ask(
            'respiration',
            () => _apiGet(
              '/wellness-service/wellness/daily/respiration/$dateStr',
            ),
          ),
        );
        final night = GarminDayInput.fromGarminConnectJson(
          date: dateStr,
          hrv: hrv,
          sleep: sleep,
          respiration: respiration,
          strictNocturnalOnly: strictNocturnalOnly,
        );
        Map<String, dynamic>? summary;
        Map<String, dynamic>? heartRates;
        Map<String, dynamic>? trainingReadiness;
        if (hasNightValues(night)) {
          summary = map(
            await ask(
              'summary',
              () => _apiGet(
                '/usersummary-service/usersummary/daily/$dn',
                query: {'calendarDate': dateStr},
              ),
            ),
          );
          heartRates = map(
            await ask(
              'hr',
              () => _apiGet(
                '/wellness-service/wellness/dailyHeartRate/$dn',
                query: {'date': dateStr},
              ),
            ),
          );
          trainingReadiness = _pickTrainingReadiness(
            await ask(
              'training_readiness',
              () => _apiGet(
                '/metrics-service/metrics/trainingreadiness/$dateStr',
              ),
            ),
          );
        }
        if (errors.isNotEmpty) errored.add(dateStr);
        if (errors.length >= requests) continue;
        tried.add(dateStr);
        days.add(
          summary == null && heartRates == null && trainingReadiness == null
              ? night
              : GarminDayInput.fromGarminConnectJson(
                  date: dateStr,
                  summary: summary,
                  heartRates: heartRates,
                  hrv: hrv,
                  sleep: sleep,
                  respiration: respiration,
                  trainingReadiness: trainingReadiness,
                  strictNocturnalOnly: strictNocturnalOnly,
                ),
        );
      }
    } on _NightPassOutOfTime {
      return result(interrupted: true);
    } on GarminAuthException {
      // Only fatal errors get here (see [_tolerantEndpoint]): a rate limit,
      // auth, no connection, no profile. A reset stop stays a throw.
      if (shouldStop?.call() == true) rethrow;
      return result(interrupted: true);
    }
    return result(interrupted: false);
  }

  /// Fetch an endpoint with partial-failure tolerance:
  /// - Auth (401/403), offline, and rate-limit (429) ALWAYS abort.
  /// - Single-endpoint server errors (5xx), timeouts, or malformed payloads are
  ///   recorded in [partialErrors] (anonymized) and return null so other streams
  ///   for the same day still complete cleanly.
  Future<dynamic> _tolerantEndpoint(
    String streamName,
    String? dateStr,
    List<String> partialErrors,
    Future<dynamic> Function() call,
  ) async {
    try {
      return await call();
    } on GarminAuthException catch (e) {
      if (e.isOffline ||
          e.isRateLimit ||
          e.statusCode == 401 ||
          e.statusCode == 403) {
        rethrow;
      }
      final code = e.isTimeout
          ? 'timeout'
          : (e.statusCode != null ? 'http_${e.statusCode}' : 'error');
      partialErrors.add(
        dateStr != null ? '$streamName@$dateStr:$code' : '$streamName:$code',
      );
      return null;
    } on FormatException {
      partialErrors.add(
        dateStr != null ? '$streamName@$dateStr:parse' : '$streamName:parse',
      );
      return null;
    }
  }

  /// `dailyStress` for one day (PS-17), or null. Unlike the core streams a
  /// failure here never aborts the sync, rate limit and timeouts included:
  /// the curve is display-only and the next sync asks again. Only a rejected
  /// login (401/403) or an ended session still propagates, because every
  /// later request would fail the same way.
  Future<Map<String, dynamic>?> _fetchDailyStress(
    String dateStr,
    List<String> partialErrors,
  ) async {
    try {
      final res = await _apiGet(
        '/wellness-service/wellness/dailyStress/$dateStr',
      );
      return res is Map<String, dynamic> ? res : null;
    } on GarminAuthException catch (e) {
      // A 429 aborts like on every other endpoint: the next requests would
      // only run into the same limit.
      if (e is _SessionEnded ||
          e.statusCode == 401 ||
          e.statusCode == 403 ||
          e.isRateLimit) {
        rethrow;
      }
      final code = e.isTimeout
          ? 'timeout'
          : e.isOffline
              ? 'offline'
              : (e.statusCode != null ? 'http_${e.statusCode}' : 'error');
      partialErrors.add('daily_stress@$dateStr:$code');
      return null;
    } on FormatException {
      partialErrors.add('daily_stress@$dateStr:parse');
      return null;
    }
  }

  Future<Map<String, dynamic>?> _safeDayEndpoint(
    String streamName,
    String dateStr,
    List<String> partialErrors,
    Future<dynamic> Function() call,
  ) async {
    final res = await _tolerantEndpoint(
      streamName,
      dateStr,
      partialErrors,
      call,
    );
    return res is Map<String, dynamic> ? res : null;
  }

  /// The detail to keep for one activity's `/details` response, or null when
  /// the request failed or the response has no samples: such an activity is
  /// not marked as fetched (retried next sync) and replaces no stored series.
  @visibleForTesting
  static GarminActivityDetail? activityDetailFromResponse(
    String actId,
    Map<String, dynamic> listItem,
    Object? response,
  ) {
    if (response is! Map<String, dynamic>) return null;
    final d = GarminActivityDetail.fromGarmin(
      activityId: actId,
      listItem: listItem,
      details: response,
    );
    return d.samples.isEmpty ? null : d;
  }

  static List<GarminTimedValue> _extractActivityHr(
    Map<String, dynamic> details,
  ) {
    final descs = details['metricDescriptors'];
    final metrics = details['activityDetailMetrics'];
    if (descs is! List || metrics is! List) return const [];
    int? tsIdx;
    int? hrIdx;
    for (final d in descs) {
      if (d is! Map) continue;
      final key = (d['key'] ?? '').toString().toLowerCase();
      final idx = _number(d['metricsIndex'])?.toInt();
      if (idx == null || idx < 0) continue;
      if (key == 'directtimestamp' || key == 'timestamp') tsIdx = idx;
      if (key == 'directheartrate' || key == 'heartrate') hrIdx = idx;
    }
    if (tsIdx == null || hrIdx == null) return const [];
    final out = <GarminTimedValue>[];
    for (final row in metrics) {
      if (row is! Map || row['metrics'] is! List) continue;
      final vals = row['metrics'] as List;
      if (tsIdx < vals.length && hrIdx < vals.length) {
        final t = _number(vals[tsIdx]);
        final h = _number(vals[hrIdx]);
        if (t != null && t > 0 && h != null && h > 0 && h <= 250) {
          out.add(GarminTimedValue(t.round(), h.toDouble()));
        }
      }
    }
    return out;
  }

  static String _fmtDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static Map<String, dynamic>? _decodeJsonMap(String raw) {
    try {
      final d = jsonDecode(raw);
      return d is Map<String, dynamic> ? d : null;
    } catch (_) {
      return null;
    }
  }

  static void _absorbCookies(
    Map<String, String> jar,
    Map<String, String> headers,
  ) {
    final setCookie = headers['set-cookie'];
    if (setCookie == null || setCookie.isEmpty) return;
    final parts = setCookie.split(RegExp(r',(?=\s*[^;=,\s]+=)'));
    for (final part in parts) {
      final pair = part.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq > 0) {
        jar[pair.substring(0, eq).trim()] = pair.substring(eq + 1).trim();
      }
    }
  }

  static String _cookieHeader(Map<String, String> jar) =>
      jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
}
