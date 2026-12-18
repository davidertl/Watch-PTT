# Datenschutzerklärung – Watch-PTT

Watch-PTT ist **selbst gehostete Open-Source-Software** (Apache License 2.0) für Push-to-Talk-Funk mit Apple Watch, Wear OS und Handy.
Verantwortlich für den Betrieb dieses Servers, seine Konfiguration und die Einhaltung des Datenschutzrechts ist allein der **Server-Betreiber**.

> **Hinweis für Betreiber:** Diese Vorlage beschreibt die Datenverarbeitung der Software im Auslieferungszustand. Vor der Inbetriebnahme bitte den Abschnitt „Verantwortlicher“ ausfüllen und die Erklärung an die eigene Konfiguration anpassen (z. B. Hosting-Anbieter, Backups, abweichende Aufbewahrungsfristen). Nach jeder inhaltlichen Änderung `POLICY_VERSION` erhöhen (Admin-CLI `service.sh`, Menüpunkt 26); alle Nutzer müssen dann neu zustimmen.

---

## 0. Verantwortlicher

- Name / Organisation: _bitte eintragen_
- Anschrift: _bitte eintragen_
- Kontakt für Datenschutzanfragen (E-Mail): _bitte eintragen_
- Datenschutzbeauftragter (falls vorhanden): _bitte eintragen_

---

## 1. Grundsätze

- Es werden nur Daten verarbeitet, die für den Funkbetrieb technisch nötig sind (Datenminimierung).
- Für die Anmeldung sind **kein Klarname, keine E-Mail-Adresse und keine Telefonnummer** nötig. Angemeldet wird mit einem Einladungscode, einem frei gewählten Anzeigenamen und einer frei gewählten dreistelligen Rufnummer.
- **Keine** Telemetrie, keine Analyse- oder Werbedienste, keine Werbe-IDs, keine Standortdaten, **keine Push-Benachrichtigungen**.
- Die Apps verbinden sich ausschließlich mit dem Server, dessen Adresse eingetragen ist. Alle Daten bleiben auf diesem Server.
- **Audio wird niemals aufgezeichnet oder gespeichert.**

### 1.1 Transparenz vor der Anmeldung

Diese Datenschutzerklärung (`/privacy-policy`) und der Server-Status (`/server-status`: DSGVO-Modus, Debug-Modus, Aufbewahrungsdauer, Version der Datenschutzerklärung) sind **ohne Anmeldung** abrufbar. Die Handy-App zeigt die Datenschutzerklärung vor der Anmeldung an; ein Konto wird nur angelegt, wenn der aktuellen Version zugestimmt wurde. Wird die Erklärung geändert (neue Version), ist eine erneute Zustimmung nötig, bevor der Funk wieder genutzt werden kann.

---

## 2. Welche Daten werden verarbeitet?

### 2.1 Konto

| Datum | Zweck | Für andere Teilnehmer sichtbar |
|---|---|---|
| Interne Konto-ID (Zufallswert) | technische Zuordnung | nein |
| Anzeigename (1–32 Zeichen, frei gewählt, änderbar) | Anzeige beim Funken | **ja** |
| Rufnummer (100–999, frei gewählt, änderbar) | Einzelruf, Anzeige beim Funken | **ja** |
| Rolle (`user`, `moderator`, `admin`) | Rechte zum Erstellen von Einladungen | nein |
| Zeitpunkt der Kontoerstellung | Verwaltung | nein |

Angemeldete Teilnehmer können zu einer Rufnummer den Anzeigenamen und den Status „erreichbar“ (mindestens eine aktive Funkverbindung) abfragen. Bei einer Änderung von Name oder Rufnummer wird nur der aktuelle Wert gespeichert, keine Historie (im Sendeprotokoll, Abschnitt 2.7, steht die zum Sendezeitpunkt gültige Rufnummer).

### 2.2 Geräte

Jedes Gerät (Handy, Uhr) erhält ein eigenes, einzeln widerrufbares Geräte-Token. Gespeichert werden je Gerät:

- zufällige Geräte-ID, zugehöriges Konto
- Plattform (`ios`, `android`, `watchos`, `wearos`) und Gerätename (frei wählbar, Standard ist der Plattformname)
- Zeitpunkt der Anmeldung und der letzten Nutzung (höchstens einmal pro Minute aktualisiert)
- das Geräte-Token **nur als SHA-256-Hash** (das Token selbst kennt nur das Gerät)

Auf den Geräten liegt das Token im geschützten Speicher des Betriebssystems (iOS/watchOS: Keychain, nur dieses Gerät; Android/Wear OS: mit dem Android Keystore verschlüsselt) und ist von Backups ausgeschlossen. Außerdem speichern die Apps die Server-Adresse und Einstellungen (z. B. Gruppe der Hardware-Taste, Lautstärke, Töne).

### 2.3 Einladungscodes

Gespeichert werden: der Code **nur als Hash**, Rolle, optionale Notiz (max. 64 Zeichen), erstellendes Konto, Erstellungs- und Ablaufzeitpunkt, Zeitpunkt der Einlösung und einlösendes Konto, ggf. Zeitpunkt des Widerrufs. Codes sind einmal verwendbar und höchstens 7 Tage gültig.

### 2.4 Zustimmung zur Datenschutzerklärung

Konto, akzeptierte Version und Zeitpunkt der Zustimmung (Nachweis).

### 2.5 Anmeldung der Uhr

- **Automatische Übertragung:** Die Handy-App fordert einen Einmal-Code an (10 Minuten gültig) und überträgt ihn zusammen mit der Server-Adresse über die Verbindung des Betriebssystems zwischen Handy und Uhr (Apple WatchConnectivity bzw. Wear OS Data Layer). Je nach Verbindungsart können dabei Dienste des Plattformanbieters (Apple bzw. Google) beteiligt sein. Die Wear-OS-App löscht die Daten nach dem Empfang.
- **Kopplungscode:** Die Uhr zeigt einen 6-stelligen Code an (5 Minuten gültig), der in der Handy-App bestätigt wird. Dabei übermittelt die Uhr Plattform und Gerätenamen.
- Diese Codes liegen **nur im Arbeitsspeicher** des Servers und nur als Hash; sie werden nach Verwendung bzw. Ablauf gelöscht. Fehlgeschlagene Bestätigungsversuche werden je Konto 10 Minuten lang gezählt (Schutz vor Erraten).

### 2.6 Funkverbindungen

Solange der Funk eingeschaltet ist, besteht eine Verbindung zum Server (WebSocket oder HTTPS). Für die Dauer der Verbindung werden gespeichert:

- Konto, Gerät, Verbindungsart, Plattform, App-Version, Beginn und letzte Aktivität
- abonnierte Gruppen (Datenbank), stummgeschaltete Gruppen und geöffnete Einzelruf-Kanäle (nur Arbeitsspeicher)
- die Sitzungskennung in der Datenbank nur als HMAC-Wert

Nach dem Ende der Verbindung werden diese Einträge gelöscht. Andere Teilnehmer sehen die **Anzahl** der Zuhörer einer Gruppe und, ob eine Rufnummer erreichbar ist.

### 2.7 Sendeprotokoll (TX-Ereignisse)

Für jeden Sendebeginn und jedes Sendeende werden gespeichert: Zeitpunkt, Art (Gruppe oder Einzelruf), Gruppe bzw. Ziel-Rufnummer und Ziel-Konto, sendendes Konto und dessen Rufnummer. **Kein Audio, keine Inhalte.** Zweck: Nachvollziehbarkeit des Funkbetriebs und Aufklärung von Missbrauch durch den Betreiber. Löschung siehe Abschnitt 3.

### 2.8 Audio

- Gesendet wird **nur aktiv**: solange die Sendetaste gedrückt ist (bzw. der Sendeumschalter einer Hardware-Taste aktiv ist; er beendet das Senden automatisch).
- Empfangenes Audio wird **automatisch abgespielt**, solange der Funk eingeschaltet ist (wie bei einem Funkgerät). Wer in eine Gruppe sendet, wird von allen Teilnehmern gehört, die diese Gruppe abonniert und nicht stummgeschaltet haben; ein Einzelruf erreicht alle aktiven Geräte des angerufenen Teilnehmers.
- Audio (Opus) wird mit **AES-256-GCM** verschlüsselt und vom Server nur **live weitergeleitet**. Es wird nicht gespeichert; ist der Empfänger nicht verbunden, wird es verworfen (kein Anrufbeantworter).
- Der Server setzt in jedem Audiopaket die Rufnummer des Senders ein, damit Empfänger sehen, wer spricht.
- **Ehrlicher Hinweis zur Verschlüsselung:** Die Schlüssel (je Gruppe bzw. je Einzelruf-Paar) erzeugt und verteilt der Server über die TLS-gesicherte Verbindung. Sie liegen nur im Arbeitsspeicher und werden gelöscht, wenn sie nicht mehr gebraucht werden. Der Server leitet nur verschlüsselte Pakete weiter, **könnte Audio technisch aber entschlüsseln**. Es handelt sich daher **nicht** um Ende-zu-Ende-Verschlüsselung gegenüber dem Server-Betreiber.

### 2.9 Sperrliste

Bei einer Sperre werden gespeichert: Konto-ID, Rufnummer, Zeitpunkt und optional ein Grund. Gesperrte Konten können sich nicht mehr verbinden. Der Eintrag bleibt auch nach einer Löschung des Kontos bestehen, bis der Betreiber die Sperre aufhebt. Das Aufheben einer Sperre stellt gelöschte Daten nicht wieder her.

### 2.10 Technische Protokolle und Schutzmaßnahmen

- **Zugriffsprotokoll des Reverse-Proxys (Traefik):** IP-Adresse, Zeitpunkt, Anfragemethode und Pfad (kann z. B. eine abgefragte Rufnummer oder die Kennung einer HTTPS-Funksitzung enthalten), Statuscode, Antwortgröße, Dauer, User-Agent und Referer. Kopfzeilen wie das Geräte-Token werden **nicht** protokolliert. Zweck: Betriebssicherheit, Fehler- und Angriffsanalyse.
- **Server-Protokoll (Backend, systemd-Journal):** Betriebsereignisse wie Verbindungsbeginn und -ende (mit gekürzter Konto-ID), Einlösen von Einladungen, Löschungen und Fehler. Ist die Protokollstufe `attackLOG` aktiv, zusätzlich Sicherheitsereignisse **mit IP-Adresse** (fehlgeschlagene Anmeldungen, überschrittene Anfragelimits, abgelehnte unverschlüsselte Anfragen, Zugriffe auf die Admin-Schnittstelle). Tokens, Codes, Schlüssel und Audio werden **nie** protokolliert.
- **Anfragelimits:** IP-Adressen werden für die Zählung von Anfragen bis zu 15 Minuten im Arbeitsspeicher gehalten.
- **fail2ban:** Bei wiederholt fehlgeschlagenen SSH-Anmeldungen am Server wird die IP-Adresse vorübergehend gesperrt (betrifft nur den Zugang des Betreibers, nicht die App).

---

## 3. Speicherdauer

Mit eingeschaltetem **DSGVO-Modus** (Standard) löscht der Server einmal täglich automatisch alle Daten, deren Aufbewahrungsfrist abgelaufen ist (**2 Tage**, im Debug-Modus **7 Tage**). Durch den täglichen Rhythmus kann ein Eintrag bis zu einem Tag länger vorhanden sein.

| Daten | Speicherdauer |
|---|---|
| Konto, Zustimmung zur Datenschutzerklärung | bis zur Löschung (App „Konto löschen“ oder durch den Betreiber); keine automatische Löschung |
| Geräte | bis zum Abmelden/Widerruf; automatisch nach **30 Tagen ohne Nutzung** |
| Einladungscodes | bis 2 Tage (Debug: 7 Tage) nach Einlösung, Widerruf oder Ablauf |
| Sendeprotokoll (TX-Ereignisse) | 2 Tage (Debug: 7 Tage) |
| Funkverbindungen, abonnierte Gruppen | bis zum Ende der Verbindung; Reste werden beim nächsten Cleanup bzw. Serverstart gelöscht |
| Kopplungs- und Einmal-Codes | 5 bzw. 10 Minuten (nur Arbeitsspeicher) |
| Audio-Schlüssel | Gruppe: bis der letzte Teilnehmer die Gruppe verlässt; Einzelruf: bis beide Seiten getrennt sind oder 60 Minuten ohne Audio (nur Arbeitsspeicher) |
| Audio | wird nicht gespeichert |
| Sperrliste | bis zur Aufhebung durch den Betreiber |
| Zugriffsprotokoll Reverse-Proxy | 7 Tage (tägliche Rotation) |
| Server-Protokoll (systemd-Journal) | 7 Tage, sofern bei der Installation so eingerichtet (Standard) |

Schaltet der Betreiber den DSGVO-Modus **und** den Debug-Modus aus, findet keine automatische Löschung statt; der Server-Status zeigt dies öffentlich an (`dsgvoEnabled: false`).

---

## 4. Löschung

- **Konto löschen (App):** Löscht sofort und unwiderruflich das Konto mit allen Geräten, Sendeprotokoll-Einträgen (als Sender oder Ziel), Einladungscodes (erstellt oder eingelöst), Verbindungseinträgen und der Zustimmung zur Datenschutzerklärung. Alle Verbindungen des Kontos werden getrennt. Die Rufnummer wird wieder frei.
- **Gerät abmelden (App):** Löscht das Gerät und trennt dessen Funkverbindung.
- **Durch den Betreiber:** gleiche Löschung über die Admin-CLI, optional verbunden mit einer Sperre (dann bleibt der Eintrag in der Sperrliste, siehe 2.9).
- Datensicherungen des Servers (Backups) richten sich nach der Konfiguration des Betreibers und sind nicht Teil der Software.

---

## 5. Debug-Modus

Der Betreiber kann einen Debug-Modus einschalten. Dann gilt:

- Der DSGVO-Modus wird automatisch ausgeschaltet; die Aufbewahrungsfrist beträgt **7 Tage**.
- Der Status ist öffentlich sichtbar (`/server-status`: `debugMode: true`).
- Beim Ausschalten des Debug-Modus gilt wieder die vom Betreiber gewählte Einstellung.

---

## 6. Empfänger und Weitergabe

- Es werden **keine Daten an Dritte verkauft oder weitergegeben**.
- **Andere Teilnehmer** dieses Servers sehen Anzeigename, Rufnummer und Erreichbarkeit, hören gesendetes Audio und sehen, wer gerade spricht.
- **Moderatoren** sehen in der Handy-App die von ihnen erstellten Einladungen, **Admins** alle Einladungen (jeweils mit Anzeigename des erstellenden und des einlösenden Kontos).
- Der **Betreiber** hat Zugriff auf alle oben genannten Daten auf seinem Server.
- **Let's Encrypt** erhält für die Ausstellung des TLS-Zertifikats nur den Domainnamen des Servers und die vom Betreiber angegebene E-Mail-Adresse, keine Nutzerdaten.
- Ein vom Betreiber genutzter **Hosting-Anbieter** kann technisch Zugriff auf den Server haben (Auftragsverarbeitung, Sache des Betreibers).
- Für die Übertragung des Einmal-Codes vom Handy zur Uhr siehe 2.5 (Plattformdienste von Apple bzw. Google).

---

## 7. Rechtsgrundlagen

Die Verarbeitung erfolgt in der Regel zur Bereitstellung des vom Nutzer gewünschten Funkdienstes (Art. 6 Abs. 1 lit. b DSGVO) sowie aufgrund des berechtigten Interesses des Betreibers an einem sicheren, missbrauchsfreien Betrieb (Art. 6 Abs. 1 lit. f DSGVO: Protokolle, Anfragelimits, Sendeprotokoll, Sperren). Der Betreiber prüft und ergänzt die Rechtsgrundlagen für seinen Einsatzzweck.

---

## 8. Sicherheit

- Transportverschlüsselung über TLS (HTTPS/WSS) mit einem öffentlich vertrauenswürdigen Zertifikat; im DSGVO-Modus lehnt der Server unverschlüsselte Anfragen ab.
- Tokens und Codes werden nur als Hash gespeichert.
- Audio zusätzlich mit AES-256-GCM verschlüsselt (siehe Hinweis in 2.8).
- Anfragelimits gegen Erraten von Codes; Browser-Zugriffe werden abgelehnt.
- Die Admin-Schnittstelle ist nur lokal auf dem Server bzw. über HTTPS mit Admin-Token erreichbar.

---

## 9. Deine Rechte

Du hast gegenüber dem Betreiber das Recht auf Auskunft (Art. 15 DSGVO), Berichtigung (Art. 16; Name und Rufnummer kannst du in der App selbst ändern), Löschung (Art. 17; „Konto löschen“ in der App), Einschränkung der Verarbeitung (Art. 18), Datenübertragbarkeit (Art. 20) und Widerspruch (Art. 21). Außerdem kannst du dich bei einer Datenschutz-Aufsichtsbehörde beschweren (Art. 77 DSGVO). Wende dich dazu an den in Abschnitt 0 genannten Kontakt.

---

## 10. Verantwortung des Betreibers

Der Betreiber ist verantwortlich für die Konfiguration (DSGVO-Modus, Debug-Modus, Protokollstufen, Aufbewahrung von Logs), einen sicheren Betrieb des Servers, die TLS-Konfiguration, Datensicherungen und die Einhaltung des geltenden Datenschutzrechts. Die Software stellt technische Werkzeuge für den Datenschutz bereit, trifft aber keine rechtlichen Entscheidungen.

---

## 11. Open Source

Der vollständige Quellcode ist öffentlich einsehbar. Alle datenrelevanten Funktionen sind nachprüfbar.

---

## 12. Änderungen

Änderungen an der Datenverarbeitung werden in dieser Erklärung dokumentiert. Jede neue Version (`POLICY_VERSION`) muss in der App erneut akzeptiert werden, bevor der Funk wieder genutzt werden kann.

---

## Haftungsausschluss

Die Software wird ohne Gewährleistung bereitgestellt („as is“, siehe Apache License 2.0). Für Betrieb, Konfiguration, Zugriffsschutz und Veränderungen am Server ist ausschließlich der Betreiber verantwortlich.
