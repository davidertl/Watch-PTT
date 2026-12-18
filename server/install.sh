#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Watch-PTT Installation (Debian/Ubuntu) | idempotent, mehrfach ausfuehrbar.
#
# Installiert: Node.js 24 (NodeSource), Traefik 3.3.3 (Let's Encrypt, HTTP->HTTPS),
# systemd-Dienste, fail2ban, logrotate, Admin-User "ops", Dienst-User "watchptt".
# Deployt das Backend aus diesem Repository (server/backend) nach /opt/watch-ptt.
#
# Aufruf (als root):  sudo bash server/install.sh

# Wenn versehentlich mit sh/dash gestartet wurde, in bash neu starten
if [ -z "${BASH_VERSION:-}" ]; then
  exec /usr/bin/env bash "$0" "$@"
fi

set -euo pipefail

# --------------------------------------------------
# Farben & Logging Helper
# --------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
NC='\033[0m'

log_ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
log_info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
log_warn()  { echo -e "${RED}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_input() { echo -e "${CYAN}$*${NC}"; }

# Eingabe mit Standardwert: ask VAR "Frage" "Standard"
ask() {
  local __var="$1" __prompt="$2" __default="${3:-}" __answer=""
  local __shown="$__prompt"
  [ -n "$__default" ] && __shown="$__prompt [$__default]"
  read -r -p "$(echo -e "${CYAN}${__shown}:${NC} ")" __answer || true
  printf -v "$__var" '%s' "${__answer:-$__default}"
}

# Ja/Nein-Frage: ask_yes_no "Frage" "j|n" -> Rueckgabe 0 = ja
ask_yes_no() {
  local __prompt="$1" __default="${2:-n}" __answer=""
  read -r -p "$(echo -e "${CYAN}${__prompt} (j/n, Standard: ${__default}):${NC} ")" __answer || true
  __answer="${__answer:-$__default}"
  [[ "$__answer" =~ ^[jJyY]$ ]]
}

# --------------------------------------------------
# Variablen
# --------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_BACKEND="$SCRIPT_DIR/backend"
SRC_SERVICE_SH="$SCRIPT_DIR/service.sh"
SRC_POLICY="$REPO_ROOT/docs/privacy-policy.md"

ADMIN_USER="ops"
SERVICE_USER="watchptt"
TRAEFIK_USER="traefik"
APP_ROOT="/opt/watch-ptt"
BACKEND_DIR="$APP_ROOT/backend"
DATA_DIR="$BACKEND_DIR/data"
ENV_FILE="$BACKEND_DIR/.env"
CONFIG_DIR="$APP_ROOT/config"
POLICY_FILE="$CONFIG_DIR/privacy-policy.md"
LOG_DIR="$APP_ROOT/logs"
TRAEFIK_LOG_DIR="$LOG_DIR/traefik"
TRAEFIK_DIR="$APP_ROOT/traefik"
NODE_MAJOR="24"
TRAEFIK_VERSION="3.3.3"
# SHA-256 aus traefik_v3.3.3_checksums.txt (GitHub Release traefik/traefik v3.3.3)
TRAEFIK_SHA256_AMD64="c3baab74bf7edf46bdfef87cff7d6b672204d6bc971408be86abc6bf01970462"
TRAEFIK_SHA256_ARM64="620ff2e2624de4aac17f81c3f76236cb350494eddc3931da55716dd3e07cd52a"
SERVICE_NAME="watch-ptt-backend"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
TRAEFIK_SERVICE_FILE="/etc/systemd/system/traefik.service"
LOGROTATE_FILE="/etc/logrotate.d/watch-ptt"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/90-watch-ptt.conf"
FAIL2BAN_JAIL="/etc/fail2ban/jail.d/watch-ptt.local"
CLI_LINK="/usr/local/bin/watch-ptt"
# Sicherungen ueberschriebener Konfigurationsdateien. Bewusst NICHT neben dem
# Original: Drop-in-Verzeichnisse (/etc/logrotate.d, /etc/systemd/system,
# /etc/fail2ban/jail.d, ...) wuerden eine Kopie wie watch-ptt.bak.<ts> als
# zweite Konfiguration einlesen (logrotate: "duplicate log entry", Exit 1).
BACKUP_DIR="${BACKUP_DIR:-/var/backups/watch-ptt}"

# --------------------------------------------------
# Helper
# --------------------------------------------------

# Wert aus einer .env-Datei lesen (letzte Zuweisung, ohne Anfuehrungszeichen)
env_get() {
  local key="$1" file="${2:-$ENV_FILE}" val=""
  [ -f "$file" ] || { printf ''; return 0; }
  val="$(grep -E "^${key}=" "$file" 2>/dev/null | tail -n1 | cut -d= -f2- || true)"
  val="${val%\"}"; val="${val#\"}"
  val="${val%\'}"; val="${val#\'}"
  printf '%s' "$val"
}

# Schluessel in .env setzen oder anhaengen
env_set() {
  local key="$1" value="$2" file="${3:-$ENV_FILE}"
  if grep -qE "^${key}=" "$file"; then
    local tmp
    tmp="$(mktemp)"
    awk -v k="$key" -v v="$value" 'BEGIN{FS=OFS="="} $1==k {print k "=" v; next} {print}' "$file" > "$tmp"
    cat "$tmp" > "$file"
    rm -f "$tmp"
  else
    printf '%s=%s\n' "$key" "$value" >> "$file"
  fi
}

# Name der Sicherung einer Datei in BACKUP_DIR: Pfad ohne fuehrenden "/",
# "/" -> "_" (z. B. etc_logrotate.d_watch-ptt.20261218-120000)
backup_name() {
  local path="${1#/}"
  printf '%s' "${path//\//_}"
}

# Datei schreiben; bei Aenderung Backup in BACKUP_DIR anlegen (Inhalt via stdin)
write_file_backup() {
  local path="$1" tmp ts backup
  tmp="$(mktemp)"
  cat > "$tmp"
  mkdir -p "$(dirname "$path")"
  if [ -f "$path" ]; then
    if cmp -s "$tmp" "$path"; then
      log_ok "Unveraendert: $path"
      rm -f "$tmp"
      return 0
    fi
    ts="$(date +%Y%m%d-%H%M%S)"
    install -d -m 0700 "$BACKUP_DIR"
    backup="$BACKUP_DIR/$(backup_name "$path").$ts"
    cp -a "$path" "$backup"
    cat "$tmp" > "$path"
    log_ok "Aktualisiert: $path (Backup: $backup)"
  else
    cat "$tmp" > "$path"
    log_ok "Erstellt: $path"
  fi
  rm -f "$tmp"
}

# Sicherungen frueherer Laeufe (<datei>.bak.<ts> neben dem Original) aus den
# Drop-in-Verzeichnissen nach BACKUP_DIR verschieben
migrate_old_backups() {
  local f old moved=0
  for f in "$LOGROTATE_FILE" "$FAIL2BAN_JAIL" "$SERVICE_FILE" "$TRAEFIK_SERVICE_FILE" "$JOURNALD_DROPIN" \
           "$TRAEFIK_DIR/traefik.yml" "$TRAEFIK_DIR/routes.yml"; do
    for old in "$f".bak.*; do
      [ -f "$old" ] || continue
      install -d -m 0700 "$BACKUP_DIR"
      mv -f "$old" "$BACKUP_DIR/$(backup_name "$f").${old##*.bak.}"
      moved=$((moved + 1))
    done
  done
  if [ "$moved" -gt 0 ]; then
    log_ok "$moved alte Sicherung(en) nach $BACKUP_DIR verschoben"
  fi
  return 0
}

valid_domain() {
  [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]
}

valid_email() {
  [[ "$1" =~ ^[^[:space:]@\"\'\`\$]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$ ]]
}

port_in_use_by_other() {
  # $1 = Port; true, wenn ein anderer Prozess als traefik lauscht
  local port="$1" listeners others
  listeners="$(ss -H -lntp "( sport = :$port )" 2>/dev/null || true)"
  others="$(grep -v '"traefik"' <<< "$listeners" || true)"
  [ -n "$others" ]
}

VERSION_TEXT="unbekannt"

echo -e "${GREEN}=== Watch-PTT Installation ===${NC}"

# ==========================================================
# Vorbedingungen
# ==========================================================
if [ "$(id -u)" -ne 0 ]; then
  log_error "Bitte als root ausfuehren: sudo bash $0"
  exit 1
fi

for f in "$SRC_BACKEND/package.json" "$SRC_BACKEND/package-lock.json" "$SRC_BACKEND/index.js" "$SRC_BACKEND/src/app.js" "$SRC_SERVICE_SH" "$SRC_POLICY"; do
  if [ ! -f "$f" ]; then
    log_error "Repository unvollstaendig: $f fehlt. install.sh muss aus einem vollstaendigen Checkout gestartet werden."
    exit 1
  fi
done

if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  if [[ "${ID:-}" != "debian" && "${ID:-}" != "ubuntu" && "${ID_LIKE:-}" != *debian* ]]; then
    log_warn "Nicht getestetes System: ${PRETTY_NAME:-unbekannt} (unterstuetzt: Debian/Ubuntu)"
    ask_yes_no "Trotzdem fortfahren?" "n" || exit 1
  else
    log_ok "System: ${PRETTY_NAME:-$ID}"
  fi
fi

VERSION_TEXT="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$SRC_BACKEND/package.json" | head -n1)"
VERSION_TEXT="${VERSION_TEXT:-1.0.0}"
log_info "Backend-Version aus dem Repository: $VERSION_TEXT"

# ==========================================================
# [1/11] Pakete
# ==========================================================
log_info "[1/11] Installiere Basis-Pakete"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q sudo curl wget ca-certificates gnupg openssl jq rsync \
  fail2ban python3 python3-systemd build-essential logrotate iproute2 >/dev/null
log_ok "Basis-Pakete installiert (curl, jq, rsync, fail2ban, build-essential, ...)"

# ==========================================================
# [2/11] Benutzer
# ==========================================================
log_info "[2/11] Benutzer anlegen"
if getent passwd "$ADMIN_USER" >/dev/null; then
  log_ok "Admin-User $ADMIN_USER existiert bereits"
else
  useradd --create-home --shell /bin/bash "$ADMIN_USER"
  log_ok "Admin-User $ADMIN_USER erstellt (Login nur per SSH-Key oder 'passwd $ADMIN_USER')"
fi
usermod -aG sudo "$ADMIN_USER"
log_ok "User $ADMIN_USER ist in der Gruppe sudo"

for u in "$SERVICE_USER" "$TRAEFIK_USER"; do
  if getent passwd "$u" >/dev/null; then
    log_ok "Dienst-User $u existiert bereits"
  else
    useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$u"
    log_ok "Dienst-User $u erstellt (ohne Login)"
  fi
done

# Sicherungen frueherer Versionen dieses Skripts aus den Drop-in-Verzeichnissen holen
migrate_old_backups

# ==========================================================
# [3/11] fail2ban
# ==========================================================
log_info "[3/11] Konfiguriere fail2ban"
F2B_BACKEND="auto"
if [ ! -f /var/log/auth.log ]; then
  # Neuere Debian-Systeme protokollieren nur noch ins Journal
  F2B_BACKEND="systemd"
fi
write_file_backup "$FAIL2BAN_JAIL" <<EOF
# Watch-PTT (install.sh) | SSH-Schutz
[sshd]
enabled = true
backend = ${F2B_BACKEND}
maxretry = 5
findtime = 10m
bantime = 1h
EOF
systemctl enable fail2ban >/dev/null 2>&1 || true
if systemctl restart fail2ban >/dev/null 2>&1; then
  log_ok "fail2ban laeuft (Jail sshd, Backend: ${F2B_BACKEND})"
else
  log_warn "fail2ban konnte nicht gestartet werden: journalctl -u fail2ban --no-pager -n 50"
fi

# ==========================================================
# [4/11] Node.js 24
# ==========================================================
log_info "[4/11] Node.js ${NODE_MAJOR}"
CURRENT_NODE_MAJOR=""
if command -v node >/dev/null 2>&1; then
  CURRENT_NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || true)"
fi
if [ "$CURRENT_NODE_MAJOR" = "$NODE_MAJOR" ]; then
  log_ok "Node.js bereits installiert: $(node -v) | npm: $(npm -v)"
else
  NODESOURCE_SETUP="$(mktemp)"
  curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" -o "$NODESOURCE_SETUP"
  bash "$NODESOURCE_SETUP" >/dev/null
  rm -f "$NODESOURCE_SETUP"
  apt-get install -y -q nodejs >/dev/null
  log_ok "Node.js installiert: $(node -v) | npm: $(npm -v)"
fi
NODE_BIN="$(command -v node)"

# ==========================================================
# [5/11] Traefik
# ==========================================================
log_info "[5/11] Traefik ${TRAEFIK_VERSION}"
INSTALLED_TRAEFIK=""
if [ -x /usr/local/bin/traefik ]; then
  INSTALLED_TRAEFIK="$(/usr/local/bin/traefik version 2>/dev/null | awk '/^Version:/{print $2}' || true)"
fi
if [ "$INSTALLED_TRAEFIK" = "$TRAEFIK_VERSION" ]; then
  log_ok "Traefik ${TRAEFIK_VERSION} bereits installiert"
else
  case "$(dpkg --print-architecture)" in
    amd64) TRAEFIK_ARCH="amd64"; TRAEFIK_SHA256="$TRAEFIK_SHA256_AMD64" ;;
    arm64) TRAEFIK_ARCH="arm64"; TRAEFIK_SHA256="$TRAEFIK_SHA256_ARM64" ;;
    *) log_error "Nicht unterstuetzte Architektur: $(dpkg --print-architecture)"; exit 1 ;;
  esac
  TRAEFIK_TAR="traefik_v${TRAEFIK_VERSION}_linux_${TRAEFIK_ARCH}.tar.gz"
  TMP_DL="$(mktemp -d)"
  curl -fsSL "https://github.com/traefik/traefik/releases/download/v${TRAEFIK_VERSION}/${TRAEFIK_TAR}" -o "$TMP_DL/$TRAEFIK_TAR"
  if ! echo "${TRAEFIK_SHA256}  $TMP_DL/$TRAEFIK_TAR" | sha256sum -c --status; then
    rm -rf "$TMP_DL"
    log_error "Pruefsumme von $TRAEFIK_TAR stimmt nicht – Abbruch"
    exit 1
  fi
  tar -xzf "$TMP_DL/$TRAEFIK_TAR" -C "$TMP_DL" traefik
  install -m 0755 -o root -g root "$TMP_DL/traefik" /usr/local/bin/traefik
  rm -rf "$TMP_DL"
  if [ -n "$INSTALLED_TRAEFIK" ]; then
    log_ok "Traefik von ${INSTALLED_TRAEFIK} auf ${TRAEFIK_VERSION} umgestellt (SHA-256 geprueft)"
  else
    log_ok "Traefik ${TRAEFIK_VERSION} installiert (SHA-256 geprueft)"
  fi
fi

# ==========================================================
# [6/11] Verzeichnisse
# ==========================================================
log_info "[6/11] Lege Verzeichnisse an: $APP_ROOT"
install -d -m 0755 -o root -g root "$APP_ROOT"
install -d -m 0750 -o "$ADMIN_USER" -g "$SERVICE_USER" "$BACKEND_DIR"
install -d -m 0700 -o "$SERVICE_USER" -g "$SERVICE_USER" "$DATA_DIR"
install -d -m 0750 -o root -g "$SERVICE_USER" "$CONFIG_DIR"
install -d -m 0755 -o root -g root "$LOG_DIR"
install -d -m 0750 -o "$TRAEFIK_USER" -g "$TRAEFIK_USER" "$TRAEFIK_LOG_DIR"
install -d -m 0750 -o "$TRAEFIK_USER" -g "$TRAEFIK_USER" "$TRAEFIK_DIR"
log_ok "Struktur: backend/ (Code), backend/data/ (SQLite), config/, logs/, traefik/"

# ==========================================================
# [7/11] .env
# ==========================================================
log_info "[7/11] Konfiguriere .env"
EXISTING_DOMAIN="$(env_get DOMAIN)"
DOMAIN="$EXISTING_DOMAIN"
CREATE_ENV="y"
if [ -f "$ENV_FILE" ]; then
  log_input ""
  log_input "Eine .env existiert bereits: $ENV_FILE"
  if ! ask_yes_no ".env aktualisieren?" "n"; then
    CREATE_ENV="n"
    log_ok ".env beibehalten"
  fi
fi

if [ "$CREATE_ENV" = "y" ]; then
  log_input ""
  log_input "=== Server-Konfiguration ==="
  log_input "Die Domain muss per DNS (A/AAAA) auf diesen Server zeigen (Let's Encrypt)."
  log_input "Leer lassen = kein TLS (nur fuer Tests; die Apps verlangen HTTPS)."
  while true; do
    ask DOMAIN "Domain (z.B. ptt.example.com)" "$EXISTING_DOMAIN"
    if [ -z "$DOMAIN" ] || valid_domain "$DOMAIN"; then break; fi
    log_warn "Ungueltige Domain: $DOMAIN"
  done

  DEFAULT_BITRATE="$(env_get OPUS_BITRATE)"
  while true; do
    ask OPUS_BITRATE "Opus-Bitrate in bit/s (6000-510000)" "${DEFAULT_BITRATE:-32000}"
    if [[ "$OPUS_BITRATE" =~ ^[0-9]+$ ]] && [ "$OPUS_BITRATE" -ge 6000 ] && [ "$OPUS_BITRATE" -le 510000 ]; then break; fi
    log_warn "Ungueltige Bitrate: $OPUS_BITRATE"
  done

  DEFAULT_POLICY_VERSION="$(env_get POLICY_VERSION)"
  log_input "Die Version der Datenschutzerklaerung: wird sie erhoeht, muessen alle Nutzer neu zustimmen."
  while true; do
    ask POLICY_VERSION "POLICY_VERSION" "${DEFAULT_POLICY_VERSION:-1.0}"
    if [[ "$POLICY_VERSION" =~ ^[A-Za-z0-9._-]{1,32}$ ]]; then break; fi
    log_warn "Ungueltige Version (erlaubt: Buchstaben, Ziffern, . _ -, max. 32 Zeichen)"
  done

  TOKEN_SECRET="$(env_get TOKEN_SECRET)"
  if [ -n "$TOKEN_SECRET" ]; then
    log_ok "TOKEN_SECRET beibehalten"
  else
    TOKEN_SECRET="$(openssl rand -hex 32)"
    log_ok "TOKEN_SECRET automatisch erzeugt"
  fi
  ADMIN_TOKEN="$(env_get ADMIN_TOKEN)"
  if [ -n "$ADMIN_TOKEN" ]; then
    log_ok "ADMIN_TOKEN beibehalten"
  else
    ADMIN_TOKEN="$(openssl rand -hex 32)"
    log_ok "ADMIN_TOKEN automatisch erzeugt"
  fi

  BIND_PORT="$(env_get BIND_PORT)"; BIND_PORT="${BIND_PORT:-3000}"
  DSGVO_ENABLED="$(env_get DSGVO_ENABLED)"; DSGVO_ENABLED="${DSGVO_ENABLED:-true}"
  DEBUG_MODE="$(env_get DEBUG_MODE)"; DEBUG_MODE="${DEBUG_MODE:-false}"
  LOG_LEVEL="$(env_get LOG_LEVEL)"; LOG_LEVEL="${LOG_LEVEL:-minimalLOG}"
  RL_GLOBAL="$(env_get RATE_LIMIT_GLOBAL_MAX)"
  RL_AUTH="$(env_get RATE_LIMIT_AUTH_MAX)"

  [ -f "$ENV_FILE" ] && cp -a "$ENV_FILE" "$ENV_FILE.bak.$(date +%Y%m%d-%H%M%S)"
  umask 077
  cat > "$ENV_FILE" <<ENVEOF
# Watch-PTT Backend | erzeugt von install.sh am $(date -Iseconds)
# ACHTUNG: enthaelt Geheimnisse. Nicht ins Repository committen, nicht weitergeben.

# Sicherheit (automatisch erzeugt)
TOKEN_SECRET=${TOKEN_SECRET}
ADMIN_TOKEN=${ADMIN_TOKEN}

# Pfade
DB_PATH=${DATA_DIR}/watch-ptt.db
POLICY_FILE=${POLICY_FILE}

# Server (nur Loopback, TLS terminiert Traefik)
BIND_HOST=127.0.0.1
BIND_PORT=${BIND_PORT}
DOMAIN=${DOMAIN}

# Funktionen
DSGVO_ENABLED=${DSGVO_ENABLED}
DEBUG_MODE=${DEBUG_MODE}
POLICY_VERSION=${POLICY_VERSION}
OPUS_BITRATE=${OPUS_BITRATE}
APP_VERSION=${VERSION_TEXT}

# Logging: minimalLOG | debugLOG | attackLOG
LOG_LEVEL=${LOG_LEVEL}
ENVEOF
  [ -n "$RL_GLOBAL" ] && printf 'RATE_LIMIT_GLOBAL_MAX=%s\n' "$RL_GLOBAL" >> "$ENV_FILE"
  [ -n "$RL_AUTH" ] && printf 'RATE_LIMIT_AUTH_MAX=%s\n' "$RL_AUTH" >> "$ENV_FILE"
  umask 022
  log_ok ".env geschrieben: $ENV_FILE"
else
  env_set APP_VERSION "$VERSION_TEXT"
fi
chown root:"$SERVICE_USER" "$ENV_FILE"
chmod 0640 "$ENV_FILE"
BIND_PORT="$(env_get BIND_PORT)"; BIND_PORT="${BIND_PORT:-3000}"
DOMAIN="$(env_get DOMAIN)"
log_ok ".env Rechte: root:${SERVICE_USER} 0640"

# ==========================================================
# [8/11] Datenschutzerklaerung
# ==========================================================
log_info "[8/11] Datenschutzerklaerung"
if [ ! -f "$POLICY_FILE" ]; then
  install -m 0640 -o root -g "$SERVICE_USER" "$SRC_POLICY" "$POLICY_FILE"
  log_ok "Datenschutzerklaerung kopiert: $POLICY_FILE"
elif cmp -s "$SRC_POLICY" "$POLICY_FILE"; then
  log_ok "Datenschutzerklaerung unveraendert: $POLICY_FILE"
else
  log_warn "Die Datenschutzerklaerung auf dem Server weicht von docs/privacy-policy.md ab."
  if ask_yes_no "Mit der Repository-Fassung ueberschreiben (Backup wird angelegt)?" "n"; then
    cp -a "$POLICY_FILE" "$POLICY_FILE.bak.$(date +%Y%m%d-%H%M%S)"
    install -m 0640 -o root -g "$SERVICE_USER" "$SRC_POLICY" "$POLICY_FILE"
    log_ok "Datenschutzerklaerung ersetzt"
    log_warn "Bei inhaltlichen Aenderungen POLICY_VERSION erhoehen (service.sh, Menuepunkt 26)."
  else
    log_ok "Server-Fassung beibehalten"
  fi
fi
chown root:"$SERVICE_USER" "$POLICY_FILE"
chmod 0640 "$POLICY_FILE"

# ==========================================================
# [9/11] Backend deployen
# ==========================================================
log_info "[9/11] Deploye Backend aus $SRC_BACKEND"
rsync -rlt --delete \
  --exclude '/node_modules/' \
  --exclude '/data/' \
  --exclude '/.env' \
  --exclude '/.env.bak.*' \
  --exclude '/test/' \
  "$SRC_BACKEND/" "$BACKEND_DIR/"
chown -R "$ADMIN_USER":"$SERVICE_USER" "$BACKEND_DIR"
chown -R "$SERVICE_USER":"$SERVICE_USER" "$DATA_DIR"
chown root:"$SERVICE_USER" "$ENV_FILE"
log_ok "Quellcode synchronisiert"

log_info "npm ci --omit=dev (kann beim ersten Mal einige Minuten dauern)"
if ! (cd "$BACKEND_DIR" && sudo -u "$ADMIN_USER" -H npm ci --omit=dev --no-audit --no-fund --loglevel=error); then
  log_error "npm ci fehlgeschlagen"
  exit 1
fi
log_ok "Abhaengigkeiten installiert (exakt nach package-lock.json)"

# Rechte: Code nur lesbar fuer den Dienst, Daten nur fuer den Dienst
chown -R "$ADMIN_USER":"$SERVICE_USER" "$BACKEND_DIR"
chown -R "$SERVICE_USER":"$SERVICE_USER" "$DATA_DIR"
chown root:"$SERVICE_USER" "$ENV_FILE"
find "$BACKEND_DIR" -path "$DATA_DIR" -prune -o -type d -exec chmod 0750 {} +
find "$BACKEND_DIR" -path "$DATA_DIR" -prune -o -type f ! -name '.env' -exec chmod g+r,g-w,o-rwx {} +
chmod 0700 "$DATA_DIR"
chmod 0640 "$ENV_FILE"
# Backups der .env (enthalten Geheimnisse) nur fuer root
find "$BACKEND_DIR" -maxdepth 1 -type f -name '.env.bak.*' -exec chown root:root {} + -exec chmod 0600 {} +

if ! (cd "$BACKEND_DIR" && sudo -u "$SERVICE_USER" "$NODE_BIN" -e "require('$BACKEND_DIR/node_modules/better-sqlite3')(':memory:').close()" 2>/dev/null); then
  log_error "better-sqlite3 laesst sich nicht laden (native Erweiterung). Ausgabe:"
  (cd "$BACKEND_DIR" && sudo -u "$SERVICE_USER" "$NODE_BIN" -e "require('$BACKEND_DIR/node_modules/better-sqlite3')(':memory:')") || true
  exit 1
fi
log_ok "better-sqlite3 geladen"

install -m 0750 -o root -g root "$SRC_SERVICE_SH" "$APP_ROOT/service.sh"
ln -sfn "$APP_ROOT/service.sh" "$CLI_LINK"
log_ok "Admin-CLI: $APP_ROOT/service.sh (Kurzform: sudo watch-ptt)"

# ==========================================================
# [10/11] systemd, logrotate, Journal
# ==========================================================
log_info "[10/11] systemd-Dienst $SERVICE_NAME"
write_file_backup "$SERVICE_FILE" <<EOF
[Unit]
Description=Watch-PTT Backend (${VERSION_TEXT})
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${BACKEND_DIR}
ExecStart=${NODE_BIN} index.js
Environment=NODE_ENV=production
Restart=always
RestartSec=3
TimeoutStopSec=15
LimitNOFILE=65536
UMask=0077

# Haertung
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectControlGroups=true
ProtectClock=true
ProtectHostname=true
RestrictSUIDSGID=true
RestrictNamespaces=true
RestrictRealtime=true
LockPersonality=true
CapabilityBoundingSet=
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
ReadWritePaths=${DATA_DIR}

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
log_ok "Dienst aktiviert"

write_file_backup "$LOGROTATE_FILE" <<EOF
# Watch-PTT (install.sh) | Traefik-Logs 7 Tage aufbewahren
# Traefik oeffnet seine Logdateien bei SIGUSR1 neu (Traefik-Doku "Log Rotation").
${TRAEFIK_LOG_DIR}/*.log {
  daily
  rotate 7
  missingok
  notifempty
  compress
  delaycompress
  postrotate
    systemctl kill -s USR1 traefik.service >/dev/null 2>&1 || true
  endscript
}
EOF

log_input ""
log_input "Das Backend schreibt seine Logs ins systemd-Journal. Fuer die DSGVO-Aufbewahrung"
log_input "kann das Journal des Systems auf 7 Tage begrenzt werden (gilt fuer ALLE Dienste)."
if [ -f "$JOURNALD_DROPIN" ]; then
  log_ok "Journal-Begrenzung bereits eingerichtet: $JOURNALD_DROPIN"
elif ask_yes_no "Journal auf 7 Tage begrenzen?" "j"; then
  write_file_backup "$JOURNALD_DROPIN" <<'EOF'
# Watch-PTT (install.sh) | Logs nach 7 Tagen loeschen (Datenschutzerklaerung)
[Journal]
MaxRetentionSec=7day
EOF
  systemctl restart systemd-journald || true
  log_ok "Journal-Aufbewahrung: 7 Tage"
else
  log_warn "Journal-Aufbewahrung unveraendert – Datenschutzerklaerung ggf. anpassen"
fi

# ==========================================================
# [11/11] Traefik
# ==========================================================
log_info "[11/11] Traefik Reverse Proxy"
if [ -n "$DOMAIN" ]; then
  for p in 80 443; do
    if port_in_use_by_other "$p"; then
      log_warn "Port $p wird bereits von einem anderen Prozess belegt (z.B. nginx/apache). Traefik kann dann nicht starten."
    fi
  done
  EXISTING_EMAIL=""
  if [ -f "$TRAEFIK_DIR/traefik.yml" ]; then
    EXISTING_EMAIL="$(sed -n 's/^[[:space:]]*email:[[:space:]]*"\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' "$TRAEFIK_DIR/traefik.yml" | head -n1)"
  fi
  while true; do
    ask ACME_EMAIL "E-Mail fuer Let's Encrypt" "${EXISTING_EMAIL:-admin@${DOMAIN}}"
    if valid_email "$ACME_EMAIL"; then break; fi
    log_warn "Ungueltige E-Mail-Adresse"
  done

  write_file_backup "$TRAEFIK_DIR/traefik.yml" <<EOF
# Traefik statische Konfiguration fuer Watch-PTT | erzeugt von install.sh

api:
  dashboard: false

global:
  checkNewVersion: false
  sendAnonymousUsage: false

log:
  level: WARN
  filePath: "${TRAEFIK_LOG_DIR}/traefik.log"

# Zugriffsprotokoll (IP, Zeit, Pfad, Status) | 7 Tage (logrotate), siehe Datenschutzerklaerung
accessLog:
  filePath: "${TRAEFIK_LOG_DIR}/access.log"
  bufferingSize: 100

entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
          permanent: true
  websecure:
    address: ":443"
    # Traefik 3 beendet Verbindungen sonst nach 60 s (readTimeout), auch Funk-WebSockets.
    # Der Funk haelt WebSockets dauerhaft offen; der Server prueft selbst per Heartbeat (60 s).
    transport:
      respondingTimeouts:
        readTimeout: 0
    http:
      tls:
        certResolver: letsencrypt

certificatesResolvers:
  letsencrypt:
    acme:
      email: "${ACME_EMAIL}"
      storage: "${TRAEFIK_DIR}/acme.json"
      httpChallenge:
        entryPoint: web

providers:
  file:
    filename: "${TRAEFIK_DIR}/routes.yml"
    watch: true
EOF

  write_file_backup "$TRAEFIK_DIR/routes.yml" <<EOF
# Traefik dynamische Konfiguration fuer Watch-PTT | erzeugt von install.sh

http:
  routers:
    watch-ptt:
      rule: "Host(\`${DOMAIN}\`)"
      entryPoints:
        - websecure
      service: backend
      tls:
        certResolver: letsencrypt
      middlewares:
        - set-proto-https

    watch-ptt-http:
      rule: "Host(\`${DOMAIN}\`)"
      entryPoints:
        - web
      service: backend
      middlewares:
        - redirect-to-https

  middlewares:
    redirect-to-https:
      redirectScheme:
        scheme: https
        permanent: true
    # Setzt X-Forwarded-Proto fuer alle Anfragen ueber 443, auch fuer den
    # WebSocket-Upgrade (/v1/radio). Das Backend vertraut dem Header nur von Loopback.
    set-proto-https:
      headers:
        customRequestHeaders:
          X-Forwarded-Proto: "https"

  services:
    backend:
      loadBalancer:
        servers:
          - url: "http://127.0.0.1:${BIND_PORT}"
EOF

  if [ ! -f "$TRAEFIK_DIR/acme.json" ]; then
    echo '{}' > "$TRAEFIK_DIR/acme.json"
  fi
  chown -R "$TRAEFIK_USER":"$TRAEFIK_USER" "$TRAEFIK_DIR" "$TRAEFIK_LOG_DIR"
  chmod 0600 "$TRAEFIK_DIR/acme.json"
  chmod 0640 "$TRAEFIK_DIR/traefik.yml" "$TRAEFIK_DIR/routes.yml"

  write_file_backup "$TRAEFIK_SERVICE_FILE" <<EOF
[Unit]
Description=Traefik Reverse Proxy (Watch-PTT)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${TRAEFIK_USER}
Group=${TRAEFIK_USER}
ExecStart=/usr/local/bin/traefik --configFile=${TRAEFIK_DIR}/traefik.yml
Restart=always
RestartSec=5
LimitNOFILE=65536

# Haertung: nur Ports 80/443 binden, Schreibrechte nur fuer Zertifikate und Logs
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
ReadWritePaths=${TRAEFIK_DIR}
ReadWritePaths=${TRAEFIK_LOG_DIR}

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable traefik >/dev/null 2>&1 || true
  log_ok "Traefik konfiguriert fuer https://${DOMAIN} (Let's Encrypt, HTTP->HTTPS)"
else
  log_warn "Keine Domain: Traefik/TLS wird nicht eingerichtet."
  log_warn "Ohne HTTPS lehnt das Backend im DSGVO-Modus alle externen Anfragen ab (nur lokal nutzbar)."
fi

# ==========================================================
# Start & Pruefung
# ==========================================================
log_info "Starte $SERVICE_NAME"
systemctl restart "$SERVICE_NAME"
HEALTH_OK="n"
for _ in $(seq 1 20); do
  if curl -sf "http://127.0.0.1:${BIND_PORT}/health" >/dev/null 2>&1; then
    HEALTH_OK="y"
    break
  fi
  sleep 1
done
if [ "$HEALTH_OK" = "y" ]; then
  log_ok "Backend Healthcheck OK (http://127.0.0.1:${BIND_PORT}/health)"
else
  log_error "Backend antwortet nicht. Logs: journalctl -u $SERVICE_NAME --no-pager -n 50"
  systemctl status "$SERVICE_NAME" --no-pager || true
fi

if [ -n "$DOMAIN" ] && [ -f "$TRAEFIK_SERVICE_FILE" ]; then
  log_info "Starte Traefik"
  systemctl restart traefik
  sleep 2
  if systemctl is-active --quiet traefik; then
    log_ok "Traefik laeuft | Zertifikat wird automatisch per Let's Encrypt bezogen"
  else
    log_warn "Traefik konnte nicht gestartet werden"
    systemctl status traefik --no-pager || true
  fi
fi

echo ""
log_ok "Installation abgeschlossen | Watch-PTT ${VERSION_TEXT}"
echo ""
log_info "Naechste Schritte:"
if [ -n "$DOMAIN" ]; then
  log_info "  1. Pruefen:            curl https://${DOMAIN}/health"
  log_info "  2. Server-URL der Apps: https://${DOMAIN}"
else
  log_info "  1. Domain einrichten:  sudo watch-ptt (Menuepunkt 63) oder install.sh erneut starten"
fi
log_info "  3. Ersten Admin-Code:  sudo watch-ptt bootstrap-admin"
log_info "  4. Verwaltung:         sudo watch-ptt   (interaktives Menue)"
log_info "  Firewall: eingehend TCP 80 und 443 freigeben (Let's Encrypt + Apps)."
