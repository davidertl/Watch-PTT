# Watch-PTT – iOS- und watchOS-Apps

Native Swift/SwiftUI-Apps für iPhone und Apple Watch. Protokoll und Architektur:
[`docs/PROTOCOL.md`](../docs/PROTOCOL.md), [`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md).

> **Wichtig:** Die App-Targets (iOS, watchOS, Widget-Erweiterung) wurden in der
> Entwicklungsumgebung dieses Repositorys **nicht kompiliert** – dort gibt es kein
> macOS/Xcode. Geprüft wurde dort nur:
> - `swift test` beider Swift-Pakete (`OpusKit`, `WatchPTTKit`) unter Linux,
> - `swiftc -parse` (reine Syntaxprüfung) aller App-Quelldateien,
> - eine Typprüfung der plattformunabhängigen App-Logik (`RadioController`,
>   `WatchAppModel`, `PhoneAppModel`, HTTPS-Transport, …) im Swift-6-Sprachmodus
>   gegen Platzhalter für WatchKit/WidgetKit/AVFoundation/Network,
> - `xcodegen generate` mit XcodeGen 2.49.1 (unter Linux gebaut): Projekt wird
>   erzeugt, Uhr-App und Widget-Erweiterung werden korrekt eingebettet,
> - ein Ende-zu-Ende-Lauf von `Watch/Network/HTTPSTransport.swift` (unter Linux mit
>   FoundationNetworking statt Apples URLSession) gegen das Backend aus `server/`:
>   Gruppenruf und Einzelruf mit verschlüsselten Frames über mehrere Long-Polls
>   ohne Verlust/Doppelung, `DELETE` beim Schließen, `404 session_closed`,
>   ungültiges Token.
>
> Der erste Build auf einem Mac kann daher noch Compilerfehler zeigen. Netzwerk-
> und Hintergrundverhalten der Uhr **müssen auf echter Hardware** geprüft werden
> (Checkliste unten) – der Simulator erlaubt alles.

## Aufbau

| Pfad | Inhalt |
|---|---|
| `project.yml` | XcodeGen-Spezifikation (Projekt wird erzeugt, nicht eingecheckt) |
| `Packages/OpusKit/` | SwiftPM: libopus 1.6.1 als C-Target `COpus` (+ Shim für die variadischen `*_ctl`-Aufrufe) und Swift-Wrapper `OpusEncoder`/`OpusDecoder` |
| `Packages/WatchPTTKit/` | SwiftPM, plattformunabhängig: Codable-Modelle (PROTOCOL-JSON), Frame-Codec, AES-256-GCM (CryptoKit, unter Linux swift-crypto), Einladungscode-Normalisierung, REST-Client, Record-Format des HTTPS-Fallbacks, Funk-Zustandsautomat `RadioSession`, Jitter-Buffer, Mixer |
| `Shared/Common/` | Konstanten (alle drei Targets) |
| `Shared/Client/` | Keychain, Fehlertexte, Lizenzhinweise (iOS + watchOS) |
| `Shared/WatchGroup/` | App-Group-Zustand und `HardwareTransmitIntent` (watchOS-App + Widget-Erweiterung) |
| `iOS/` | Handy-App `WatchPTT` |
| `Watch/` | Uhr-App `WatchPTTWatch` (eigenständig lauffähig) |
| `WatchWidgets/` | Widget-Erweiterung `WatchPTTWidgets`: Komplikation „Schnellstart“ + Steuerelement „HW-Gruppe PTT“ |

Abweichend von der Skizze in ARCHITECTURE 2.1 liegt der Protokoll-Code nicht in
`Shared/`, sondern im testbaren Paket `Packages/WatchPTTKit/`.

Oberflächentexte: String Catalogs (`Localizable.xcstrings` je Target,
`Watch/Resources/InfoPlist.xcstrings` für die Mikrofon-Begründung), Englisch als
Quellsprache/Fallback, Deutsch übersetzt.

## Voraussetzungen

- Mac mit **Xcode 26 oder neuer** (iOS-26- und watchOS-26-SDK; Mindest-OS der Apps: iOS 26, watchOS 26)
- **XcodeGen 2.49.x** (z. B. `brew install xcodegen`)
- Internetzugang beim ersten Öffnen: Xcode löst die Paketabhängigkeit
  `swift-crypto` von `WatchPTTKit` auf (sie wird nur unter Linux gelinkt, SwiftPM
  lädt sie aber auf allen Plattformen)
- Für echte Geräte: Apple-Developer-Team, eigene Bundle-IDs und App Group

## Projekt erzeugen

```sh
# im Repository-Wurzelverzeichnis: lädt libopus 1.6.1 und prüft SHA-256
scripts/fetch-libopus.sh

cd apple
xcodegen generate          # erzeugt WatchPTT.xcodeproj und Generated/ (Info.plist, Entitlements)
open WatchPTT.xcodeproj
```

Vor dem Start auf Geräten in `project.yml` ersetzen (danach erneut `xcodegen generate`):

- Bundle-IDs `com.example.watchptt`, `com.example.watchptt.watchkitapp`,
  `com.example.watchptt.watchkitapp.widgets` (auch `WKCompanionAppBundleIdentifier`)
- App Group `group.com.example.watchptt` (zusätzlich in `Shared/Common/AppConstants.swift`)
- `DEVELOPMENT_TEAM`
- Standard-Server `https://ptt.example.com` steht in `AppConstants.defaultServerURL`
  und `ServerURL.defaultString` (WatchPTTKit)

App-Icons: `iOS/Assets.xcassets` und `Watch/Assets.xcassets` enthalten je ein
Platzhalter-Icon (1024 × 1024, ohne Alphakanal) und die `AccentColor`; vor einer
Veröffentlichung durch das endgültige Icon ersetzen.

Noch offen für eine Veröffentlichung: die Exportkontroll-Angabe
(`ITSAppUsesNonExemptEncryption`; die Apps nutzen TLS und AES-GCM) – bewusst nicht
vorbelegt.

## Bauen und Testen

Paket-Tests (ohne Xcode-Projekt; laufen auch unter Linux):

```sh
cd apple/Packages/OpusKit    && swift test     # benötigt scripts/fetch-libopus.sh
cd apple/Packages/WatchPTTKit && swift test     # u. a. docs/test-vectors.json byte-genau
```

Interop-Test gegen das echte Backend (optional, auch unter Linux): `InteropE2ETests` startet `server/backend` (über `test/interop/serve.js`, freier Port, temporäre Datenbank) und prüft `APIClient`, `RadioSession`, Record-Framing und Frame-Verschlüsselung Ende-zu-Ende über den HTTPS-Fallback (Gruppen- und Einzelruf, Schlüsselrotation, `kicked`, Sitzungsfehler). Ohne `WATCHPTT_E2E` wird er übersprungen; vorher `npm ci` in `server/backend`.

```sh
cd apple/Packages/WatchPTTKit && WATCHPTT_E2E=1 swift test --filter InteropE2ETests   # optional WATCHPTT_NODE=/pfad/zu/node
```

Paket-Tests im Simulator (Schema-Namen mit `xcodebuild -list` prüfen):

```sh
cd apple/Packages/WatchPTTKit
xcodebuild test -scheme WatchPTTKit -destination 'platform=watchOS Simulator,name=<Uhr aus xcrun simctl list>'
```

Apps bauen (ohne Signierung):

```sh
cd apple
xcodebuild build -project WatchPTT.xcodeproj -scheme WatchPTT \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
xcodebuild build -project WatchPTT.xcodeproj -scheme WatchPTTWatch \
  -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO
```

Paket-Tests über das App-Schema (Test-Aktion enthält `WatchPTTKitTests` und `OpusKitTests`):

```sh
xcodebuild test -project WatchPTT.xcodeproj -scheme WatchPTT \
  -destination 'platform=iOS Simulator,name=<iPhone aus xcrun simctl list>'
```

Für Audio-Tests auf der Uhr die Konfiguration **Release** verwenden
(`-configuration Release` bzw. Schema „Run“ auf Release): Im Debug-Build wird
libopus ohne Optimierung übersetzt (`OPUS_WILL_BE_SLOW`) und braucht deutlich mehr
Rechenzeit.

## Funktionsweise (Uhr)

- **Funk an** (Schalter oben links, Komplikation „Funk“): Mikrofon-Erlaubnis,
  `AVAudioSession` `.playAndRecord` aktivieren (`activate(options:completionHandler:)`),
  `AVAudioEngine` starten, dann verbinden. Das muss im Vordergrund geschehen.
- **Audio-Session-Modus `.default`** statt `.voiceChat`: Die Wirkung von `.voiceChat`
  auf watchOS ist nicht dokumentiert. Echo wird vermieden, indem die Wiedergabe
  während des eigenen Sendens stumm geschaltet wird (halbduplex wie ein Funkgerät).
  Eingehende Rufe (Gruppe, Einzelruf, HW-Gruppe) werden sonst immer gemischt und
  **ohne Interaktion** abgespielt, solange der Funk an ist.
- Das Mikrofon läuft während der ganzen Funk-Session (es lässt sich nur im
  Vordergrund starten); kodiert und gesendet wird nur, solange gesendet wird.
- **Senden per Bildschirmtaste** nur, solange der Finger auf der Taste liegt
  (`@GestureState`): Loslassen, ein abgebrochener Druck (Systemeinblendung,
  Handgelenk senken, Navigation), das Verlassen des Vordergrunds oder das
  Verschwinden der Taste beenden das Senden. Zusätzlich endet eine gehaltene
  Sendung als Sicherung nach 60 s (wie die Sendezeitbegrenzung eines Funkgeräts).
- **Opus-Bitrate**: kommt aus dem Audio-Profil des Servers (`auth_ok`, `.env`
  `OPUS_BITRATE`, auf 6000–510000 bit/s begrenzt) und gilt ab dem nächsten Frame.
- **Audio-Threads und Swift 6**: Render- und Tap-Block von `AVAudioEngine` werden
  in nicht isolierten Fabrikfunktionen als `@Sendable` erzeugt. Ein im
  `@MainActor`-Kontext geschriebener Block würde sonst als Main-Actor-isoliert
  gelten und auf dem Audio-Thread an der Laufzeit-Isolationsprüfung abstürzen.
- **Verbindung**: WebSocket über `NWConnection` + `NWProtocolWebSocket` (TLS).
  Wird die Verbindung nicht innerhalb von 5 s `ready` oder ist der Netzpfad
  `unsatisfied`, wechselt die Uhr sofort auf den **HTTPS-Fallback**
  (`/v1/radio/http/...`, Streaming per `URLSessionDataDelegate`, Audio-Upload
  gebündelt alle 100 ms) und versucht alle 60 s wieder den WebSocket (PROTOCOL 10).
- **Workaround FB24377808** (inoffiziell): Die Audio-Session wird alle 30 s erneut
  aktiviert.
- **Unterbrechung** (Anruf, Siri, Medienserver-Neustart): Der Funk geht aus und
  zeigt den Grund; er muss im Vordergrund wieder eingeschaltet werden.
- **Hardware-Gruppe** (Einstellungen → HW-Gruppe): wird mitgehört. Senden als
  Umschalter mit Auto-Stopp nach 60 s über
  - das Steuerelement „HW-Gruppe PTT“ (watchOS 26 Control; auf der Apple Watch Ultra
    der Action-Taste zuweisbar oder im Kontrollzentrum),
  - Doppeltippen (Double Tap) auf dem Funk-Bildschirm (`handGestureShortcut(.primaryAction)`).
  Das Intent des Steuerelements läuft im Vordergrund der Uhr-App
  (`supportedModes = .foreground(.immediate)`); läuft es doch in der
  Widget-Erweiterung, wird die Anfrage über die App Group übergeben und beim
  Aktivieren der App (max. 10 s alt) ausgeführt.
- Ein eingehender **Einzelruf** setzt das Einzelruf-Ziel auf den Anrufer, sofern die
  Uhr nicht gerade selbst per Einzelruf sendet. Das Sendeziel (Gruppe/Einzel) bleibt
  unverändert.
- Ein Verbindungsabbruch beendet das eigene Senden.
- **Anmeldung**: automatische Übertragung vom iPhone (`WCSession.transferUserInfo`
  + `updateApplicationContext`, Schlüssel `provision`) oder Kopplungscode
  (Uhr zeigt Code, Handy-App bestätigt). Token im Schlüsselbund
  (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).

## Pflicht-Test auf echter Hardware

Der Simulator prüft weder die watchOS-Regeln für Low-Level-Networking noch das
Hintergrundverhalten. Vor jeder Freigabe auf einer echten Apple Watch (mit und
ohne iPhone in Reichweite, WLAN und Mobilfunk) prüfen:

1. Funk an im Vordergrund: Mikrofon-Abfrage, Status „Online“ (nicht „Online (HTTPS)“).
2. Handgelenk senken / Bildschirm aus: eingehender Gruppenruf wird **ohne Interaktion**
   abgespielt; nach 1, 5 und 15 Minuten wiederholen.
3. Verbindung über 60 s hinaus beobachten (FB24377808: Netzpfad-Entzug ca. 36 s nach
   Aktivierung) – bleibt der WebSocket bestehen? Falls nein: erfolgt der Wechsel auf
   HTTPS und alle 60 s der WebSocket-Versuch?
4. Gleichzeitiger Empfang Gruppe + Einzelruf + HW-Gruppe: wird gemischt.
5. Senden: Bildschirmtaste halten → Töne, Haptik, Empfänger hören; Loslassen beendet.
   Während des Haltens Handgelenk senken, Kontrollzentrum/Mitteilung öffnen,
   Digital Crown drücken: das Senden muss sofort enden. Nach 60 s Halten endet es
   automatisch. Kein Absturz beim Einschalten des Funks (Audio-Threads).
6. HW-Gruppe: Steuerelement auf der Action-Taste (Ultra) und Double Tap starten/
   stoppen das Senden; Auto-Stopp nach 60 s; Verhalten bei ausgeschaltetem Funk und
   bei nicht laufender App.
7. Unterbrechung durch Telefonanruf/Siri: Funk stoppt mit Hinweis, Wiedereinschalten
   im Vordergrund funktioniert.
8. Netzwechsel WLAN ↔ Mobilfunk ↔ iPhone-Bluetooth: Reconnect, erneutes `join`.
9. Anmeldung per automatischer Übertragung und per Kopplungscode; Widerruf der Uhr in
   der Handy-App beendet den Funk („Diese Uhr wurde abgemeldet“).
10. Komplikation „Funk“ startet die App und schaltet den Funk ein.
11. Akkuverbrauch über eine Stunde Funk an (Release-Build).
12. Deutsch und Englisch (Systemsprache) prüfen.

## Bekannte Grenzen und offene Punkte

- Nicht gegen die echten SDKs kompiliert (siehe oben); Swift-6-Concurrency-Diagnosen
  der SDK-Typen (AVFoundation, WatchConnectivity, Network) sind nur gegen die
  Dokumentation geprüft. `Watch/Audio/RadioAudioEngine.swift` wurde unter Linux
  mit einem AVFoundation-Ersatzmodul (Signaturen laut Apple-Dokumentation) im
  Swift-6-Modus übersetzt und mit Render-/Tap-Aufrufen von einem Hintergrund-Thread
  ausgeführt.
- Push-to-Talk über WebSocket auf watchOS ist von Apple **nicht offiziell
  dokumentiert**; der HTTPS-Fallback ist die abgesicherte Rückfallebene.
- Ob das Steuerelement die App tatsächlich in den Vordergrund holt und das Intent im
  App-Prozess ausführt, ist für watchOS 26 nicht abschließend dokumentiert (daher der
  App-Group-Rückweg).
- Kein CallKit (Vollbild-Anrufbildschirm des Systems, ARCHITECTURE 4.3).
- Keine Push-Benachrichtigungen: Funk aus = kein Empfang.
