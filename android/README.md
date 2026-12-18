# Watch-PTT – Android & Wear OS

Ein Gradle-Projekt mit vier Modulen:

| Modul | Inhalt |
|---|---|
| `:core` | Reines Kotlin/JVM: Protokoll-Modelle (kotlinx.serialization, exakt nach `docs/PROTOCOL.md`), `FrameCodec`, `AudioCrypto` (AES-256-GCM, 7-Byte-AAD), Einladungscode-Normalisierung (Crockford), `ApiClient` (OkHttp, suspend), `RadioClient` (WebSocket-Zustandsmaschine mit Reconnect/Backoff, Heartbeat, Re-Join, Schlüsseltabellen je Gruppe/Einzelruf-Paar und `keyId`), `JitterBuffer`, `RxMixer`, Signaltöne. JUnit-Tests inkl. byte-genauer Prüfung von `docs/test-vectors.json`. |
| `:opus` | JNI-Hülle um libopus 1.6.1 (VOIP, Bitrate vom Server, In-Band-FEC, PLC über `opus_decode(NULL)`; DNN/DRED/OSCE aus). ABIs `arm64-v8a`, `armeabi-v7a`, `x86_64`; 16-KB-Seitenausrichtung. |
| `:mobile` | Handy-App (Compose Material 3): Ersteinrichtung (Server, Datenschutzerklärung, Einladungscode, Name, Rufnummer mit Verfügbarkeitsprüfung), Profil, Geräte, Konto löschen, Einladungen (Moderator/Admin), „Uhr verbinden“ (automatische Übertragung über den Data Layer + Kopplungscode). |
| `:wear` | Uhr-App (Compose for Wear OS Material 3): Einrichtung (Data-Layer-Übertragung oder Kopplungscode), Funk-Bildschirm, Einstellungen, Vordergrund-Dienst mit Ongoing Activity, Audio-Engine, Kachel, Hardware-Taste (best effort). |

Beide Apps verwenden die Platzhalter-App-ID `com.example.watchptt` (Namespaces `com.example.watchptt.mobile` bzw. `com.example.watchptt.wear`) und den Platzhalter-Server `https://ptt.example.com`. Beides vor einer Veröffentlichung ersetzen.

## Voraussetzungen

- JDK 17 oder neuer (getestet mit JDK 21; Ziel-JVM ist 17)
- Android SDK mit
  - Platform **android-37.2** (`compileSdk 37`, Minor-Level 2; Compose 1.13 aus BOM 2026.12.00 verlangt mindestens 37.1)
  - Build-Tools 36.0.0 oder neuer
  - NDK **28.2.13676358**
  - CMake **3.31.6**
- Internetzugang für Gradle (Google Maven, Maven Central) und für `scripts/fetch-libopus.sh`

SDK-Pakete installieren (Beispiel):

```bash
sdkmanager "platforms;android-37.2" "build-tools;36.0.0" "ndk;28.2.13676358" "cmake;3.31.6"
```

Den SDK-Pfad entweder über `ANDROID_HOME` setzen oder in `android/local.properties` eintragen (die Datei ist in `.gitignore`):

```properties
sdk.dir=/pfad/zum/android-sdk
```

## libopus holen

Die libopus-Quellen werden nicht eingecheckt. Vor dem ersten Build im Repository-Wurzelverzeichnis ausführen:

```bash
scripts/fetch-libopus.sh
```

Das Skript lädt libopus 1.6.1, prüft die SHA-256-Prüfsumme und legt die Quellen unter `third_party/opus/` ab. Fehlen sie, bricht der CMake-Schritt von `:opus` mit einem Hinweis auf das Skript ab.

## Bauen

```bash
cd android
./gradlew :core:test :mobile:assembleDebug :wear:assembleDebug
./gradlew :mobile:lintDebug :wear:lintDebug
```

Ergebnisse:

- `mobile/build/outputs/apk/debug/mobile-debug.apk`
- `wear/build/outputs/apk/debug/wear-debug.apk`

Release-Builds (`assembleRelease`) sind mit R8 verkleinert und müssen signiert werden (eigene `signingConfig` bzw. Signatur in der Play Console).

Gradle-Wrapper: 9.6.1. Android Gradle Plugin 9.5.3 mit eingebautem Kotlin (das Plugin `org.jetbrains.kotlin.android` wird bewusst nicht angewendet; nur `kotlin.plugin.compose` und `kotlin.plugin.serialization`).

### Maven-Central-Spiegel

`settings.gradle.kts` fragt zuerst Googles Spiegel von Maven Central (`maven-central.storage-download.googleapis.com`) ab, weil `repo.maven.apache.org` geteilte CI-/Proxy-Adressen mit HTTP 429 drosselt. Der Spiegel liefert dieselben Artefakte. Abschalten mit:

```bash
./gradlew -Pwatchptt.centralMirror=false …
```

## Signatur (wichtig für die automatische Übertragung)

Die automatische Übertragung der Anmeldung vom Handy auf die Uhr läuft über die Wear OS Data Layer API (`DataItem` `/watchptt/provision`, Capability `watchptt_wear`). Der Data Layer verbindet nur Apps mit **gleicher `applicationId` und gleichem Signaturschlüssel**:

- Debug-Builds vom selben Rechner verwenden denselben Debug-Keystore → funktioniert.
- Release: Handy- und Uhr-App **mit demselben Schlüssel** signieren (bei Play App Signing: derselbe App-Signaturschlüssel für beide Artefakte derselben App).
- Weicht die Signatur ab, findet das Handy keine Uhr. Der **Kopplungscode** funktioniert immer (auch mit Apple Watch).

## Testen

### Unit-Tests

`./gradlew :core:test` prüft u. a.:

- Header, AAD, Frame, Chiffrat und Tag byte-genau gegen `docs/test-vectors.json`
- JSON-Modelle gegen die Beispiele aus `PROTOCOL.md`
- Einladungscode- und URL-Normalisierung
- Jitter-Buffer und Mischer
- Jitter-Buffer-Start nach Zeit statt nach Abrufen, inklusive Simulation des ungetakteten Starts eines neuen `AudioTrack` (kein Paketverlust am Empfangsbeginn)
- `ApiClient` und `RadioClient` gegen einen lokalen MockWebServer (Authentifizierung, Join, TX/RX, Einzelruf, Reconnect mit Re-Join, `kicked`, `kicked: replaced` mit erneutem Verbinden und Abbruch erst nach 3 Ersetzungen in 60 s, `auth_error`)

### Interop-Test gegen das echte Backend (optional)

`InteropE2ETest` startet `server/backend` (über `test/interop/serve.js`, freier Port, temporäre Datenbank) und prüft `ApiClient` und `RadioClient` Ende-zu-Ende: Registrierung, Einladungen, Enroll-Code, Kopplungscode, Gruppen- und Einzelruf mit verschlüsselten Frames (inkl. Header-Umschreibung des Servers), Schlüsselrotation, `kicked`, `auth_error`, Sitzungslimit und Policy-Wechsel. Ohne `WATCHPTT_E2E` wird er übersprungen.

```sh
(cd ../server/backend && npm ci)
WATCHPTT_E2E=1 ./gradlew :core:test --tests '*InteropE2ETest'   # optional WATCHPTT_NODE=/pfad/zu/node
```

### Mit lokalem Server

Debug-Builds erlauben unverschlüsseltes HTTP nur zu `localhost`, `127.0.0.1` und `10.0.2.2` (Emulator → Host). Release-Builds erlauben nur HTTPS.

- Handy-Emulator: Server-Adresse `http://10.0.2.2:<port>`
- Echtes Gerät per USB: `adb reverse tcp:<port> tcp:<port>` und `http://localhost:<port>`

### Uhr

- Wear-OS-Emulator (API 34 oder neuer) mit dem Handy-Emulator koppeln (Android Studio: Device Manager → „Pair Wearable“). Danach in der Handy-App „Uhr verbinden“ → Uhr auswählen → „Anmeldung an Uhr senden“. Ein Enroll-Code ist nur einmal gültig; deshalb geht jede Übertragung an genau eine Uhr (Schlüssel `targetNodeId` im `DataItem`, andere Uhren ignorieren es). Bei mehreren gekoppelten Uhren nacheinander übertragen.
- Ohne gekoppeltes Handy: auf der Uhr „Kopplungscode“ wählen und den 6-stelligen Code in der Handy-App eingeben.
- Funk an: Bildschirm-Schalter oder Kachel „Funk an“. Beim ersten Einschalten fragt die App nach Mikrofon- und Benachrichtigungsberechtigung. Ohne Mikrofon-Berechtigung läuft der Funk nur als Empfänger.
- Empfang erfolgt automatisch ohne Bedienung, solange der Funk an ist (auch bei ausgeschaltetem Display). Senden nur, solange die PTT-Taste gedrückt gehalten wird.
- Damit das bei gesenktem Handgelenk funktioniert, hält der Vordergrund-Dienst bei eingeschaltetem Funk einen **Partial Wake Lock** (`WatchPTT:RadioService`). Ein Vordergrund-Dienst allein verhindert nicht, dass die CPU schläft; ohne Wake Lock blieben Heartbeat und Reconnect stehen, und der Server beendet die Sitzung nach 60 s ohne Nachricht. **Kosten:** Die CPU bleibt wach, solange der Funk an ist; das verbraucht spürbar Akku. Funk ausschalten, wenn er nicht gebraucht wird (Bildschirm-Schalter, Kachel oder „Funk aus“ in der laufenden Benachrichtigung).
- Die Hardware-Taste (Multifunktionstaste `KEYCODE_STEM_1..3`) wird nur genutzt, wenn das Gerät sie über `WearableButtons` meldet. Laut Berichten liefern Samsung- und Pixel-Uhren diese Tasten nicht an Dritt-Apps; dann steht nur die Bildschirmtaste zur Verfügung. Tasten-Ereignisse erreichen die App nur, solange sie im Vordergrund ist.
- Bei eingeschaltetem Funk fordert die App WLAN an (`requestNetwork`), weil der Bluetooth-Proxy über das Handy oft nur wenige KB/s liefert.

**Echte Hardware ist für Audio-Latenz, Lautsprecher, Mikrofon, Hardware-Tasten und Hintergrundbetrieb unverzichtbar.** In der Entwicklungsumgebung dieses Repositories wurden die Apps nur gebaut und statisch geprüft (Lint), nicht auf Geräten oder Emulatoren ausgeführt.

## Sicherheit

- Geräte-Token: DataStore, verschlüsselt mit Tink AES-256-GCM (`datastore-tink`), Schlüssel im Android Keystore; von Cloud-Backup und Geräte-Übertragung ausgeschlossen (`allowBackup=false`, `data_extraction_rules.xml`).
- Nur TLS (Network Security Config); Klartext ausschließlich für lokale Test-Server in Debug-Builds.
- Audio AES-256-GCM mit vom Server verteilten Schlüsseln (KRT-0.0.9-Modell, keine Ende-zu-Ende-Verschlüsselung gegenüber dem Server-Betreiber, siehe `docs/PROTOCOL.md` 9.5).
- Berechtigungen der Handy-App: nur `INTERNET`. Uhr-App: Netzwerk, `RECORD_AUDIO` und `POST_NOTIFICATIONS` (zur Laufzeit angefragt), Vordergrund-Dienst (Mikrofon, Medienwiedergabe), Vibration, `WAKE_LOCK` (Partial Wake Lock nur bei eingeschaltetem Funk, siehe oben).

## Versionen

| Komponente | Version |
|---|---|
| Android Gradle Plugin | 9.5.3 |
| Gradle (Wrapper) | 9.6.1 |
| Kotlin (Compose-/Serialization-Plugin) | 2.3.21 |
| compileSdk / targetSdk | 37 (Minor 2) / 36 |
| minSdk | 33 (Handy), 34 (Uhr) |
| NDK / CMake | 28.2.13676358 / 3.31.6 |
| Compose BOM | 2026.12.00 |
| Wear Compose | 1.7.2 |
| wear-ongoing / wear-input | 1.1.1 / 1.2.0 |
| Tiles / ProtoLayout | 1.6.2 / 1.4.2 |
| play-services-wearable | 20.0.1 |
| DataStore (+ Tink) | 1.3.0 |
| OkHttp | 5.5.1 |
| kotlinx-coroutines / kotlinx-serialization | 1.11.0 / 1.11.0 |
| libopus | 1.6.1 |
