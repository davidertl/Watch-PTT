# Watch-PTT – Protokoll v1

Verbindlicher Vertrag zwischen Server (`server/`), Android/Wear OS (`android/`) und iOS/watchOS (`apple/`).
Jede Abweichung im Code ist ein Fehler – entweder im Code oder in diesem Dokument (dann zuerst hier ändern).

- Protokollversion: **1** (`protocol: 1`)
- Alle Zeitstempel: Unix-Millisekunden (`*_ms` bzw. `...At` als Zahl)
- Alle Texte: UTF-8
- Transport: ausschließlich TLS (HTTPS/WSS) über den Reverse Proxy (Traefik). Unverschlüsselt nur über Loopback (Admin-CLI).

---

## 1. Begriffe und Wertebereiche

| Begriff | Wertebereich | Beschreibung |
|---|---|---|
| **Gruppe** (`group`) | Ganzzahl **100–999** | Offener Gruppenruf-Kanal. Jeder angemeldete Nutzer kann jede Gruppe betreten (wie KRT-Frequenzen). |
| **Rufnummer** (`callNumber`, `number`) | Ganzzahl **100–999**, eindeutig je Nutzer | Persönliche Einzelruf-Nummer. Eigener Nummernkreis, unabhängig von Gruppen (Gruppe 123 ≠ Teilnehmer 123). |
| **Rolle** (`role`) | `user` \| `moderator` \| `admin` | Rangfolge `user` < `moderator` < `admin`. |
| **Anzeigename** (`displayName`) | 1–32 Zeichen nach Trim, keine Steuerzeichen (`\p{Cc}`) | |
| **Einladungscode** | 12 Zeichen Crockford-Base32 (`0-9A-HJKMNP-TV-Z`), Anzeige `XXXX-XXXX-XXXX` | Eingabe case-insensitiv; `-`, Leerzeichen werden entfernt; `O→0`, `I/L→1`. |
| **Geräte-Token** (`deviceToken`) | `wpt_` + base64url(32 Zufallsbytes) | Pro Gerät. Gültig bis Widerruf; verfällt nach **30 Tagen ohne Nutzung** (gleitend). |
| **Kopplungscode** (`pairingCode`) | 6 Dezimalziffern | Auf der Uhr angezeigt, im Handy eingegeben. 5 Minuten gültig. |
| **Enroll-Code** (`enrollCode`) | base64url(32 Zufallsbytes) | Einmal-Code, vom Handy angefordert und per WatchConnectivity/Data Layer an die Uhr übertragen. 10 Minuten gültig. |
| **Plattform** (`platform`) | `ios` \| `android` \| `watchos` \| `wearos` | |

Der Server speichert Tokens, Einladungs-, Enroll- und Kopplungs-Geheimnisse **nur als SHA-256-Hash** (hex).

## 2. REST – allgemeine Regeln

- Basis: `https://<domain>`; JSON (`Content-Type: application/json`), max. Body 16 KiB.
- Antwortformat (wie KRT):
  - Erfolg: `{ "ok": true, "data": { ... } }`
  - Fehler: `{ "ok": false, "error": "<code>", "message": "<optional, Englisch>" }`
- Authentifizierung: `Authorization: Bearer <deviceToken>`. Jede erfolgreiche Nutzung aktualisiert `last_used_at_ms` des Geräts (max. 1× pro Minute schreiben).
- Browser-Anfragen (Header `Origin` vorhanden) werden abgelehnt (CORS wie KRT). WebSocket-Upgrade: ohne `Origin` oder mit genau `https://<domain>` erlaubt, jeder andere `Origin` wird abgelehnt.
- Fehlercodes (HTTP-Status):

| `error` | HTTP | Bedeutung |
|---|---|---|
| `bad_request` | 400 | Feld fehlt/ungültig (Details in `message`) |
| `unauthorized` | 401 | Token fehlt, unbekannt, widerrufen oder abgelaufen |
| `banned` | 403 | Nutzer gesperrt |
| `forbidden` | 403 | Rolle reicht nicht |
| `policy_required` | 403 | Aktuelle Datenschutzerklärung nicht akzeptiert |
| `not_found` | 404 | |
| `conflict` | 409 | z. B. Rufnummer vergeben (`message`: `number_taken`) |
| `rate_limited` | 429 | |
| `https_required` | 403 | DSGVO-Modus aktiv und Anfrage nicht über HTTPS |
| `server_error` | 500 | |

Spezifische Fehlercodes sind bei den Endpunkten angegeben und haben Vorrang vor den generischen.

### 2.1 Objekte

```jsonc
// User
{ "id": "uuid", "displayName": "Anna", "callNumber": 123, "role": "user", "createdAt": 1766000000000 }
// Device
{ "id": "uuid", "platform": "watchos", "name": "Apple Watch", "createdAt": 0, "lastUsedAt": 0, "current": true }
// AudioProfile
{ "codec": "opus", "sampleRate": 48000, "channels": 1, "frameMs": 20, "bitrate": 32000 }
```

## 3. REST – öffentliche Endpunkte

| Methode & Pfad | Beschreibung |
|---|---|
| `GET /health` | `{ "ok": true }` |
| `GET /server-status` | `data`: `{ version, protocol: 1, dsgvoEnabled, debugMode, retentionDays, policyVersion, audio: AudioProfile }` |
| `GET /privacy-policy` | `data`: `{ version, text }` (Text ist Markdown) |

## 4. REST – Registrierung (Handy-App)

### `POST /v1/auth/check-number`
Prüft, ob eine Rufnummer frei ist. Benötigt einen gültigen (unbenutzten, nicht abgelaufenen) Einladungscode, damit Fremde keine Nummern abfragen können. Rate-Limit: Auth-Limiter.
- Body: `{ "code": "XXXX-XXXX-XXXX", "callNumber": 123 }`
- `data`: `{ "callNumber": 123, "available": true }`
- Fehler: `invalid_code` (404), `bad_request`

### `POST /v1/auth/redeem`
Löst einen Einladungscode ein, legt den Nutzer an und gibt ein Geräte-Token aus. Rate-Limit: Auth-Limiter.
- Body:
```json
{ "code": "XXXX-XXXX-XXXX", "displayName": "Anna", "callNumber": 123,
  "policyVersion": "1.0", "device": { "platform": "android", "name": "Pixel 9" } }
```
- `data`: `{ "deviceToken": "wpt_…", "device": Device, "user": User }`
- Rolle des neuen Nutzers = Rolle des Einladungscodes.
- Fehler: `invalid_code` (404, unbekannt/widerrufen), `code_expired` (410), `code_used` (410), `number_taken` (409), `policy_required` (403, `policyVersion` ≠ aktuelle Version), `bad_request`.
- Atomar (eine DB-Transaktion): Code als benutzt markieren, Nutzer anlegen, Policy-Akzeptanz speichern, Gerät anlegen.

### `POST /v1/auth/policy` (auth)
Akzeptiert eine (neue) Version der Datenschutzerklärung (KRT: `/auth/accept-policy`).
- Body: `{ "policyVersion": "1.1" }` → `data`: `{ "policyVersion": "1.1", "accepted": true }`
- Fehler: `bad_request` wenn Version ≠ aktuelle.

## 5. REST – Uhr anmelden

Zwei Wege. Beide erzeugen ein **eigenes** Geräte-Token für die Uhr (einzeln widerrufbar).

### 5.1 Automatische Übertragung (gleiche Plattform)
1. Handy: `POST /v1/devices/enroll-code` (auth) → `data`: `{ "enrollCode": "…", "expiresAt": 0 }`
2. Handy überträgt `{ "serverUrl": "https://…", "enrollCode": "…" }`
   - iOS → watchOS: `WCSession.transferUserInfo` (Key `provision`), zusätzlich `updateApplicationContext`.
   - Android → Wear OS: Data Layer `DataItem` Pfad `/watchptt/provision`, `setUrgent()`; die Uhr löscht das DataItem nach Empfang (`deleteDataItems`). Zusätzliche Keys: `targetNodeId` (optional; Node-ID der einen Ziel-Uhr – andere Uhren ignorieren das Item und lassen es liegen; Items ohne `targetNodeId` werden angenommen) und `timestamp` (macht jede Übertragung zu einer eigenen DataItem-Änderung).
3. Uhr: `POST /v1/devices/enroll` (ohne Auth) Body `{ "enrollCode": "…", "device": { "platform": "watchos", "name": "Apple Watch" } }` → `data`: `{ "deviceToken", "device", "user" }`
   - Fehler: `invalid_code` (404), `code_expired` (410), `code_used` (410), `banned` (403). Einmalig verwendbar. `invalid_code` auch, wenn das ausstellende Gerät inzwischen widerrufen wurde.

### 5.2 Kopplungscode (immer verfügbar, plattformübergreifend)
1. Uhr: `POST /v1/pairing/start` Body `{ "device": { "platform": "wearos", "name": "Galaxy Watch" } }` → `data`: `{ "pairingId": "<base64url 32 B, geheim>", "code": "482913", "expiresAt": 0, "pollIntervalMs": 2000 }`
   - Der Server garantiert, dass `code` unter allen aktiven Kopplungen eindeutig ist. Rate-Limit: Auth-Limiter.
2. Uhr zeigt `code` an.
3. Handy (eingeloggt): `POST /v1/pairing/confirm` (auth) Body `{ "code": "482913" }` → `data`: `{ "device": { "platform", "name" } }`
   - Fehler: `invalid_code` (404). Pro Nutzer max. **5 Fehlversuche je 10 Minuten**, danach `rate_limited`.
4. Uhr: `POST /v1/pairing/poll` Body `{ "pairingId": "…" }` alle `pollIntervalMs`:
   - `data`: `{ "status": "pending" }` | `{ "status": "approved", "deviceToken", "device", "user" }` (genau einmal, danach wird die Kopplung gelöscht) | `{ "status": "expired" }`
   - `expired` auch bei unbekannter `pairingId` und wenn das bestätigende Gerät inzwischen widerrufen wurde. Gesperrter Nutzer → 403 `banned`.
   - Rate-Limit: für eine bekannte `pairingId` eigener Limiter (max. 10 Anfragen je 10 s je `pairingId`, nicht der globale Limiter); unbekannte `pairingId`s zählen gegen den globalen Limiter.

Die Server-URL kennt die Uhr beim Kopplungscode-Weg aus ihrer Build-Konfiguration (Standard-Server) oder aus einer manuellen Eingabe in den Uhr-Einstellungen.

## 6. REST – Profil, Geräte, Verzeichnis (auth)

| Methode & Pfad | Body | `data` | Fehler |
|---|---|---|---|
| `GET /v1/me` | – | `{ user, policy: { version, accepted }, audio: AudioProfile }` | |
| `PATCH /v1/me` | `{ displayName?, callNumber? }` | `{ user }` | `number_taken` (409) |
| `DELETE /v1/me` | – | `{ deleted: true }` | – (DSGVO: löscht alle Daten des Nutzers, trennt alle Sitzungen) |
| `GET /v1/me/devices` | – | `{ devices: Device[] }` | |
| `DELETE /v1/me/devices/:id` | – | `{ revoked: true }` | `not_found`; trennt aktive Funk-Sitzung des Geräts (`kicked`, `revoked`) |
| `POST /v1/devices/enroll-code` | – | `{ enrollCode, expiresAt }` | siehe 5.1 |
| `GET /v1/directory/:number` | – | `{ callNumber, displayName, online }` | `not_found`; `online` = Nutzer hat ≥ 1 aktive Funk-Sitzung |

`policy_required` wird von allen Endpunkten dieses Abschnitts außer `GET /v1/me`, `DELETE /v1/me` und `POST /v1/auth/policy` zurückgegeben, solange die aktuelle Policy nicht akzeptiert ist.

## 7. REST – Einladungen (auth, Moderator/Admin)

Rangregel: **Moderator** darf nur `user`-Codes erstellen. **Admin** darf `user`, `moderator`, `admin` erstellen. Der erste Admin-Code entsteht per Admin-CLI (`POST /admin/invites`).

| Methode & Pfad | Body | `data` |
|---|---|---|
| `POST /v1/invites` | `{ role, expiresInHours?: 1–168 (Standard 72), note?: ≤64 Zeichen }` | `{ invite: { id, code, role, createdAt, expiresAt, note } }` – Klartext-`code` **nur hier** |
| `GET /v1/invites` | – | `{ invites: [{ id, role, note, createdAt, expiresAt, usedAt, usedByName, revokedAt, createdByName }] }` – Moderator: eigene; Admin: alle |
| `DELETE /v1/invites/:id` | – | `{ revoked: true }` – Moderator: nur eigene; Admin: alle |

Fehler: `forbidden` (Rolle/Rangregel), `not_found`.

Gültigkeit: Eine Einladung ist beim Prüfen/Einlösen ungültig (`invalid_code`), wenn ihr Ersteller gesperrt ist oder seine aktuelle Rolle die Rangregel für die Einladungsrolle nicht mehr erfüllt. Sperren (`/admin/ban`) und Herabstufen (`/admin/users/:id/role`) widerrufen die offenen Einladungen des Betroffenen; Konto-Löschung löscht sie. Einladungen aus der Admin-CLI (ohne Ersteller) sind davon nicht betroffen.

## 8. REST – Admin (`x-admin-token`, wie KRT)

Header `x-admin-token: <ADMIN_TOKEN aus .env>`. Vergleich zeitkonstant. Ein `ADMIN_TOKEN` unter 32 Zeichen oder der Platzhalter `change-me` deaktiviert die Admin-API (`install.sh` erzeugt 64 Hex-Zeichen). Zusätzlich nur über Loopback oder HTTPS erreichbar.

| Methode & Pfad | Body | Funktion |
|---|---|---|
| `POST /admin/reload` | – | Policy-Text/-Version neu aus Datei laden |
| `GET /admin/dsgvo/status` | – | `{ dsgvoEnabled, dsgvoSetting, debugMode, debugToolActive, retentionDays, schedulerRunning, lastCleanup, nextCleanup, ... }` – `dsgvoSetting` = Betreiber-Einstellung, die nach Ende des Debug-Modus wieder gilt; `lastCleanup` übersteht Neustarts |
| `POST /admin/dsgvo/toggle` | `{ enabled }` | DSGVO-Modus an/aus |
| `POST /admin/dsgvo/debug` | `{ enabled }` | Debug-Modus: DSGVO-Modus aus (u. a. keine HTTPS-Pflicht), Auto-Cleanup mit 7 Tagen Aufbewahrung; beim Ausschalten gilt wieder die Betreiber-Einstellung |
| `POST /admin/dsgvo/delete-user` | `{ userId? , callNumber? }` | Nutzerdaten löschen |
| `POST /admin/dsgvo/cleanup` | – | Cleanup sofort |
| `POST /admin/ban` | `{ userId?, callNumber?, reason? }` | Sperren + Sitzungen trennen + offene Einladungen des Nutzers widerrufen → `{ userId, callNumber, banned, kicked, invitesRevoked }` |
| `POST /admin/unban` | `{ userId }` | Entsperren |
| `GET /admin/bans` | – | Sperrliste |
| `POST /admin/dsgvo/delete-and-ban` | `{ userId?, callNumber?, reason? }` | Sperren, dann Daten löschen (Sperreintrag bleibt) |
| `GET /admin/log-level` · `POST /admin/log-level` | `{ service, level }` | wie KRT (`minimalLOG`/`debugLOG`/`attackLOG`) |
| `POST /admin/invites` | `{ role, expiresInHours?, note? }` | Einladungscode erzeugen (auch `admin`) |
| `GET /admin/invites` · `DELETE /admin/invites/:id` | – | |
| `GET /admin/users` | – | alle Nutzer inkl. Rolle, Nummer, Geräteanzahl, online |
| `POST /admin/users/:id/role` | `{ role }` | Rolle setzen; widerruft offene Einladungen, die die neue Rolle nicht mehr erstellen dürfte → `{ user, invitesRevoked }` |
| `POST /admin/users/:id/number` | `{ callNumber }` | Rufnummer setzen |
| `POST /admin/users/:id/revoke-devices` | – | alle Geräte widerrufen |
| `GET /admin/sessions` | – | aktive Funk-Sitzungen (Nutzer, Gerät, Transport, Gruppen) |
| `GET /admin/tx/recent?limit=50` | – | letzte TX-Ereignisse |
| `POST /admin/tx/test` | `{ group, action: "start"\|"stop" }` | Test-`rx_start`/`rx_stop` an eine Gruppe (ohne Audio) |

## 9. Funk-Verbindung (Echtzeit)

Zwei gleichwertige Transporte mit **identischen Nachrichten**:

- **WebSocket**: `wss://<domain>/v1/radio` (Standard; Wear OS immer, watchOS wenn der Netzpfad verfügbar ist).
- **HTTPS-Fallback** (Abschnitt 9.6): für watchOS, wenn Low-Level-Networking nicht verfügbar ist.

### 9.1 Sitzung und Authentifizierung

Erste Nachricht innerhalb von 10 s nach Verbindungsaufbau (sonst Close `4001`):
```json
{ "type": "auth", "token": "wpt_…", "client": { "platform": "watchos", "app": "1.0.0", "protocol": 1 } }
```
Antwort:
```json
{ "type": "auth_ok", "sessionId": "…", "user": User, "audio": AudioProfile, "heartbeatMs": 15000 }
```
oder `{ "type": "auth_error", "reason": "<grund>" }`, danach Close `4001`. Gründe: `invalid_token`, `banned`, `policy_required`, `protocol_unsupported`, `too_many_sessions`.

Regeln:
- **Ein Gerät = eine Sitzung.** Meldet sich dasselbe Gerät erneut an, wird die alte Sitzung mit `{ "type": "kicked", "reason": "replaced" }` + Close `4009` beendet (schneller Reconnect nach Netzwechsel).
- Max. **3 gleichzeitige Sitzungen pro Nutzer** (KRT-Parität), sonst `too_many_sessions`.
- Nach einem Reconnect sendet der Client alle `join`/`call_open` erneut (der Server hält keinen Zustand über Sitzungen hinweg).
- Heartbeat: Client sendet `{ "type": "ping" }` alle `heartbeatMs`; Server antwortet `{ "type": "pong", "t": <serverzeit> }`. Server beendet Sitzungen ohne Nachricht seit **60 s**.
- Sperre/Widerruf/Löschung: Server sendet `{ "type": "kicked", "reason": "banned" | "revoked" | "deleted" }` und schließt (`4003`).

Close-Codes: `4000` Timeout, `4001` Auth, `4003` gesperrt/widerrufen, `4009` ersetzt, `4400` Protokollfehler (Close-Reason `rate_limited` bei anhaltender Überschreitung des Steuer-Limits, siehe 9.2).

### 9.2 Steuer-Nachrichten Client → Server

| `type` | Felder | Wirkung / Antwort |
|---|---|---|
| `join` | `group` | Gruppe abonnieren → `joined` |
| `leave` | `group` | → `left` |
| `mute` / `unmute` | `group` | Empfang der Gruppe serverseitig aus/an (KRT-Parität) → `muted` |
| `call_open` | `number` | Einzelruf-Kanal zu Teilnehmer `number` öffnen → `call_ready` |
| `call_close` | `number` | Einzelruf-Kanal schließen → `call_closed` |
| `tx_start` | `target` | Sendebeginn melden → `tx_ack`; Empfänger erhalten `rx_start` |
| `tx_stop` | `target` | Sendeende melden; Empfänger erhalten `rx_stop` |
| `ping` | – | → `pong` |

`target` ist `{ "kind": "group", "group": 123 }` oder `{ "kind": "private", "number": 456 }`.

Limits: max. **4 Gruppen** pro Sitzung (`too_many_groups`), max. **8 offene Einzelruf-Kanäle** pro Sitzung (`too_many_calls`).

Rate-Limit für Steuer-Nachrichten (beide Transporte, Token-Bucket je Gerät, bleibt über Reconnects erhalten):
- alle Steuer-Nachrichten: 20/s, Burst 40 (nicht parsbarer Text und HTTPS-`up`-Records zählen mit);
- zusätzlich `tx_start`, das eine Sendung öffnet: 5/s, Burst 10;
- ein `tx_stop`, das eine offene Sendung beendet, wird nie verworfen;
- Überschuss wird **stillschweigend verworfen** (keine Fehlermeldung); nach 200 verworfenen Nachrichten innerhalb von 10 s wird die Sitzung beendet (WebSocket: Close `4400` `rate_limited`; HTTPS-Fallback: Sitzung geschlossen, siehe 9.6).

### 9.3 Steuer-Nachrichten Server → Client

| `type` | Felder |
|---|---|
| `joined` | `group`, `key` (base64, 32 B), `keyId` (0–255), `listeners` |
| `left` | `group` |
| `muted` | `group`, `muted` (bool) |
| `listeners` | `group`, `count` – bei jeder Änderung der Abonnentenzahl und nach jedem `rx_stop` (KRT-Parität) |
| `group_key` | `group`, `key`, `keyId` – neuer Schlüssel (nur nach Neuerzeugung, siehe 9.5) |
| `call_ready` | `number`, `name`, `online`, `key`, `keyId` – wird an **beide** Seiten gesendet: an den Öffnenden und an alle Sitzungen der Gegenstelle (dort mit `number` = Nummer des Öffnenden) |
| `call_closed` | `number` |
| `tx_ack` | `target`, `listeners` (Anzahl Sitzungen, die das Audio erhalten) |
| `rx_start` | `kind` (`group`\|`private`), `group` (nur bei `group`), `from`: `{ number, name }` |
| `rx_stop` | wie `rx_start` |
| `error` | `op` (auslösender `type`; `null`, wenn die Nachricht nicht lesbar war), `reason`, plus `group`/`number` falls vorhanden |
| `pong` | `t` |
| `kicked` | `reason` |

`error.reason`: `bad_group`, `bad_number`, `unknown_number`, `self` (Einzelruf an sich selbst), `not_joined`, `no_call`, `too_many_groups`, `too_many_calls`, `bad_message`.

Verhalten:
- **Mehrere Sprecher gleichzeitig sind erlaubt** (kein Sprechrecht/Floor-Control). Clients mischen alle eingehenden Ströme.
- `rx_start`/`rx_stop` gehen nicht an Sitzungen desselben Nutzers wie der Sender (kein Echo auf eigene Geräte) und nicht an Sitzungen, die die Gruppe gemutet haben.
- Trennt ein Sender die Verbindung während des Sendens, sendet der Server für jedes offene `tx_start` ein `rx_stop`.
- Jedes `tx_start`/`tx_stop` wird als TX-Ereignis gespeichert (`tx_events`, DSGVO-Cleanup).
- Einzelruf an eine Nummer ohne aktive Sitzung: `call_ready` mit `online: false`; gesendetes Audio wird verworfen (kein Mailbox-Betrieb).
- **Empfangszustand wird abgeglichen:** Bei `join` und `unmute` erhält die Sitzung `rx_start` für bereits laufende Sendungen der Gruppe; bei `mute` und `leave` `rx_stop` für diese (vor der `muted`/`left`-Antwort). Kommt ein Angerufener online, während an ihn privat gesendet wird, erhält er `rx_start`.
- **Rufnummer-/Namensänderung eines Teilnehmers:** Laufende eigene Sendungen werden unter der alten Identität mit `rx_stop` beendet und unter der neuen mit `rx_start` neu angekündigt. Gegenstellen mit offenem Einzelruf erhalten unaufgefordert `call_closed` (alte Nummer) und `call_ready` (neue Nummer/Name, gleicher Schlüssel und `keyId`).
- Wird ein Paar-Schlüssel neu erzeugt (siehe 9.5), erhalten alle Sitzungen beider Nutzer, die den Einzelruf kennen, `call_ready` mit neuem Schlüssel.

### 9.4 Audio-Frames (binär)

Jede Binärnachricht enthält genau **ein** Opus-Paket (20 ms).

| Offset | Länge | Feld | Client → Server | Server → Client |
|---|---|---|---|---|
| 0 | 1 | `version` | `1` | `1` |
| 1 | 1 | `kind` | `1` = Gruppe, `2` = Einzelruf | gleich |
| 2 | 2 | `channel` (uint16 BE) | Gruppe bzw. **Ziel**-Rufnummer | Gruppe bzw. **Absender**-Rufnummer |
| 4 | 2 | `sender` (uint16 BE) | `0` | Rufnummer des Absenders (vom Server gesetzt) |
| 6 | 1 | `keyId` | Schlüssel-ID | unverändert |
| 7 | 1 | `flags` | `0` (reserviert) | unverändert |
| 8 | 4 | `seq` (uint32 BE) | fortlaufend je Sender-Strom, Start bei 0 pro `tx_start` | unverändert |
| 12 | n | `payload` | `nonce(12) ‖ ciphertext ‖ tag(16)` | unverändert |

Verschlüsselung: **AES-256-GCM**, Nonce 12 Zufallsbytes, Tag 16 Bytes, Klartext = Opus-Paket.
**AAD** (7 Bytes) = `version ‖ kind ‖ keyId ‖ seq(4, BE)` – diese Bytes verändert der Server nicht.

Testvektoren (verbindlich für alle Implementierungen): [`test-vectors.json`](test-vectors.json).

Server-Regeln:
- Länge ≥ 12 + 12 + 1 + 16 und ≤ 1500 Bytes, `version == 1`, sonst verwerfen.
- Gruppe: nur weiterleiten, wenn der Sender die Gruppe abonniert hat; an alle anderen Abonnenten (außer Sitzungen desselben Nutzers und Muter).
- Einzelruf: nur weiterleiten, wenn der Sender `call_open` für das Ziel gemacht hat; an alle Sitzungen des Ziel-Nutzers.
- Der Server setzt `sender` (beide Arten) und bei Einzelruf `channel` = Absendernummer; alle anderen Bytes bleibt unverändert.
- Max. 100 Frames/s pro Sitzung; Überschuss wird verworfen.

Client-Regeln:
- Je Strom (`kind`, `channel`, `sender`) ein eigener Opus-Decoder und Jitter-Buffer (Ziel 60 ms, max. 200 ms); Ströme werden gemischt.
- Frames mit unbekanntem `keyId` verwerfen; Entschlüsselungsfehler verwerfen.
- Fehlende `seq` → Packet-Loss-Concealment des Decoders.

Audio-Profil (vom Server in `auth_ok`/`server-status`): Opus, 48 kHz, Mono, 20 ms (960 Samples), Bitrate `bitrate` (Standard 32 000, `.env` `OPUS_BITRATE`), Anwendung VOIP.

### 9.5 Schlüssel (KRT-0.0.9-Modell)

- **Gruppe**: Der Server erzeugt beim ersten Abonnenten 32 Zufallsbytes, `keyId` startet bei 0; jeder `joined` liefert den aktuellen Schlüssel. Verlässt der letzte Abonnent die Gruppe, wird der Schlüssel gelöscht. Beim nächsten ersten Abonnenten entsteht ein neuer Schlüssel mit `keyId = (vorherige + 1) mod 256` (der Server merkt sich die letzte `keyId` je Gruppe im Speicher).
- **Einzelruf**: Ein Schlüssel je ungeordnetem Teilnehmer-Paar, erzeugt beim ersten `call_open`, an beide Seiten mit `call_ready` verteilt. Gelöscht, wenn keiner der beiden mehr eine Sitzung hat oder nach 60 min ohne Frames; danach neuer Schlüssel mit erhöhter `keyId`.
- **Hinweis (ehrlich):** Wie bei KRT 0.0.9 erzeugt und verteilt der Server die Schlüssel. Der Server leitet nur Chiffrat weiter und speichert keine Schlüssel, könnte Audio aber technisch entschlüsseln. Es ist daher **keine** Ende-zu-Ende-Verschlüsselung gegenüber dem Server-Betreiber.

### 9.6 HTTPS-Fallback-Transport

Für watchOS, wenn ein WebSocket (Low-Level-Networking) nicht möglich ist. Gleiche Nachrichten, verpackt in **Records**:

```
record = type(1) ‖ length(4, uint32 BE) ‖ body(length)
type 0x01 = JSON-Steuernachricht (UTF-8), 0x02 = Audio-Frame (Format 9.4)
```

| Methode & Pfad | Beschreibung |
|---|---|
| `POST /v1/radio/http/session` | Header `Authorization: Bearer`, Body `{ "client": {...} }` → `data`: `{ "sessionId", "user", "audio", "heartbeatMs", "pollTimeoutMs": 25000 }` (entspricht `auth_ok`). Fehler (statt `auth_error`): `invalid_token` → 401 `unauthorized`, `banned` → 403 `banned`, `policy_required` → 403 `policy_required`, `protocol_unsupported` → 400 `protocol_unsupported`, `too_many_sessions` → 409 `too_many_sessions`. |
| `GET /v1/radio/http/:sessionId/down?cursor=<n>` | Streamt Records (Chunked, `application/octet-stream`), sobald sie anfallen. Antwort endet nach `pollTimeoutMs` oder 256 KiB. Jeder Record trägt implizit eine laufende Nummer; Header `X-Cursor-Start` = Nummer des ersten Records dieser Antwort. Der Client ruft sofort erneut mit `cursor` = letzte empfangene Nummer + 1 auf. Der Server puffert max. 10 s bzw. 2000 Records; ältere gehen verloren. |
| `POST /v1/radio/http/:sessionId/up` | Body: eine Folge von Records (`application/octet-stream`, max. 64 KiB). Client bündelt Audio-Frames (empfohlen: alle 100 ms). Antwort `data`: `{ "records": <Anzahl> }`; fehlerhafte Records → 400 `bad_request`. |
| `DELETE /v1/radio/http/:sessionId` | Sitzung beenden → `data`: `{ "closed": true }`. |

Alle drei `…/:sessionId/…`-Aufrufe tragen denselben `Authorization`-Header; `sessionId` muss zu diesem Gerät gehören (sonst 401 `unauthorized` bzw. 404 `not_found`). Ohne `down`-Aufruf für 60 s wird die Sitzung beendet. Für authentifizierte Aufrufe dieser Pfade gilt nicht der globale Rate-Limiter, sondern ein eigener (max. 50 Anfragen/s je Sitzung, sonst 429 `rate_limited`); nicht authentifizierte Aufrufe zählen gegen den globalen Limiter. `ping` ist bei diesem Transport optional (die `down`-Aufrufe zählen als Lebenszeichen).

Beenden durch den Server (ersetzt, gekickt, Rate-Limit, Timeout): `down` liefert zuerst die noch nicht bestätigten Records (inkl. `kicked`); erst wenn der Client sie mit dem nächsten `cursor` bestätigt hat, antwortet `down` mit 404 `not_found` (`message`: `session_closed`). `up` auf eine beendete Sitzung → 404 `not_found` (`session_closed`).

## 10. Verbindungswahl auf der Uhr

- **Wear OS**: immer WebSocket. Bei aktiver Funk-Session wird WLAN angefordert (`requestNetwork` mit `TRANSPORT_WIFI`); falls nicht verfügbar, normale Verbindung.
- **watchOS**: WebSocket über `NWConnection` (`NWProtocolWebSocket`) nur bei aktiver Audio-Session. Erreicht die Verbindung nicht innerhalb von 5 s `ready` oder meldet der Pfad `unsatisfied`, wechselt der Client auf den HTTPS-Fallback und versucht alle 60 s wieder WebSocket.
