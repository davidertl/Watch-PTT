# Watch-PTT Server

Backend für Watch-PTT: REST-API (Einladungen, Konten, Geräte, Kopplung), Funk-Relay für Gruppen- und Einzelruf (WebSocket und HTTPS-Fallback), SQLite, DSGVO-Modul, Sperren, Sendeprotokoll und Admin-API. Abgeleitet aus KRT-Com (Alpha 0.0.9), ohne Discord.

Spezifikation: [`docs/PROTOCOL.md`](../docs/PROTOCOL.md), Architektur: [`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md), Datenschutzerklärung (Vorlage): [`docs/privacy-policy.md`](../docs/privacy-policy.md).

```
server/
  backend/      Node.js-Quellcode (index.js, src/), Tests (test/), package.json, .env.example
  install.sh    Idempotente Installation auf Debian/Ubuntu
  service.sh    Admin-CLI mit Menü
```

---

## 1. Voraussetzungen

- Debian 12/13 oder Ubuntu 22.04/24.04 (amd64 oder arm64), root-Zugang
- Eine Domain (z. B. `ptt.example.com`), deren DNS-Eintrag (A/AAAA) auf den Server zeigt
- Eingehend offen: TCP **80** (Let's Encrypt, Weiterleitung) und **443** (Apps)
- Ports 80/443 dürfen nicht von einem anderen Webserver (nginx, Apache) belegt sein

## 2. Installation

```bash
git clone <repository-url> watch-ptt
cd watch-ptt
sudo bash server/install.sh
```

Das Skript ist **idempotent** und kann jederzeit erneut ausgeführt werden (auch für Updates). Es fragt interaktiv nach:

| Frage | Bedeutung |
|---|---|
| `.env aktualisieren?` | nur, wenn schon eine `.env` existiert (Standard: nein, bestehende Werte bleiben) |
| Domain | Hostname des Servers; leer = kein TLS (nur Tests) |
| Opus-Bitrate | Audio-Bitrate in bit/s (6000–510000, Standard 32000) |
| `POLICY_VERSION` | Version der Datenschutzerklärung (Standard 1.0) |
| E-Mail für Let's Encrypt | Kontaktadresse für das Zertifikat |
| Journal auf 7 Tage begrenzen | systemweite Aufbewahrung des systemd-Journals (Standard: ja, siehe Datenschutzerklärung) |
| Datenschutzerklärung überschreiben | nur, wenn die Server-Fassung von `docs/privacy-policy.md` abweicht |

`TOKEN_SECRET` und `ADMIN_TOKEN` werden beim ersten Lauf automatisch erzeugt (`openssl rand -hex 32`) und danach beibehalten.

Was das Skript einrichtet:

| Komponente | Details |
|---|---|
| Pakete | curl, jq, rsync, openssl, fail2ban, build-essential, python3, logrotate |
| Benutzer | `ops` (Admin, Gruppe sudo), `watchptt` (Dienst, ohne Login), `traefik` (Proxy, ohne Login) |
| Node.js 24 | über NodeSource (nur wenn nicht bereits Node 24 installiert ist) |
| Traefik 3.3.3 | Binärdatei von GitHub (SHA-256 geprüft), Let's Encrypt (HTTP-Challenge), HTTP→HTTPS, Middleware `set-proto-https` (auch für den WebSocket-Upgrade), `readTimeout: 0` für dauerhafte Funk-WebSockets |
| Backend | Kopie von `server/backend` nach `/opt/watch-ptt/backend`, `npm ci --omit=dev` |
| systemd | `watch-ptt-backend.service` (gehärtet, Benutzer `watchptt`), `traefik.service` (nur `CAP_NET_BIND_SERVICE`) |
| fail2ban | Jail `sshd` |
| logrotate | Traefik-Logs täglich, 7 Tage |
| Admin-CLI | `/opt/watch-ptt/service.sh`, Kurzform `sudo watch-ptt` |

Verzeichnisse:

```
/opt/watch-ptt/
  backend/                 Code (ops:watchptt, nur lesbar für den Dienst)
  backend/.env             Konfiguration (root:watchptt, 0640)
  backend/data/            SQLite-Datenbank (watchptt, 0700)
  config/privacy-policy.md Datenschutzerklärung (wird von der App angezeigt)
  traefik/                 traefik.yml, routes.yml, acme.json (0600)
  logs/traefik/            traefik.log, access.log
  service.sh               Admin-CLI
```

Prüfen:

```bash
curl https://ptt.example.com/health          # {"ok":true}
curl https://ptt.example.com/server-status
sudo watch-ptt status
```

## 3. Ersten Admin anlegen

Konten entstehen nur über Einladungscodes. Den ersten Admin-Code erzeugt die Admin-CLI:

```bash
sudo watch-ptt bootstrap-admin
```

Ausgabe (Beispiel):

```
  Einladungscode:  9SWY-4AHE-X4DT
  Rolle:           admin
  Gueltig bis:     19.12.2026 02:22
```

In der **Handy-App**: Server-URL `https://ptt.example.com` eintragen → Datenschutzerklärung akzeptieren → Einladungscode → Anzeigename und freie Rufnummer (100–999) wählen. Danach erstellt der Admin weitere Codes direkt in der App (Admin: alle Rollen, Moderator: nur `user`). Die Uhr wird anschließend über die Handy-App verbunden (automatische Übertragung oder Kopplungscode).

Der Code wird nur einmal angezeigt (gespeichert ist nur ein Hash), ist einmal verwendbar und 24 Stunden gültig.

## 4. Admin-CLI (`service.sh`)

```bash
sudo watch-ptt                 # interaktives Menü
sudo watch-ptt status          # Dienst-Status + Healthcheck
sudo watch-ptt restart
sudo watch-ptt logs            # journalctl -f
sudo watch-ptt health
sudo watch-ptt bootstrap-admin
```

Menü:

| Bereich | Punkte |
|---|---|
| Dienst | 1 Start · 2 Stopp · 3 Neustart · 4 Status & Healthcheck · 5 Server-Status · 6 Logs · 7 Live-Logs |
| Funk | 8 TX-Test an eine Gruppe · 9 TX-Ereignisse · 10 Aktive Funk-Sitzungen · 11 Statistik |
| DSGVO | 20 Status · 21 Compliance-Modus an/aus · 22 Debug-Modus an/aus · 23 Nutzerdaten löschen · 24 Cleanup · 26 Datenschutzerklärung bearbeiten/Version/neu laden |
| Nutzer & Einladungen | 30 Nutzer · 31 Einladungscode · 32 Erster Admin-Code · 33 Einladungen · 34 Einladung widerrufen · 35 Rolle · 36 Rufnummer · 37 Alle Geräte abmelden |
| Sperren | 40 Sperren · 41 Entsperren · 42 Sperrliste · 43 Löschen und sperren |
| Sicherheit | 50 `ADMIN_TOKEN` erneuern |
| Traefik | 60 Status & Zertifikat · 61 Neustart · 62 Logs · 63 Domain ändern · 64 Let's-Encrypt-Prüfung |
| Logging | 70 Log-Level anzeigen · 71 Log-Level setzen (`radio`, `http`, `auth`, `dsgvo`, `admin`) |

Nutzer werden in der CLI über ihre **Rufnummer** angesprochen. Die CLI spricht die Admin-API über `http://127.0.0.1:<BIND_PORT>` an; der Admin-Token wird aus `.env` gelesen und nicht auf der Kommandozeile übergeben. DSGVO-/Debug-Umschalter wirken sofort und können optional dauerhaft in `.env` gespeichert werden.

## 5. Konfiguration (`/opt/watch-ptt/backend/.env`)

| Variable | Standard | Bedeutung |
|---|---|---|
| `TOKEN_SECRET` | (erzeugt) | HMAC-Schlüssel für interne Kennungen (Sitzungs-IDs in der DB) |
| `ADMIN_TOKEN` | (erzeugt) | Header `x-admin-token` der Admin-API |
| `DB_PATH` | `backend/data/watch-ptt.db` | SQLite-Datei (WAL) |
| `POLICY_FILE` | `config/privacy-policy.md` | Datenschutzerklärung (Markdown) |
| `POLICY_VERSION` | `1.0` | Erhöhen ⇒ alle Nutzer müssen neu zustimmen |
| `BIND_HOST` / `BIND_PORT` | `127.0.0.1` / `3000` | Backend nur lokal; TLS terminiert Traefik |
| `DOMAIN` | – | Hostname; WebSocket-Origin `https://<DOMAIN>` wird akzeptiert |
| `DSGVO_ENABLED` | `true` | HTTPS-Zwang, automatischer Cleanup (2 Tage) |
| `DEBUG_MODE` | `false` | Aufbewahrung 7 Tage (weiterhin automatisch gelöscht); setzt den DSGVO-Modus aus, solange er aktiv ist. Danach gilt wieder `DSGVO_ENABLED` |
| `OPUS_BITRATE` | `32000` | Audio-Bitrate, wird den Apps im Audio-Profil mitgeteilt |
| `LOG_LEVEL` | `minimalLOG` | `minimalLOG` \| `debugLOG` \| `attackLOG` |
| `APP_VERSION` | aus `package.json` | Anzeige in `/server-status` |
| `RATE_LIMIT_GLOBAL_MAX` / `RATE_LIMIT_AUTH_MAX` | `200` / `20` | Anfragen je IP in 15 Minuten |

Nach Änderungen: `sudo watch-ptt restart` (Policy-Text und `POLICY_VERSION` auch ohne Neustart über Menüpunkt 26).

## 6. Betrieb

- **Update:** `git pull` im Checkout, dann `sudo bash server/install.sh` (Code wird synchronisiert, `.env`, Datenbank und Zertifikate bleiben erhalten).
- **Logs:** Backend im systemd-Journal (`journalctl -u watch-ptt-backend`), Traefik unter `/opt/watch-ptt/logs/traefik/`.
- **Sicherungen geänderter Konfigurationsdateien** (systemd-Units, logrotate, fail2ban, Journal, Traefik) legt `install.sh` unter `/var/backups/watch-ptt/` ab (nicht neben dem Original, damit Drop-in-Verzeichnisse wie `/etc/logrotate.d` keine Kopie als zweite Konfiguration einlesen). Sicherungen älterer Skriptversionen (`*.bak.<Zeit>`) werden beim nächsten Lauf dorthin verschoben.
- **DSGVO-Cleanup:** läuft täglich; der Zeitpunkt des letzten Laufs wird in der Datenbank gespeichert. Ist er nach einem (Neu-)Start überfällig oder unbekannt, folgt der erste Lauf eine Minute nach dem Start. Neustarts verschieben den Cleanup also nicht. Menüpunkt 20 zeigt letzten und nächsten Lauf.
- **Backup der Datenbank** (im laufenden Betrieb konsistent):
  ```bash
  sudo apt-get install -y sqlite3
  sudo sqlite3 /opt/watch-ptt/backend/data/watch-ptt.db ".backup '/root/watch-ptt-$(date +%F).db'"
  ```
  Backups unterliegen ebenfalls dem Datenschutz (Aufbewahrung festlegen, in der Datenschutzerklärung nennen).
- **Datenschutzerklärung anpassen:** `/opt/watch-ptt/config/privacy-policy.md` ausfüllen (Abschnitt „Verantwortlicher“), dann Menüpunkt 26 (Version erhöhen, neu laden).
- **Firewall:** nur 22 (SSH), 80 und 443 öffnen; Port 3000 ist nur lokal gebunden.

## 7. Entwicklung & Tests

```bash
cd server/backend
npm ci
npm test          # node:test, keine weiteren Test-Abhängigkeiten
npm start         # liest .env neben index.js (Vorlage: .env.example)
```

Node.js 24 (läuft auch mit Node 22). Die Tests starten das Backend auf einem freien Port mit temporärer Datenbank und prüfen u. a.:

| Datei | Inhalt |
|---|---|
| `test/unit.test.js` | Tokens, Codes, Validierung, Rangregel, Frame-Umschreibung gegen `docs/test-vectors.json` |
| `test/rest-public.test.js` | öffentliche Endpunkte, helmet, CORS/Origin, DSGVO-HTTPS-Zwang, Rate-Limits |
| `test/registration.test.js` | Einladung einlösen (atomar), Rufnummern, Policy, Einladungen |
| `test/devices.test.js` | Profil, Geräte, Enroll-Code, Kopplungscode, Token-Ablauf |
| `test/radio-ws.test.js` | WebSocket-Auth, Sitzungsersatz, Sitzungslimit, Heartbeat, Gruppen, Schlüssel |
| `test/radio-audio.test.js` | Gruppen-Audio byte-genau gegen die Testvektoren, Mute, rx/tx-Ereignisse, Frame-Limit |
| `test/radio-private.test.js` | Einzelruf byte-genau gegen die Testvektoren, Paar-Schlüssel, Erreichbarkeit |
| `test/radio-http.test.js` | HTTPS-Fallback (Records, Cursor, Puffergrenzen, Leerlauf, eigener Limiter) gemischt mit WebSocket |
| `test/radio-sync.test.js` | Empfangszustand (rx_start/rx_stop bei Beitritt, Mute, Verlassen, Online-Kommen), Rufnummern-/Namensänderung bei offenen Einzelrufen, Verteilung neu erzeugter Paar-Schlüssel |
| `test/admin.test.js` | alle Admin-Endpunkte, Sperren, Löschen, Log-Level |
| `test/dsgvo.test.js` | Cleanup (Sendeprotokoll, Sitzungen, Einladungen, Geräte nach 30 Tagen), Debug-Aufbewahrung |
| `test/security.test.js` | Widerruf (Enroll-Codes, Kopplungen), Sperre/Herabstufung vs. Einladungen, Steuer-Rate-Limit, Limiter-Umgehung, Forwarded-Header nur von Loopback, Cleanup-Zeitplan, Debug-Modus, `install.sh`-Sicherungen mit logrotate |

**Interop-Tests der Clients (optional):** `test/interop/serve.js` startet das echte Backend auf `127.0.0.1` mit freiem Port, temporärer Datenbank und zufälligem Admin-Token, gibt eine JSON-Zeile (`url`, `wsUrl`, `adminToken`, `policyVersion`, `envFile`) aus und beendet sich (samt Aufräumen), sobald stdin geschlossen wird. Es ist kein Teil von `npm test`; die Kotlin- und Swift-Clients nutzen es für ihre End-to-End-Tests (`WATCHPTT_E2E=1`, siehe `android/README.md` und `apple/README.md`).

## 8. Sicherheitshinweise

- Das Backend vertraut `X-Forwarded-Proto`/`X-Forwarded-For` nur, wenn die Verbindung von Loopback (Traefik) kommt (Express `trust proxy` = `loopback`, WebSocket-Upgrade ebenso); Traefik übernimmt keine weitergeleiteten Header von Clients (kein `forwardedHeaders.insecure`). Ein direkt verbundener Client kann weder Loopback noch HTTPS vortäuschen noch seine IP für die Rate-Limits wechseln.
- Rate-Limits: global 200 Anfragen je IP in 15 Minuten, Anmeldung/Kopplung 20. Ausgenommen sind nur Anfragen einer **authentifizierten** HTTPS-Fallback-Sitzung (eigener Limiter, 50/s je Sitzung) und `POST /v1/pairing/poll` einer **bekannten** Kopplung (eigener Limiter, 10 je 10 s je Kopplung); unbekannte Sitzungs-/Kopplungs-IDs und falsche Tokens zählen global.
- Funk-Steuernachrichten (JSON, beide Transporte): je Sitzung 20/s (Burst 40), davon Sendebeginne (`tx_start`) 5/s (Burst 10). Überschuss wird ohne Antwort verworfen; ein `tx_stop` für eine offene Sendung wird nie verworfen. Wer dauerhaft überzieht (200 verworfene Nachrichten in 10 s), wird mit Close `4400` (`rate_limited`) getrennt.
- Widerruf eines Geräts macht auch dessen noch nicht eingelöste Enroll-Codes und von ihm bestätigte, noch nicht abgeholte Kopplungen ungültig. Eine Sperre widerruft die offenen Einladungen des Nutzers; eine Herabstufung widerruft offene Einladungen, die die neue Rolle nicht mehr erstellen darf. Beim Einlösen wird zusätzlich geprüft, dass der Ersteller nicht gesperrt ist und die Rangregel noch erfüllt.
- Die Admin-API (`/admin/*`) ist nur über Loopback oder HTTPS mit `x-admin-token` erreichbar; die CLI nutzt Loopback.
- Audio ist AES-256-GCM-verschlüsselt, die Schlüssel erzeugt aber der Server (KRT-Modell, **keine** Ende-zu-Ende-Verschlüsselung gegenüber dem Betreiber), siehe `docs/PROTOCOL.md` 9.5.
- Traefik ist auf 3.3.3 festgelegt (KRT-Parität). Neuere 3.x-Versionen auf Sicherheitskorrekturen prüfen und ggf. `TRAEFIK_VERSION` samt SHA-256 in `install.sh` anheben.
