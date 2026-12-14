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

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:openstrap_analytics/garmin.dart';
import 'package:shared_preferences/shared_preferences.dart';

class GarminAuthException implements Exception {
  final String message;
  final int? statusCode;
  final bool isRateLimit;
  final bool isServerError;
  const GarminAuthException(
    this.message, {
    this.statusCode,
    this.isRateLimit = false,
    this.isServerError = false,
  });
  @override
  String toString() => message;
}

class GarminMfaRequired implements Exception {
  final String message;
  const GarminMfaRequired([
    this.message = 'Garmin verlangt einen 2FA-Bestätigungscode.',
  ]);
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
  }) =>
      GarminTokens(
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
      : _http = client ?? http.Client();

  @visibleForTesting
  GarminConnectClient.forTest(this._http);

  static const _apple =
      IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device);
  static const _macos = MacOsOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );
  static const _android = AndroidOptions();

  static const _kTokensKey = 'garmin_connect_di_tokens';
  static const _kLastSyncPref = 'garmin_last_sync_ms';
  static const _kWatchNamePref = 'garmin_watch_model';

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

  final http.Client _http;
  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  GarminTokens? _tokens;
  _PendingMfaSession? _pendingMfa;
  int? _lastSyncMs;
  String? _watchModel;
  bool _authFailed = false;
  Future<void>? _loadFuture;
  Future<void>? _refreshInFlight;

  bool get signedIn => _tokens != null;
  bool get authFailed => _authFailed;
  bool get awaitingMfa => _pendingMfa != null && !_pendingMfa!.isExpired;
  String? get displayName => _tokens?.displayName;
  String? get watchModel => _watchModel;
  int? get lastSyncMs => _lastSyncMs;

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
    try {
      final raw = await _secure.read(
        key: _kTokensKey,
        iOptions: _apple,
        mOptions: _macos,
        aOptions: _android,
      );
      if (raw != null) _tokens = GarminTokens.tryParse(raw);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastSyncMs = prefs.getInt(_kLastSyncPref);
      _watchModel = prefs.getString(_kWatchNamePref);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _saveTokens(GarminTokens tokens) async {
    _tokens = tokens;
    _authFailed = false;
    await _secure.write(
      key: _kTokensKey,
      value: jsonEncode(tokens.toJson()),
      iOptions: _apple,
      mOptions: _macos,
      aOptions: _android,
    );
    notifyListeners();
  }

  Future<void> recordSyncSuccess({String? watchModel}) async {
    _lastSyncMs = DateTime.now().millisecondsSinceEpoch;
    if (watchModel != null && watchModel.isNotEmpty) {
      _watchModel = watchModel;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kLastSyncPref, _lastSyncMs!);
    if (_watchModel != null) {
      await prefs.setString(_kWatchNamePref, _watchModel!);
    }
    notifyListeners();
  }

  Future<void> signOut() async {
    _tokens = null;
    _pendingMfa = null;
    _authFailed = false;
    _lastSyncMs = null;
    _watchModel = null;
    await _secure.delete(
      key: _kTokensKey,
      iOptions: _apple,
      mOptions: _macos,
      aOptions: _android,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kLastSyncPref);
    await prefs.remove(_kWatchNamePref);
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
    final previous = _tokens;
    _tokens = parsed;
    try {
      final meta = await fetchUserMeta(strictAuth: true);
      final verified = parsed.copyWith(displayName: meta.displayName);
      await _saveTokens(verified);
      if (meta.watchModel != null) {
        await recordSyncSuccess(watchModel: meta.watchModel);
      }
      return meta;
    } catch (e) {
      _tokens = previous;
      rethrow;
    }
  }

  /// Sign in natively via Garmin's mobile SSO endpoint and exchange the CAS
  /// service ticket for persistent DI OAuth2 tokens.
  Future<GarminUserMeta> signIn(String email, String password) async {
    final cookies = <String, String>{};
    final signInUri = Uri.parse('$_ssoHost/mobile/sso/en_US/sign-in').replace(
      queryParameters: {
        'clientId': _iosSsoClientId,
        'service': _iosServiceUrl,
      },
    );

    final getRes = await _http.get(
      signInUri,
      headers: {
        'User-Agent': _iosLoginUa,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9',
      },
    ).timeout(_timeout);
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
      queryParameters: {
        'clientId': _iosSsoClientId,
        'service': _iosServiceUrl,
      },
    );
    final postRes = await _http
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
    _absorbCookies(cookies, postRes.headers);

    if (postRes.statusCode == 403 || postRes.statusCode == 429) {
      throw GarminAuthException(
        'Garmin hat den Login temporär blockiert (HTTP ${postRes.statusCode}). '
        'Bitte später erneut versuchen oder Token-JSON importieren.',
        statusCode: postRes.statusCode,
        isRateLimit: postRes.statusCode == 429,
      );
    }

    final body = _decodeJsonMap(postRes.body);
    final status =
        (body?['responseStatus'] as Map?)?['type']?.toString() ?? '';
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
      final msg =
          (body?['responseStatus'] as Map?)?['message']?.toString() ??
              'Anmeldung fehlgeschlagen (HTTP ${postRes.statusCode}).';
      throw GarminAuthException(msg, statusCode: postRes.statusCode);
    }

    await _exchangeServiceTicket(ticket, _iosServiceUrl);
    final meta = await fetchUserMeta(strictAuth: true);
    if (meta.displayName != null && _tokens != null) {
      await _saveTokens(_tokens!.copyWith(displayName: meta.displayName));
    }
    return meta;
  }

  /// Complete a pending 2FA/MFA challenge after [GarminMfaRequired].
  /// [mfaMethod] is typically `'email'`, `'sms'`, or `'totp'`.
  Future<GarminUserMeta> submitMfa(
    String mfaCode, {
    String mfaMethod = 'email',
  }) async {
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
    final res = await _http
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

    final body = _decodeJsonMap(res.body);
    final ticket = body?['serviceTicketId']?.toString();
    if (ticket == null || ticket.isEmpty) {
      throw GarminAuthException(
        '2FA-Code wurde nicht akzeptiert (HTTP ${res.statusCode}).',
        statusCode: res.statusCode,
      );
    }
    _pendingMfa = null;
    await _exchangeServiceTicket(ticket, pending.serviceUrl);
    final meta = await fetchUserMeta(strictAuth: true);
    if (meta.displayName != null && _tokens != null) {
      await _saveTokens(_tokens!.copyWith(displayName: meta.displayName));
    }
    return meta;
  }

  Future<void> _exchangeServiceTicket(String ticket, String serviceUrl) async {
    for (final clientId in _diClientIds) {
      final res = await _http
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
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final j = _decodeJsonMap(res.body);
        final access = j?['access_token']?.toString();
        final refresh = j?['refresh_token']?.toString();
        final expiresIn = (j?['expires_in'] as num?)?.toInt();
        final expSec = expiresIn != null
            ? (DateTime.now().millisecondsSinceEpoch ~/ 1000) + expiresIn
            : null;
        if (access != null &&
            access.isNotEmpty &&
            refresh != null &&
            refresh.isNotEmpty) {
          await _saveTokens(GarminTokens(
            diToken: access,
            diRefreshToken: refresh,
            diClientId: clientId,
            expiresAtSec: expSec,
          ));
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
    final cur = _tokens;
    if (cur == null) {
      throw const GarminAuthException('Nicht bei Garmin Connect angemeldet.');
    }
    final res = await _http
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
    final expiresIn = (j?['expires_in'] as num?)?.toInt();
    final expSec = expiresIn != null
        ? (DateTime.now().millisecondsSinceEpoch ~/ 1000) + expiresIn
        : cur.expiresAtSec;
    if (access == null || access.isEmpty) {
      _authFailed = true;
      notifyListeners();
      throw const GarminAuthException('Garmin Refresh lieferte kein Token.');
    }
    await _saveTokens(cur.copyWith(
      diToken: access,
      diRefreshToken: refresh,
      expiresAtSec: expSec,
    ));
  }

  String _sanitizePathForError(String path) {
    final dn = _tokens?.displayName;
    if (dn != null && dn.isNotEmpty) {
      return path.replaceAll(dn, '<user>');
    }
    return path;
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
    final active = _tokens!;
    final uri = Uri.parse('$_connectApi$path').replace(queryParameters: query);
    final res = await _http
        .get(
          uri,
          headers: _nativeHeaders({
            'Authorization': 'Bearer ${active.diToken}',
            'Accept': 'application/json',
          }),
        )
        .timeout(_timeout);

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
      throw const GarminAuthException(
        'Garmin Rate-Limit erreicht (HTTP 429). Bitte in wenigen Minuten erneut synchronisieren.',
        statusCode: 429,
        isRateLimit: true,
      );
    }
    if (res.statusCode >= 500) {
      throw GarminAuthException(
        'Garmin Server vorübergehend nicht erreichbar (HTTP ${res.statusCode}).',
        statusCode: res.statusCode,
        isServerError: true,
      );
    }
    if (res.statusCode == 204 || res.statusCode == 404) return null;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw GarminAuthException(
        'Garmin API Fehler ${res.statusCode} auf ${_sanitizePathForError(path)}',
        statusCode: res.statusCode,
      );
    }
    if (res.body.trim().isEmpty) return null;
    return jsonDecode(res.body);
  }

  Future<String> _requireDisplayName() async {
    if (_tokens?.displayName != null && _tokens!.displayName!.isNotEmpty) {
      return _tokens!.displayName!;
    }
    final meta = await fetchUserMeta(strictAuth: true);
    if (meta.displayName == null || meta.displayName!.isEmpty) {
      throw const GarminAuthException(
        'Garmin Profil konnte nicht geladen werden.',
      );
    }
    if (_tokens != null) {
      await _saveTokens(_tokens!.copyWith(displayName: meta.displayName));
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
      final settings =
          await _apiGet('/userprofile-service/userprofile/user-settings');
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
      final devices =
          await _apiGet('/device-service/deviceregistration/devices');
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

  /// Fetch the last [days] days of complete Garmin Connect data.
  ///
  /// Throws [GarminAuthException] on 401/403/429/5xx instead of silently
  /// returning empty days. [skipActivityIds] avoids re-fetching 1-Hz HR details
  /// for workouts already persisted locally.
  Future<({List<GarminDayInput> days, GarminUserMeta meta})> fetchRecentDays({
    int days = 14,
    bool strictNocturnalOnly = true,
    Set<String> skipActivityIds = const {},
    void Function(int done, int total, String currentDate)? onProgress,
  }) async {
    await load();
    final meta = await fetchUserMeta(strictAuth: true);
    final dn = meta.displayName ?? await _requireDisplayName();

    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day)
        .subtract(Duration(days: days - 1));
    final startStr = _fmtDate(start);
    final endStr = _fmtDate(today);

    // 1. Fetch activities in the date range (+ 1-Hz HR streams for new ones).
    final workoutsByDate = <String, List<GarminWorkoutInput>>{};
    final rawActs = await _apiGet(
      '/activitylist-service/activities/search/activities',
      query: {
        'startDate': startStr,
        'endDate': endStr,
        'start': '0',
        'limit': '100',
      },
    );
    if (rawActs is List) {
      for (final act in rawActs) {
        if (act is! Map) continue;
        final startLocal = act['startTimeLocal']?.toString() ?? '';
        if (startLocal.length < 10) continue;
        final dayKey = startLocal.substring(0, 10);
        final actId = act['activityId']?.toString();
        final beginMs = (act['beginTimestamp'] as num?)?.round() ?? 0;
        final durSec = (act['duration'] as num?)?.toDouble() ?? 0.0;
        final hrSeries = <GarminTimedValue>[];
        if (actId != null && !skipActivityIds.contains(actId)) {
          final det = await _apiGet(
            '/activity-service/activity/$actId/details',
            query: {'maxChartSize': '4000'},
          );
          if (det is Map<String, dynamic>) {
            hrSeries.addAll(_extractActivityHr(det));
          }
        }
        (workoutsByDate[dayKey] ??= <GarminWorkoutInput>[]).add(
          GarminWorkoutInput(
            id: actId,
            sport: ((act['activityType'] as Map?)?['typeKey'] ?? 'other')
                .toString(),
            startMs: beginMs,
            endMs: beginMs + (durSec * 1000.0).round(),
            hrSeries: hrSeries,
            garminCaloriesKcal: (act['calories'] as num?)?.toDouble(),
            distanceMeters: (act['distance'] as num?)?.toDouble(),
            avgHr: (act['averageHR'] as num?)?.toDouble(),
            maxHr: (act['maxHR'] as num?)?.toDouble(),
          ),
        );
      }
    }

    // 2. Fetch per-day wellness endpoints (critical auth/429/5xx errors abort!).
    final out = <GarminDayInput>[];
    for (var i = 0; i < days; i++) {
      final dateStr = _fmtDate(start.add(Duration(days: i)));
      onProgress?.call(i, days, dateStr);

      final summary = await _safeDayEndpoint(
        () => _apiGet(
          '/usersummary-service/usersummary/daily/$dn',
          query: {'calendarDate': dateStr},
        ),
      );
      final heartRates = await _safeDayEndpoint(
        () => _apiGet(
          '/wellness-service/wellness/dailyHeartRate/$dn',
          query: {'date': dateStr},
        ),
      );
      final hrv = await _safeDayEndpoint(
        () => _apiGet('/hrv-service/hrv/$dateStr'),
      );
      final sleep = await _safeDayEndpoint(
        () => _apiGet(
          '/wellness-service/wellness/dailySleepData/$dn',
          query: {'date': dateStr, 'nonSleepBufferMinutes': '60'},
        ),
      );
      final respiration = await _safeDayEndpoint(
        () => _apiGet('/wellness-service/wellness/daily/respiration/$dateStr'),
      );
      final rawTr = await _apiGet(
        '/metrics-service/metrics/trainingreadiness/$dateStr',
      );
      Map<String, dynamic>? trainingReadiness;
      if (rawTr is List && rawTr.isNotEmpty) {
        final wake = rawTr.whereType<Map<String, dynamic>>().where(
              (m) => m['inputContext'] == 'AFTER_WAKEUP_RESET',
            );
        trainingReadiness = wake.isNotEmpty
            ? wake.first
            : rawTr.whereType<Map<String, dynamic>>().firstOrNull;
      } else if (rawTr is Map<String, dynamic>) {
        trainingReadiness = rawTr;
      }

      out.add(GarminDayInput.fromGarminConnectJson(
        date: dateStr,
        summary: summary,
        heartRates: heartRates,
        hrv: hrv,
        sleep: sleep,
        respiration: respiration,
        trainingReadiness: trainingReadiness,
        workouts: workoutsByDate[dateStr] ?? const [],
        strictNocturnalOnly: strictNocturnalOnly,
      ));
    }
    onProgress?.call(days, days, endStr);
    await recordSyncSuccess(watchModel: meta.watchModel);
    return (days: out, meta: meta);
  }

  /// Fetch a per-day map endpoint, rethrowing fatal auth/rate-limit/5xx errors.
  Future<Map<String, dynamic>?> _safeDayEndpoint(
    Future<dynamic> Function() call,
  ) async {
    try {
      final res = await call();
      return res is Map<String, dynamic> ? res : null;
    } on GarminAuthException {
      rethrow;
    }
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
      final idx = (d['metricsIndex'] as num?)?.toInt();
      if (key == 'directtimestamp' || key == 'timestamp') tsIdx = idx;
      if (key == 'directheartrate' || key == 'heartrate') hrIdx = idx;
    }
    if (tsIdx == null || hrIdx == null) return const [];
    final out = <GarminTimedValue>[];
    for (final row in metrics) {
      if (row is! Map || row['metrics'] is! List) continue;
      final vals = row['metrics'] as List;
      if (tsIdx < vals.length && hrIdx < vals.length) {
        final t = vals[tsIdx];
        final h = vals[hrIdx];
        if (t is num && h is num && h > 0) {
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
