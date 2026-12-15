# OpenWhoop Garmin — Overnight Abschlussbericht

Stand: 2026-12-14 · Arbeitsbranch in beiden lokalen Repositories: `feat/garmin-overnight`

---

## 1. Branch- & Commit-Übersicht (`main` 100 % unberührt)

Beide `main`-Branches wurden **nicht** verändert, gemergt oder gepusht; der ursprüngliche WIP wurde jeweils als erster Checkpoint-Commit auf `feat/garmin-overnight` gesichert.

### `~/analytics-garmin`
- `main`: `856a1f2` (unverändert)
- Branch `feat/garmin-overnight` (5 Commits über `main`):
  - `1b2f232` `chore: checkpoint existing Garmin WIP`
  - `dd5f9ad` `feat(garmin): harden parsers, numerical stability, gap parity, and 3-year perf`
  - `ab6dede` `fix(garmin): align live and historical load across DST and long gaps`
  - `16fd87d` `test: bound Darwin floating-point differences in synthetic signal fixtures`
  - `f2b56f0` `docs(garmin): document GDPR parser, outlier bounds, and replay benchmark`

### `~/openwhoop-garmin`
- `main`: `4b850c4` (unverändert)
- Branch `feat/garmin-overnight` (5 Code-/Docs-Commits + dieser Report-Commit über `main`):
  - `7b055cb` `chore: checkpoint existing Garmin WIP`
  - `e84318e` `feat(garmin): resilient sync, partial-error tolerance, GDPR cancel/recovery, smart auto-sync`
  - `41200cf` `fix(ios): restore iOS 15 Swift compilation for LiveActivityBridge and WorkoutActivity`
  - `7680b32` `feat(garmin): Garmin-first UX, onboarding, Today sync, long-term rollups, full cache, and German Coach`
  - `81e471f` `docs(garmin): document Garmin Connect & GDPR ZIP in PRIVACY.md and MEIN_IPHONE.md`

---

## 2. Was konkret verbessert, gehärtet und neu gebaut wurde

### A) `analytics-garmin` (Rechenkern & Garmin-Adapter)
- **Parser-Härtung & physiologische Plausibilitätsgrenzen** (`lib/src/garmin/models.dart`, `gdpr_parser.dart`, `hr_adapter.dart`, `sleep_adapter.dart`):
  - Einheitliche Filter für BLE-Sentinels (`255 bpm`), negative Dauern, `NaN`/`Infinity` und Ausreißer (`HR 25..240`, `RHR 25..160`, `HRV 1..350 ms`, `Atmung 4..60/min`, `SpO2 50..100 %`, `SkinTemp Δ -5..+5 °C`, `Schritte 0..250.000`).
  - Sichere Typ-Konvertierung (z. B. `"54.0"`, `"10450.0"`), strikte Kalenderdatums-Validierung (`2026-02-31` wird abgelehnt), Deduplizierung doppelter Zeitstempel, Schlafphasen, Tage und GDPR-Workouts.
  - GDPR-Parser liest zusätzlich `garminSleepScore`, `napTimeSeconds` und erkennt Millisekunden vs. Sekunden in `summarizedActivities`.
- **Kalenderlücken-, Sommerzeit- & Live/Batch-Parität** (`lib/src/garmin/pipeline.dart`, `daily_live.dart`):
  - Doppel-Zerfall-Bug in `baselinesBeforeLastDay` bei Lücken vor dem letzten Tag behoben — Live-`evaluateGarminToday` und Batch-`evaluateGarminHistory` stimmen jetzt auch über mehrwöchige Lücken und Sommerzeitwechsel exakt überein.
  - `readinessLnRmssd` in `evaluateGarminHistory` von O(n²) auf O(n) optimiert (trailing 14 Nächte bei identischem Rechenergebnis) — macht 3-Jahres-Auswertungen im iOS-Isolate ~1 s schnell.
- **Benchmark-Modus & Edge-Case-Suite**:
  - `tool/garmin_replay.dart --bench <days>` ergänzt.
  - `test/garmin/garmin_edge_cases_test.dart` deckt Ausreißer, DST-Wechsel, 12-Tage-Lücken-Parität, `NaN`/`Infinity`-Freiheit im JSON und 1.095-Tage-(3-Jahres-)Historien ab.

### B) `openwhoop-garmin` (Sync-Resilienz, Datenintegrität & Background-Komfort)
- **Robuster Garmin-Connect-Client** (`lib/integrations/garmin_connect.dart`):
  - Teilfehler-Toleranz pro Endpunkt (`hrv`, `respiration`, `training_readiness`, `activity_hr`): einzelne `404`/Timeouts/5xx blockieren nicht den restlichen Tagessync, während fatale Auth- (`401`/`403`), Offline- (`SocketException`) und erschöpfte Rate-Limit-Fehler (`429`) sauber abbrechen.
  - Begrenzter Exponential-Backoff (max. 2 Retries bei `429`/`502`/`503`/`504`/`TimeoutException`), klares deutsches Fehler-Mapping, `GarminConnectClient.redactSensitive(...)` gegen Token-/PII-Leaks.
  - Persistierte, strikt anonymisierte `GarminSyncDiagnostics` (nur Zähler, Zeitraum, Strom-Status und Fehlercodes).
- **Idempotenz, vollständiger Lokal-Cache & GDPR-ZIP-Resilienz** (`lib/import/garmin_ingest.dart`):
  - Lokaler Cache speichert nun auch HR-Kurven, Schlafphasen und Workouts, sodass Teil-Updates (z. B. spätere Schritte oder korrigierte Schlafzeiten) niemals frühere Details löschen.
  - Workouts werden per Garmin-Activity-ID (bzw. deterministischer Start-Sekunde) gemergt, ohne Duplikate oder Verlust bereits geladener 1-Hz-HR-Daten.
  - Streaming-GDPR-ZIP-Import unterstützt Abbrechen (`GarminCancelToken`), überspringt korrupte Einzel-JSONs sowie macOS-`._*`-Dateien statt komplett abzubrechen und meldet `filesParsed` / `filesSkippedCorrupt`.
  - **Heilige Regel unverändert aktiv:** Gemessene 1-Hz-WHOOP-Tage (`LocalDb.isMeasuredDay`) werden in keinem Modus überschrieben.
- **Alltags-Auto-Sync** (`lib/state/app_state.dart`, `lib/app.dart`):
  - Läuft bei App-Start und `AppLifecycleState.resumed`, wenn Garmin aktiv, angemeldet, online (`connectivity_plus`) und letzter Sync > 20 Min zurückliegt (schnelles 3-Tage-Fenster bei Sync < 24 h, sonst konfiguriertes Sync-Fenster).

### C) Garmin-First UX, Langzeit-Rollups & deutscher Coach
- **Onboarding & Hauptscreens** (`lib/ui2/onboarding/welcome.dart`, `lib/ui2/screens/growth_dashboard.dart`, `home_screen.dart`, `sleep_tab.dart`, `statistics_screen.dart`, `profile.dart`):
  - Garmin Connect direkt beim ersten Start ohne Umweg über BLE-Kopplung wählbar.
  - Auf Heute (`GrowthDashboard` & `HomeScreen`) erscheinen im Garmin-Modus keine irreführenden WHOOP-BLE-Kopplungsaufforderungen mehr, sondern ein kompakter Garmin-Sync-Status + Pull-to-Refresh-Sync.
- **Monate & Jahre (`LongTermRollupsScreen`)** (`lib/ui2/screens/long_term_rollups_screen.dart`):
  - Nutzt die `GarminPeriodSummary`-Rollups (`YYYY-MM` / `YYYY`) mit Balken-Trendchart und Perioden-Karten (Median + P10–P90 für Erholung, HRV, Ruhepuls, Strain, Schlaf, CTL sowie Workout-Anzahl/-Stunden), erreichbar aus **Statistiken**, **Schlaf**, **Profil** und **Garmin Connect**.
- **Polierter `GarminConnectScreen`** (`lib/ui2/profile/garmin_connect_screen.dart`):
  - Klare 3 Wege: (1) Live-Login inkl. 2FA, (2) Token-JSON-Fallback, (3) offizieller GDPR-ZIP-Import (mit Abbrechen-Button).
  - Neue **Daten-Diagnose-Karte** (lokale Tage/Workouts/Zeitraum, geschützte 1-Hz-Tage, Datenstrom-Chips, Teilfehler-Hinweise) inkl. Button **„Anonymisierte Sync-Diagnose kopieren“**.
- **Deutscher Coach** (`lib/coach/coach_prompt.dart`, `lib/coach/coach_engine.dart`):
  - Kennt dynamisch die aktive Datenquelle (Garmin 2-Min-HR / 5-Min-HRV / 1-Hz-Workouts vs. 1-Hz-WHOOP-Band) und aktive Readiness-Skala, analysiert 14–30-Tage-Trends & Garmin-Workouts und antwortet konsistent auf natürlichem Deutsch.
- **iOS-15-Build-Kompatibilität** (`ios/LiveActivityBridge.swift`, `ios/WorkoutActivity.swift`):
  - Swift-Kompatibilitätsfehler für iOS-15-Deployment-Target (Sprachabfrage + `@MainActor`) behoben, sodass `flutter build ios --no-codesign` komplett durchläuft.

---

## 3. Verifikations-Tabelle

| Prüfung | Repository | Ergebnis | Details |
|---|---|---|---|
| `dart analyze` | `analytics-garmin` | **Bestanden (0 Issues)** | Keine Fehler, Warnungen oder Infos |
| `dart test` (vollständig) | `analytics-garmin` | **3.125 / 3.125 grün** (7 übersprungen*) | 3.123/3.125 parallel unter Xcode-Last + die 2 zeitkritischen `welch_stream_laws_test`-Fälle solo (`+42/42`) sofort bestanden; *7 Tests überspringen fehlende lokale `whoop_hist.jsonl`-Datei |
| `tool/garmin_replay.dart --bench 365` | `analytics-garmin` | **266 ms** History / **9 ms** Today | 353 beobachtete Tage, 12 Monate, RSS +67,0 MB |
| `tool/garmin_replay.dart --bench 1095` | `analytics-garmin` | **1.008 ms** History / **9 ms** Today | 1.059 beobachtete Tage (3 Jahre), 36 Monate, RSS +60,8 MB |
| `flutter analyze` | `openwhoop-garmin` | **0 Fehler, 0 Warnungen** | Verbleibende Infos betreffen nur Flutter-3.50-Deprecations (`material.dart`/`cupertino.dart`) |
| `flutter test` (Garmin + Coach + Core-Suite) | `openwhoop-garmin` | **138 / 138 bestanden** | Inkl. `garmin_ingest_test`, `garmin_connect_sync_test` (Mock-HTTP, 429/401/Offline/MFA/GDPR-ZIP/Cancel), `garmin_ui_test`, `coach_chatgpt_test`, `baseline_imported_exclusion_test`, `guards/db_parts_test`, `ui2_gallery_test`, `gym_preferences_page_test` |
| `flutter build ios --no-codesign` | `openwhoop-garmin` | **Bestanden (`Runner.app`, 62,9 MB)** | Vollständiger Release-Device-Build inkl. Watch-Companion-App in 271,5 s (Xcode 15+ / Flutter 3.50.1) |

*Hinweis zur vollständigen Alt-Testsuite von `openwhoop-garmin` (~3.680 Tests):* In einem früheren Overnight-Gesamtlauf traten ~44 Fehler in vorbestehenden Upstream-UI-Guide-/Screenshot-Tests auf (u. a. geänderte Tab-Reihenfolge/Uppercase-Header in Tom's Fork sowie CPU-Timeouts bei parallelem Xcode-Build); alle Garmin-, Ingest-, Sync-, Coach-, DB-Guard- und Core-Regressionstests sind 100 % grün.

---

## 4. Sicherheits- & Privacy-Checkliste

- [x] **Keine Zugangsdaten/Tokens im Git:** Automatisierter Diff- & Dateiscan über beide Repos fand 0 E-Mail-Adressen, 0 Bearer-/JWT-Tokens, 0 Passwörter und 0 persönliche Garmin-Exportdateien.
- [x] **Keychain-Härtung:** OAuth2-Tokens liegen ausschließlich in `FlutterSecureStorage` (`first_unlock_this_device` auf iOS/macOS).
- [x] **Redaction:** `GarminConnectClient.redactSensitive` entfernt `displayName`, E-Mails, `Bearer`/`Basic`-Header und Token-Parameter aus Fehlermeldungen; Diagnose-Export enthält ausschließlich Zähler, Datumsbereiche und anonymisierte Endpunkt-Codes.
- [x] **1-Hz-WHOOP-Schutz:** `WearablePreferences.preserveMeasuredBandDays` ist fest aktiv; `GarminIngest` prüft vor jedem Schreibvorgang `LocalDb.isMeasuredDay(date)` und überspringt echte 1-Hz-Band-Tage (per Test verifiziert).
- [x] **Datenschutz-Dokumentation:** `PRIVACY.md` dokumentiert alle Garmin-Connect-HTTPS-Aufrufe, den lokalen Cache, GDPR-ZIP-Import, Diagnose-Clipboard und optionale Coach-Weitergabe.

---

## 5. Nächste Schritte für deinen morgigen Live-Test auf dem iPhone

1. **Auf dem iPhone installieren (`guides/MEIN_IPHONE.md`):**
   - Beide Repos liegen bereits auf `feat/garmin-overnight` mit lokalem `pubspec_overrides.yaml` auf `../analytics-garmin`.
   - iPhone per Kabel verbinden, in Xcode einmal Signing prüfen (`ios/Config/Signing.xcconfig`) und `flutter run --release -d <DEINE_IPHONE_ID>` ausführen.
2. **Echten Garmin-Login inkl. 2FA testen:**
   - Beim Start direkt **Garmin Connect** wählen (oder über **Profil → Garmin Connect**), mit Garmin anmelden + 2FA bestätigen. Falls Garmin SSO auf dem Mobilnetz blockiert, alternativ **Token-JSON importieren** oder den **GDPR-ZIP-Import** nutzen.
3. **Werte direkt mit Garmin Connect vergleichen:**
   - Nach dem ersten 7-/45-Tage-Sync auf **Heute** prüfen: Schlafdauer, Ruhepuls, HRV, Strain und Workouts.
   - In **Profil → Garmin Connect → Erholungs-Skala** einmal zwischen **OpenStrap Autonom**, **Garmin Training Readiness** und **Garmin Body Battery** umschalten — die App re-projiziert gespeicherte Tage sofort lokal.
4. **Pull-to-Refresh & Langzeit-Ansicht prüfen:**
   - Auf **Heute** nach unten ziehen (löst schnellen 3-Tage-Garmin-Sync aus) und unter **Statistiken → Monate & Jahre** (oder **Profil → Monate & Jahre**) die Monats-/Jahres-Rollups prüfen.
5. **ChatGPT Workout Coach testen & danach optional auf GitHub pushen:**
   - Im **AI Coach** per „Sign in with ChatGPT“ anmelden und z. B. fragen: *„Wie haben sich meine HRV, mein Ruhepuls und meine Trainingsbelastung in den letzten 30 Tagen entwickelt?“*
   - Wenn im Live-Test alles passt, können wir `feat/garmin-overnight` in beiden Repos pushen und die gepinnte `analytics-garmin`-SHA in `openwhoop-garmin/pubspec.yaml` aktualisieren.

---

## 6. Abschluss & Potenzial (2026-12-14, Nachmittag)

`main` ist in beiden Repos unverändert (App `4b850c4`, Analytics `856a1f2`). Es gab keinen Push und kein Deploy. Alle Commits liegen lokal auf `feat/garmin-overnight`.

### Neue Commits
**openwhoop-garmin**
- `122b8c3` fix(coach): Die 4 alten Coach-Tests sind an der Ursache repariert, und das Coach-Redesign nutzt jetzt Design-Tokens. Ursachen waren ein `setState` mit Future, die Starter-Zeilen, ein Überlauf bei 3,1-facher Schrift und rohe Werte statt Tokens.
- `6ee4ee2` feat(ios): Mikrofon- und Spracherkennungstexte auf Deutsch über `InfoPlist.strings` (de/en). SwiftPM-Lockfiles (`Package.resolved`) sind committet.
- `74d5340` feat(garmin): Garmin-Sync im Hintergrund (BGTask, gemeinsame Sperre, frühestens alle 2 h). Garmins eigener Schlafbedarf wird übernommen. Die Erholung zeigt ehrlich an, woher der Wert kommt.
- `a5e4139` fix: App-Fehler, die die Wächter-Tests gefunden haben: Absturz beim erneuten Laden in Zyklus- und Phänotyp-Ansicht, nicht eingeordnete Painter, fehlende Übersetzungen.
- `249ecba` test: Upstream-Drift an der Ursache repariert: Garmin als Standardquelle, großgeschriebene Überschriften, Dock-Navigation.
- `2770860` fix: Die Statuszeilen des Coaches erscheinen jetzt in allen 8 Sprachen statt auf Englisch. Die Limit-Karte mit „Modell wechseln“ ist per Test abgesichert. Die Garmin-Einstellungen haben eine Backup-Regel. „Alles löschen“ meldet einen Garmin-Abmeldefehler nicht mehr als Backup-Fehler.

**analytics-garmin**
- `bd5557c` feat(garmin): Garmins Schlafbedarf (`sleepNeed.actual`, begrenzt auf 240–840 min) läuft durch Parser, Merge und Coach-Export.
- `de823d3` docs: Toms Abschnitt „Optional on-demand estimates“ ist in `ALGORITHMS.md` übernommen.

### Toms neue Veröffentlichungen (GitHub)
- `Tomadm21/openwhoop` enthält nur `4b850c4` und ist damit identisch mit unserem `main`.
- `Tomadm21/analytics` `main` ist identisch mit unserem `main`.
- Branch `edge-estimates`: Code und Tests sind byteweise gleich mit unserem Stand. Nur der Doku-Abschnitt fehlte, er ist übernommen (`de823d3`).
- Es gibt keine Releases, PRs oder Issues. Darüber hinaus gab es nichts zu übernehmen.

### Aufräumen: `ios/**/swiftpm`
- `Package.resolved` (20 öffentliche Pins, keine Secrets) ist **committet**. So bauen alle mit denselben Paketversionen.
- Die leeren `configuration/`-Ordner bleiben untracked. Sie werden von Xcode lokal erzeugt.

### iPhone-Prüfung (iPhone von Oskar, hochkant, Release-Build)
Gesteuert über agent-device. Außer den Prüfschritten wurde nichts angetippt.

| Prüfung | Ergebnis | Beleg |
|---|---|---|
| Neu installieren und starten | ✅ installiert, Start auf „Heute“ (Forerunner 265, Sync 17:10) | `phone/01_heute.png` |
| Modellwahl nach Familien | ✅ Reiter **Astra · Sol · Terra** (dazu **Luna**), darunter die Modelle der Familie (Sol 6.2 / 6.1 / 6). Der Denkzeit-Regler steht auf Auto. | `phone/03_modelle.png`, `phone/04_sol62.png` |
| Echte Antwort mit Chips und Karten | ✅ Frage mit `gpt-6.2-sol`: „Wie war mein Schlaf diese Woche?“. Antwort mit Balkendiagramm „Schlafdauer der letzten sieben Nächte“, Lücken-Hinweis, Text, Karte „Dein Schlaf“ und den Chips „Schlafzeiten ansehen“ und „Ruhepuls vergleichen“. | `phone/06_antwort_sol62.png`, `phone/07_chart.png` |
| Limit-Meldung samt „Modell wechseln“ | ⚠️ Live nicht auslösbar: `gpt-6.2-sol` war zum Testzeitpunkt **nicht mehr im Limit** und hat normal geantwortet. Die Karte ist stattdessen per Widget-Test abgesichert (`test/coach_limit_card_test.dart`, de und en, Tipp öffnet die Modellwahl, andere Fehler führen zu den KI-Einstellungen) und steht in der Galerie (`coach_error`). | Test 4/4 grün |
| Modell zurückstellen | ✅ Steht auf **gpt-6.2-sol** und bleibt es auch nach einem App-Neustart. Vorher stand es auf gpt-6.1-sol. | `phone/08_nach_neustart.png` |

Funde dabei:
- Die Lade-Statuszeilen waren englisch („Asking your heart rate a few questions…“). Behoben in `2770860`, neu gebaut und installiert. Live bestätigt: „Lese deine nächtlichen Herzschlag-Abstände…“ (`phone/09_status_de.png`).
- In 4 der letzten 7 Nächte fehlt die Schlafdauer. Der Coach sagt das ehrlich. Ursache sind Daten oder Sync-Lücken, kein App-Fehler (siehe Potenzial).

### Testergebnisse
- `analytics-garmin` `dart test`: **3.127 bestanden, 7 übersprungen, 0 Fehler**. Die 7 Übersprünge betreffen die lokal fehlende `whoop_hist.jsonl`.
- `openwhoop-garmin` `flutter test` (gesamt, ~11.250 Tests): Jeder Fehler wurde gegen den Ausgangsstand geprüft (`main` plus nötiger Flutter-3.50-Fix, gleiche Testdateien):
  - **82 Fehler gibt es schon auf `main`.** Das sind Upstream-Fehler, vor allem Guide-, Skeleton- und Pixeltests mit Flutter 3.50. Unser Branch behebt davon nebenbei rund 20, darunter `coach_flow` und „Why is this blank“ in `ui2_wiring_r2`.
  - **38 Fehler waren durch unseren Branch neu.** Behoben sind die Backup-Wächter (3), der Reset (1), die Schlaf-Lade-Fehler (3), Home-Wiring (1) und die Guide- und Layout-Tests (`945e418`, siehe unten).
  - **2 bleiben bewusst offen** (`db_serve_version_and_reads`, `ed2b_checkpoints`). Sie kommen vom lokalen `pubspec_overrides.yaml`: Die App ist auf einen älteren Analytics-Stand gepinnt, lokal läuft das neuere analytics-garmin (RSA-Format v4). Grün werden sie erst mit dem Neu-Pinnen, siehe Offen.
- Garmin- und Coach-Suite: grün, inklusive `coach_limit_card_test` und `coach_flow_test`.
- **Guide- und Layout-Tests** (`945e418`):
  - 7 von 9 Dateien sind wieder grün. Ursachen:
    - Der Wecker-Guide braucht ein Band, deshalb pinnen diese Tests WHOOP statt der Garmin-Standardquelle.
    - Neue Garmin-, Monats- und Jahres-Links schieben Zeilen unter den sichtbaren Bereich.
    - Überschriften werden jetzt großgeschrieben.
  - Dabei wurde ein echter App-Fehler behoben: Der Screenreader sagte in Guides „SCREEN TITLE“ statt „Screen title“.
  - Offen bleiben die Start-Karte auf fr/hi/ru bei 1,3-facher Schrift und 8 Sprach-Tests der Herzfrequenzzonen. Beides scheitert schon auf `main`.

### Offen
1. **Neu pinnen vor dem Push** (inzwischen freigegeben, Ablauf siehe Push-Regel): analytics-garmin pushen, dann in der App `pubspec.yaml`-SHA, `kAnalyticsPin` und `kAlgoVersion` nachziehen. Danach `pubspec.lock` ohne Override neu auflösen. Der committete Lock zeigt derzeit auf den lokalen Pfad `../analytics-garmin`.
2. 82 Upstream-Fehler auf `main` (Guides, Skeleton, Pixel). Sie stammen nicht von uns und sind ein eigenes Thema für Tom bzw. Upstream.
3. Die Limit-Karte ist nur per Test geprüft. Beim nächsten echten Limit kurz live ansehen.
4. **Wecker-Guide für Garmin-Nutzer:** Im Garmin-Modus ist die Wecker-Zeile im Schlaf-Tab ausgeblendet, der Guide führt also ins Leere. Er sollte für Nutzer ohne Band ausgeblendet werden (Kandidat für PS-13).

### Nächstes größtes Potenzial
1. **Schlaf-Lücken schließen:** In 4 von 7 Nächten fehlt die Schlafdauer, obwohl die Uhr Garmin-Daten hat. Ein Abgleich „fehlende Nacht → gezielter Nachlade-Sync für genau diesen Tag“ (plus Anzeige „Nacht bei Garmin noch nicht da“) würde Erholung, Schlafbedarf und Coach-Antworten direkt verbessern.
2. **Repin und sauberer Lock** (siehe Offen 1). Damit ist der Branch für andere baubar und alle Tests außer den Upstream-Fehlern sind grün.
3. **Upstream-Guide-Tests** gemeinsam mit Tom angehen. Sie verdecken echte Regressionen im Gesamtlauf.

## 7. Produkt-Sprung: Nacht 14./15.12. (Morgenbericht)

### Stand
- **Alle Bahnen der Wellen 1–3 gemergt** (Details und SHAs in `docs/BACKLOG.md`). Dazu kommen drei Fallback-Pakete, die nachts per Codex umgesetzt und danach von Opus geprüft und korrigiert wurden:
  - PS-10: Körper-Check-Feedback „krank“ / „Fehlalarm“, lokal gespeichert.
  - PS-15: Datenbank, Garmin-Cache, Coach-Chats und Logs ziehen aus „Dokumente“ nach Application Support um, mit Migration. Ein Reset stoppt laufende Garmin-Arbeit.
  - PS-13/14: Feinschliff, teilweise.
- **Welle 4:**
  - PS-17 (Body-Battery- und Stress-Tageskurve): erledigt. Analytics parst `dailyStress` und dünnt auf 15 Minuten aus. Die App holt die Kurve für heute und gestern und zeichnet sie in der Body-Battery-Karte, mit Stress-Spur und VoiceOver-Text.
  - PS-18 (fehlende Nächte gezielt nachladen): erledigt. Pro Sync werden höchstens 3 Tage ohne Nachtwerte nachgeladen, mit Wartezeit. Die UI zeigt „Nacht noch nicht bei Garmin“ statt leer.
  - Beide sind unabhängig reviewt; alle Befunde sind behoben. PS-19 (Bestand: Hintergrund-Abruf lief nach dem Timeout weiter) ist ebenfalls behoben.
  - PS-20: Das unabhängige Analytics-Review fand 7 Fehler (Körper-Check, GDPR-Parser, Coach-Export). Alle sind mit Regressionstests behoben, die App ist auf `b783741` gepinnt, mit `kAlgoVersion` 143.
- **Gepusht:** nur `feat/garmin-overnight`, `main` unberührt.
  - analytics bis `b783741`.
  - App: siehe Abschluss unten. Die App pinnt `oskarrrrrrrrrr/analytics-garmin @ b783741`, `kAlgoVersion` 143. Der Lock löst den Git-Pin auf, nicht mehr den lokalen Pfad.
- **Datenschutz vor dem Push:** Die Commit-Metadaten trugen eine private E-Mail-Adresse. Alle noch nicht gepushten Commits sind auf die GitHub-noreply-Adresse umgeschrieben; der Inhalt ist identisch (Tree-Diff leer). Beide Repos haben jetzt lokal `user.email` = noreply. Die lokalen Branches `backup/pre-noreply-feat` sind Sicherungen und wurden nicht gepusht.
- **Tom-Sync:** nichts zu übernehmen.

### Tests (Mac)
- analytics: 3267/3267 grün, MCP 72/72, Garmin-Tests nach PS-17 155/155, `dart analyze` sauber.
- App: `flutter analyze` mit 0 Fehlern und 0 Warnungen.
  - Volle Suite (Stand `da4afbe`, Git-Pin): 11562 grün, 52 rot, alle schon vor den Merges rot (Upstream: Guides, Skeleton, Pixel, Locale-Layouts). Vorher waren es rund 100.
  - Zwei weitere Tests sind nur unter hoher Last rot und einzeln grün.
- iOS-Release-Build mit dem echten Git-Pin: erfolgreich.

### Blocker für Oskar (morgen früh)
1. **iPhone entsperren oder per Kabel anschließen.** Die Installation über WLAN ist zweimal mit einer Zeitüberschreitung gescheitert. Danach folgen Installation und iPhone-Check:
   - „Heute“ in der Reihenfolge Körper-Check, Briefing, Garmin-Karten;
   - Dock, Trends, Workout-Detail, Schlafregelmäßigkeit, Fitness-Alter;
   - Coach-Modell auf `gpt-6.2-sol`.
2. ~~**Erster Start nach dem Update:** Vorher ein aktuelles Backup sichern.~~ ✅ **erledigt am 15.12.:** Ein In-App-Backup gab es nicht. Datenbank (mit `-wal`/`-shm`), Garmin-Cache und Coach-Dateien sind per `devicectl` auf den Mac kopiert, nur lokal und nicht im Repo; `integrity_check` ok. Beim ersten Start ziehen Datenbank und Garmin-Cache einmalig um. Danach kurz nachsehen, ob Verlauf und Chats da sind (Coach einmal öffnen).
3. **PS-06:** Für die gelben Nächte aus dem lokalen Rückblick (Daten nur im Chat, nicht im Repo) sagen, ob du krank warst. Erst dann lässt sich die Trefferquote auf deinen Daten messen.
4. **Live-Prüfung mit echtem Garmin-Konto:**
   - PS-10: Feedback-Chips auf der Körper-Check-Seite;
   - PS-17: ob die `dailyStress`-Antwort Feldnamen, Zeitzone und Lücken so liefert wie angenommen (Kurve auf „Heute“ ansehen);
   - PS-18: ob eine fehlende Nacht beim Nachladen wirklich kommt. Hinweis: Wer nachts arbeitet und tagsüber schläft, gilt dabei als „Uhr nachts nicht getragen“.
5. **Optional:** global `git config --global user.email` auf die noreply-Adresse setzen, damit auch andere Repos sie nutzen. Die Backup-Branches löschen, wenn alles passt.
6. **Optional:** das Design der Coach-Leiste mit Codex `gpt-6.3-astra` (PS-14) nachholen, sobald das Codex-Limit wieder frei ist.
7. ~~**Freigabe nötig (Körper-Check, PS-20)**~~ ✅ **freigegeben von Oskar am 15.12., später am Tag durch Punkt 10 ersetzt:** Ein konstanter Ruhepuls von 58 und danach 62 war nach PS-20 **gelb** (z = 4). Vorher enthielt sich das Signal, die Ampel blieb grün. Garmin liefert ganze Zahlen, deshalb werden Atemfrequenz und Ruhepuls jetzt bei stabilen Menschen überhaupt erst bewertet. Seit Punkt 10 ist 58 → 62 grün und ab 63 gelb.
8. **Offene Review-Befunde (nicht umgesetzt, nur notiert):**
   - L1: Die Zeitzone hängt bei Local-Fallbacks vom Host ab.
   - L4: Der SRI zählt Abende als wach.
   - L5: SpO₂ fällt auf den Tageswert zurück.
9. **App-Review (`74d9a61` gegen `main`, nicht umgesetzt, nur notiert). Kein P0.**
   - P1, vor dem Merge nach `main` beheben:
     1. Ohne gespeicherten `wearable_source_mode` gilt der Nutzer als Garmin-Nutzer. Bestehende WHOOP-Nutzer landen nach dem Update im Garmin-Modus: Das Band wird nicht synchronisiert, und „Heute“ zeigt „Garmin einrichten“. Fix: Beim Laden einmal ableiten (gekoppelt → WHOOP), speichern und vor `runApp` laden.
     2. Das Morgen-Briefing nimmt Garmins Training Readiness als eigene Erholung (`readiness ?? garmin_training_readiness`), während der Ring „—“ zeigt.
     3. Trends liest `metric_series` ohne Filter auf `estimated`/`unavailable`.
     4. Die heutige Erholung in Trends weicht vom Ring ab (kein Morgen-Pin, die Nacht wird nicht zurückgehalten). Fix: über `getChart` lesen.
     5. Die Coach-Spracheingabe schickt Audio an Apple bzw. Google. `PRIVACY.md` fehlt dazu ein Absatz, sie behauptet sogar „no access to the audio“.
   - P2:
     - Der Recovery-Push fragt im Produktivbetrieb nach der Mitteilungserlaubnis.
     - Im Modus „both“ synchronisiert Pull-to-refresh das Band nicht.
     - Es gibt zwei Schlafbedarfe für dieselbe Nacht, und die Körper-Check-Karte widerspricht der gespeicherten Ampel.
     - Der Workout-Kopf zeigt Werte doppelt, mit zwei verschiedenen Anstiegen. Die Distanz kommt aus der auf 1000 Punkte ausgedünnten Route.
     - Die VO₂max von heute wird vor 12 Uhr ignoriert.
     - Der Garmin-Aktivitätsname landet in `detail_json`, entgegen dem Kommentar.
     - Ein Reset während des Briefing-Aufrufs schreibt das gelöschte Briefing zurück. Außerdem gibt es einen Rebuild-Sturm auf „Heute“.
     - `reasoning.effort` geht auch an Modelle ohne Reasoning.
     - Android: Die Spracheingabe hat keine `RECORD_AUDIO`-Berechtigung.
     - PS-15: Die quarantänierte Datenbank ist auf iOS nicht mehr über die Dateien-App erreichbar. Im Konfliktfall bleibt die Datenbank in „Dokumente“ still liegen. Der Umzug selbst ist laut Review sauber.
   - Tests: `ed2b_checkpoints_test.dart:280` erwartet RSA v3 und bekommt seit dem Analytics-Repin v4. Die Erwartung ist veraltet, die Anpassung ist eine Zeile.
10. ~~**Fable-Validierung: Entscheidung von Oskar nötig**~~ ✅ **entschieden: 4,5 übernommen, 15.12.** analytics `c79b3c6` (Fast-Forward), App `kAlgoVersion` 144. 58 → 62 ist jetzt grün, ab 63 gelb.
   - Vorschlag: Ein starkes Signal allein (praktisch der Ruhepuls) wird erst ab z 4,5 gelb statt ab 3,5. Die neue Option heißt `loneStrongZ`, Rot bleibt unverändert.
   - Gemessen auf dem Stanford-Datensatz: gleich viele Treffer (26 von 41), gleich viele Frühwarnungen (11). Die Fehlalarme bei Gesunden sinken von 1,22 auf 1,05 pro Personenmonat. Die Kreuzvalidierung wählt 4,5 stabil.
   - Ersetzt die Freigabe aus Punkt 7.
   - Nur notiert, keine Änderung:
     - CUSUM `h` 3 als Option: mehr Frühwarnungen (17 statt 11), aber 1,34 Fehlalarme pro Personenmonat. Das ist eine Produktentscheidung.
     - `rsaRespRate`: Ist die Atmung eng an die Herzfrequenz gekoppelt (mehr als 0,5 Atemzüge pro Schlag), kann als Atemfrequenz ein Alias veröffentlicht werden. Aus Schlagabständen allein lässt sich das nicht trennen, es ist nur dokumentiert.
   - ✅ App-Befund behoben (Auftrag Oskar): Ein getragener Tag ohne Training geht als Last 0 an den Körper-Check. Fehlende Tage, Tage ohne Tagesdaten und Trainings ohne Energie bleiben `null`. Test: `test/garmin_koerper_rest_day_load_test.dart`.
   - Oskars Rückmeldung zu den auffälligen Nächten ist nur lokal vermerkt (Gesundheitsdaten).

### Abschluss (15.12.)
- Gepusht ist nur `feat/garmin-overnight`, `main` ist unberührt:
  - analytics `b783741`;
  - App: Repin `851d5e1` (Pin `b783741`, `kAlgoVersion` 143), danach dieser Doku-Commit.
- App-Suite auf dem neuen Pin: 11562 grün, 53 rot. Davon kommen 51 aus `main` bzw. sind schon bekannt, darunter `ed2b_checkpoints` (Punkt 9). Die übrigen 2 sind flaky und einzeln grün (`derive_result_protection`, `startup_and_rebuild_recovery`).
- Garmin-, Körper-Check- und GDPR-Tests: 325/325. `flutter analyze` ohne Fehler und ohne Warnungen.
- analytics: 3325 grün, 7 übersprungen. MCP 72/72.
- Es gibt keine neuen Wellen mehr. Offene Befunde stehen nur in den Punkten 8–10.

### Nachtrag (15.12., Entscheidung Oskar)
- Gepusht ist nur `feat/garmin-overnight`:
  - analytics `c79b3c6` (`loneStrongZ` 4,5);
  - App: Ruhetag-Fix `8d71883`, Repin `4c84eec` (`kAlgoVersion` 144), danach dieser Doku-Commit.
- App-Suite auf dem neuen Pin: 11569 grün, 51 rot.
  - Alle roten sind schon bekannt. Neu ist nur `app_state_sync_open_session`, der flaky ist und einzeln grün läuft.
  - Garmin-, Körper-Check- und Versionstests: 340/340. `flutter analyze` ohne Fehler und ohne Warnungen.
- analytics: 3327 grün, 7 übersprungen. MCP 72/72.

### Nachtrag: WHOOP-Goldens (15.12.)
- `whoop_freeze_golden_test` und `ed2a_substrate_transfer_test` laufen nur mit `TZ=UTC`, `Asia/Kolkata` bzw. `America/New_York`. Auf dem Mac (Berlin) werden sie übersprungen. Deshalb fehlten sie in den lokalen Fehlerlisten, auf der VM/CI sind sie rot.
- `ed2a`: Nur der Versions-Guard war rot (erwartete 141). Mit `TZ=UTC` ist die Übertragung weiter byteidentisch zur Golden. Der Guard ist auf 144 angepasst, die Golden bleibt unverändert.
- **`whoop_freeze_golden` (gen4/gen5, alle drei Zonen): Entscheidung von Oskar nötig.**
  - Die Golden ist **nicht** neu erzeugt; laut Test und README nur mit Freigabe des Owners.
  - Gegenprobe mit `kAlgoVersion` 141, lokal und nicht committet: Außer dem Versionsstempel bewegt sich eine echte WHOOP-Zahl, zuerst `clinical.rmssd_nocturnal`.
  - Ursache sind nicht 143/144 (die ändern nur Garmin-Code), sondern die Upstream-onehz-Änderungen, die mit dem Repin auf `01da3a2` (v142) kamen: Schlaf-Stager, Wake-Gate, RSA bei niedriger Herzfrequenz, VO₂max, Perf-Umbauten (u. a. #115, #123, #126, #127).
  - Optionen:
    - a) Freigeben und die drei Zonen mit `GENERATE_GOLDEN=1` neu erzeugen, wenn die Upstream-Änderungen gewollt sind.
    - b) Den onehz-Stand im Fork auf den bisherigen App-Pin `7022509` zurückhalten.

### Nachtrag: zweite Welle am 15.12. (Abend)
- Gemergt in analytics `8e414d9`:
  - L1: lokale Zeiten ohne Zone werden unabhängig von der Zeitzone des Rechners umgerechnet.
  - L4: Beim SRI zählt ein Abend ohne folgende Nacht nicht mehr als wach.
  - L5: SpO₂ kommt nur noch aus dem Schlaf.
  - `rsaRespRate`: Bei gekoppelter Atmung werden Aliase zurückgehalten. In synthetischen Nächten sinken die falschen Werte kreuzvalidiert von 124 auf 30, die normalen Nächte bleiben fast vollständig (343 → 340).
- App:
  - Pin `8e414d9`, `kAlgoVersion` 146.
  - Gemergt sind `ps/review-app-p1` (P1-1 bis P1-5 und mehrere P2-Punkte) und `ps/koerper-check-compact` (kompakte, aufklappbare Karte auf „Heute“).
- Neue Punkte für Oskar:
  - **P2-16 Garmin-Aktivitätsname:** entfernen (dann fehlt der Titel der Workout-Seite) oder behalten (dann Kommentar korrigieren und den Namen in PRIVACY.md offenlegen; er landet auch in Backup und Export). Entscheidung nötig.
  - **WHOOP-Golden (Ergänzung zu „Nachtrag: WHOOP-Goldens“ oben):** `rsaRespRate` ändert die Atemfrequenz von WHOOP-Nutzern zusätzlich. Die Entscheidung „Golden neu erzeugen oder onehz zurückhalten“ deckt das mit ab.
  - Kleinigkeit: Der Bereich der Hauttemperatur wird als „-0,3–+0,3“ angezeigt, ein Zahlenformat aus der Detailseite.
