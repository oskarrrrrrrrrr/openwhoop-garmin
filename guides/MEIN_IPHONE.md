# Eigene Version installieren

## Garmin-Version vorbereiten

Die beiden lokalen Checkouts liegen nebeneinander auf `feat/garmin-overnight`.
Der lokale Override in `pubspec_overrides.yaml` verweist auf
`../analytics-garmin`. Ein neuer Klon vom öffentlichen Hauptzweig enthält
diese lokalen Änderungen nicht. Der Teststand verwendet Flutter 3.50.1.

```sh
cd ~/analytics-garmin
dart pub get
cd ../openwhoop-garmin
flutter doctor
flutter pub get
flutter devices
```

## iPhone

Auf einem Mac mit Xcode, iOS-Unterstützung und CocoaPods das iPhone anschließen und entsperren. In Xcode unter Accounts deinen Apple-Account hinzufügen.

```sh
cp -n ios/Config/Signing.xcconfig.example ios/Config/Signing.xcconfig
open -e ios/Config/Signing.xcconfig
```

Trage deine Team-ID, eine eindeutige App-ID und die passende App-Gruppe ein. Die Widget-ID muss zur App-ID passen. Prüfe bei Problemen die [Signierungsanleitung](IOS_INSTALLATION.md) und die Berechtigungen für HealthKit und App Groups in Xcode. Die Signierungsdatei bleibt lokal. Aktiviere den Entwicklermodus auf dem iPhone, wenn iOS dazu auffordert.

## Android

Installiere Android Studio mit Android SDK, aktiviere USB-Debugging auf dem Telefon und bestätige den verbundenen Computer.

## Start auf beiden Plattformen

Ersetze GERAETE_ID durch den passenden Eintrag aus `flutter devices`.

```sh
flutter run --release -d GERAETE_ID
```

## Garmin einrichten

1. Synchronisiere die Uhr in Garmin Connect. Öffne in dieser App **Profil → Garmin Connect** und wähle **Garmin** als primäre Datenquelle.
2. Melde dich direkt bei Garmin an und bestätige gegebenenfalls die zweite Stufe. Die Schnittstelle ist inoffiziell. Alternativ kannst du dein eigenes Token-JSON oder den offiziellen Garmin-Datenexport als ZIP lokal importieren. Teile keine Zugangsdaten, Exporte oder Diagnosen mit persönlichen Angaben.
3. Starte die erste Synchronisierung manuell. Vergleiche Datum, Schlafdauer, Garmin Sleep Score, Ruhepuls und ein Training mit Garmin Connect. In **Schlafbewertung** kannst du zwischen Score und Effizienz wechseln. Die Erholungsskala ist separat einstellbar.
4. Zum Aktualisieren auf Heute nach unten ziehen. Bei aktivierter Automatik prüft die App beim Öffnen und bei Rückkehr in den Vordergrund nach 20 Minuten erneut. Die Uhr muss ihre Werte bereits an Garmin übertragen haben.
5. Prüfe **Monate & Jahre** nach dem ZIP-Import. Ein Abbruch stoppt die Übernahme zwischen Tagen. Bereits gespeicherte Tage bleiben erhalten. Die ZIP-Datei kannst du erneut importieren.

Für ein WHOOP-Band wähle **WHOOP / BLE-Band** oder **Beide (Auto)**. Beachte die [Firmware-Hinweise](../README.md#whoop-firmware-compatibility). Abmelden entfernt die Garmin-Sitzung. Lokal importierte Gesundheitsdaten bleiben bis zum Zurücksetzen erhalten. Der optionale ChatGPT-Coach überträgt Anfragen und verwendete Daten an OpenAI.

## Muskelaufbau im eigenen Build

Unter **Training → Deine heutige Einheit** zeigt der Muskelaufbauplan fünf Studioübungen vor dem Start. Im ausgewogenen Plan plant die App bei zwei Trainingstagen drei Arbeitssätze pro Übung, bei drei Tagen je zwei. **Heute leichter trainieren** streicht einen Satz pro Übung und pausiert die Steigerung für diese Einheit. Unter **Muskelpriorität** kannst du Brust, Rücken oder die vorderen Oberschenkel wählen. Die passende Übung jeder Einheit erhält zwei zusätzliche Sätze. So ergeben sich bei zwei regulären Einheiten zehn direkte Sätze pro Woche für den gewählten Schwerpunkt, bei drei Einheiten zwölf. Das sind geplante Sätze unter der Annahme, dass du die Vorlagen absolvierst. Der leichtere Tag und ausgetauschte Übungen verändern diese Rechnung. Unter **Warum diese Vorgaben?** findest du die Begründung und die Literatur. Eine Übung lässt sich während des Trainings durch Antippen ihres Namens wechseln.

Wähle beim ersten Mal das Arbeitsgewicht. Bestätige nach jedem Satz die tatsächlichen Wiederholungen und gib nach Möglichkeit die Anstrengung an. RPE 8 bedeutet, dass ungefähr zwei saubere Wiederholungen möglich gewesen wären. Die App nutzt die jüngste abgeschlossene, sichtbare Einheit mit dieser Übung aus den letzten 28 Tagen. Wenn alle vorgesehenen letzten Sätze mit gleichem Gewicht mindestens zwölf Wiederholungen bei RPE 9 oder darunter erreichten, schlägt sie die nächste Gewichtsstufe vor, sofern der Sprung höchstens zehn Prozent beträgt. Die beiden Übungslisten und die Steigerungsregeln stehen in [growth_plan.dart](../lib/ui2/activity/growth_plan.dart).

Die ACSM-Übersicht von 2026 findet im Mittel Vorteile für ein höheres Wochenvolumen. Die Dosis-Wirkungs-Analyse von Pelland und Kollegen findet abnehmenden Zusatznutzen. Bei anspruchsvollen Sätzen spricht die Forschung für die Nähe zum Muskelversagen. Der genaue optimale Abstand bleibt unsicher. 1–3 Wiederholungen in Reserve, 8–12 Wiederholungen pro Satz, die Stufen für den Schwerpunkt und die Steigerungsschwellen sind praktische Entscheidungen dieses Plans. [ACSM](https://pubmed.ncbi.nlm.nih.gov/41843416/) · [Wochenvolumen](https://pubmed.ncbi.nlm.nih.gov/41343037/) · [Wiederholungsreserve](https://pubmed.ncbi.nlm.nih.gov/38970765/) · [Satzpausen](https://pubmed.ncbi.nlm.nih.gov/39205815/)

Unter **Training → Ernährung → Ziele** aktiviert **Ziele für Muskelaufbau berechnen** die automatischen Tagesziele für Erwachsene. Profil und selbst gewählte Alltagsaktivität ermöglichen eine erste Kalorienschätzung. Ab drei abgeschlossenen Tagen mit mindestens 23 Stunden Tragezeit verwendet die App den mittleren geschätzten Tagesverbrauch. Beide Startschätzungen enthalten fünf Prozent Überschuss. Eiweiß beginnt bei 1,6 g pro kg, Fett bei 25 Prozent der Energie, Kohlenhydrate decken den Rest.

Nach drei Wochen kann der protokollierte Verlauf die Startschätzung ablösen. Dafür braucht die App in jeder Woche sechs als vollständig eingestufte Ernährungstage und in der ersten und letzten Woche je vier Gewichtseinträge im Journal. Aus den Wochenmitteln schätzt sie die wöchentliche Gewichtsänderung. Bei unter 0,1 Prozent schlägt sie 100 kcal mehr als die durchschnittlich protokollierte Zufuhr vor, bei über 0,3 Prozent 100 kcal weniger. Bei einer Änderung über einem Prozent pro Woche in beide Richtungen verwendet sie wieder eine Startschätzung. Abschalten stellt die zuvor manuell gesetzten Ziele wieder her. Diese Schwellen sind anpassbare Planungsregeln. [Ernährungsregeln im Quellcode](../lib/ui2/screens/growth_nutrition.dart)

### Aufbaucoach vor dem Training

Unter **Krafttraining → Muskelaufbauplan → Aufbaucoach** kannst du deine Erholung angeben. Ohne aktuelle Rückmeldung kann der Coach die heutigen Journalwerte für Energie und Muskelkater verwenden. Unter **Deine Verlaufsdaten** stehen die tatsächlich einbezogenen Übungstage. Die Ernährungszeilen zeigen Tagesmittel, aktives Tagesziel und Zahl vollständiger Protokolltage. **Ernährungsziele öffnen** führt zu den bestehenden Zielen. Nach der Rückkehr liest der Coach die Ziele neu ein.

Der Coach betrachtet abgeschlossene, sichtbare Trainingseinheiten aus sechs Wochen. Für eine Übung vergleicht er den ersten protokollierten Satz mit Zusatzgewicht und RPE 7–10 an vier verschiedenen Tagen. Die Tage müssen mindestens zwei Wochen überspannen. Ein Anstieg braucht zwei jüngere Einheiten, in denen mehr Wiederholungen oder Last bei mindestens vergleichbarer Anstrengung gelang als in beiden älteren. Für einen Volumenversuch müssen zusätzlich Satzzahl, Arbeitsgewicht und Gesamtwiederholungen stabil sein. Ohne vergleichbare Einträge nutzt die App weiter die normale Satzprogression.

Bei geringer Erholung kann der Coach die laufende Planung um einen Satz je Übung reduzieren. Der bestätigte Tagesformwert aus der bestehenden Bandanalyse kann eine solche Anpassung bei wiederholt sinkender Leistung mehrerer Übungen stützen. Bei einem Plateau und ausreichend vielen vollständigen Ernährungstagen vergleicht der Coach die erreichte Eiweiß- und Energiezufuhr mit deinen Zielen. Er berücksichtigt die bereits vorhandene Kalorienanpassung anhand des Gewichtsverlaufs. Erst wenn die Kriterien für Training, Ernährung und Erholung zusammenpassen, plant er versuchsweise einen weiteren Satz für genau eine Übung ein. Du kannst die Anpassung vor dem Start abschalten. Der begonnene Trainingsentwurf behält die gewählten Satzziele auch beim erneuten Öffnen.

Die Vergleichsfenster, Eingriffsschwellen und die Größe einer Anpassung sind nachvollziehbare Planungsregeln. Die App misst dadurch weder lokalen Muskelzuwachs noch die Ursache eines Plateaus. [Entscheidungsregeln](../lib/ui2/activity/growth_review.dart)

#### Muskelkater und längerfristiger Verlauf

Über **Muskelaufbauplan → Heute → Muskelkater heute** lassen sich zehn Muskelgruppen einzeln bewerten. **1** bedeutet kein Muskelkater, **10** sehr starker Muskelkater. **Keine Angabe** lässt einen Bereich offen oder entfernt einen früheren Eintrag desselben Tages. Änderungen werden beim Speichern im lokalen Journal hinterlegt. Die bisherige allgemeine Journalskala bleibt separat; im Coach haben regionale Angaben für heute Vorrang vor dem allgemeinen Muskelkaterwert.

Für eine Übung zählt die stärkste relevante Einschränkung aus den erfassten Muskelgruppen. 1–3 lässt den normalen Plan zu. Bei 4–6 pausiert die automatische Steigerung für die Übung, bei 7–8 reduziert sich das Satzziel um einen Satz (mindestens einer bleibt). Bei 9–10 setzt die Übung im vorbereiteten Plan für heute aus. Ein Eintrag ab 7 in jedem der beiden vorangegangenen Siebentagesfenster reduziert bei einer aktuellen Bewertung von 4–6 ebenfalls das Satzziel. Alte Einträge allein ändern die heutige Einheit nicht. Die Schwellen sind vorsichtige Planungsregeln für subjektives Empfinden. Ein gestartetes Training behält seine Regeln bis zum Abschluss.

Unter **Deine Verlaufsdaten** vergleicht der Coach für jede Übung zusätzlich die durchschnittliche Anzahl protokollierter Arbeitssätze pro Trainingstag in zwei aufeinanderfolgenden Zeiträumen von je 28 Tagen. Dafür braucht jeder Zeitraum mindestens zwei erfasste Tage mit mindestens sieben Tagen Abstand. Wenn in den jüngeren Einheiten sowohl die Satzzahl als auch die Leistung gestiegen sind, kann der Coach bei passender Erholung und Ernährung einen bereits vertragenen zusätzlichen Satz beibehalten. Dieser beobachtete Zusammenhang belegt keine Ursache und misst keinen Muskelzuwachs.

#### Start und Navigation

Beim normalen Öffnen startet die App auf **Heute** mit deinem Dashboard. **Einheit ansehen** öffnet den geführten Muskelaufbauplan. **Ernährung** zeigt deine heute erfassten Kalorien und Proteinmenge. **Bandübersicht** öffnet die ausführliche Tagesansicht. Über die untere Leiste erreichst du **Heute**, **Training**, **Ernährung**, **Schlaf** und **Gesundheit** direkt. Im Muskelaufbauplan findest du die aktuelle Einheit und den Muskelkater unter **Heute**, Auswertung und Ernährungshinweise unter **Aufbaucoach**, Häufigkeit und Schwerpunkt unter **Einstellungen**.

#### Wochenplanung und Banddaten

Unter **Dashboard → Einheit ansehen** stehen die Übungen in Trainingsreihenfolge mit ihren heutigen Satzzielen. **Training starten** bleibt beim Scrollen erreichbar. Unter **Aufbaucoach → Muskelgruppen diese Woche** siehst du die protokollierten und geplanten Satzanteile von Montag bis Sonntag. Die Wochenvorgabe ergibt sich aus den beiden Ganzkörpervorlagen, deinem Schwerpunkt und zwei oder drei Trainingstagen. Bei vollständig zuordenbaren Einträgen zieht der Coach weniger trainierte Muskelgruppen innerhalb deiner Priorität vor.

Für abgeschlossene, sichtbare Einheiten zählen Wiederholungssätze mit eingetragener Anstrengung von 7–10, auch bei Körpergewichtsübungen. Hauptmuskeln erhalten einen Satzanteil, mitarbeitende Muskeln einen halben. Drei Sätze Bankdrücken ergeben so drei für die Brust und anderthalb für den Trizeps. Die Anteile sind Planungshilfen. Sätze ohne verwertbare Zuordnung werden ausgewiesen. Der Coach verteilt den verbleibenden Umfang auf die noch möglichen Einheiten, begrenzt das Satzziel und lässt abgedeckte Übungen aus. Eine spät begonnene Woche führt zu keinem Aufholen ausgefallener Sätze. Eine schon gestartete Einheit behält ihre Vorschau auch nach Band-Sync oder App-Neustart.

**Aufbaucoach → Banddaten heute** zeigt die Werte, die dein lokaler OpenStrap-Datenbestand hergibt. Tagesbelastung, persönlicher Belastungsbereich, Erholung, Schlaf im Verhältnis zum Bedarf und die Kombination aus erhöhter Trainingslast und wiederholt erhöhtem nächtlichen Ruhepuls können Steigerungen beeinflussen. Bei fehlendem Erholungswert können niedrige HRV relativ zu deinem Mittel und gleichzeitig erhöhter nächtlicher Puls die Erholungsplanung stützen. Vitalwert-Auffälligkeiten der aktuellen Nacht berücksichtigen die von der Analyse ausgewerteten Signale. Schritte, Tragezeit, Atmung oder geschätzte Kalorien liefern zusätzlichen Kontext. Kalorien ausreichend getragener Tage fließen bei aktivierten automatischen Ernährungszielen weiterhin in die Verbrauchsschätzung ein. Der Coach übernimmt ausschließlich abgeschlossene aktuelle Nächte für Tagesentscheidungen. Schlaf unter 80 % des persönlichen Bedarfs und die Halbgewichtung indirekter Sätze sind anpassbare Planungsregeln.

## Anpassen

Für Ansichten und Bedienung unter [lib/ui2](../lib/ui2) beginnen. Das [Theme](../lib/ui2/theme.dart) steuert die Darstellung, die [deutschen Texte](../lib/l10n/app_de.arb) lassen sich separat ändern. Für Änderungen an den Formeln das in `pubspec.yaml` festgelegte Analytics-Paket als lokale Arbeitskopie einbinden. [Anleitung zu den drei Repositories](../CONTRIBUTING.md)

```sh
flutter test --concurrency=1 test/ui2_onboarding_profile_test.dart test/gen5_pairing_filter_test.dart
```

### WHOOP-Verlauf im Aufbaucoach

Der Import unter **Profil → Export und Sicherung → Datei importieren** liest auch deutsche WHOOP-ZIP-Dateien. Alternativ kannst du die Originaldatei unter **Auf meinem iPhone → Edge** als `WHOOP-Import.zip` ablegen. Beim nächsten Öffnen des Dashboards importiert die App sie und benennt die verarbeitete Datei um. Ein erneuter Import desselben Exports aktualisiert dessen Werte. Bereits in Edge gemessene Tage und bearbeitete Trainings bleiben erhalten.

Die Wochenplanung zählt abgeschlossene WHOOP-Krafttrainingstage einmal pro Datum. Der Coach vergleicht die jüngste Belastung mit deinen früheren WHOOP-Tages- und Trainingswerten. Hohe Belastung zusammen mit eingeschränkter Erholung kann eine Gewichtssteigerung pausieren. Die Vorschau zeigt heutigen WHOOP-Strain und gegebenenfalls WHOOP-Erholung sowie die verwendeten Daten unter **Aufbaucoach → WHOOP im Trainingsplan**. Ältere Logbuchantworten behalten ihr Datum. Automatische Ernährungsziele können den Median von mindestens sieben vergangenen WHOOP-Verbrauchstagen im 28-Tage-Fenster als Startschätzung verwenden. Vollständige Edge-Tragetage und ausreichend protokollierte Ernährung mit Gewichtsverlauf haben Vorrang.

## Nach dem Update

Beim ersten Start verschiebt die App auf iOS die Datenbank und den Garmin-Verlauf aus „Dokumente“ in den privaten App-Bereich. Öffne den Coach einmal, damit auch bisherige Chats umziehen. Automatische Backups bleiben in „Dateien“ sichtbar. Wenn dort noch eine alte Datenbank liegt, lösche sie nicht von Hand. Die App bewahrt bei widersprüchlichen Kopien beide auf.

Unter „Heute“ öffnet die Körper-Check-Karte den Verlauf. „Ich bin krank“ nimmt diese Nacht künftig aus deinem Vergleich. „Fehlalarm“ verändert den üblichen Bereich auffälliger Signale ab der Folgenacht in kleinen Schritten. Erneutes Tippen hebt deine Auswahl auf. Diese Angaben bleiben lokal. Der Körper-Check liefert keine Diagnose.
