// Native German Garmin Connect setup, live sync, GDPR-ZIP import, anonymized
// sync diagnostics & reversible wearable/scoring settings screen.

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../import/garmin_ingest.dart';
import '../../l10n/app_localizations.dart';
import '../../integrations/garmin_connect.dart';
import '../../state/app_state.dart';
import '../../state/wearable_preferences.dart';
import '../screens/long_term_rollups_screen.dart';
import '../ui2.dart';
import 'profile.dart' show SetRow, goto, settingsGroup;

class GarminConnectScreen extends StatefulWidget {
  /// Optional injected client/stats for deterministic widget testing.
  final GarminConnectClient? client;
  final GarminLocalStats? initialStats;

  const GarminConnectScreen({super.key, this.client, this.initialStats});

  @override
  State<GarminConnectScreen> createState() => _GarminConnectScreenState();
}

class _GarminConnectScreenState extends State<GarminConnectScreen> {
  late final GarminConnectClient _garmin =
      widget.client ?? GarminConnectClient.instance;
  final _prefs = WearablePreferences.instance;
  bool _busy = false;
  String? _status;
  GarminCancelToken? _cancelToken;
  GarminLocalStats? _localStats;

  @override
  void initState() {
    super.initState();
    _localStats = widget.initialStats;
    _garmin.addListener(_refresh);
    _prefs.addListener(_refresh);
    _garmin.load();
    _prefs.load();
    if (_localStats == null) {
      _loadLocalStats();
    }
  }

  Future<void> _loadLocalStats() async {
    try {
      final stats = await GarminIngest.loadLocalStats();
      if (mounted) setState(() => _localStats = stats);
    } catch (_) {
      // DB may not be open in minimal widget tests.
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _garmin.removeListener(_refresh);
    _prefs.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _sayError(Object error) {
    if (!mounted) return;
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    if (error is GarminAuthException) {
      if (error.isRateLimit) return _say(l.garminWaitLimit);
      if (error.isOffline || error.isTimeout) return _say(l.garminOfflineMsg);
      if (error.isServerError) return _say(l.garminServerMsg);
      if (error.isInvalidCredentials) return _say(l.garminAuthMsg);
      if (l.localeName.startsWith('de')) return _say(error.message);
      return _say(l.garminRetryMsg);
    }
    // Not a Garmin Connect error (a ZIP that does not parse, a StateError
    // from a running import or reset): the shared user text, as before the
    // auth errors were localized. Its copy is German, so other languages get
    // the localized equivalent.
    _say(l.localeName.startsWith('de')
        ? GarminAuthException.userMessage(error)
        : l.garminRetryMsg);
  }

  void _say(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _signInDialog() async {
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final (String, String)? creds;
    try {
      creds = await showHealthDialog<(String, String)?>(
        context: context,
        builder: (d) => healthAlert(
          title: const Text('Mit Garmin Connect anmelden'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Inoffizieller Client: Zugangsdaten gehen direkt an Garmin; lokal wird nur das verschlüsselte OAuth-Token im Keychain gespeichert. Alternativ funktioniert der offizielle Garmin-GDPR-ZIP-Export ganz ohne Login.',
                style: F.cap,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Garmin E-Mail'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: passCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Passwort'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: const Text('Abbrechen'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.pop(d, (emailCtrl.text.trim(), passCtrl.text)),
              child: const Text('Anmelden'),
            ),
          ],
        ),
      );
    } finally {
      emailCtrl.dispose();
      passCtrl.dispose();
    }
    if (creds == null || creds.$1.isEmpty || creds.$2.isEmpty) return;

    setState(() {
      _busy = true;
      _status = 'Melde bei Garmin Connect an…';
    });
    try {
      final meta = await _garmin.signIn(creds.$1, creds.$2);
      await _applyMetaToProfile(meta);
      _say(
        'Verbunden${meta.watchModel != null ? ' (${meta.watchModel})' : ''}.',
      );
    } on GarminMfaRequired {
      if (!mounted) return;
      await _handleMfaFlow();
    } catch (e) {
      _sayError(e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  Future<void> _handleMfaFlow() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (!mounted) return;
      final res = await _askMfaCode();
      if (res == null || res.$1.isEmpty) return;
      try {
        setState(() => _status = 'Prüfe 2FA-Code…');
        final meta = await _garmin.submitMfa(res.$1, mfaMethod: res.$2);
        await _applyMetaToProfile(meta);
        _say('2FA erfolgreich — Garmin verbunden!');
        return;
      } catch (e) {
        _sayError(e);
        if (!_garmin.awaitingMfa) return;
      }
    }
  }

  Future<(String, String)?> _askMfaCode() async {
    final ctrl = TextEditingController();
    var method = 'email';
    try {
      return await showHealthDialog<(String, String)?>(
        context: context,
        builder: (d) => StatefulBuilder(
          builder: (d, setModal) => healthAlert(
            title: const Text('Garmin 2FA-Code'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: ctrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '6-stelliger Bestätigungscode',
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: method,
                  decoration: const InputDecoration(labelText: '2FA-Methode'),
                  items: const [
                    DropdownMenuItem(value: 'email', child: Text('E-Mail')),
                    DropdownMenuItem(value: 'sms', child: Text('SMS')),
                    DropdownMenuItem(
                      value: 'totp',
                      child: Text('Authenticator-App (TOTP)'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setModal(() => method = v);
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d),
                child: const Text('Abbrechen'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(d, (ctrl.text.trim(), method)),
                child: const Text('Bestätigen'),
              ),
            ],
          ),
        ),
      );
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _importTokenDialog() async {
    final ctrl = TextEditingController();
    final String? raw;
    try {
      raw = await showHealthDialog<String?>(
        context: context,
        builder: (d) => healthAlert(
          title: const Text('Garmin Token-JSON einfügen'),
          content: TextField(
            controller: ctrl,
            maxLines: 5,
            decoration: const InputDecoration(
              hintText:
                  '{"di_token":"...","di_refresh_token":"...","di_client_id":"..."}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: const Text('Abbrechen'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(d, ctrl.text.trim()),
              child: const Text('Importieren'),
            ),
          ],
        ),
      );
    } finally {
      ctrl.dispose();
    }
    if (raw == null || raw.isEmpty) return;

    setState(() {
      _busy = true;
      _status = 'Prüfe Garmin-Token…';
    });
    try {
      final meta = await _garmin.importTokenJson(raw);
      await _applyMetaToProfile(meta);
      _say(
        'Garmin-Token verbunden${meta.watchModel != null ? ' (${meta.watchModel})' : ''}.',
      );
    } catch (e) {
      _sayError(e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  Future<void> _applyMetaToProfile(GarminUserMeta meta) async {
    if (!mounted) return;
    try {
      final app = context.read<AppState>();
      await app.seedProfileFromGarminMeta(meta);
    } catch (_) {}
  }

  Future<void> _syncNow({required int days}) async {
    if (_busy) return;
    final app = context.read<AppState>();
    setState(() {
      _busy = true;
      _status = 'Lade $days Tage von Garmin Connect…';
    });
    try {
      final GarminIngestResult res = await app.syncGarmin(
        days: days,
        onProgress: (done, total, label) {
          if (!mounted) return;
          setState(() => _status = '$label ($done/$total)');
        },
      );
      await _loadLocalStats();
      final skippedNote = res.daysSkippedMeasured > 0
          ? ' (${res.daysSkippedMeasured} gemessene 1-Hz-Tage geschützt)'
          : '';
      final diag = _garmin.lastDiagnostics;
      final partialNote = (diag != null && diag.hasPartialErrors)
          ? ' · ${diag.partialErrors.length} Teilmetrik(en) fehlten'
          : '';
      _say(
        '${res.daysWritten} Tage & ${res.workoutsWritten} Workouts synchronisiert$skippedNote$partialNote.',
      );
    } catch (e) {
      _sayError(e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  Future<void> _importGdprZip() async {
    if (_busy) return;
    final pick = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final path = pick?.files.single.path;
    if (path == null || !mounted) return;
    final app = context.read<AppState>();
    final token = GarminCancelToken();

    setState(() {
      _busy = true;
      _cancelToken = token;
      _status = 'Streame & berechne Garmin-Datenexport…';
    });
    try {
      final res = await app.importGarminGdprZip(
        path,
        cancelToken: token,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() => _status = 'Verarbeite Tag $done/$total…');
        },
      );
      await _loadLocalStats();
      final corruptNote = res.filesSkippedCorrupt > 0
          ? ' · ${res.filesSkippedCorrupt} fehlerhafte Datei(en) übersprungen'
          : '';
      final prefix = res.cancelled
          ? 'Import abgebrochen: '
          : 'Export importiert: ';
      _say(
        '$prefix${res.daysWritten} Tage, ${res.workoutsWritten} Workouts '
        '(${res.yearsCovered} Jahre / ${res.monthsCovered} Monate)$corruptNote.',
      );
    } catch (e) {
      _sayError(e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancelToken = null;
          _status = null;
        });
      }
    }
  }

  Future<void> _copyAnonymizedDiagnostics() async {
    final diag = _garmin.lastDiagnostics;
    final stats = _localStats;
    final String report;
    if (diag != null) {
      report = diag.toAnonymizedReport(
        localGarminDays: stats?.garminDays,
        localWorkouts: stats?.garminWorkouts,
        localDateRange: stats?.dateRangeLabel,
        sourceMode: _prefs.source.name,
        readinessMode: _prefs.readinessMode.wire,
      );
    } else {
      report = [
        'OpenWhoop Garmin — Anonymisierte Sync-Diagnose',
        'Datenquelle: ${_prefs.source.name} | Readiness: ${_prefs.readinessMode.wire}',
        'Status: ${_garmin.signedIn ? (_garmin.authFailed ? 'Sitzung abgelaufen' : 'Verbunden') : 'Nicht angemeldet'}',
        if (stats != null)
          'Lokaler Bestand: ${stats.garminDays} Garmin-Tage, ${stats.garminWorkouts} Workouts '
              '(${stats.dateRangeLabel}, ${stats.monthsCovered} Monate / ${stats.yearsCovered} Jahre)',
        if (stats != null && stats.bandDays > 0)
          'Geschützte 1-Hz-Band-Tage: ${stats.bandDays}',
        'Noch kein Live-Sync protokolliert.',
      ].join('\n');
    }
    await Clipboard.setData(ClipboardData(text: report));
    _say('Anonymisierte Sync-Diagnose kopiert (ohne Tokens oder E-Mail).');
  }

  Future<void> _pickSource() async {
    final picked = await showHealthSheet<WearableSourceMode>(
      context: context,
      builder: (s) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final mode in WearableSourceMode.values)
              ListTile(
                leading: HealthIcon(
                  _prefs.source == mode
                      ? LucideIcons.circleCheck
                      : LucideIcons.circle,
                ),
                title: Text(mode.labelDe),
                subtitle: Text(mode.subtitleDe),
                onTap: () => Navigator.pop(s, mode),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      await _prefs.setSource(picked);
      _say('Datenquelle umgestellt auf: ${picked.labelDe}');
    }
  }

  Future<void> _pickReadinessMode() async {
    final picked = await showHealthSheet<GarminReadinessMode>(
      context: context,
      builder: (s) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final mode in GarminReadinessMode.values)
              ListTile(
                leading: HealthIcon(
                  _prefs.readinessMode == mode
                      ? LucideIcons.circleCheck
                      : LucideIcons.circle,
                ),
                title: Text(mode.labelDe),
                subtitle: Text(mode.subtitleDe),
                onTap: () => Navigator.pop(s, mode),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await _prefs.setReadinessMode(picked);
    if (!mounted) return;
    AppState? app;
    try {
      app = context.read<AppState>();
    } catch (_) {}
    if (app == null) {
      _say('Erholungs-Skala: ${picked.labelDe}');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Aktualisiere gespeicherte Tage auf ${picked.labelDe}…';
    });
    try {
      final res = await app.reprojectGarminDays();
      _say(
        res.daysWritten > 0
            ? 'Erholungs-Skala sofort auf ${res.daysWritten} Tagen umgestellt.'
            : 'Erholungs-Skala: ${picked.labelDe} (greift ab dem nächsten Sync).',
      );
    } catch (e) {
      _sayError(e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  Future<void> _pickSyncDays() async {
    final picked = await showHealthSheet<int>(
      context: context,
      builder: (s) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final d in const [7, 14, 30, 45])
              ListTile(
                leading: HealthIcon(
                  _prefs.syncWindowDays == d
                      ? LucideIcons.circleCheck
                      : LucideIcons.circle,
                ),
                title: Text('$d Tage'),
                onTap: () => Navigator.pop(s, d),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      await _prefs.setSyncWindowDays(picked);
    }
  }

  String _formatLastSync() {
    if (_garmin.authFailed) {
      return 'Sitzung abgelaufen — bitte neu anmelden.';
    }
    final ms = _garmin.lastSyncMs;
    if (ms == null) return 'Noch nie synchronisiert';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return 'Letzter Sync: $dd.$mm.${dt.year} $hh:$min';
  }

  Widget _buildDiagnosticsCard(BuildContext c) {
    final p = P.of(c);
    final stats = _localStats;
    final diag = _garmin.lastDiagnostics;

    final streamChips = <Widget>[
      if (diag != null) ...[
        _StreamChip(
          label: 'Schlaf',
          count: diag.sleepDays,
          ok: diag.sleepDays > 0,
        ),
        _StreamChip(label: 'HRV', count: diag.hrvDays, ok: diag.hrvDays > 0),
        _StreamChip(label: '2-Min-HR', count: diag.hrDays, ok: diag.hrDays > 0),
        _StreamChip(
          label: 'Atmung',
          count: diag.respDays,
          ok: diag.respDays > 0,
        ),
        _StreamChip(
          label: 'Readiness',
          count: diag.trDays,
          ok: diag.trDays > 0,
        ),
        _StreamChip(
          label: 'Workouts',
          count: diag.workoutsFetched,
          ok: diag.workoutsFetched > 0,
        ),
      ],
    ];

    return settingsGroup(c, 'Daten-Diagnose & Bestand', [
      SetRow(
        LucideIcons.database,
        C.teal,
        stats == null
            ? 'Lokaler Bestand wird geladen…'
            : '${stats.garminDays} Garmin-Tage · ${stats.garminWorkouts} Workouts',
        sub: stats == null
            ? ''
            : stats.garminDays == 0
            ? 'Noch keine Garmin-Daten lokal gespeichert'
            : 'Zeitraum: ${stats.dateRangeLabel} (${stats.monthsCovered} Mon. / ${stats.yearsCovered} J.)'
                  '${stats.bandDays > 0 ? ' · ${stats.bandDays} 1-Hz-Band-Tage geschützt' : ''}',
        chevron: false,
      ),
      if (diag != null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: S.x3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Datenströme im letzten Sync (${diag.daysReceived}/${diag.daysRequested} Tage)',
                style: F.cap.copyWith(
                  color: p.ink2,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: S.x2),
              Wrap(spacing: S.x2, runSpacing: S.x2, children: streamChips),
              if (diag.hasPartialErrors) ...[
                const SizedBox(height: S.x2),
                Text(
                  'Hinweis: ${diag.partialErrors.length} Teilendpunkt(e) lieferten keine Daten (${diag.partialErrors.take(3).join(', ')}). Restliche Daten wurden sauber übernommen.',
                  style: F.cap.copyWith(color: p.on(C.orange)),
                ),
              ],
            ],
          ),
        ),
      if (stats != null && stats.garminDays > 0)
        SetRow(
          LucideIcons.barChart3,
          C.purple,
          'Monate & Jahre vergleichen',
          sub: 'Langzeit-Rollups für Erholung, HRV, Ruhepuls, Strain & Schlaf',
          onTap: () => goto(c, const LongTermRollupsScreen()),
        ),
      SetRow(
        LucideIcons.copy,
        C.blue,
        'Anonymisierte Sync-Diagnose kopieren',
        sub:
            'Nur Zähler, Zeitraum & Fehlercodes — garantiert ohne Tokens oder E-Mail',
        onTap: _copyAnonymizedDiagnostics,
      ),
    ]);
  }

  @override
  Widget build(BuildContext c) {
    final connected = _garmin.signedIn;
    return appleSubPage(c, 'Garmin Connect', [
      if (_status != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(_status!)),
              if (_cancelToken != null)
                TextButton(
                  onPressed: () {
                    _cancelToken?.cancel();
                    setState(() => _status = 'Import wird abgebrochen…');
                  },
                  child: const Text('Abbrechen'),
                ),
            ],
          ),
        ),
      settingsGroup(c, '1 · Live-Sync (Garmin Connect)', [
        if (!connected || _garmin.authFailed) ...[
          SetRow(
            LucideIcons.watch,
            C.teal,
            _garmin.authFailed
                ? 'Garmin Connect erneut anmelden'
                : 'Mit Garmin Connect anmelden',
            sub:
                'Direkt-Login inkl. 2FA (E-Mail / SMS / TOTP) für 2-Min-HR, nächtliche HRV, Schlafphasen, Training Readiness & Workouts',
            onTap: _busy ? null : _signInDialog,
          ),
          SetRow(
            LucideIcons.keyRound,
            C.blue,
            '2 · Token-JSON importieren (Fallback)',
            sub:
                'Falls Garmin SSO auf dem Handy blockiert, garmin_tokens.json direkt einfügen',
            onTap: _busy ? null : _importTokenDialog,
          ),
        ],
        if (connected) ...[
          SetRow(
            _garmin.authFailed
                ? LucideIcons.triangleAlert
                : LucideIcons.circleCheck,
            _garmin.authFailed ? C.orange : C.green,
            _garmin.watchModel ?? 'Garmin Connect verbunden',
            sub: _formatLastSync(),
            value: _garmin.authFailed ? 'Abgelaufen' : 'Aktiv',
            chevron: false,
          ),
          SetRow(
            LucideIcons.refreshCw,
            C.blue,
            'Heute & letzte 7 Tage synchronisieren',
            sub:
                'Schneller inkrementeller Sync (bestehende Baselines bleiben erhalten)',
            onTap: _busy ? null : () => _syncNow(days: 7),
          ),
          SetRow(
            LucideIcons.calendarRange,
            C.indigo,
            'Letzte 45 Tage synchronisieren',
            sub:
                'Lädt die letzten 6 Wochen für 28d-Readiness, SRI & ChatGPT-Coach nach',
            onTap: _busy ? null : () => _syncNow(days: 45),
          ),
          SetRow(
            LucideIcons.logOut,
            C.red,
            'Garmin-Verbindung trennen',
            sub:
                'Löscht gespeicherte OAuth-Tokens (bereits importierte Daten bleiben lokal erhalten)',
            onTap: _busy
                ? null
                : () async {
                    await _garmin.signOut();
                    _say('Garmin-Verbindung getrennt.');
                  },
          ),
        ],
      ]),
      settingsGroup(c, '3 · Offizieller GDPR-Export (Monate & Jahre)', [
        SetRow(
          LucideIcons.folderArchive,
          C.purple,
          'Garmin-Datenexport (ZIP) importieren',
          sub:
              'Offizieller Export von garmin.com/account/datamanagement/exportdata — alle vergangenen Monate & Jahre ganz ohne Login',
          onTap: _busy ? null : _importGdprZip,
        ),
      ]),
      _buildDiagnosticsCard(c),
      settingsGroup(c, 'Gerät & Berechnungen (jederzeit umstellbar)', [
        SetRow(
          LucideIcons.arrowLeftRight,
          C.teal,
          'Primäre Datenquelle',
          sub: _prefs.source.subtitleDe,
          value: _prefs.source.labelDe,
          onTap: _pickSource,
        ),
        SetRow(
          LucideIcons.activity,
          C.green,
          'Erholungs-Skala (Readiness)',
          sub: _prefs.readinessMode.subtitleDe,
          value: _prefs.readinessMode.labelDe,
          onTap: _busy ? null : _pickReadinessMode,
        ),
        SetRow(
          LucideIcons.moon,
          C.indigo,
          'Schlafbewertung',
          sub:
              'Fehlt der Garmin Sleep Score, bleibt die Schlafeffizienz sichtbar.',
          value: _prefs.sleepScoreMode.labelDe,
          onTap: () => _prefs.setSleepScoreMode(
            _prefs.sleepScoreMode == GarminSleepScoreMode.openstrap
                ? GarminSleepScoreMode.garminSleepScore
                : GarminSleepScoreMode.openstrap,
          ),
        ),
        SetRow(
          LucideIcons.refreshCcw,
          C.blue,
          'Auto-Sync beim App-Start',
          sub:
              'Synchronisiert im Vordergrund (max. alle 20 Min, nur online) automatisch nach',
          value: _prefs.autoSyncOnOpen ? 'Ein' : 'Aus',
          chevron: false,
          onTap: () => _prefs.setAutoSyncOnOpen(!_prefs.autoSyncOnOpen),
        ),
        SetRow(
          LucideIcons.calendarDays,
          C.blue,
          'Standard-Sync-Fenster',
          sub: 'Anzahl Tage beim Erstsynchronisieren oder nach > 24 h Pause',
          value: '${_prefs.syncWindowDays} Tage',
          onTap: _pickSyncDays,
        ),
        SetRow(
          LucideIcons.shieldCheck,
          C.purple,
          'Strikter Nacht-Filter',
          sub:
              'Verhindert, dass Wach-Puls/Atmung ohne Schlaf die Nacht-Baseline verfälschen',
          value: _prefs.strictNocturnalOnly ? 'Ein' : 'Aus',
          chevron: false,
          onTap: () =>
              _prefs.setStrictNocturnalOnly(!_prefs.strictNocturnalOnly),
        ),
      ]),
    ]);
  }
}

class _StreamChip extends StatelessWidget {
  final String label;
  final int count;
  final bool ok;

  const _StreamChip({
    required this.label,
    required this.count,
    required this.ok,
  });

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final accent = ok ? C.green : C.orange;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.14),
        borderRadius: R.rPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          HealthIcon(
            ok ? LucideIcons.check : LucideIcons.minus,
            size: 12,
            color: p.on(accent),
          ),
          const SizedBox(width: 4),
          Text(
            '$label: $count',
            style: F.over.copyWith(color: p.on(accent)),
          ),
        ],
      ),
    );
  }
}
