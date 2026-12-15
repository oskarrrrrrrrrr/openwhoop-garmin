# Backlog „Produkt-Sprung“

Einzige Aufgabenliste für die Arbeit auf `feat/garmin-overnight`. GitHub-Issues sind deaktiviert.

**Regeln**
- Nur der Orchestrator ändert den Status. Subagenten lesen diese Datei, schreiben aber nicht hinein.
- Jede Subagent-Aufgabe nennt ihre ID. Commits beginnen mit der ID, z. B. `PS-01: …`.
- Keine persönlichen Gesundheitswerte und keine Zugangsdaten in diese Datei, nur Funktionen und Kriterien.
- `main` bleibt in beiden Repos unberührt. Kein Push, kein Deploy.
- Status: `offen` · `in Arbeit` · `Review` · `fertig`.
- Vor jedem Merge auf `feat/garmin-overnight`:
  - Diff gelesen;
  - `dart test` (analytics-garmin) und `flutter test` gelaufen;
  - `flutter analyze` ohne neue Befunde;
  - unabhängiges Review;
  - neue Funktionen haben Tests.
- Nach jeder Prio-Stufe:
  - Build auf dem iPhone, Screenshots;
  - Coach-Modell zurück auf `gpt-6.2-sol`;
  - Kurzmeldung mit Backlog-Übersicht.

**Reihenfolge:** zuerst nach Abhängigkeiten, dann nach Nutzen pro Aufwand. P0 ist das Fundament, P1 der Kern (danach parallel), P2 bringt Tiefe, P3 ist Bonus.

## Übersicht

| ID | Titel | Prio | Aufwand | Abhängig von | Status | Branch / Worktree | Commit |
|---|---|---|---|---|---|---|---|
| PS-01 | Garmin-Felder vollständig einlesen, alle Eval-Ausgaben persistieren, Rollup-Fix | P0 | L | – | erledigt | analytics `ps/garmin-felder` gemergt; Details überleben inkrementellen Sync; Heute-Schlüssel und Aktivitäts-Extras gespeichert | analytics: 757cbd9, c7a3844 · App: 92324f9, 36dfa34, 746e422 |
| PS-02 | Widgets und Push „Erholung bereit“ nach Garmin-Sync | P0 | S | – | erledigt | `ps/widgets-push` gemergt | App: e90f97f |
| PS-03 | Körper-Check v1 (Engine, Karte, Detailseite, Push, eigener Rückblick) | P1 | L | PS-01 | erledigt (iPhone-Check offen) | Engine, UI und App-Verdrahtung gemergt; Lutealphase als Störfaktor → PS-10 | analytics: 6759d46 · App: b972fdf, 61abcb8, c14389f, 69fa548, 577d032 |
| PS-04 | Beschriftetes Dock, Schlaf/Gesundheit direkt, Trends-Bereich | P1 | M | – | erledigt (iPhone-Check offen) | `ps/navigation` gemergt; doppelte Chips in Trends entfernt | App: dd1adb1, fda84be |
| PS-05 | Garmin-Karten auf „Heute“ (Body Battery, Stress, HRV-Status) | P1 | M | PS-01 | erledigt (iPhone-Check offen) | `ps/heute-karten` gemergt; Schlüssel kommen jetzt aus dem Sync. Keine Body-Battery-Kurve, weil Analytics keine Tagesreihe liefert | App: 2802322, 746e422 |
| PS-06 | Körper-Check-Validierung (Stanford, Welltory) | P2 | M | PS-03 | gemergt, Rest offen | Engine im Werkzeug (97cf684); offen: Rückblick auf eigene Historie | analytics: 9cd0463, 345f063, 97cf684 |
| PS-07 | Trend-Bereich | P2 | L | PS-01, PS-04 | erledigt | `ps/trends` gemergt; HRV-Band aus Garmins gespeichertem Bereich | App: 01e6ca6, e8cc2ca, fda84be |
| PS-08 | Workout-Details | P2 | M | – | erledigt | `ps/workout-details` gemergt | App: 79ca536 |
| PS-09 | Morgen-Briefing vom Coach | P2 | M | PS-01, PS-03 | erledigt (iPhone-Check offen) | `ps/coach-briefing` gemergt, Körper-Check angeschlossen | App: 6564a62, 82c84fa |
| PS-10 | Körper-Check v2 (Störfaktoren, Lernen per Feedback) | P3 | M | PS-03, PS-06 | erledigt (Live-Prüfung offen) | Fehlalarm- und Krank-Feedback lokal; Störfaktoren aus Journal (Alkohol, Impfung, krank); Review-Fixes eingearbeitet | analytics: 6b7eb80, 01da3a2 · App: d24f5b0, ce31089 |
| PS-11 | Schlafregelmäßigkeit + Garmin-Schlaf-Teilscores | P3 | S | PS-01 | gemergt | `ps/schlaf-fitnessalter` gemergt | App: 71e7ecd |
| PS-12 | Fitness-Alter und VO₂max-Karte | P3 | S | PS-01 | erledigt | `ps/schlaf-fitnessalter` gemergt; Garmin-VO₂max (≤ 90 Tage) bevorzugt, Lauf-Median als Ersatz | App: 71e7ecd, ca14691 |
| PS-13 | Feinschliff (l10n, Fehlertexte, Anleitungen, Zustände, Tokens) | P3 | M | P1, P2 | teilweise | Garmin-Hilfe, Fehlertexte, Guide-Anker (Start-Karte, HF-Zonen) gefixt; restliche Inline-Texte offen | App: d0674b7, 2fafcb4 |
| PS-14 | Coach-Leiste „Frag deinen Coach“ (Design, Astra) | P3 | S | PS-04 | teilweise | Coach-Eingabe angeglichen; Astra-Design und iPhone-Vorher/Nachher offen | App: d0674b7 |
| PS-15 | Datenschutz: Garmin-Tagescache raus aus „Dokumente“, Reset wartet auf laufenden Sync | P1 | S | PS-01 | erledigt | DB, Garmin-Cache, Coach-Chats, Logs nach Application Support mit Migration; Reset stoppt Garmin-Arbeit vor dem Gate; späte Token-Speicherung verweigert | App: b13f639, d24f5b0, 4a257d9 |
| PS-16 | MCP-Server für Gesundheitsdaten (lokal, optional Oracle) | P3 | M | PS-01, PS-03 | erledigt | analytics `ps/mcp-server` gemergt; Körper-Check-Engine standardmäßig aktiv, Aktivitätsnamen nie im Cache | analytics: 913bc83, 3dab657 |
| PS-17 | Body-Battery- und Stress-Tageskurve auf „Heute“ | P1 | M | PS-01, PS-05 | erledigt (Live-Prüfung offen) | analytics `ps/garmin-tageskurven` gemergt; App holt `dailyStress` für heute/gestern, Kurve und Stress-Spur in der Body-Battery-Karte; 429 bricht ab wie überall | analytics: f038a14, c84940a, f780b68 · App: 3e199dc, a736bef, 3abc384, da4afbe |
| PS-18 | Schlaf-Lücken schließen: fehlende Nächte gezielt nachladen, ehrliche Anzeige | P0 | M | PS-01 | erledigt (Live-Prüfung offen) | Höchstens 3 Lücken-Tage pro Sync, Wartezeit 6 h/24 h, Aufgabe nach 4 Versuchen; UI-Hinweis statt leer | App: 613488a, 403eb81, bb51cbe |
| PS-19 | Hintergrund-Abruf nach Ablauf des Budgets sauber beenden | P2 | S | PS-18 | erledigt | Abruf stoppt selbst an der Wake-Deadline; Sperre und Arbeitszähler bleiben bis zum Ende, später Ergebnis wird verworfen | App: 2b733bd |
| PS-20 | Review-Fixes analytics (Körper-Check, GDPR-Parser, Coach-Export) | P1 | M | PS-01, PS-03 | erledigt | F1–F7, L2, L3, L6 behoben mit Regressionstests; L1, L4, L5 offen (Blocker-Liste im Morgenbericht) | analytics: df207a2, e8e2cd2, aa509dd, 1e0b2cd, 97a7c3c, 77e239a, b783741, c424c05, c79b3c6 · App: 851d5e1, 8d71883, 4c84eec |

## Bahnen für parallele Subagenten

**Stand 2026-12-14 abends: alle Bahnen gemergt** (analytics: garmin-felder, koerper-check-engine, koerper-check-validation, mcp-server · App: navigation, widgets-push, workout-details, trends, koerper-check-ui, heute-karten, coach-briefing, schlaf-fitnessalter). PS-06 lokal ausgewertet (nur Aggregate, nichts im Repo), Krankheitsabgleich braucht Oskar. PS-10 und PS-15 umgesetzt, PS-13/PS-14 teilweise.

**Gestartet 2026-12-14 (Watchdog-Start, Opus 5.5, je eigener Worktree, kein Bahn-Merge/-Push):** `ps/garmin-felder`, `ps/koerper-check-engine`, `ps/koerper-check-validation` (analytics-garmin) · `ps/navigation`, `ps/widgets-push`, `ps/workout-details`, `ps/trends` (openwhoop-garmin). Integration, Merge, Pin-Bump und App-Persistenz/Körper-Check-Karte macht der Orchestrator.

PS-01 und PS-02 laufen zuerst. Sie berühren getrennte Dateien und können deshalb parallel laufen. Danach:

| Bahn | Abfolge | Hauptbereiche |
|---|---|---|
| A | PS-03 → PS-06 → PS-10 | `analytics-garmin` (Körper-Check-Engine, Tool), Körper-Check-UI, Push |
| B | PS-04 → PS-14 | `lib/ui2/app_shell.dart`, Navigation, Coach-Leiste |
| C | PS-05 → PS-07 | Karten auf „Heute“, Trend-Bereich |
| D | PS-08 | Garmin-Aktivitätsdetails, Workout-Ansicht |
| E | PS-09, sobald PS-03 steht | Briefing, `ai_briefing.dart`, Coach-Export |

Lückenfüller: PS-11 und PS-12. PS-13 kommt zum Schluss, wenn P1 und P2 stehen.

---

## P0 · Fundament

### PS-01 · Garmin-Felder vollständig einlesen, Eval-Ausgaben persistieren, Rollup-Fix
Prio P0 · Aufwand L · Abhängig von: – · Status: erledigt

Körper-Check, Karten, Trends und Briefing hängen davon ab.

Abnahmekriterien:
1. **Vollständiges Einlesen** in `analytics-garmin/lib/src/garmin/models.dart`. Jedes Feld kommt Ende-zu-Ende bis in die Speicherung der App und ist dort lesbar:
   - HRV-Summary: `status`, `weeklyAvg`, Baseline (Normalbereich) und `lastNightAvg`;
   - Atemfrequenz im Schlaf, Hauttemperatur-Abweichung und SpO₂ im Schlaf;
   - Teil-Scores des Garmin-Schlaf-Scores;
   - Stress im Schlaf und Stress-Buckets;
   - Body Battery geladen und verbraucht;
   - Intensitätsminuten und Stockwerke.
2. **Eval persistieren:** `garmin_ingest` speichert aus `evaluateGarminHistory` zusätzlich `illness`, `anomaly`, `tempIllness`, `percentiles`, `sleepNeed`, `sleepPerformance`, `strainTarget`, `changePoints` und `sleepLongTerm`.
3. **Rollup-Fix:** `loadPeriodRollups` zählt `illnessRedDays` und `anomalyFlaggedDays` echt, statt sie fest auf 0 zu setzen.
4. Die Tagesverläufe für Stress und Body Battery werden nachgeladen, soweit die API sie liefert. Teilfehler blockieren den Sync nicht.
5. Tests:
   - Parser-Tests mit anonymisierten Fixtures;
   - Persistenz und Idempotenz (ein erneuter Sync dupliziert nichts und löscht nichts);
   - Rollups;
   - `dart test` und `flutter test` grün für alle betroffenen Dateien.
6. App-Integration nach dem Merge von `ps/garmin-felder` (Orchestrator):
   - `GarminIngest._mergeDay` und `_mergeWorkouts` übernehmen `hrvDetails`, `sleepDetails`, `dailyDetails` und die neuen Workout-Felder, sonst verliert der inkrementelle Sync sie;
   - die Schlüssel aus `GarminTodayKeys` (PS-05) und die Body-Battery-Kurve werden geschrieben;
   - der Schema-Text des Coach nennt die neuen Spalten;
   - Aktivitätsnamen gehen nicht an den Coach, denn sie enthalten den Ort.

### PS-02 · Widgets und Push „Erholung bereit“ nach Garmin-Sync
Prio P0 · Aufwand S · Abhängig von: – · Status: erledigt

Vertrauensbug: Heute ruft `syncGarmin` nur `bumpInsights()` auf.

Abnahmekriterien:
1. Nach einem Garmin-Sync laufen `WidgetService.refresh` und `_maybeNotifyRecoveryReady` im reinen Garmin-Modus. Das gilt vorne wie im Hintergrund (BGTask).
2. Keine doppelten Meldungen pro Tag. Ruhezeiten und Benachrichtigungs-Einstellungen werden respektiert.
3. Tests decken Vordergrund und Hintergrund ab, ebenso den Fall „keine neue Nacht, also keine Meldung“.

## P1 · Kern

### PS-03 · Körper-Check v1
Prio P1 · Aufwand L · Abhängig von: PS-01 · Status: erledigt (iPhone-Check offen) · Bahn A

Ampel nach dem Vorbild von WHOOP, aber mit kombiniertem Urteil und Verlaufserkennung über mehrere Nächte. Die Logik liegt in `analytics-garmin`, die UI in der App.

Signale (Wirkrichtung, Gewicht):

| Signal | Wirkrichtung | Gewicht |
|---|---|---|
| Atemfrequenz im Schlaf | steigt | hoch |
| Ruhe- bzw. Schlafpuls | steigt | hoch |
| Hauttemperatur-Abweichung | steigt | hoch, falls gemessen |
| HRV-Nachtschnitt | fällt | mittel |
| SpO₂ | fällt | niedrig, nur bestätigend |

Body Battery (Aufladung) und Stress im Schlaf dienen nur als Stütze.

**Baseline:**
- Median und MAD über 28 Tage, ohne die letzten 2 Tage und ohne als krank markierte Tage;
- ab 14 Nächten aktiv, vorher „lernt dich kennen“.

**Urteil:**
- **Grün:** höchstens 1 Signal leicht außerhalb.
- **Gelb:** eine dieser Bedingungen:
  - 2 Signale außerhalb;
  - ein langsamer Anstieg über ≥3 Nächte (CUSUM);
  - Atemfrequenz oder Temperatur allein über ca. 2,5 MAD.
- **Rot:** ≥3 Signale außerhalb, oder 2 starke Signale in 2 Nächten hintereinander.

Die bestehenden Werte `illness`, `anomaly` und `tempIllness` fließen als Bestätigung ein.

Abnahmekriterien:
1. Die Engine liegt in `analytics-garmin` und ist per Unit-Tests abgesichert:
   - Wirkrichtung;
   - Baseline-Ausschlüsse;
   - Lernphase;
   - jede Ampelregel inklusive CUSUM-Anstieg;
   - fehlende Signale (z. B. Uhr ohne Hauttemperatur).
2. Karte „Körper-Check“ auf „Heute“:
   - große Ampel und ein Satz mit Begründung (welche Signale, wie stark, seit wie vielen Nächten);
   - 5 Signalzeilen mit Punkt und typischem Bereich.
3. Detailseite:
   - 14-Tage-Verlauf je Signal mit Baseline-Band;
   - Tipps (Belastung runter, früh schlafen, trinken);
   - Hinweis „Frühwarnsignal, keine Diagnose, kein Medizinprodukt“.
4. Morgendliche Push-Meldung nur beim Wechsel auf **Rot**, nicht täglich. Gelb erscheint nur in der App und ist weich formuliert („Körper unter Last, beobachten“). Grund: In der Validierung (PS-06) liegt Gelb kaum über Zufall, Rot klar darüber.
5. Rückblick auf die eigene Garmin-Historie über ein Replay-Werkzeug: Wie oft und wann hätte die Ampel ausgelöst, und passt das zum Journal? Das Ergebnis steht im Report, nur aggregiert, ohne Rohwerte.
6. Widget-Tests für Karte und Detailseite (de/en, große Schrift, hell/dunkel). Auf dem iPhone geprüft.
7. Eine Quelle für das Urteil. Die Ampel der Engine wird pro Tag als eigene Reihe gespeichert, und die Monats- und Jahresübersichten zählen sie statt `illness_state`. `illness_state`, `anomaly_flag` und `temp_illness_flag` bleiben Eingangswerte. Ein Temperaturanstieg in der Lutealphase (`temp_illness_flag = -1`) geht als Störfaktor an die Engine.

### PS-04 · Beschriftetes Dock, Schlaf/Gesundheit direkt, Trends-Bereich
Prio P1 · Aufwand M · Abhängig von: – · Status: erledigt (iPhone-Check offen) · Bahn B

Abnahmekriterien:
1. Das Dock zeigt Icons mit Beschriftung. Die Markierung stimmt für jeden Bereich: Schlaf und Gesundheit markieren nicht mehr fälschlich „Statistik“.
2. Schlaf und Gesundheit sind direkt erreichbar. „Statistik“ heißt jetzt „Trends“ und ist der Ort für PS-07.
3. Wird das Dock zu voll, wird das begründet entschieden und im Report dokumentiert.
4. Große Schrift, VoiceOver-Beschriftungen und „Bewegung reduzieren“ funktionieren. Guide- und Navigationstests sind angepasst und grün.

### PS-05 · Garmin-Karten auf „Heute“
Prio P1 · Aufwand M · Abhängig von: PS-01 · Status: erledigt (iPhone-Check offen) · Bahn C

Abnahmekriterien:
1. Body Battery: Tagesverlauf, geladen und verbraucht.
2. Stress: Tagesmittel, Stress-Buckets und Stress im Schlaf.
3. HRV-Status (Balanced/Unbalanced/Low) mit Wochenschnitt und Normalbereich.
4. Intensitätsminuten und Stockwerke dort, wo sie sinnvoll sind.
5. Leer- und Ladezustände sind sauber, Design-Tokens werden genutzt. Widget-Tests liegen vor (große Schrift, hell/dunkel).

## P2 · Tiefe

### PS-06 · Körper-Check-Validierung
Prio P2 · Aufwand M · Abhängig von: PS-03 · Status: gemergt, Rest offen · Bahn A

Abnahmekriterien:
1. **Stanford-Datensatz** (Mishra et al. 2020, Fitbit-Puls, Schritte und Schlaf, mit Symptombeginn) validiert den Pulsteil über ein Replay-Werkzeug in `analytics-garmin/tool/`. Gemessen werden:
   - Trefferquote;
   - Vorlauf in Tagen vor den Symptomen;
   - Fehlalarme pro Person und Monat.
2. **Welltory** (`Welltory/hrv-covid19`) validiert den HRV-Teil.
3. Zielwerte:
   - höchstens 1 Fehlalarm pro 2 Monate und Person;
   - Vorlauf ≥1 Tag bei einem relevanten Anteil der Fälle.

   Werden sie verfehlt, werden die Schwellen begründet angepasst und erneut gemessen.
4. Die Rohdaten liegen nur lokal (`~/data/illness-validation/`), nie im Repo, und dienen nur der Forschung.
5. Die Ergebnisse stehen im Report. Eine Kurzfassung „So zuverlässig ist der Körper-Check“ steht in der App. Sie muss ehrlich sein:
   - echte Erkrankungen werden deutlich öfter erkannt als durch Zufall, meist aber erst um den ersten Symptomtag;
   - getestet nur mit Puls;
   - mit Atemfrequenz und Hauttemperatur soll es früher werden, das wird mit den eigenen Daten noch bestätigt;
   - keine Werbeversprechen wie „weiß es vor dir“.
6. Rückblick auf die eigene Garmin-Historie mit allen Signalen, sobald Engine und Garmin-Felder gemergt sind. Nur dort lässt sich die Rot-Regel mit zwei Signalen prüfen, denn Stanford hat nur Puls. Später wird über die Feedback-Knöpfe aus PS-10 nachkalibriert.

Stand Teil 1 (gemergt in analytics 9cd0463, Nacharbeit auf `ps/koerper-check-validation`):
- Rot mit Puls allein liegt deutlich über Zufall.
- Gelb liegt kaum darüber, wenn nur frisch beginnende Warnungen zählen.
- Der Vorlauf liegt im Median bei 0 Tagen.
- Das Vorlaufziel ist damit mit Puls allein nicht erreicht.

### PS-07 · Trend-Bereich
Prio P2 · Aufwand L · Abhängig von: PS-01, PS-04 · Status: erledigt · Bahn C

Abnahmekriterien:
1. Zeiträume 7, 30, 90 und 365 Tage.
2. HRV mit Band des Normalbereichs, dazu Erholung gegen Belastung.
3. Vergleich mit der Vorwoche.
4. Trendbrüche aus `changePoints` sind im Diagramm markiert.
5. Der Bereich ersetzt bzw. erweitert die bisherige Statistik. Widget-Tests sind vorhanden.

### PS-08 · Workout-Details
Prio P2 · Aufwand M · Abhängig von: – · Status: erledigt · Bahn D

Abnahmekriterien:
1. Aus `/activity/{id}/details`: Route (Karte mit `flutter_map`), Tempo, Höhenprofil, Kadenz und Splits.
2. Aus der Aktivitätsliste: `activityName`, Trainingseffekt und `vO2MaxValue`.
3. Die Speicherung ist idempotent, vorhandene HR-Daten bleiben erhalten.
4. Tests für Parser und Detailansicht.

### PS-09 · Morgen-Briefing vom Coach
Prio P2 · Aufwand M · Abhängig von: PS-01, PS-03 · Status: erledigt (iPhone-Check offen) · Bahn E

Abnahmekriterien:
1. Läuft automatisch nach dem Morgen-Sync und nutzt `exportGarminHistoryForCoach`. Bindet die bestehende `ai_briefing.dart` an.
2. Kompakte Karte auf „Heute“ mit Ampel, Erholung und Tagesempfehlung. Ein Tipp öffnet den Coach mit Details.
3. Ohne eingerichteten Coach erscheint ein sauberer Hinweis statt eines Fehlers. Ein Limit wird wie in der Coach-Limit-Karte behandelt.
4. Tests vorhanden.

## P3 · Bonus

### PS-10 · Körper-Check v2
Prio P3 · Aufwand M · Abhängig von: PS-03, PS-06 · Status: erledigt (Live-Prüfung offen) · Bahn A

Abnahmekriterien:
1. **Störfaktoren** dämpfen oder erklären eine Warnung:
   - hohe Belastung am Vortag;
   - Alkohol, Krankheit oder Impfung laut Journal;
   - Zeitzonenwechsel;
   - späte Schlafenszeit.

   Beispiel: „Puls erhöht, wahrscheinlich wegen des harten Trainings gestern“.
2. **Lernen:** Die Knöpfe „Ich bin krank“ und „Fehlalarm“ wirken nur lokal. Krank markierte Tage fallen aus der Baseline. Ein Fehlalarm verschiebt die Schwelle pro Signal behutsam und begrenzt.
3. Unit-Tests für Störfaktoren und Feedback-Anpassung.

### PS-11 · Schlafregelmäßigkeit + Garmin-Schlaf-Teilscores
Prio P3 · Aufwand S · Abhängig von: PS-01 · Status: gemergt · Lückenfüller

Abnahmekriterien:
1. Aus `sleepLongTerm` werden verständlich erklärt: Regelmäßigkeitsindex (SRI), Schlafschuld, sozialer Jetlag und Chronotyp.
2. Die Teil-Scores des Garmin-Schlaf-Scores werden angezeigt.
3. Tests vorhanden.

### PS-12 · Fitness-Alter und VO₂max-Karte
Prio P3 · Aufwand S · Abhängig von: PS-01 · Status: erledigt · Lückenfüller

Abnahmekriterien:
1. `fitnessAge` aus `vo2max_standing.dart` zusammen mit dem VO₂max-Wert von Garmin.
2. Karte mit Einordnung und Verlauf sowie ehrlichem Hinweis zur Messgenauigkeit.
3. Tests vorhanden.

### PS-13 · Feinschliff
Prio P3 · Aufwand M · Abhängig von: P1, P2 · Status: teilweise

Abnahmekriterien:
1. In den angefassten Garmin-, Coach-, Trend- und Ampel-Dateien laufen die Inline-Texte `de ? … : …` über l10n-Schlüssel.
2. Sync-Fehlermeldungen sind übersetzt.
3. Für Garmin gibt es eigene Anleitungen statt der Armband-Anleitungen. Der Wecker-Guide wird ohne gekoppeltes Band ausgeblendet: Im Garmin-Modus fehlt die Wecker-Zeile, der Guide führt sonst ins Leere.
4. Leer- und Ladezustände sind sauber. Design-Tokens, „Bewegung reduzieren“ und große Schrift sind durchgängig berücksichtigt.
5. Offene Upstream-Guide-Fehler: Start-Karte fr/hi/ru bei 1,3-facher Schrift (Wochentage brechen um) und der Anker von Schritt 1 im Herzfrequenzzonen-Guide, der auch auf „Day Strain“ passt.

### PS-14 · Coach-Leiste „Frag deinen Coach“
Prio P3 · Aufwand S · Abhängig von: PS-04 · Status: teilweise · Bahn B

Design-Subagent auf Codex `gpt-6.3-astra` (high). Ist er im Limit, übernimmt Opus 5.5 high.

Abnahmekriterien:
1. Geprüft wird:
   - Symmetrie, Abstände und Höhe;
   - Ausrichtung von Icon, Text und Mikrofon;
   - Radius und Schatten;
   - Übergang zum Dock.
2. Mutige Varianten werden vorgeschlagen, die beste wird im eigenen Worktree umgesetzt.
3. Widget- und Golden-Tests sind grün.
4. Vorher- und Nachher-Screenshots vom iPhone in hell und dunkel, mit großer Schrift.

### PS-15 · Datenschutz: Garmin-Tagescache und Reset
Prio P1 · Aufwand S · Abhängig von: PS-01 · Status: erledigt

Gefunden im Review von PS-01. Der Garmin-Tagescache (`garmin_days_cache`) liegt im Ordner „Dokumente“ der App. Dieser Ordner ist über die Dateien-App sichtbar (UIFileSharingEnabled) und landet in Geräte-Backups. Die neuen Verlaufs-Auswertungen liegen schon in „Application Support“.

Kriterien:
1. Der Cache zieht nach „Application Support“ um. Eine vorhandene Datei wird beim ersten Start verschoben, nicht neu geladen.
2. Wird „Alles zurücksetzen“ während eines Garmin-Syncs gedrückt, wartet der Reset auf das Ende des Syncs oder bricht ihn ab. Danach bleibt keine Cache- oder Auswertungsdatei zurück.
3. Test für Umzug und Reset während eines Syncs.
4. Gefunden im Review von PS-08: Auch die SQLite-Datenbank liegt unter iOS in „Dokumente“ (`getDatabasesPath()` von sqflite) und ist damit über die Dateien-App sichtbar. Prüfen, ob `UIFileSharingEnabled` nötig ist. Wenn nicht, abschalten. Sonst die Datenbank nach „Library“ verschieben, mit Migration.

## Welle 4 (geplant 2026-12-15 nachts)

### PS-17 · Body-Battery- und Stress-Tageskurve
Prio P1 · Aufwand M · Abhängig von: PS-01, PS-05 · Status: erledigt (Live-Prüfung offen)

Garmin liefert über `dailyStress` Body Battery und Stress im 3-Minuten-Raster. Heute zeigt die App nur Tageswerte.

Kriterien:
1. analytics parst `stressValuesArray` und `bodyBatteryValuesArray` über die Deskriptoren (Rückfall: Position), verwirft Messlücken (-1, -2) als Lücken und dünnt deterministisch auf etwa 15 Minuten aus.
2. Die App ruft `dailyStress` nur für heute und gestern ab (wenige Zusatz-Requests), speichert die Kurve im Tagescache und zeichnet sie in der Body-Battery-Karte (Lücken sichtbar, Tokens, VoiceOver-Zusammenfassung).
3. Tests für Parser, Ausdünnung, Cache-Rundlauf und Karte. Live-Abgleich mit echtem Konto: Oskar.

Umgesetzt (App): `GarminConnectClient.fetchRecentDays` holt `dailyStress` nur für heute und gestern (zwei Zusatz-Requests pro Sync, auch beim 90-Tage-Backfill; nie beim Nachladen fehlender Nächte). Fehler, 404, 429 oder Zeitüberschreitung landen nur in den Teilfehlern, Tag und Sync laufen weiter; der Stopp-Check vor und nach dem Request bricht bei einem Reset ab. Die Kurven liegen im Tagescache (`intraday`, höchstens 96 Punkte je Kurve, nur an Tagen mit Kurve) und werden beim Zusammenführen per `mergedWith` übernommen, also behält ein älterer Tag seine Kurve. `_writeDay` schreibt sie als `series.body_battery_curve` und `series.stress_curve` in den Tages-Payload. Die Body-Battery-Karte zeichnet die Kurve mit Lücken als Unterbrechung, darunter Stress als blasse Balkenspur, dazu „Stand hh:mm“ und eine VoiceOver-Zusammenfassung (Stand, aufgeladen, verbraucht, Uhrzeit, Hinweis auf Lücken). Ohne Kurve bleibt die Karte unverändert. Tests: `test/garmin_intraday_curve_test.dart`. Offen: Feldnamen, Zeitzone und Lücken der echten Antwort prüft nur ein echtes Konto.

### PS-18 · Schlaf-Lücken schließen
Prio P0 · Aufwand M · Abhängig von: PS-01 · Status: erledigt (Live-Prüfung offen)

Im eigenen Rückblick (PS-06) fehlen in einem Teil der Nächte alle Nachtwerte (HRV, Atmung, Schlafscore), obwohl Tagesdaten derselben Tage da sind. Die Uhr war also getragen. Vermutlich war die Nacht beim Abruf noch nicht bei Garmin, und der inkrementelle Sync lädt einen gecachten Tag nicht erneut.

Kriterien:
1. Jeder Sync erkennt gecachte Tage der letzten 30 Tage mit Tagesdaten, aber ohne Nachtwerte, und lädt für höchstens wenige solcher Tage pro Sync gezielt Schlaf, HRV und Atmung nach (rate-limit-schonend, älteste zuletzt).
2. Kommt auch beim Nachladen nichts, merkt sich die App das pro Tag mit Zeitstempel und versucht es erst nach einer Wartezeit erneut. Die UI sagt „Nacht bei Garmin noch nicht da“ bzw. „Keine Nachtdaten von Garmin“ statt still leer zu bleiben.
3. Nachgeladene Nächte laufen durch dieselbe Auswertung (Körper-Check, Erholung, Rollups) wie frische.
4. Tests mit synthetischen Tagen: Lücke wird erkannt, Nachladen begrenzt, Erfolg füllt die Nacht, Misserfolg setzt die Wartezeit.

Umgesetzt: Regel in `lib/import/garmin_night_gaps.dart` (`isNightGap`): ein Tag mit Schritten, HR-Reihe, Stress oder Body Battery, aber ohne HRV-Nachtwert oder -Messungen, Atemfrequenz, Garmin-Schlafscore und gewerteten Schlaf (Ruhepuls allein zählt nicht). Nach jedem Sync (Vordergrund; im Hintergrund nur im langen Verarbeitungs-Wake) lädt `GarminIngest.closeNightGaps` höchstens 3 solcher Tage der letzten 30 Tage nach, neueste zuerst, nie heute und nie einen Tag, den das Sync-Fenster gerade geholt hat. `GarminConnectClient.fetchNightDays` fragt nur Schlaf, HRV und Atmung ab, die Tageszusammenfassung (Ruhepuls) nur bei gefundener Nacht. Gefüllte Nächte gehen über `ingestDays` mit dem Cache zusammen und durchlaufen dieselbe Auswertung. 429, Auth- oder Netzfehler beenden nur das Nachladen. Leere Antworten zählen pro Tag einen Versuch in `garmin_night_gaps.json` (Application Support, gleiche Dateisperre und Reset-Generation wie der Cache, `clearHistory` löscht sie); Wartezeit 6 h, danach 24 h; nach 4 Versuchen oder älter als 30 Tage gilt der Tag als aufgegeben. Heute und Schlafdetail zeigen „Nacht noch nicht bei Garmin“ bzw. „Keine Nachtdaten von Garmin“. Tests: `test/garmin_night_gaps_test.dart`, `test/garmin_night_gap_ui_test.dart`. Offen: ob Garmin die Nacht beim Nachladen wirklich liefert, prüft nur ein echtes Konto.

### PS-19 · Hintergrund-Abruf nach Ablauf des Budgets sauber beenden
Prio P2 · Aufwand S · Abhängig von: PS-18 · Status: erledigt

Gefunden im Review von PS-18 (Bestand, nicht neu): Im Hintergrund-Wake läuft `fetchRecentDays(...).timeout(budget)`. Der Timeout beendet nur das Warten, nicht den Abruf selbst. Der Abruf kann also weiterlaufen, nachdem der Arbeitszähler freigegeben ist, und dann parallel zu einem Reset schreiben.

Kriterien:
1. Der Abruf bekommt ein Abbruchsignal (Deadline oder Stopp-Check) und hört nach Ablauf des Budgets vor dem nächsten Request auf.
2. Nach dem Timeout schreibt kein später Abruf mehr in den Cache.
3. Test mit langsamem Fake-Client: Timeout, danach keine weiteren Requests und keine Cache-Schreibvorgänge.

Umgesetzt: `backgroundIfDue` übergibt `fetchRecentDays` als Stopp-Check „Reset oder Wake-Deadline überschritten“ und wartet über `holdUntilStopped`. Nach dem Timeout hält der Wake Sperre und Arbeitszähler, bis der Abruf wirklich beendet ist, und schreibt nichts. Test: `test/garmin_cloud_background_test.dart` (PS-19).

### PS-20 · Review-Fixes analytics
Prio P1 · Aufwand M · Abhängig von: PS-01, PS-03 · Status: erledigt

Ein unabhängiges Korrektheits-Review von analytics `feat/garmin-overnight` (f780b68) gegen `main` fand sieben Fehler. Alle sind per Probe bestätigt und jetzt behoben, jeweils mit Regressionstest:
1. Körper-Check: Ganzzahlige, stabile Atemfrequenz und ganzzahliger Ruhepuls enthielten sich, statt bewertet zu werden. Die Skala ist jetzt mindestens ein Messschritt. Bei ganzzahligen Baselines wird die Mitte über den Median gruppierter Daten bestimmt, damit die CUSUM nicht driftet.
2. Körper-Check: Eine negative nächtliche Body-Battery-Änderung zählte als fehlend. Die Grenzen sind jetzt −100..100.
3. Körper-Check: Der Trainingslast-Störfaktor vergleicht mit dem Median der Trainingstage (Last > 0). Neu ist `trainingLoadMinSessions`.
4. `koerperCheck()` reicht `falseAlarms` durch.
5. GDPR-Parser: Die Distanz wird im GDPR-Format immer von cm in m umgerechnet und auf 500 km begrenzt. Ein numerisches `startTimeLocal` bestimmt den lokalen Tag. Schlaf-Vitalwerte kommen aus der längsten Schlafzeile. Intervals-Workouts ohne Start werden übersprungen.
6. Coach-Export: Die History-Baselines enthalten den letzten Tag nicht mehr. Bei doppelten Tagen passen die Rohdaten zum ausgewerteten Tag.

Verhaltensänderung, freigegeben von Oskar am 15.12.: Ein konstanter Ruhepuls von 58 und danach 62 ist jetzt gelb (z = 4) statt grün. Vorher enthielt sich das Signal.

Nachtrag 15.12. (Entscheidung Oskar): Die Fable-Validierung (zweiter Durchlauf) ist übernommen, analytics `c79b3c6`. Ein starkes Signal allein wird erst ab z 4,5 gelb (`loneStrongZ`), Rot bleibt unverändert. 58 → 62 ist damit grün, ab 63 gelb. Die Fehlalarme bei Gesunden sinken auf dem Stanford-Datensatz von 1,22 auf 1,05 pro Personenmonat, die Treffer bleiben gleich (26/41). Außerdem bekommt ein Ruhetag in der App die Trainingslast 0 statt `null`, damit der Trainingslast-Störfaktor greift. App: `kAlgoVersion` 144.

Fehlalarmrate (Validierungswerkzeug): unverändert bei etwa 1,2 pro Personenmonat, Trefferquote gleich. Die App ist auf `b783741` gepinnt, mit `kAlgoVersion` 143. Offen: L1 (Zeitzone der Local-Fallbacks hängt vom Host ab), L4 (SRI zählt Abende als wach), L5 (SpO₂ fällt auf den Tageswert zurück).

Nachtrag 15.12. (Tom-Sync): Übernommen ist das Daily-Load-Banking aus Toms `edge-estimates` (`bankDailyLoad`, nur die Hunks in `load_trimp.dart`). Ruhige Minuten vor einem Spaziergang rechnen den Tagesaufwand nicht mehr weg, getrennte anhaltende Belastungen werden aufaddiert. Für Garmin ist das live und im Batch aktiv, für WHOOP bleibt es aus. Nicht übernommen: `edge_recovery.dart` (nicht verdrahtet) und `personal_nights.dart` (braucht WHOOP-Labels). analytics `9a290f8`, App `kAlgoVersion` 145.
