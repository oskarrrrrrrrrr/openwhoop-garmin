# Backlog „Produkt-Sprung“

Einzige Aufgabenliste für die Arbeit auf `feat/garmin-overnight` (GitHub-Issues sind deaktiviert).

**Regeln**
- Den Status ändert nur der Orchestrator. Subagenten lesen diese Datei, schreiben aber nicht hinein.
- Jede Subagent-Aufgabe nennt ihre ID. Commits beginnen mit der ID, z. B. `PS-01: …`.
- Hier stehen keine persönlichen Gesundheitswerte und keine Zugangsdaten, nur Funktionen und Kriterien.
- `main` bleibt in beiden Repos unberührt. Kein Push, kein Deploy.
- Status: `offen` · `in Arbeit` · `Review` · `fertig`.
- Vor jedem Merge auf `feat/garmin-overnight` gilt: Diff gelesen, `dart test` (analytics-garmin) und `flutter test` laufen, `flutter analyze` ohne neue Befunde, unabhängiges Review, neue Funktionen haben Tests.
- Nach jeder Welle: Build auf dem iPhone, Screenshots, Coach-Modell zurück auf `gpt-6.2-sol`, Kurzmeldung.

## Übersicht

| ID | Titel | Welle / Prio | Status | Branch / Worktree | Commit |
|---|---|---|---|---|---|
| PS-01 | Körper-Check (Krankheits-Frühwarnung) | Leuchtturm · höchste | offen | – | – |
| PS-02 | Berechnete Werte persistieren + Rollup-Fix | Welle 1 | offen | – | – |
| PS-03 | Navigation: beschriftetes Dock, Schlaf/Gesundheit, Trends | Welle 1 | offen | – | – |
| PS-04 | Garmin-Karten auf „Heute“ (Body Battery, Stress, HRV-Status) | Welle 1 | offen | – | – |
| PS-05 | Widgets und Push „Erholung bereit“ nach Garmin-Sync | Welle 1 | offen | – | – |
| PS-06 | Trend-Bereich | Welle 2 | offen | – | – |
| PS-07 | Workout-Details | Welle 2 | offen | – | – |
| PS-08 | Schlafregelmäßigkeit + Garmin-Schlaf-Teilscores | Welle 2 | offen | – | – |
| PS-09 | Morgen-Briefing vom Coach | Welle 3 | offen | – | – |
| PS-10 | Fitness-Alter und VO₂max-Karte | Welle 3 | offen | – | – |
| PS-11 | Feinschliff (l10n, Fehlertexte, Anleitungen, Zustände, Tokens) | Welle 3 | offen | – | – |
| PS-12 | Coach-Leiste „Frag deinen Coach“ (Design, Astra) | Kosmetik · niedrig | offen | – | – |

---

## PS-01 · Körper-Check (Krankheits-Frühwarnung)
Welle: Leuchtturm, höchste Priorität · Status: offen

Eine Ampel, die früh erkennt, dass der Körper gegen etwas kämpft. Logik in `analytics-garmin`, UI in der App.

Signale, jeweils mit Wirkrichtung und Gewicht:
- Atemfrequenz im Schlaf: steigt, Gewicht hoch.
- Ruhe- bzw. Schlafpuls: steigt, Gewicht hoch.
- Hauttemperatur-Abweichung: steigt, Gewicht hoch, falls die Uhr sie misst.
- HRV-Nachtschnitt: fällt, Gewicht mittel.
- SpO₂: fällt, Gewicht niedrig, nur zur Bestätigung.
- Body Battery (Aufladung) und Stress im Schlaf dienen nur als Stütze.

Baseline: Median und MAD über 28 Tage. Die letzten 2 Tage und als krank markierte Tage fallen heraus. Ab 14 Nächten aktiv, davor zeigt der Check „lernt dich kennen“.

Urteil:
- Grün: höchstens 1 Signal leicht außerhalb.
- Gelb: 2 Signale außerhalb, oder ein langsamer Anstieg über ≥3 Nächte (CUSUM), oder Atemfrequenz bzw. Temperatur allein über ca. 2,5 MAD.
- Rot: ≥3 Signale außerhalb, oder 2 starke Signale in 2 Nächten hintereinander.

Störfaktoren dämpfen oder erklären die Warnung: hohe Vortagesbelastung, Alkohol/Krankheit/Impfung laut Journal, Zeitzonenwechsel, späte Schlafenszeit.

Lernen über die Knöpfe „Ich bin krank“ und „Fehlalarm“, nur lokal.

Abnahmekriterien:
1. Die Logik liegt in `analytics-garmin` und ist per Unit-Tests abgesichert: Baseline-Ausschlüsse, Lernphase, alle Ampelregeln, Wirkrichtung, Störfaktor-Erklärung und Feedback-Anpassung.
2. Validierung vor dem App-Einbau:
   - Stanford-Datensatz (Pulsteil): Trefferquote, Vorlauf vor Symptomen, Fehlalarme pro Person und Monat.
   - Welltory (HRV-Teil).
   - Rückblick auf die eigene Garmin-Historie.

   Zielwerte: höchstens 1 Fehlalarm pro 2 Monate und Person, Vorlauf ≥1 Tag bei einem relevanten Anteil. Die Ergebnisse stehen im Report. Rohdaten liegen nur lokal, nie im Repo.
3. Karte „Körper-Check“ auf „Heute“:
   - Ampel und ein Satz mit Begründung, welches Signal wie stark abweicht und seit wie vielen Nächten.
   - 5 Signalzeilen mit Punkt und typischem Bereich.
4. Detailseite:
   - 14-Tage-Verlauf je Signal mit Baseline-Band.
   - Tipps und Feedback-Knöpfe.
   - Abschnitt „So zuverlässig ist der Körper-Check“.
   - Hinweis „Frühwarnsignal, keine Diagnose, kein Medizinprodukt“.
5. Morgendliche Push-Meldung nur beim Wechsel auf Gelb oder Rot, nicht täglich.
6. Widget-Tests für Karte und Detailseite (de/en, große Schrift, hell/dunkel). Auf dem iPhone geprüft.

## PS-02 · Berechnete Werte persistieren + Rollup-Fix
Welle 1 · Status: offen

Abnahmekriterien:
1. `garmin_ingest` speichert aus `evaluateGarminHistory` zusätzlich: `illness`, `anomaly`, `tempIllness`, `percentiles`, `sleepNeed`, `sleepPerformance`, `strainTarget`, `changePoints` und `sleepLongTerm`.
2. `loadPeriodRollups` zählt `illnessRedDays` und `anomalyFlaggedDays` echt, statt fest 0 einzutragen.
3. Atemfrequenz, Hauttemperatur-Abweichung, SpO₂ und Ruhepuls sind nachweislich gespeichert und lesbar.
4. Tests für Persistenz, Idempotenz (erneuter Sync dupliziert nichts) und Rollups.

## PS-03 · Navigation
Welle 1 · Status: offen

Abnahmekriterien:
1. Das Dock zeigt Icons mit Beschriftung. Die Markierung stimmt für jeden Bereich, und Schlaf markiert nicht mehr fälschlich „Statistik“.
2. Schlaf und Gesundheit sind direkt erreichbar.
3. Statistik geht im Bereich „Trends“ auf. Wird das Dock zu voll, wird das begründet entschieden und dokumentiert.
4. Große Schrift und VoiceOver-Beschriftungen funktionieren. Guide- und Navigationstests sind angepasst.

## PS-04 · Garmin-Karten auf „Heute“
Welle 1 · Status: offen

Abnahmekriterien:
1. Karte Body Battery mit Tagesverlauf, Laden und Verbrauch.
2. Karte Stress, inklusive der Stress-Buckets.
3. HRV-Status (Balanced/Unbalanced) mit Wochenschnitt und Normalbereich.
4. Fehlende Felder werden in `models.dart` eingelesen: Stockwerke, Intensitätsminuten, Stress-Buckets, HRV-Summary. Tagesverläufe werden nachgeladen, wo sinnvoll.
5. Leer- und Ladezustände sind sauber. Widget-Tests vorhanden.

## PS-05 · Widgets und Push „Erholung bereit“ nach Garmin-Sync
Welle 1 · Status: offen

Abnahmekriterien:
1. Nach einem Garmin-Sync (vorne und im Hintergrund) laufen `WidgetService.refresh` und `_maybeNotifyRecoveryReady` auch im reinen Garmin-Modus.
2. Keine doppelten Meldungen. Ruhezeiten und Einstellungen werden respektiert.
3. Tests decken beide Wege ab.

## PS-06 · Trend-Bereich
Welle 2 · Status: offen

Abnahmekriterien:
1. Zeiträume 7, 30, 90 und 365 Tage.
2. HRV mit Band des Normalbereichs. Erholung gegen Belastung.
3. Vergleich mit der Vorwoche.
4. Trendbrüche aus `changePoints` sind im Diagramm markiert.
5. Ersetzt bzw. erweitert die bisherige Statistik. Widget-Tests vorhanden.

## PS-07 · Workout-Details
Welle 2 · Status: offen

Abnahmekriterien:
1. Aus `/activity/{id}/details`: Route (Karte mit `flutter_map`), Tempo, Höhenprofil, Kadenz und Splits.
2. Aus der Aktivitätsliste: `activityName`, Trainingseffekt und `vO2MaxValue`.
3. Speicherung idempotent, vorhandene HR-Daten bleiben erhalten.
4. Tests für Parser und Detailansicht.

## PS-08 · Schlafregelmäßigkeit + Garmin-Schlaf-Teilscores
Welle 2 · Status: offen

Abnahmekriterien:
1. Aus `sleepLongTerm`: Regelmäßigkeitsindex (SRI), Schlafschuld, sozialer Jetlag und Chronotyp, verständlich erklärt.
2. Die Teil-Scores des Garmin-Schlaf-Scores werden eingelesen und angezeigt.
3. Tests vorhanden.

## PS-09 · Morgen-Briefing vom Coach
Welle 3 · Status: offen

Abnahmekriterien:
1. Läuft automatisch nach dem Morgen-Sync und nutzt `exportGarminHistoryForCoach`.
2. Kompakte Karte auf „Heute“ mit Ampel, Erholung und Tagesempfehlung. Ein Tipp öffnet den Coach mit den Details.
3. Ohne eingerichteten Coach gibt es einen sauberen Hinweis statt eines Fehlers.
4. Tests vorhanden.

## PS-10 · Fitness-Alter und VO₂max-Karte
Welle 3 · Status: offen

Abnahmekriterien:
1. `fitnessAge` aus `vo2max_standing.dart` zusammen mit dem VO₂max-Wert von Garmin.
2. Karte mit Einordnung und Verlauf, ehrlicher Hinweis zur Messgenauigkeit.
3. Tests vorhanden.

## PS-11 · Feinschliff
Welle 3 · Status: offen

Abnahmekriterien:
1. Inline-Texte `de ? … : …` in den angefassten Garmin-, Coach-, Trend- und Ampel-Dateien laufen über l10n-Schlüssel.
2. Sync-Fehlermeldungen sind übersetzt.
3. Für Garmin gibt es Anleitungen statt der Armband-Anleitungen.
4. Leer- und Ladezustände sind sauber. Design-Tokens, „Bewegung reduzieren“ und große Schrift sind durchgängig berücksichtigt.

## PS-12 · Coach-Leiste „Frag deinen Coach“
Kosmetik, niedrige Priorität, erst nach PS-01 bis PS-08 · Status: offen

Design-Subagent auf Codex `gpt-6.3-astra` (high). Ist er im Limit, übernimmt Opus 5.5 high.

Abnahmekriterien:
1. Geprüft werden Symmetrie, Abstände, Höhe, die Ausrichtung von Icon, Text und Mikrofon, Radius und Schatten sowie der Übergang zum Dock.
2. Mutige Varianten werden vorgeschlagen, die beste wird im eigenen Worktree umgesetzt.
3. Widget- und Golden-Tests sind grün.
4. Vorher-/Nachher-Screenshots vom iPhone in hell und dunkel, mit großer Schrift.
