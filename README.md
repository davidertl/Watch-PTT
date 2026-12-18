# Watch-PTT

Push-to-Talk-Funk für **Apple Watch (watchOS)** und **Wear-OS-Uhren**, mit eigenem Backend. Die Sprachkanäle sind von [KRT-Com_Discord](https://github.com/davidertl/KRT-Com_Discord) abgeleitet, ohne Discord und ohne Interoperabilität mit KRT.

- **Gruppenruf**: offene Gruppen `100`–`999` (3 Ziffern), mehrere Sprecher gleichzeitig, eingehendes Audio wird gemischt.
- **Einzelruf**: jeder Teilnehmer hat eine eigene, frei gewählte Rufnummer `100`–`999` (eigener Nummernraum).
- **Gleichzeitig**: Die Uhr hört eine Gruppe und einen Einzelruf-Kanal und sendet in beide. Sie arbeitet **unabhängig vom Handy** über WLAN oder LTE.
- **Wie ein Funkgerät ohne VOX**: Senden nur bei aktivem Drücken. Solange „Funk an“ ist, wird Empfangenes automatisch abgespielt, ohne Interaktion.
- **Hardware-Taste (optional, best effort)**: sendet in eine auf der Uhr voreingestellte Gruppe, die die Uhr auch mithört.
- **Konten nur per Einladungscode**: Moderatoren erstellen `user`-Codes, Admins alle Rollen. Den ersten Admin-Code erzeugt die Admin-CLI.
- **Sprachen**: Deutsch und Englisch. **Keine** Push-Benachrichtigungen.

## Komponenten

| Verzeichnis | Inhalt | Details |
|---|---|---|
| [`server/`](server/) | Node.js-Backend (REST, Funk-Relay über WebSocket und HTTPS-Fallback, SQLite, DSGVO, Sperren, Admin-API), `install.sh`, `service.sh` | [server/README.md](server/README.md) |
| [`android/`](android/) | Kotlin/Compose: Handy-App (`mobile`), Wear-OS-App (`wear`), gemeinsame Logik (`core`), libopus per NDK (`opus`) | [android/README.md](android/README.md) |
| [`apple/`](apple/) | Swift/SwiftUI: iOS-App, watchOS-App, Widgets/Control, Pakete `OpusKit` und `WatchPTTKit` (XcodeGen) | [apple/README.md](apple/README.md) |
| [`docs/`](docs/) | [Architektur](docs/ARCHITECTURE.md), verbindliches [Protokoll v1](docs/PROTOCOL.md), [Testvektoren](docs/test-vectors.json), [Datenschutzerklärung (Vorlage)](docs/privacy-policy.md) | |
| [`scripts/`](scripts/) | `fetch-libopus.sh`: lädt libopus 1.6.1 und prüft die SHA-256 (für Android und Apple nötig) | |

Mindestversionen: watchOS 26, iOS 26, Wear OS 5 (API 34), Android 13 (API 33).

## Schnellstart

1. Server auf Debian/Ubuntu installieren: `sudo bash server/install.sh` (Domain, Let's Encrypt, systemd, Traefik).
2. Ersten Admin-Code erzeugen: `sudo watch-ptt bootstrap-admin`.
3. Handy-App: Server-URL, Datenschutzerklärung akzeptieren, Einladungscode, Name und freie Rufnummer.
4. Uhr verbinden: automatische Übertragung (iPhone → Apple Watch bzw. Android → Wear OS) oder Kopplungscode, der auf der Uhr angezeigt und in der Handy-App eingegeben wird.
5. Auf der Uhr „Funk an“, Gruppe und Einzelruf-Nummer wählen, zum Senden die PTT-Taste gedrückt halten.

## Bauen und Testen

```bash
scripts/fetch-libopus.sh                                   # einmalig, für Android und Apple

cd server/backend && npm ci && npm test                    # Node 24
cd android && ./gradlew :core:test :mobile:assembleDebug :wear:assembleDebug :mobile:lintDebug :wear:lintDebug
cd apple/Packages/OpusKit && swift test
cd apple/Packages/WatchPTTKit && swift test
cd apple && xcodegen generate                              # danach Xcode 26+ auf macOS
```

End-to-End-Tests gegen den echten Server (opt-in): siehe [ARCHITECTURE.md, Abschnitt 7](docs/ARCHITECTURE.md#7-bauen--testen).

## Stand der Prüfung

Im Entwicklungs-Container (Linux, ohne Mac und ohne Uhren) geprüft:

- Backend: alle Unit- und Integrationstests grün; `bash -n` und ShellCheck für `install.sh`/`service.sh`.
- Android/Wear OS: Debug-Build beider Apps, Unit-Tests von `core` und Lint grün.
- Swift-Pakete `OpusKit` und `WatchPTTKit`: Tests unter Linux grün; alle App-Quellen per `swiftc -parse` geprüft; `xcodegen generate` erfolgreich.
- Interop: Kotlin- und Swift-Client gegen den echten Server (Gruppen- und Einzelruf-Audio, Header-Rewrite, Schlüsselwechsel, Kick/Sperre/Löschung, HTTPS-Fallback); alle Implementierungen reproduzieren `docs/test-vectors.json`.

**Nicht geprüft:**

- Die iOS-, watchOS- und Widget-Targets sind **nicht** gegen die echten SDKs kompiliert, weil kein Mac verfügbar war.
- Nichts lief auf echten Uhren oder Emulatoren.
- **Pflicht vor dem Einsatz**: Test auf echter Apple-Watch-Hardware (der Simulator erlaubt WebSockets immer) und auf echten Wear-OS-Uhren. Die Checklisten stehen in [apple/README.md](apple/README.md#pflicht-test-auf-echter-hardware) und [android/README.md](android/README.md#uhr).

## Wichtige Plattform-Grenzen

- **watchOS**:
  - WebSockets nur während einer aktiven Audio-Session (TN3135), sonst HTTPS-Fallback mit höherer Latenz.
  - Kein Drücken/Loslassen für Hardware-Tasten: die Action-Taste (Ultra) und Double Tap schalten nur um, mit Auto-Stopp nach 60 s.
  - Mikrofonstart nur im Vordergrund.
- **Wear OS**:
  - Vordergrund-Dienst plus Wake-Lock, solange Funk an ist. Das kostet Akku.
  - Stem-Tasten werden nur verwendet, wenn das Gerät sie meldet.
  - Über den Bluetooth-Proxy ist die Bandbreite gering, deshalb fordert die App WLAN an.
- **Verschlüsselung**: AES-256-GCM pro Gruppe bzw. Einzelruf-Paar. Die Schlüssel erzeugt der Server (KRT-0.0.9-Modell). Das ist **keine** Ende-zu-Ende-Verschlüsselung gegenüber dem Server-Betreiber.

## Platzhalter vor einer Veröffentlichung ersetzen

- App-/Bundle-ID `com.example.watchptt`. Auf Android brauchen Handy- und Uhr-App dieselbe `applicationId` und Signatur.
- Standard-Server `https://ptt.example.com`.
- App-Icons (generierte Platzhalter).

## Lizenz

[Apache License 2.0](LICENSE).
