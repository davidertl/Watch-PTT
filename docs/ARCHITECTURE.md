# Watch-PTT – Architektur

Push-to-Talk-Funk für Apple Watch (watchOS) und Wear OS. Vorlage für Sprachkanäle, Funklogik, Backend-Betrieb und DSGVO: **KRT-Com Discord** (Alpha 0.0.9). Watch-PTT ist ein eigenständiges System ohne Discord.

Protokoll-Details: [`PROTOCOL.md`](PROTOCOL.md).

---

## 1. Festgelegte Anforderungen

| Thema | Entscheidung |
|---|---|
| Server | Eigenes Backend (Node.js), abgeleitet aus KRT, **volle KRT-Parität** ohne Discord-Teile |
| Kanalwahl | Ausschließlich **3 Ziffern**: Gruppen **100–999** (offen wie KRT-Frequenzen) und persönliche Rufnummern **100–999** (eigener Nummernkreis) |
| Uhr gleichzeitig | **1 Gruppenruf-Kanal + Einzelruf** (Privatruf an eine Rufnummer) + zusätzlich die **Hardware-Tasten-Gruppe** (auf der Uhr eingestellt, wird mitgehört) |
| Senden | Nur aktiv: Bildschirmtaste **gedrückt halten** |
| Empfangen | **Automatisch ohne Interaktion** (Funkgerät ohne VOX), solange der Funk eingeschaltet ist |
| Mehrere Sprecher | Erlaubt; die Uhr **mischt** alle Ströme (Gruppe + Einzelruf + HW-Gruppe) |
| Netz | Uhr **standalone** (WLAN/LTE) direkt zum Server, Handy nicht nötig |
| Anmeldung | Einladungscode in der **Handy-App** (Name + selbst gewählte freie Rufnummer). Uhr: **automatische Übertragung** (WatchConnectivity / Wear Data Layer) **+ Kopplungscode** als plattformübergreifende Alternative |
| Rollen | `user` < `moderator` < `admin`. Erster Admin-Code per Admin-CLI. Moderator erstellt `user`-Codes, Admin alle Rollen. Codes werden in der Handy-App erstellt |
| Hardware-Taste | Best effort: Apple Watch Ultra Action-Taste (watchOS 26 Control) und Double Tap als **Umschalter** mit Auto-Stopp; Wear OS Multifunktionstaste als **Halten**, nur wenn vom Gerät gemeldet |
| Gerätetoken | Pro Gerät, widerrufbar, verfällt nach **30 Tagen ohne Nutzung** |
| Push-Benachrichtigungen | **Keine** (Funk aus = nichts kommt an) |
| Mindest-OS | **watchOS 26, iOS 26, Wear OS 5 (API 34), Android 13 (API 33)** |
| Sprache | Deutsch + Englisch (Systemsprache, Fallback Englisch) |
| Stack | Nativ: Swift/SwiftUI (iOS + watchOS), Kotlin/Jetpack Compose (Android + Wear OS) |
| Lizenz | Apache License 2.0 |

## 2. Komponenten

```
┌────────────────────┐   Einladung, Profil,     ┌──────────────────────────────┐
│ Handy-App          │   Einladungen, Geräte    │ Watch-PTT Backend (Node.js)  │
│ iOS / Android      │ ───────── HTTPS ───────► │  REST API (Public/Auth/Admin)│
│                    │                          │  Funk-Relay (WS + HTTPS)     │
│  ── Enroll-Code ──►│ WatchConnectivity /      │  SQLite WAL                  │
└────────┬───────────┘ Data Layer               │  DSGVO-Modul, Bans, TX-Log   │
         │                                      │  Logger (Level je Service)   │
         ▼                                      └──────────────▲───────────────┘
┌────────────────────┐   WSS /v1/radio (Opus, AES-256-GCM)     │
│ Uhr-App            │ ────────────────────────────────────────┤ Traefik (TLS, Let's Encrypt)
│ watchOS / Wear OS  │   watchOS-Fallback: HTTPS-Streaming     │
└────────────────────┘ ────────────────────────────────────────┘
```

### 2.1 Repository-Struktur

```
server/              Node.js-Backend
  backend/           Quellcode (index.js, src/*.js), package.json, Tests (test/)
  install.sh         Idempotente Installation (Debian/Ubuntu): Node 24, Traefik, systemd, fail2ban
  service.sh         Admin-CLI mit Menü (KRT-Parität)
android/             Gradle-Projekt
  core/              Kotlin/JVM: Protokoll, Frame-Codec, AES-GCM, REST-/Funk-Client
  opus/              Android-Library: libopus 1.6.1 via NDK + JNI
  mobile/            Handy-App (Compose)
  wear/              Uhr-App (Compose for Wear OS)
apple/               XcodeGen-Projekt (project.yml)
  Packages/OpusKit/  SPM: libopus 1.6.1 (C) + Swift-Wrapper
  Shared/            Protokoll, Frame-Codec, AES-GCM (CryptoKit), REST-Client
  iOS/               Handy-App (SwiftUI)
  Watch/             Uhr-App (SwiftUI)
  WatchWidgets/      Komplikation (Schnellstart) + Control (Action-Taste)
scripts/             fetch-libopus.sh (lädt libopus 1.6.1, prüft SHA-256)
docs/                Diese Dokumente, Datenschutzerklärung
```

## 3. Backend

Abgeleitet aus KRT `server/install.sh` (dort als Heredocs eingebettet). In Watch-PTT liegt der Quellcode als normale Dateien in `server/backend/`; `install.sh` kopiert ihn aus dem Repository nach `/opt/watch-ptt/backend`.

| KRT-Funktion | Watch-PTT |
|---|---|
| Discord OAuth2, Bot, Guild-Sync, Kanal-Sync, `channels.json` | **entfällt** → Einladungscodes, Rollen, Rufnummern |
| Voice-Relay (WS, Opus, AES-256-GCM je Frequenz) | Funk-Relay: Gruppen + Einzelruf, WS + HTTPS-Fallback |
| `freqId` 1000–9999 | Gruppe 100–999, Rufnummer 100–999 |
| HMAC-Token 24 h | Opakes Geräte-Token (SHA-256 in DB), 30 Tage gleitend |
| User-ID-Hashing (Discord-IDs) | Keine externen IDs; interne UUIDs. Tokens/Codes nur gehasht |
| DSGVO-Modul (Cleanup 2/7 Tage, Debug-Modus, Löschen, Policy-Akzeptanz, HTTPS-Zwang) | übernommen |
| Ban-System, Delete-and-Ban | übernommen (Sperre wirkt auf das Konto; ein Neuzugang braucht einen neuen Einladungscode) |
| TX-Historie | übernommen (Gruppe und Einzelruf) |
| Logger mit Leveln je Service | übernommen (Services: `radio`, `http`, `auth`, `dsgvo`, `admin`) |
| helmet, CORS (keine Browser), Rate-Limits | übernommen; eigener Limiter für HTTPS-Fallback |
| Max. 3 Sitzungen je Nutzer, 60 s Heartbeat-Timeout | übernommen |
| `install.sh` (Node 24, Traefik 3.3.3, Let's Encrypt, systemd, fail2ban, `.env`) | übernommen, ohne Discord-Abfragen; zusätzlich `OPUS_BITRATE` |
| `service.sh` (Menü: Service, Logs, TX, DSGVO, Ban, Traefik, Log-Level) | übernommen; Kanal-Sync/OAuth-Punkte ersetzt durch Einladungen, Nutzer/Rollen/Rufnummern, Geräte |

Datenbank (SQLite WAL): `users`, `devices`, `invites`, `radio_sessions`, `group_listeners`, `tx_events`, `banned_users`, `policy_acceptance`, `server_state` (Schlüssel/Wert, z. B. Zeitpunkt des letzten DSGVO-Cleanups). Kopplungen und Enroll-Codes sind kurzlebig und liegen nur im Speicher (wie KRT `pendingOAuth`).

DSGVO-Cleanup (Standard 2 Tage, Debug 7 Tage): `tx_events`, verwaiste `radio_sessions`, benutzte/abgelaufene/widerrufene `invites`. Geräte ohne Nutzung seit 30 Tagen werden gelöscht. Nutzerkonten selbst werden nicht automatisch gelöscht (Löschung per App „Konto löschen“ oder Admin-CLI). Zeitplan: erster Lauf frühestens 1 min nach dem Start (bzw. 24 h nach dem letzten gespeicherten Lauf), danach täglich – ein Neustart verschiebt den Cleanup also nicht.

## 4. Uhr-App

### 4.1 Funk-Session („Funkgerät an/aus“)
- **Funk an** (Bildschirm-Schalter, Schnellstart per Komplikation/Tile): Audio-Session/Vordergrund-Dienst starten, verbinden, Gruppe + HW-Gruppe abonnieren, Einzelruf-Kanal bereit.
- Solange an: eingehendes Audio wird **automatisch** abgespielt, auch bei gesenktem Handgelenk.
- **Funk aus** oder App beendet: kein Empfang (keine Push-Benachrichtigungen, siehe Entscheidung).

### 4.2 Bedienung
- Hauptbildschirm: oben **Gruppe** `123` (Teilnehmerzahl), darunter **Einzel** `456` (Name, erreichbar ja/nein). Antippen einer Zeile wählt das **Sendeziel**; langes Drücken öffnet die 3-Ziffern-Eingabe (Krone/Drehlünette oder Ziffernräder).
- Große **PTT-Taste**: gedrückt halten = senden an das gewählte Ziel. TX-Beep am Anfang und Ende (KRT-Parität), Haptik.
- watchOS zusätzlich: Bildschirm-PTT endet, sobald die App nicht mehr aktiv ist (z. B. Handgelenk gesenkt, Kontrollzentrum), und spätestens nach 60 s (Sicherheitsgrenze gegen „hängendes“ Senden, `AppConstants.screenTransmitLimit`); der HW-Umschalter endet ebenfalls nach 60 s. Wear OS hat keine solche Zeitgrenze.
- Empfang: Anzeige „Name (Nummer)“ je aktivem Sprecher und Quelle (Gruppe/Einzel/HW-Gruppe). Ein eingehender Einzelruf setzt das Einzelruf-Ziel auf den Anrufer, wenn gerade kein anderes Einzelruf-Ziel aktiv sendet, damit direkt geantwortet werden kann.
- Einstellungen: HW-Gruppe (3 Ziffern), Lautstärke, Töne an/aus, Server-URL, Geräteabmeldung.

### 4.3 Plattform-Grenzen (recherchiert, Stand Dezember 2026)

**watchOS**
- WebSockets (`URLSessionWebSocketTask`, `NWConnection`) gelten als *Low-Level-Networking* und sind nur während einer aktiven Audio-Session oder eines CallKit-Anrufs erlaubt; der Simulator prüft das nicht ([TN3135](https://developer.apple.com/documentation/technotes/tn3135-low-level-networking-on-watchos)).
- Die Uhr-App aktiviert daher beim Einschalten eine `.playAndRecord`-Audio-Session (`activate(options:completionHandler:)`) und nutzt `NWConnection` mit `NWProtocolWebSocket`. Für Push-to-Talk ist das **nicht offiziell dokumentiert**; Entwickler berichten unter watchOS 26.5/26.6 vom Entzug des Netzpfads ca. 36 s nach jeder Aktivierung (Apple FB24377808). Inoffizieller Workaround: Re-Aktivierung alle ~30 s. Fällt der WebSocket aus, wechselt die App auf den **HTTPS-Fallback** (immer erlaubt, höhere Latenz).
- Mikrofon-Aufnahme muss im Vordergrund gestartet werden; danach läuft sie im Hintergrund weiter. Nach einer Unterbrechung (Telefonat, Siri) muss die App einmal in den Vordergrund (Apple Forum 750432).
- CallKit wurde verworfen: das System zeigt dann seinen Vollbild-Anrufbildschirm ohne eigene Bedienelemente (Apple DTS, Forum 818140/850528).
- Keine Hardware-Taste mit Drücken/Loslassen: Krone und Seitentaste sind für Apps gesperrt; Action-Taste (Ultra) und Double Tap liefern nur ein Ereignis → Umschalter.
- Opus: Apples Opus-Codec ist auf watchOS nicht dokumentiert → libopus wird mitgeliefert.
- **Pflicht: Test auf echter Apple-Watch-Hardware** (Simulator erlaubt alles).

**Wear OS**
- Vordergrund-Dienst mit Typen `microphone|mediaPlayback`, gestartet aus der sichtbaren App (Android-14+-Regeln), plus Ongoing Activity → Empfang läuft offiziell im Hintergrund weiter.
- Ein Vordergrund-Dienst verhindert den CPU-Schlaf nicht; daher hält der Dienst bei Funk an einen `PARTIAL_WAKE_LOCK` (sonst stoppt der Heartbeat und der Server trennt nach 60 s). Kosten: höherer Akkuverbrauch, solange Funk an ist (nicht gemessen).
- Nach einer automatischen Neu-Anmeldung der Uhr wird Funk ausgeschaltet und muss in der App wieder eingeschaltet werden (Android 14+ erlaubt keinen Mikrofon-Dienststart aus dem Hintergrund).
- Hardware-Tasten (`KEYCODE_STEM_1..3`) gehen nur an die Activity im Vordergrund; Samsung und Pixel liefern sie laut Berichten nicht an Dritt-Apps → Funktion wird nur angezeigt, wenn `WearableButtons` eine Taste meldet.
- Über Bluetooth-Proxy zum Handy stehen u. U. nur ~4 KB/s zur Verfügung → die App fordert bei Funk an WLAN an.
- Opus: libopus 1.6.1 via NDK (VOIP-Modus, Packet-Loss-Concealment).

## 5. Handy-App
- Erststart: Server-URL, Datenschutzerklärung anzeigen + akzeptieren, Einladungscode, Name, Rufnummer (Verfügbarkeit prüfen) → Geräte-Token.
- **Uhr verbinden**: automatische Übertragung (gleiche Plattform) oder Kopplungscode der Uhr eingeben.
- Profil (Name, Rufnummer ändern), Geräte (Liste, widerrufen), Konto löschen.
- Einladungen (nur Moderator/Admin): erstellen gemäß Rangregel, teilen, Liste, widerrufen.

## 6. Sicherheit & Datenschutz
- TLS über Traefik/Let's Encrypt (öffentlich vertrauenswürdiges Zertifikat; Wear OS mit targetSdk 37 verlangt Certificate Transparency).
- Audio AES-256-GCM, Schlüssel je Gruppe bzw. Einzelruf-Paar vom Server erzeugt (KRT-0.0.9-Modell, **keine** Ende-zu-Ende-Verschlüsselung gegenüber dem Server-Betreiber, siehe PROTOCOL 9.5).
- Tokens auf den Geräten: watchOS/iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), Android/Wear OS DataStore + Tink (Android Keystore); von Backups ausgeschlossen.
- Kein Audio wird gespeichert. Gespeichert werden: Anzeigename, Rufnummer, Rolle, Geräte (Plattform, Name, Zeiten), TX-Ereignisse (Zeit, Gruppe/Ziel, Sender) bis zum Cleanup.

## 7. Bauen & Testen
- Backend: `cd server/backend && npm ci && npm test` (Node 24; läuft auch mit Node 22).
- End-to-End-Interop gegen den echten Server (opt-in): Kotlin `cd android && WATCHPTT_E2E=1 WATCHPTT_NODE=$(command -v node) ./gradlew :core:test --tests '*InteropE2ETest'`; Swift `cd apple/Packages/WatchPTTKit && WATCHPTT_E2E=1 WATCHPTT_NODE=$(command -v node) swift test --filter InteropE2ETests` (Server-Abhängigkeiten vorher mit `npm ci` installieren).
- Android/Wear OS: `scripts/fetch-libopus.sh && cd android && ./gradlew :core:test :mobile:assembleDebug :wear:assembleDebug :mobile:lintDebug :wear:lintDebug` (JDK 17+, Android SDK 37, NDK 28.2.13676358).
- Swift-Pakete (auch unter Linux): `scripts/fetch-libopus.sh && (cd apple/Packages/OpusKit && swift test) && (cd apple/Packages/WatchPTTKit && swift test)`.
- iOS/watchOS: macOS mit Xcode 26+: `scripts/fetch-libopus.sh && cd apple && xcodegen generate && xcodebuild …` (siehe `apple/README.md`). **In der Entwicklungsumgebung dieses Repos nicht kompiliert** (kein Mac verfügbar).
- App-/Bundle-ID ist ein Platzhalter (`com.example.watchptt`) und muss vor einer Veröffentlichung ersetzt werden (Handy- und Uhr-App benötigen auf Android dieselbe `applicationId` und Signatur).
