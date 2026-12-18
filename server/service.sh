#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Watch-PTT Service-Verwaltung & Admin-Werkzeuge
# Aufruf: sudo bash service.sh [start|stop|restart|status|logs|health|bootstrap-admin|menu]
# Nach install.sh auch als: sudo watch-ptt [...]

# Wenn versehentlich mit sh/dash gestartet wurde, in bash neu starten
if [ -z "${BASH_VERSION:-}" ]; then
  exec /usr/bin/env bash "$0" "$@"
fi

set -uo pipefail

# --------------------------------------------------
# Farben & Logging Helper
# --------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

log_ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
log_info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
log_warn()  { echo -e "${RED}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_input() { echo -e "${CYAN}$*${NC}"; }

# --------------------------------------------------
# Variablen (WPTT_* nur fuer Tests/abweichende Installationen)
# --------------------------------------------------
SERVICE_NAME="watch-ptt-backend"
APP_ROOT="${WPTT_APP_ROOT:-/opt/watch-ptt}"
ENV_FILE="${WPTT_ENV_FILE:-$APP_ROOT/backend/.env}"
POLICY_FILE_DEFAULT="$APP_ROOT/config/privacy-policy.md"
TRAEFIK_SERVICE="traefik"
TRAEFIK_DIR="$APP_ROOT/traefik"
TRAEFIK_LOG_DIR="$APP_ROOT/logs/traefik"

API_STATUS=""
API_BODY=""

# --------------------------------------------------
# Helper
# --------------------------------------------------
need_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    log_error "Benoetigtes Programm fehlt: $1 (apt-get install $1)"
    exit 1
  fi
}

ask() {
  local __var="$1" __prompt="$2" __default="${3:-}" __answer=""
  local __shown="$__prompt"
  [ -n "$__default" ] && __shown="$__prompt [$__default]"
  read -r -p "$(echo -e "${CYAN}${__shown}:${NC} ")" __answer || true
  printf -v "$__var" '%s' "${__answer:-$__default}"
}

ask_yes_no() {
  local __prompt="$1" __default="${2:-n}" __answer=""
  read -r -p "$(echo -e "${CYAN}${__prompt} (j/n, Standard: ${__default}):${NC} ")" __answer || true
  __answer="${__answer:-$__default}"
  [[ "$__answer" =~ ^[jJyY]$ ]]
}

env_get() {
  local key="$1" val=""
  [ -r "$ENV_FILE" ] || { printf ''; return 0; }
  val="$(grep -E "^${key}=" "$ENV_FILE" 2>/dev/null | tail -n1 | cut -d= -f2- || true)"
  val="${val%\"}"; val="${val#\"}"
  val="${val%\'}"; val="${val#\'}"
  printf '%s' "$val"
}

env_set() {
  local key="$1" value="$2" tmp
  if [ ! -w "$ENV_FILE" ]; then
    log_error "$ENV_FILE ist nicht beschreibbar (sudo?)"
    return 1
  fi
  if grep -qE "^${key}=" "$ENV_FILE"; then
    tmp="$(mktemp)"
    awk -v k="$key" -v v="$value" 'BEGIN{FS=OFS="="} $1==k {print k "=" v; next} {print}' "$ENV_FILE" > "$tmp"
    cat "$tmp" > "$ENV_FILE"
    rm -f "$tmp"
  else
    printf '%s=%s\n' "$key" "$value" >> "$ENV_FILE"
  fi
}

base_url() {
  local host port
  host="$(env_get BIND_HOST)"
  port="$(env_get BIND_PORT)"
  case "$host" in
    ""|0.0.0.0|127.0.0.1|localhost) host="127.0.0.1" ;;
    ::|::1) host="[::1]" ;;
  esac
  printf 'http://%s:%s' "$host" "${port:-3000}"
}

get_admin_token() {
  env_get ADMIN_TOKEN
}

require_env() {
  if [ ! -r "$ENV_FILE" ]; then
    log_error "$ENV_FILE nicht lesbar. Bitte mit sudo ausfuehren."
    return 1
  fi
  if [ -z "$(get_admin_token)" ]; then
    log_error "ADMIN_TOKEN fehlt in $ENV_FILE"
    return 1
  fi
}

# api METHOD PFAD [JSON]  -> API_STATUS, API_BODY; Rueckgabe 0 bei HTTP 200.
# Der Admin-Token wird ueber stdin (curl -K -) uebergeben, nicht in der Prozessliste.
api() {
  local method="$1" path="$2" body="${3:-}" token out
  API_STATUS="000"
  API_BODY=""
  require_env || return 1
  token="$(get_admin_token)"
  local args=(-sS -X "$method" --max-time 30 -w '\n%{http_code}' -K -)
  if [ -n "$body" ]; then
    args+=(-H 'content-type: application/json' --data-binary "$body")
  fi
  out="$(printf 'header = "x-admin-token: %s"\n' "$token" | curl "${args[@]}" "$(base_url)${path}" 2>/dev/null)" || true
  API_STATUS="$(printf '%s' "$out" | tail -n1)"
  API_BODY="$(printf '%s' "$out" | sed '$d')"
  [ "$API_STATUS" = "200" ]
}

# Fehlermeldung des Backends ausgeben
api_fail() {
  local what="$1" msg=""
  if [ "$API_STATUS" = "000" ] || [ -z "$API_STATUS" ]; then
    log_error "$what: Backend nicht erreichbar ($(base_url)). Laeuft der Dienst? (Menuepunkt 4)"
    return
  fi
  msg="$(printf '%s' "$API_BODY" | jq -r '[.error, .message] | map(select(. != null)) | join(": ")' 2>/dev/null || true)"
  log_error "$what fehlgeschlagen (HTTP $API_STATUS): ${msg:-$API_BODY}"
}

# Datum aus Millisekunden (jq-Filter)
JQ_DATE='def d: if . == null then "-" else (. / 1000 | floor | localtime | strftime("%d.%m.%Y %H:%M")) end;'

valid_number() {
  [[ "$1" =~ ^[1-9][0-9]{2}$ ]]
}

ask_number() {
  # ask_number VAR "Frage" [Standard]
  local __v="$1" __p="$2" __d="${3:-}" __n=""
  ask __n "$__p" "$__d"
  if ! valid_number "$__n"; then
    log_error "Ungueltige Nummer: '$__n' (3 Ziffern, 100-999)"
    return 1
  fi
  printf -v "$__v" '%s' "$__n"
}

# Nutzer per Rufnummer suchen -> FOUND_ID, FOUND_NAME, FOUND_ROLE
find_user_by_number() {
  local number="$1"
  FOUND_ID=""; FOUND_NAME=""; FOUND_ROLE=""
  if ! api GET /admin/users; then
    api_fail "Nutzerliste"
    return 1
  fi
  local row
  row="$(printf '%s' "$API_BODY" | jq -r --argjson n "$number" '.data.users[] | select(.callNumber == $n) | [.id, .displayName, .role] | @tsv' | head -n1)"
  if [ -z "$row" ]; then
    log_error "Keine Rufnummer $number gefunden"
    return 1
  fi
  IFS=$'\t' read -r FOUND_ID FOUND_NAME FOUND_ROLE <<< "$row"
}

restart_hint_or_restart() {
  if ask_yes_no "Backend jetzt neu starten?" "j"; then
    do_restart
  else
    log_warn "Aenderung wird erst nach einem Neustart wirksam"
  fi
}

# --------------------------------------------------
# Dienst
# --------------------------------------------------
do_start() {
  log_info "Starte $SERVICE_NAME ..."
  systemctl start "$SERVICE_NAME"
  sleep 1
  if systemctl is-active --quiet "$SERVICE_NAME"; then
    log_ok "$SERVICE_NAME gestartet"
  else
    log_error "$SERVICE_NAME konnte nicht gestartet werden"
    systemctl status "$SERVICE_NAME" --no-pager || true
    return 1
  fi
}

do_stop() {
  log_info "Stoppe $SERVICE_NAME ..."
  systemctl stop "$SERVICE_NAME"
  log_ok "$SERVICE_NAME gestoppt (alle Funk-Sitzungen beendet)"
}

do_restart() {
  log_info "Starte $SERVICE_NAME neu ..."
  systemctl restart "$SERVICE_NAME"
  sleep 1
  if systemctl is-active --quiet "$SERVICE_NAME"; then
    log_ok "$SERVICE_NAME neu gestartet"
  else
    log_error "$SERVICE_NAME konnte nicht gestartet werden"
    systemctl status "$SERVICE_NAME" --no-pager || true
    return 1
  fi
}

do_health() {
  local url
  url="$(base_url)"
  if curl -sf --max-time 5 "$url/health" >/dev/null 2>&1; then
    log_ok "Healthcheck: OK ($url/health)"
    curl -s --max-time 5 "$url/server-status" | jq -r '.data | "  Version: \(.version) | Protokoll: \(.protocol) | DSGVO: \(.dsgvoEnabled) | Debug: \(.debugMode) | Aufbewahrung: \(.retentionDays) Tage | Policy: \(.policyVersion) | Opus: \(.audio.bitrate) bit/s"' 2>/dev/null || true
    return 0
  fi
  log_warn "Healthcheck: FEHLGESCHLAGEN ($url/health nicht erreichbar)"
  return 1
}

do_status() {
  echo ""
  systemctl status "$SERVICE_NAME" --no-pager || true
  echo ""
  do_health || true
}

do_logs() {
  log_info "Live-Logs (Strg+C beendet): journalctl -u $SERVICE_NAME -f"
  journalctl -u "$SERVICE_NAME" -f
}

do_logs_tail() {
  journalctl -u "$SERVICE_NAME" --no-pager -n 200 || true
}

show_dsgvo_warnings() {
  [ -r "$ENV_FILE" ] || return 0
  [ -n "$(get_admin_token)" ] || return 0
  api GET /admin/dsgvo/status >/dev/null 2>&1 || return 0
  local w
  while IFS= read -r w; do
    [ -n "$w" ] && log_warn "$w"
  done < <(printf '%s' "$API_BODY" | jq -r '.data.warnings[]?' 2>/dev/null)
}

# --------------------------------------------------
# Funk
# --------------------------------------------------
do_tx_test() {
  local group action
  ask_number group "Gruppe" "123" || return
  ask action "Aktion (start/stop)" "start"
  if [ "$action" != "start" ] && [ "$action" != "stop" ]; then
    log_error "Aktion muss start oder stop sein"
    return
  fi
  if api POST /admin/tx/test "$(jq -cn --argjson g "$group" --arg a "$action" '{group:$g, action:$a}')"; then
    log_ok "Test-rx_${action} an Gruppe $group gesendet ($(printf '%s' "$API_BODY" | jq -r '.data.listeners') Empfaenger)"
  else
    api_fail "TX-Test"
  fi
}

do_tx_recent() {
  local limit group path
  ask limit "Anzahl" "20"
  [[ "$limit" =~ ^[0-9]+$ ]] || limit=20
  ask group "Nur Gruppe (leer = alle)" ""
  path="/admin/tx/recent?limit=${limit}"
  if [ -n "$group" ]; then
    valid_number "$group" || { log_error "Ungueltige Gruppe"; return; }
    path="${path}&group=${group}"
  fi
  if ! api GET "$path"; then
    api_fail "TX-Ereignisse"
    return
  fi
  echo ""
  printf '%-17s %-6s %-8s %-6s %s\n' "Zeit" "Aktion" "Art" "Ziel" "Sender"
  printf '%s' "$API_BODY" | jq -r "$JQ_DATE"' .data.events[] | [(.ts | d), .action, .kind, ((.group // .targetNumber) | tostring), (if .senderNumber == null then "Test" else "\(.senderNumber) \(.senderName // "")" end)] | @tsv' |
    while IFS=$'\t' read -r ts action kind target sender; do
      printf '%-17s %-6s %-8s %-6s %s\n' "$ts" "$action" "$kind" "$target" "$sender"
    done
  echo ""
}

do_sessions() {
  if ! api GET /admin/sessions; then
    api_fail "Sitzungen"
    return
  fi
  echo ""
  local count
  count="$(printf '%s' "$API_BODY" | jq '.data.sessions | length')"
  log_info "Aktive Funk-Sitzungen: $count"
  printf '%s' "$API_BODY" | jq -r "$JQ_DATE"' .data.sessions[] | "  #\(.callNumber) \(.displayName) | \(.platform) \(.appVersion // "") | \(.transport) | Gruppen: \(.groups | map(tostring) | join(",")) | Stumm: \(.muted | map(tostring) | join(",")) | Einzel: \(.calls | map(tostring) | join(",")) | seit \(.createdAt | d)"'
  echo ""
}

do_stats() {
  if api GET /admin/stats; then
    printf '%s' "$API_BODY" | jq '.data'
  else
    api_fail "Statistik"
  fi
}

# --------------------------------------------------
# Nutzer & Einladungen
# --------------------------------------------------
do_users_list() {
  if ! api GET /admin/users; then
    api_fail "Nutzerliste"
    return
  fi
  echo ""
  printf '%-6s %-32s %-10s %-7s %-6s %-9s %s\n' "Nr." "Name" "Rolle" "Geraete" "Online" "Gesperrt" "Seit"
  printf '%s' "$API_BODY" | jq -r "$JQ_DATE"' .data.users | sort_by(.callNumber)[] | [(.callNumber|tostring), .displayName, .role, (.devices|tostring), (if .online then "ja" else "-" end), (if .banned then "JA" else "-" end), (.createdAt | d)] | @tsv' |
    while IFS=$'\t' read -r nr name role devs online banned since; do
      printf '%-6s %-32s %-10s %-7s %-6s %-9s %s\n' "$nr" "$name" "$role" "$devs" "$online" "$banned" "$since"
    done
  echo ""
}

print_invite() {
  # $1 = JSON-Antwort von POST /admin/invites
  echo ""
  printf '%s' "$1" | jq -r "$JQ_DATE"' .data.invite | "  Einladungscode:  \(.code)\n  Rolle:           \(.role)\n  Gueltig bis:     \(.expiresAt | d)\n  Notiz:           \(.note // "-")"'
  echo ""
  log_warn "Der Code wird nur jetzt angezeigt (gespeichert ist nur ein Hash). Einmalig verwendbar."
}

create_invite() {
  # create_invite ROLLE STUNDEN NOTIZ
  local body
  body="$(jq -cn --arg r "$1" --argjson h "$2" --arg n "$3" '{role:$r, expiresInHours:$h} + (if $n == "" then {} else {note:$n} end)')"
  if api POST /admin/invites "$body"; then
    print_invite "$API_BODY"
    return 0
  fi
  api_fail "Einladung erstellen"
  return 1
}

do_invite_create() {
  local role hours note
  ask role "Rolle (user/moderator/admin)" "user"
  case "$role" in user|moderator|admin) ;; *) log_error "Ungueltige Rolle: $role"; return ;; esac
  ask hours "Gueltigkeit in Stunden (1-168)" "72"
  if ! [[ "$hours" =~ ^[0-9]+$ ]] || [ "$hours" -lt 1 ] || [ "$hours" -gt 168 ]; then
    log_error "Ungueltige Gueltigkeit: $hours"
    return
  fi
  ask note "Notiz (optional, max. 64 Zeichen)" ""
  create_invite "$role" "$hours" "$note" || true
}

do_bootstrap_admin() {
  require_env || return 1
  if ! api GET /admin/users; then
    api_fail "Nutzerliste"
    return 1
  fi
  local admins
  admins="$(printf '%s' "$API_BODY" | jq '[.data.users[] | select(.role == "admin")] | length')"
  if [ "${admins:-0}" -gt 0 ]; then
    log_warn "Es gibt bereits ${admins} Admin(s). Weitere Admin-Codes koennen auch in der Handy-App erstellt werden."
    ask_yes_no "Trotzdem einen Admin-Code erzeugen?" "n" || return 0
  fi
  log_info "Erzeuge Admin-Einladungscode (24 Stunden gueltig)"
  create_invite admin 24 "Erster Admin (service.sh)" || return 1
  log_info "Code in der Handy-App eingeben: Server-URL https://$(env_get DOMAIN) → Einladungscode → Name und Rufnummer."
}

do_invites_list() {
  if ! api GET /admin/invites; then
    api_fail "Einladungen"
    return
  fi
  echo ""
  printf '%-10s %-10s %-9s %-17s %-17s %-20s %s\n' "ID" "Rolle" "Status" "Erstellt" "Gueltig bis" "Erstellt von" "Notiz / Benutzt von"
  printf '%s' "$API_BODY" | jq -r "$JQ_DATE"' .data.invites[] | [.id[0:8], .role, .status, (.createdAt | d), (.expiresAt | d), (.createdByName // "Admin-CLI"), ((.note // "-") + (if .usedByName then " → " + .usedByName else "" end))] | @tsv' |
    while IFS=$'\t' read -r id role status created expires by note; do
      printf '%-10s %-10s %-9s %-17s %-17s %-20s %s\n' "$id" "$role" "$status" "$created" "$expires" "$by" "$note"
    done
  echo ""
}

do_invite_revoke() {
  do_invites_list
  local prefix matches id
  ask prefix "ID der Einladung (mind. 8 Zeichen aus der Liste)" ""
  if [ "${#prefix}" -lt 8 ] || ! [[ "$prefix" =~ ^[0-9a-fA-F-]+$ ]]; then
    log_error "Bitte mindestens die ersten 8 Zeichen der ID eingeben"
    return
  fi
  matches="$(printf '%s' "$API_BODY" | jq -r --arg p "${prefix,,}" '[.data.invites[] | select(.id | startswith($p)) | .id] | join(" ")')"
  if [ -z "$matches" ]; then
    log_error "Keine Einladung mit ID $prefix"
    return
  fi
  if [[ "$matches" == *" "* ]]; then
    log_error "ID nicht eindeutig, bitte mehr Zeichen eingeben"
    return
  fi
  id="$matches"
  if api DELETE "/admin/invites/$id"; then
    log_ok "Einladung ${id:0:8} widerrufen"
  else
    api_fail "Widerrufen"
  fi
}

do_user_role() {
  local number role
  ask_number number "Rufnummer des Nutzers" || return
  find_user_by_number "$number" || return
  log_info "Nutzer: $FOUND_NAME (#$number), Rolle: $FOUND_ROLE"
  ask role "Neue Rolle (user/moderator/admin)" "$FOUND_ROLE"
  case "$role" in user|moderator|admin) ;; *) log_error "Ungueltige Rolle: $role"; return ;; esac
  if api POST "/admin/users/$FOUND_ID/role" "$(jq -cn --arg r "$role" '{role:$r}')"; then
    log_ok "Rolle von $FOUND_NAME (#$number) ist jetzt: $role"
    local revoked
    revoked="$(printf '%s' "$API_BODY" | jq -r '.data.invitesRevoked // 0')"
    if [ "$revoked" != "0" ]; then
      log_info "$revoked offene Einladung(en) widerrufen, die diese Rolle nicht mehr erstellen darf (Rangregel)"
    fi
  else
    api_fail "Rolle aendern"
  fi
}

do_user_number() {
  local number newnum
  ask_number number "Aktuelle Rufnummer des Nutzers" || return
  find_user_by_number "$number" || return
  ask_number newnum "Neue Rufnummer fuer $FOUND_NAME" || return
  if api POST "/admin/users/$FOUND_ID/number" "$(jq -cn --argjson n "$newnum" '{callNumber:$n}')"; then
    log_ok "Rufnummer von $FOUND_NAME: $number → $newnum"
  elif [ "$API_STATUS" = "409" ]; then
    log_error "Rufnummer $newnum ist bereits vergeben"
  else
    api_fail "Rufnummer aendern"
  fi
}

do_user_revoke_devices() {
  local number
  ask_number number "Rufnummer des Nutzers" || return
  find_user_by_number "$number" || return
  log_warn "Alle Geraete von $FOUND_NAME (#$number) werden abgemeldet (Handy und Uhr). Das Konto bleibt bestehen."
  ask_yes_no "Fortfahren?" "n" || return
  if api POST "/admin/users/$FOUND_ID/revoke-devices"; then
    printf '%s' "$API_BODY" | jq -r '"  \(.data.revoked) Geraet(e) widerrufen, \(.data.kicked) Funk-Sitzung(en) beendet"'
    log_info "Ohne angemeldetes Geraet ist das Konto nicht mehr nutzbar; Neuanmeldung nur per neuem Einladungscode (neues Konto)."
    log_info "Die Rufnummer bleibt belegt, bis das Konto geloescht wird (Menuepunkt 23)."
  else
    api_fail "Geraete widerrufen"
  fi
}

# --------------------------------------------------
# DSGVO
# --------------------------------------------------
do_dsgvo_status() {
  if ! api GET /admin/dsgvo/status; then
    api_fail "DSGVO-Status"
    return
  fi
  echo ""
  printf '%s' "$API_BODY" | jq -r "$JQ_DATE"' .data | "  Compliance-Modus:   \(if .dsgvoEnabled then "AN" else "AUS" end)\(if .debugMode and .dsgvoSetting then " (nach dem Debug-Modus wieder AN)" else "" end)\n  Debug-Modus:        \(if .debugMode then "AN" else "AUS" end)\n  Aufbewahrung:       \(.retentionDays) Tage\n  Scheduler:          \(if .schedulerRunning then "laeuft" else "aus" end)\n  Letzter Cleanup:    \(.lastCleanup | d)\n  Naechster Cleanup:  \(.nextCleanup | d)\n  Gesperrte Nutzer:   \(.bannedCount)"'
  printf '%s' "$API_BODY" | jq -r '.data.warnings[]?' | while IFS= read -r w; do log_warn "$w"; done
  echo ""
}

persist_flag() {
  # persist_flag KEY true|false -> Rueckgabe 0, wenn in .env gespeichert
  if ask_yes_no "Auch dauerhaft in .env speichern ($1=$2)?" "j"; then
    env_set "$1" "$2" || return 1
    log_ok ".env: $1=$2"
    return 0
  fi
  log_warn "Nur zur Laufzeit geaendert – nach einem Neustart gilt wieder .env"
  return 1
}

do_dsgvo_toggle() {
  local enable
  if ask_yes_no "DSGVO Compliance-Modus aktivieren? (n = deaktivieren)" "j"; then enable=true; else enable=false; fi
  if api POST /admin/dsgvo/toggle "{\"enabled\":$enable}"; then
    log_ok "Compliance-Modus: $enable (Debug-Modus wird dabei ausgeschaltet)"
    if persist_flag DSGVO_ENABLED "$enable" && [ "$enable" = "true" ]; then
      env_set DEBUG_MODE false && log_ok ".env: DEBUG_MODE=false"
    fi
  else
    api_fail "Umschalten"
  fi
}

do_dsgvo_debug() {
  local enable
  log_warn "Debug-Modus: Aufbewahrung 7 Tage, der DSGVO Compliance-Modus ist waehrenddessen AUSGESCHALTET."
  log_info "Beim Ausschalten des Debug-Modus gilt wieder die gewaehlte Compliance-Einstellung (DSGVO_ENABLED bleibt unveraendert)."
  if ask_yes_no "Debug-Modus aktivieren? (n = deaktivieren)" "n"; then enable=true; else enable=false; fi
  if api POST /admin/dsgvo/debug "{\"enabled\":$enable}"; then
    log_ok "Debug-Modus: $enable"
    persist_flag DEBUG_MODE "$enable" || true
    if [ "$enable" = "false" ]; then
      log_info "Compliance-Modus jetzt: $(printf '%s' "$API_BODY" | jq -r 'if .data.dsgvoEnabled then "AN" else "AUS (Menuepunkt 21 zum Einschalten)" end')"
    fi
  else
    api_fail "Umschalten"
  fi
}

do_dsgvo_delete_user() {
  local number confirm
  ask_number number "Rufnummer des Nutzers" || return
  find_user_by_number "$number" || return
  log_warn "ALLE Daten von $FOUND_NAME (#$number) werden unwiderruflich geloescht (Konto, Geraete, TX-Ereignisse, Einladungen)."
  ask confirm "Zur Bestaetigung die Rufnummer erneut eingeben" ""
  if [ "$confirm" != "$number" ]; then
    log_warn "Abgebrochen"
    return
  fi
  if api POST /admin/dsgvo/delete-user "$(jq -cn --arg id "$FOUND_ID" '{userId:$id}')"; then
    printf '%s' "$API_BODY" | jq -r '"  \(.data.totalRows) Datensaetze geloescht, \(.data.kicked) Sitzung(en) beendet"'
    log_ok "Nutzer geloescht"
  else
    api_fail "Loeschen"
  fi
}

do_dsgvo_cleanup() {
  ask_yes_no "DSGVO-Cleanup jetzt ausfuehren?" "n" || return
  if api POST /admin/dsgvo/cleanup; then
    printf '%s' "$API_BODY" | jq -r '.data | "  Geloescht (aelter als \(.retentionDays) Tage): \(.totalRows) Datensaetze\n  " + (.deleted | to_entries | map("\(.key)=\(.value)") | join(", "))'
    log_ok "Cleanup abgeschlossen"
  else
    api_fail "Cleanup"
  fi
}

do_policy_update() {
  local policy_file cur newv
  policy_file="$(env_get POLICY_FILE)"
  policy_file="${policy_file:-$POLICY_FILE_DEFAULT}"
  cur="$(env_get POLICY_VERSION)"
  log_info "Datenschutzerklaerung: $policy_file (Version ${cur:-1.0})"
  if ask_yes_no "Datei jetzt bearbeiten (${EDITOR:-nano})?" "n"; then
    "${EDITOR:-nano}" "$policy_file"
  fi
  log_input "Wird die Version erhoeht, muessen alle Nutzer in der App neu zustimmen."
  ask newv "Neue POLICY_VERSION (leer = unveraendert)" ""
  if [ -n "$newv" ]; then
    if ! [[ "$newv" =~ ^[A-Za-z0-9._-]{1,32}$ ]]; then
      log_error "Ungueltige Version"
      return
    fi
    env_set POLICY_VERSION "$newv" || return
    log_ok ".env: POLICY_VERSION=$newv"
  fi
  if api POST /admin/reload; then
    printf '%s' "$API_BODY" | jq -r '"  Version: \(.data.policyVersion) | geladen: \(.data.loaded) | \(.data.length) Zeichen"'
    log_ok "Datenschutzerklaerung neu geladen"
  else
    api_fail "Neu laden"
  fi
}

# --------------------------------------------------
# Sperren
# --------------------------------------------------
do_ban_user() {
  local number reason
  ask_number number "Rufnummer des Nutzers" || return
  find_user_by_number "$number" || return
  ask reason "Grund (optional)" ""
  if api POST /admin/ban "$(jq -cn --arg id "$FOUND_ID" --arg r "$reason" '{userId:$id} + (if $r == "" then {} else {reason:$r} end)')"; then
    log_ok "$FOUND_NAME (#$number) gesperrt, $(printf '%s' "$API_BODY" | jq -r '.data.kicked') Sitzung(en) beendet, $(printf '%s' "$API_BODY" | jq -r '.data.invitesRevoked // 0') offene Einladung(en) widerrufen"
  else
    api_fail "Sperren"
  fi
}

do_unban_user() {
  local number userid
  ask_number number "Rufnummer des gesperrten Nutzers" || return
  if ! api GET /admin/bans; then
    api_fail "Sperrliste"
    return
  fi
  userid="$(printf '%s' "$API_BODY" | jq -r --argjson n "$number" '[.data.bans[] | select(.callNumber == $n) | .userId] | first // empty')"
  if [ -z "$userid" ]; then
    log_error "Keine Sperre fuer Rufnummer $number gefunden"
    return
  fi
  if api POST /admin/unban "$(jq -cn --arg id "$userid" '{userId:$id}')"; then
    log_ok "Sperre aufgehoben (#$number)"
  else
    api_fail "Entsperren"
  fi
}

do_list_bans() {
  if ! api GET /admin/bans; then
    api_fail "Sperrliste"
    return
  fi
  echo ""
  printf '%-6s %-17s %-10s %s\n' "Nr." "Gesperrt am" "Konto-ID" "Grund"
  printf '%s' "$API_BODY" | jq -r "$JQ_DATE"' .data.bans[] | [((.callNumber // "-") | tostring), (.bannedAt | d), .userId[0:8], (.reason // "-")] | @tsv' |
    while IFS=$'\t' read -r nr at id reason; do
      printf '%-6s %-17s %-10s %s\n' "$nr" "$at" "$id" "$reason"
    done
  echo ""
}

do_delete_and_ban() {
  local number reason confirm
  ask_number number "Rufnummer des Nutzers" || return
  find_user_by_number "$number" || return
  ask reason "Grund (optional)" ""
  log_warn "ALLE Daten von $FOUND_NAME (#$number) werden geloescht und das Konto gesperrt."
  ask confirm "Zur Bestaetigung die Rufnummer erneut eingeben" ""
  if [ "$confirm" != "$number" ]; then
    log_warn "Abgebrochen"
    return
  fi
  if api POST /admin/dsgvo/delete-and-ban "$(jq -cn --arg id "$FOUND_ID" --arg r "$reason" '{userId:$id} + (if $r == "" then {} else {reason:$r} end)')"; then
    printf '%s' "$API_BODY" | jq -r '"  \(.data.totalRows) Datensaetze geloescht, \(.data.kicked) Sitzung(en) beendet, gesperrt"'
    log_ok "Geloescht und gesperrt"
  else
    api_fail "Loeschen und Sperren"
  fi
}

# --------------------------------------------------
# Sicherheit
# --------------------------------------------------
do_rotate_admin_token() {
  log_warn "Ein neuer ADMIN_TOKEN wird erzeugt; das Backend wird neu gestartet (Funk-Sitzungen verbinden sich neu)."
  ask_yes_no "Fortfahren?" "n" || return
  env_set ADMIN_TOKEN "$(openssl rand -hex 32)" || return
  log_ok "ADMIN_TOKEN erneuert"
  do_restart
}

# --------------------------------------------------
# Traefik
# --------------------------------------------------
traefik_installed() {
  if [ ! -f "/etc/systemd/system/${TRAEFIK_SERVICE}.service" ]; then
    log_warn "Traefik ist nicht eingerichtet (keine Domain bei der Installation?)"
    return 1
  fi
}

do_traefik_status() {
  traefik_installed || return
  echo ""
  systemctl status "$TRAEFIK_SERVICE" --no-pager || true
  echo ""
  if [ -f "$TRAEFIK_DIR/acme.json" ]; then
    if jq -e '[.[]? | objects | .Certificates // [] | .[]] | length > 0' "$TRAEFIK_DIR/acme.json" >/dev/null 2>&1; then
      log_ok "TLS-Zertifikat: vorhanden ($(jq -r '[.[]? | objects | .Certificates // [] | .[] | .domain.main] | join(", ")' "$TRAEFIK_DIR/acme.json"))"
    else
      log_warn "TLS-Zertifikat: noch nicht bezogen (Menuepunkt 64 fuer Details)"
    fi
  else
    log_warn "acme.json nicht gefunden: $TRAEFIK_DIR/acme.json"
  fi
  local d
  d="$(env_get DOMAIN)"
  if [ -n "$d" ]; then
    log_info "Domain: $d | URL: https://$d"
  else
    log_warn "Keine Domain in .env"
  fi
  echo ""
}

do_traefik_restart() {
  traefik_installed || return
  log_info "Starte Traefik neu ..."
  systemctl restart "$TRAEFIK_SERVICE"
  sleep 1
  if systemctl is-active --quiet "$TRAEFIK_SERVICE"; then
    log_ok "Traefik neu gestartet"
  else
    log_error "Traefik konnte nicht gestartet werden"
    systemctl status "$TRAEFIK_SERVICE" --no-pager || true
  fi
}

do_traefik_logs() {
  log_info "Traefik-Log (Fehler, letzte 50 Zeilen): $TRAEFIK_LOG_DIR/traefik.log"
  tail -n 50 "$TRAEFIK_LOG_DIR/traefik.log" 2>/dev/null || true
  echo ""
  log_info "Live: Zugriffsprotokoll + Dienst (Strg+C beendet)"
  journalctl -u "$TRAEFIK_SERVICE" -f &
  local jpid=$!
  tail -F "$TRAEFIK_LOG_DIR/access.log" "$TRAEFIK_LOG_DIR/traefik.log" 2>/dev/null
  kill "$jpid" 2>/dev/null || true
}

do_traefik_update_domain() {
  local cur newd email
  cur="$(env_get DOMAIN)"
  log_info "Aktuelle Domain: ${cur:-(keine)}"
  if [ ! -f "$TRAEFIK_DIR/routes.yml" ]; then
    log_warn "Traefik ist noch nicht eingerichtet. Bitte install.sh erneut ausfuehren und die Domain dort angeben."
    return
  fi
  ask newd "Neue Domain (z.B. ptt.example.com)" ""
  if ! [[ "$newd" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; then
    log_error "Ungueltige Domain: $newd"
    return
  fi
  email="$(sed -n 's/^[[:space:]]*email:[[:space:]]*"\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' "$TRAEFIK_DIR/traefik.yml" | head -n1)"
  ask email "E-Mail fuer Let's Encrypt" "${email:-admin@$newd}"
  if ! [[ "$email" =~ ^[^[:space:]@\"\'\`\$]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$ ]]; then
    log_error "Ungueltige E-Mail-Adresse"
    return
  fi
  env_set DOMAIN "$newd" || return
  sed -i "s/Host(\`[^\`]*\`)/Host(\`${newd}\`)/g" "$TRAEFIK_DIR/routes.yml"
  sed -i "s|^\([[:space:]]*email:\).*|\1 \"${email}\"|" "$TRAEFIK_DIR/traefik.yml"
  log_ok "Domain geaendert: ${cur:-(keine)} → $newd (Zertifikat wird neu bezogen)"
  log_warn "Die Apps muessen die neue Server-URL https://$newd verwenden."
  if ask_yes_no "Traefik und Backend jetzt neu starten?" "j"; then
    do_traefik_restart
    do_restart
  else
    log_warn "Aenderungen werden erst nach einem Neustart wirksam"
  fi
}

do_traefik_cert_check() {
  local d out issuer end_date end_epoch days verify
  d="$(env_get DOMAIN)"
  if [ -z "$d" ]; then
    log_error "Keine Domain in .env"
    return
  fi
  log_info "=== Zertifikatspruefung fuer $d ==="
  if [ -f "$TRAEFIK_DIR/acme.json" ]; then
    local perms
    perms="$(stat -c %a "$TRAEFIK_DIR/acme.json" 2>/dev/null || echo '?')"
    if [ "$perms" = "600" ]; then log_ok "acme.json Rechte: 600"; else log_warn "acme.json Rechte: $perms (muss 600 sein)"; fi
    jq -r '.[]? | objects | "  ACME-Konto: \(if .Account.Registration then "registriert" else "fehlt" end) | Zertifikate: \((.Certificates // []) | map(.domain.main) | join(", "))"' "$TRAEFIK_DIR/acme.json" 2>/dev/null || log_warn "acme.json nicht lesbar"
  fi
  if ! command -v openssl >/dev/null 2>&1; then
    log_warn "openssl fehlt – Live-Pruefung uebersprungen"
    return
  fi
  out="$(echo | timeout 10 openssl s_client -servername "$d" -connect "$d:443" 2>/dev/null)"
  if [ -z "$out" ]; then
    log_error "Keine TLS-Verbindung zu $d:443 (Traefik gestartet? Firewall? DNS?)"
    return
  fi
  issuer="$(printf '%s' "$out" | openssl x509 -noout -issuer 2>/dev/null | sed 's/^issuer= *//')"
  end_date="$(printf '%s' "$out" | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)"
  echo "  Aussteller:  $issuer"
  echo "  Gueltig bis: $end_date"
  if grep -qi 'TRAEFIK DEFAULT CERT' <<< "$issuer"; then
    log_error "Selbstsigniertes Traefik-Standardzertifikat: Let's Encrypt hat (noch) kein Zertifikat ausgestellt."
    log_info "  Pruefen: DNS von $d zeigt auf diesen Server, Port 80 und 443 offen, Traefik-Log (Menuepunkt 62)."
    return
  fi
  end_epoch="$(date -d "$end_date" +%s 2>/dev/null || echo 0)"
  if [ "$end_epoch" -gt 0 ]; then
    days=$(( (end_epoch - $(date +%s)) / 86400 ))
    if [ "$days" -lt 0 ]; then log_error "Zertifikat ist abgelaufen"
    elif [ "$days" -lt 14 ]; then log_warn "Zertifikat laeuft in $days Tagen ab (Erneuerung pruefen)"
    else log_ok "Zertifikat gueltig fuer $days Tage"; fi
  fi
  verify="$(echo | timeout 10 openssl s_client -servername "$d" -connect "$d:443" -verify_return_error 2>&1 || true)"
  if grep -q 'Verify return code: 0' <<< "$verify"; then
    log_ok "Zertifikatskette gueltig"
  else
    log_warn "Zertifikatskette konnte nicht verifiziert werden"
  fi
}

# --------------------------------------------------
# Logging
# --------------------------------------------------
LOG_SERVICES="radio http auth dsgvo admin"

do_logging_status() {
  if ! api GET /admin/log-level; then
    api_fail "Log-Level"
    return
  fi
  echo ""
  log_info "Globales Level: $(printf '%s' "$API_BODY" | jq -r '.data.global')"
  local s lvl
  for s in $LOG_SERVICES; do
    lvl="$(printf '%s' "$API_BODY" | jq -r --arg s "$s" '.data[$s]')"
    if [[ "$lvl" == *override* ]]; then
      echo -e "  ${YELLOW}${s}: ${lvl}${NC}"
    else
      echo -e "  ${GREEN}${s}: ${lvl}${NC}"
    fi
  done
  echo ""
  log_info "Levels: minimalLOG | debugLOG | attackLOG (zur Laufzeit; dauerhaft: LOG_LEVEL in .env)"
}

do_logging_set() {
  local svc level body
  echo ""
  echo -e "  ${CYAN}all${NC}    Alle Dienste (globales Level, hebt Einzelwerte auf)"
  echo -e "  ${CYAN}radio${NC}  Funk-Relay (WebSocket + HTTPS-Fallback)"
  echo -e "  ${CYAN}http${NC}   REST-API, HTTPS-Zwang, Rate-Limits"
  echo -e "  ${CYAN}auth${NC}   Anmeldung, Einladungen, Kopplung"
  echo -e "  ${CYAN}dsgvo${NC}  DSGVO-Modul, Cleanup, Sperren"
  echo -e "  ${CYAN}admin${NC}  Admin-API"
  echo ""
  echo "  minimalLOG = nur wichtige Ereignisse"
  echo "  debugLOG   = zusaetzlich Debug-Meldungen"
  echo "  attackLOG  = zusaetzlich Sicherheitsereignisse (fehlgeschlagene Anmeldungen mit IP, Rate-Limits)"
  echo ""
  ask svc "Dienst (all/radio/http/auth/dsgvo/admin)" "all"
  case "$svc" in all|radio|http|auth|dsgvo|admin) ;; *) log_error "Unbekannter Dienst: $svc"; return ;; esac
  ask level "Level (minimalLOG/debugLOG/attackLOG)" ""
  case "$level" in minimalLOG|debugLOG|attackLOG) ;; *) log_error "Unbekanntes Level: $level"; return ;; esac
  if [ "$svc" = "all" ]; then
    body="$(jq -cn --arg l "$level" '{level:$l}')"
  else
    body="$(jq -cn --arg s "$svc" --arg l "$level" '{service:$s, level:$l}')"
  fi
  if api POST /admin/log-level "$body"; then
    log_ok "Log-Level fuer $svc: $level"
    if [ "$svc" = "all" ] && ask_yes_no "Auch dauerhaft in .env speichern (LOG_LEVEL=$level)?" "n"; then
      env_set LOG_LEVEL "$level" && log_ok ".env: LOG_LEVEL=$level"
    fi
  else
    api_fail "Log-Level setzen"
  fi
}

# --------------------------------------------------
# Menue
# --------------------------------------------------
do_menu() {
  echo -e "${GREEN}=== Watch-PTT Service ===${NC}"
  show_dsgvo_warnings
  local choice
  while true; do
    echo ""
    log_input "=== Watch-PTT Menue ==="
    echo -e "${CYAN} 1) Dienst starten${NC}"
    echo -e "${CYAN} 2) Dienst stoppen${NC}"
    echo -e "${CYAN} 3) Dienst neu starten${NC}"
    echo -e "${CYAN} 4) Dienst-Status & Healthcheck${NC}"
    echo -e "${CYAN} 5) Healthcheck & Server-Status${NC}"
    echo -e "${CYAN} 6) Backend-Logs (letzte 200 Zeilen)${NC}"
    echo -e "${CYAN} 7) Backend Live-Logs (journalctl -f)${NC}"
    echo -e "${CYAN} 8) TX-Test an eine Gruppe (rx_start/rx_stop)${NC}"
    echo -e "${CYAN} 9) TX-Ereignisse anzeigen${NC}"
    echo -e "${CYAN}10) Aktive Funk-Sitzungen${NC}"
    echo -e "${CYAN}11) Statistik${NC}"
    echo -e "${CYAN}--- DSGVO ---${NC}"
    echo -e "${CYAN}20) DSGVO-Status${NC}"
    echo -e "${CYAN}21) DSGVO Compliance-Modus an/aus${NC}"
    echo -e "${CYAN}22) Debug-Modus an/aus${NC}"
    echo -e "${CYAN}23) Nutzerdaten loeschen (Rufnummer)${NC}"
    echo -e "${CYAN}24) DSGVO-Cleanup jetzt ausfuehren${NC}"
    echo -e "${CYAN}26) Datenschutzerklaerung bearbeiten / Version / neu laden${NC}"
    echo -e "${CYAN}--- Nutzer & Einladungen ---${NC}"
    echo -e "${CYAN}30) Nutzer anzeigen${NC}"
    echo -e "${CYAN}31) Einladungscode erstellen${NC}"
    echo -e "${CYAN}32) Ersten Admin-Code erstellen${NC}"
    echo -e "${CYAN}33) Einladungen anzeigen${NC}"
    echo -e "${CYAN}34) Einladung widerrufen${NC}"
    echo -e "${CYAN}35) Rolle aendern${NC}"
    echo -e "${CYAN}36) Rufnummer aendern${NC}"
    echo -e "${CYAN}37) Alle Geraete eines Nutzers abmelden${NC}"
    echo -e "${CYAN}--- Sperren ---${NC}"
    echo -e "${CYAN}40) Nutzer sperren${NC}"
    echo -e "${CYAN}41) Sperre aufheben${NC}"
    echo -e "${CYAN}42) Sperrliste anzeigen${NC}"
    echo -e "${CYAN}43) Loeschen und sperren${NC}"
    echo -e "${CYAN}--- Sicherheit ---${NC}"
    echo -e "${CYAN}50) ADMIN_TOKEN erneuern${NC}"
    echo -e "${CYAN}--- Traefik (Reverse Proxy / TLS) ---${NC}"
    echo -e "${CYAN}60) Traefik-Status & TLS-Zertifikat${NC}"
    echo -e "${CYAN}61) Traefik neu starten${NC}"
    echo -e "${CYAN}62) Traefik-Logs${NC}"
    echo -e "${CYAN}63) Domain aendern${NC}"
    echo -e "${CYAN}64) Let's-Encrypt-Zertifikat pruefen${NC}"
    echo -e "${CYAN}--- Logging ---${NC}"
    echo -e "${CYAN}70) Log-Level anzeigen${NC}"
    echo -e "${CYAN}71) Log-Level setzen${NC}"
    echo -e "${CYAN} 0) Beenden${NC}"
    echo ""
    choice=""
    read -r -p "$(echo -e "${CYAN}Auswahl: ${NC}")" choice || { echo ""; break; }
    case "$choice" in
      1) do_start ;;
      2) do_stop ;;
      3) do_restart ;;
      4) do_status ;;
      5) do_health ;;
      6) do_logs_tail ;;
      7) do_logs ;;
      8) do_tx_test ;;
      9) do_tx_recent ;;
      10) do_sessions ;;
      11) do_stats ;;
      20) do_dsgvo_status ;;
      21) do_dsgvo_toggle ;;
      22) do_dsgvo_debug ;;
      23) do_dsgvo_delete_user ;;
      24) do_dsgvo_cleanup ;;
      26) do_policy_update ;;
      30) do_users_list ;;
      31) do_invite_create ;;
      32) do_bootstrap_admin ;;
      33) do_invites_list ;;
      34) do_invite_revoke ;;
      35) do_user_role ;;
      36) do_user_number ;;
      37) do_user_revoke_devices ;;
      40) do_ban_user ;;
      41) do_unban_user ;;
      42) do_list_bans ;;
      43) do_delete_and_ban ;;
      50) do_rotate_admin_token ;;
      60) do_traefik_status ;;
      61) do_traefik_restart ;;
      62) do_traefik_logs ;;
      63) do_traefik_update_domain ;;
      64) do_traefik_cert_check ;;
      70) do_logging_status ;;
      71) do_logging_set ;;
      0) log_ok "Tschuess."; break ;;
      *) log_warn "Ungueltige Auswahl." ;;
    esac
  done
}

usage() {
  echo ""
  echo -e "${GREEN}Watch-PTT Service-Verwaltung${NC}"
  echo ""
  echo "Aufruf: sudo bash service.sh [Befehl]"
  echo ""
  echo "Befehle:"
  echo "  start            Backend-Dienst starten"
  echo "  stop             Backend-Dienst stoppen"
  echo "  restart          Backend-Dienst neu starten"
  echo "  status           Dienst-Status & Healthcheck"
  echo "  logs             Live-Logs (journalctl -f)"
  echo "  health           Healthcheck & Server-Status"
  echo "  bootstrap-admin  Ersten Admin-Einladungscode erzeugen"
  echo "  menu             Interaktives Menue (Standard)"
  echo ""
}

# --------------------------------------------------
# Einstieg
# --------------------------------------------------
need_cmd curl
need_cmd jq

case "${1:-menu}" in
  start) do_start ;;
  stop) do_stop ;;
  restart) do_restart ;;
  status) do_status ;;
  logs) do_logs ;;
  health) do_health ;;
  bootstrap-admin) do_bootstrap_admin ;;
  menu) do_menu ;;
  -h|--help|help) usage ;;
  *) usage; exit 1 ;;
esac
