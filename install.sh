#!/usr/bin/env bash
# Familienplan – Ein-Befehl-Installation für Proxmox VE.
#
# Auf dem Proxmox-Host als root:
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
#
# Das Skript fragt Container-ID und Netzwerk ab, holt die App direkt aus dem
# (privaten) Quell-Repository, legt den Debian-13-LXC an und installiert
# Node.js, Dienst, Zertifikat und Autostart im Container.
#
# Optionen:
#   --defaults, -y      keine Rückfragen (CTID automatisch, DHCP, Standardgröße)
#   --dry-run           nur zeigen, was passieren würde – ohne Änderungen
#   --update            Code im bestehenden Container erneuern, Daten bleiben
#   --token <PAT>       GitHub-Token (sonst $GH_TOKEN, $GITHUB_TOKEN oder Abfrage)
#   --repo <owner/name> anderes Quell-Repository
#   --ref <branch>      anderer Zweig (Standard: main)
#   --help
#
# Alles ist auch per Umgebungsvariable steuerbar:
#   CTID=131 CT_HOSTNAME=familienplan IP_CIDR=192.168.1.51/24 GATEWAY=192.168.1.1 \
#   STORAGE=<name aus pvesm status> CT_MEMORY=512 CT_CORES=1 CT_DISK=4 HTTPS_PORT=443 \
#   NODE_VERSION=lts bash -c "$(curl -fsSL …/install.sh)"
set -euo pipefail

APP_REPO="${APP_REPO:-acdcnow/family-home}"
APP_REF="${APP_REF:-main}"
SCRIPT_URL="${SCRIPT_URL:-https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh}"

CTID="${CTID:-}"
CT_HOSTNAME="${CT_HOSTNAME:-familienplan}"
IP_CIDR="${IP_CIDR:-dhcp}"
GATEWAY="${GATEWAY:-192.168.1.1}"
STORAGE="${STORAGE:-}"
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-}"
BRIDGE="${BRIDGE:-vmbr0}"
CT_MEMORY="${CT_MEMORY:-512}"
CT_CORES="${CT_CORES:-1}"
CT_DISK="${CT_DISK:-4}"
HTTPS_PORT="${HTTPS_PORT:-443}"
HTTP_PORT="${HTTP_PORT:-80}"
NODE_VERSION="${NODE_VERSION:-lts}"
DEBIAN_MAJOR="${DEBIAN_MAJOR:-13}"
UNPRIVILEGED="${UNPRIVILEGED:-1}"
[[ "${PRIVILEGED:-0}" == "1" ]] && UNPRIVILEGED=0
# Debian 13 hat systemd 257 – das braucht in Proxmox "nesting".
# FEATURES= (leer) schaltet es ab.
FEATURES="${FEATURES-nesting=1}"
SWAP="${SWAP:-}"
APPARMOR_UNCONFINED="${APPARMOR_UNCONFINED:-0}"

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
ASSUME_DEFAULTS=0
DRY_RUN=0
UPDATE_ONLY=0
PROBE_ONLY=0
ADVANCED=0

# Erlaubt "bash -c \"$(curl …)\" --update": dort landet die Option in $0.
[[ "${0:-}" == -* ]] && set -- "$0" "$@"

WORK_DIR=""
# return 0 ist wichtig: ein fehlschlagender Befehl im EXIT-Trap würde den
# Erfolgs-Status des Skripts auf 1 setzen.
cleanup() { [[ -n "$WORK_DIR" ]] && rm -rf "$WORK_DIR"; return 0; }
trap cleanup EXIT

say() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '\033[1;33m  %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }

# Major-Version des Proxmox-Managers (z. B. 9), leer wenn nicht vorhanden.
pve_major() {
  command -v pveversion >/dev/null 2>&1 || return 0
  pveversion 2>/dev/null | sed -n 's|^pve-manager/\([0-9][0-9]*\).*|\1|p' | head -n1 || true
}

# Prüft den Host selbst – ohne Token, ohne Download. Zeigt, ob der Host
# Container starten kann und welche Storages nutzbar sind.
probe_host() {
  local ok=1 apparmor userns
  printf '\n\033[1;36m== Host-Prüfung: Kann dieser Host Container starten?\033[0m\n'
  printf '  %-20s %s\n' "Kernel" "$(uname -r 2>/dev/null || echo unbekannt)"
  if command -v pveversion >/dev/null 2>&1; then
    printf '  %-20s %s\n' "Proxmox" "$(pveversion 2>/dev/null | head -n1 || true)"
  else
    printf '  %-20s %s\n' "Proxmox" "pveversion fehlt – kein vollständiges Proxmox VE"
    ok=0
  fi

  apparmor="unbekannt"
  if [[ -r /sys/module/apparmor/parameters/enabled ]]; then
    apparmor="$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null || echo unbekannt)"
  fi
  printf '  %-20s %s\n' "AppArmor aktiv" "$apparmor"

  userns="unbekannt"
  if [[ -r /proc/sys/user/max_user_namespaces ]]; then
    userns="$(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo unbekannt)"
  fi
  printf '  %-20s %s\n' "User-Namespaces" "$userns"
  printf '  %-20s %s\n' "LXC-Version" "$(lxc-start --version 2>/dev/null || echo unbekannt)"
  printf '  %-20s %s\n' "Architektur" "$(dpkg --print-architecture 2>/dev/null || uname -m)"

  local major
  major="$(pve_major)"
  if [[ -n "$major" && "$major" -lt 9 ]]; then
    printf '\n'
    warn "Proxmox VE $major erkannt: Debian-13-Container (systemd 257) starten dort mit"
    warn "sync_wait-Fehlern. Der Installer nimmt automatisch Debian 12 – das läuft dort."
  fi

  if command -v pvesm >/dev/null 2>&1; then
    printf '\n== Storages (Disk = rootdir, Template = vztmpl)\n'
    pvesm status 2>&1 | sed 's/^/  /' || true
    pvesm status -content rootdir 2>/dev/null | sed 's/^/  rootdir: /' || true
  fi

  if [[ "$apparmor" == "N" ]]; then
    ok=0
    warn "AppArmor ist AUS -> mit APPARMOR_UNCONFINED=1 installieren."
  fi
  if [[ "$userns" =~ ^[0-9]+$ && "$userns" -eq 0 ]]; then
    ok=0
    warn "User-Namespaces sind gesperrt -> mit PRIVILEGED=1 installieren."
  fi

  printf '\n'
  if [[ "$ok" == "1" ]]; then
    printf '\033[1;32mFazit: Host sieht verwendbar aus.\033[0m\n'
    printf '  Startet ein Container trotzdem nicht, in dieser Reihenfolge versuchen:\n'
    printf '   1) FEATURES=nesting=1     (Debian 13 hat systemd 257 – ist Standard)\n'
    printf '   2) APPARMOR_UNCONFINED=1  (schaltet das Container-Profil ab)\n'
    printf '   3) apt update && apt dist-upgrade   (veraltete lxc-pve-Version)\n'
  else
    printf '\033[1;31mFazit: Dieser Host kann Container voraussichtlich nicht starten.\033[0m\n'
    printf '  Ohne Container: Debian-13-VM anlegen und dort installieren.\n'
  fi
  return 0
}

usage() {
  cat <<'TEXT'
Familienplan – Ein-Befehl-Installation für Proxmox VE

  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"

Optionen:
  --defaults, -y      keine Rückfragen (CTID automatisch, DHCP, Standardgröße)
  --dry-run           nur zeigen, was passieren würde – ohne Änderungen
  --update            Code im bestehenden Container erneuern, Daten bleiben
  --probe             nur prüfen, ob der Host Container starten kann (ohne Token)
  --privileged        Container privilegiert anlegen (wenn der Start scheitert)
  --no-apparmor       AppArmor-Profil des Containers abschalten (APPARMOR_UNCONFINED=1)
  --token <PAT>       GitHub-Token (sonst $GH_TOKEN, $GITHUB_TOKEN oder Abfrage)
  --repo <owner/name> anderes Quell-Repository
  --ref <branch>      anderer Zweig (Standard: main)
  --help

Umgebung: CTID, CT_HOSTNAME, IP_CIDR (dhcp oder CIDR), GATEWAY, STORAGE,
  TEMPLATE_STORAGE, BRIDGE, CT_MEMORY, CT_CORES, CT_DISK, HTTPS_PORT,
  HTTP_PORT, NODE_VERSION, DEBIAN_MAJOR, PRIVILEGED=1, APPARMOR_UNCONFINED=1,
  FEATURES=<nesting=1 (Standard)|leer|keyctl=1>, SWAP=<MB>
TEXT
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --defaults|-y|--yes) ASSUME_DEFAULTS=1 ;;
    --dry-run|--dry) DRY_RUN=1 ;;
    --update) UPDATE_ONLY=1 ;;
    --probe|--check) PROBE_ONLY=1 ;;
    --privileged) UNPRIVILEGED=0 ;;
    --no-apparmor) APPARMOR_UNCONFINED=1 ;;
    --token) TOKEN="${2:-}"; shift ;;
    --token=*) TOKEN="${1#*=}" ;;
    --repo) APP_REPO="${2:-}"; shift ;;
    --repo=*) APP_REPO="${1#*=}" ;;
    --ref) APP_REF="${2:-}"; shift ;;
    --ref=*) APP_REF="${1#*=}" ;;
    --help|-h) usage; exit 0 ;;
    *) die "Unbekannte Option: $1 (--help zeigt alle)" ;;
  esac
  shift
done

if [[ "$PROBE_ONLY" -eq 1 ]]; then
  probe_host
  exit 0
fi

# ------------------------------------------------------------- Grundprüfung ---
# FH_ALLOW_NONROOT=1 ist nur für die Stub-Tests (tools/installer-check.mjs) gedacht.
[[ $EUID -eq 0 || "${FH_ALLOW_NONROOT:-}" == "1" ]] || die "Bitte als root auf dem Proxmox-Host ausführen."
command -v pct >/dev/null || die "pct fehlt – das Skript läuft nur auf einem Proxmox-VE-Host."
command -v pveam >/dev/null || die "pveam fehlt – bitte 'pveam' bzw. proxmox-ve prüfen."
command -v curl >/dev/null || die "curl fehlt – 'apt-get install -y curl' ausführen."
command -v tar >/dev/null || die "tar fehlt – 'apt-get install -y tar' ausführen."

if ! command -v whiptail >/dev/null; then
  say "whiptail installieren (für die Dialoge)"
  apt-get update -qq >/dev/null 2>&1 || true
  apt-get install -y -qq whiptail >/dev/null 2>&1 || warn "whiptail nicht installierbar – nutze einfache Textabfragen."
fi
HAVE_WHIPTAIL=0
command -v whiptail >/dev/null && HAVE_WHIPTAIL=1

# Debian 13 bringt systemd 257 – das kann erst Proxmox VE 9 starten. Auf älteren
# Hosts scheitert der Start mit "sync_wait: 34 … Failed to spawn": dann Debian 12.
PVE_MAJOR="$(pve_major)"
if [[ -n "$PVE_MAJOR" && "$PVE_MAJOR" -lt 9 && "$DEBIAN_MAJOR" -eq 13 ]]; then
  warn "Proxmox VE $PVE_MAJOR kann Debian 13 (systemd 257) nicht starten."
  warn "Es wird Debian 12 verwendet – die App ist identisch."
  DEBIAN_MAJOR=12
fi

# ------------------------------------------------------------------ Dialoge ---
wt() { whiptail --backtitle "Familienplan – Proxmox LXC" --title "Familienplan" "$@"; }

ask_input() { # $1 prompt, $2 default
  local out
  if [[ "$HAVE_WHIPTAIL" -eq 1 ]]; then
    out="$(wt --inputbox "$1" 10 62 "$2" 3>&1 1>&2 2>&3)" || return 1
  else
    printf '  %s [%s]: ' "$1" "$2" >&2
    read -r out || return 1
  fi
  printf '%s' "${out:-$2}"
}

ask_menu() { # $1 prompt, $2 default tag (leer = keine Vorauswahl), rest: tag label pairs
  local prompt="$1" def="$2"; shift 2
  local out arr=()
  if [[ -n "$def" ]]; then arr=(--default-item "$def"); fi
  if [[ "$HAVE_WHIPTAIL" -eq 1 ]]; then
    out="$(wt ${arr[@]+"${arr[@]}"} --menu "$prompt" 18 70 8 "$@" 3>&1 1>&2 2>&3)" || return 1
  else
    printf '  %s\n' "$prompt" >&2
    printf '    %s\n' "$@" >&2
    if [[ -n "$def" ]]; then
      printf '  Auswahl [%s]: ' "$def" >&2
    else
      printf '  Auswahl: ' >&2
    fi
    read -r out || return 1
  fi
  printf '%s' "${out:-$def}"
}

ask_yesno() { # $1 prompt
  if [[ "$HAVE_WHIPTAIL" -eq 1 ]]; then
    wt --yesno "$1" 14 70
  else
    local a
    printf '  %s [J/n]: ' "$1" >&2
    read -r a || return 1
    [[ "${a:-j}" =~ ^[JjYy] ]]
  fi
}

show_msg() { # $1 text
  if [[ "$HAVE_WHIPTAIL" -eq 1 ]]; then
    wt --msgbox "$1" 20 74 || true
  else
    printf '\n%s\n' "$1"
  fi
}

# ------------------------------------------------------------- Ermittlungen ---
free_ctid() {
  local id=130
  while pct status "$id" >/dev/null 2>&1; do
    id=$((id + 1))
    [[ $id -lt 900 ]] || die "Keine freie Container-ID gefunden."
  done
  printf '%s' "$id"
}

first_storage() { # $1 content-type
  pvesm status -content "$1" 2>/dev/null | awk 'NR>1 && $3=="active" {print $1; exit}'
}

# Aktive Storages für einen Inhaltstyp: "name<TAB>typ<TAB>frei-GiB".
list_storages() {
  pvesm status -content "$1" 2>/dev/null \
    | awk 'NR>1 && $3=="active" { if ($6 ~ /^[0-9]+$/) printf "%s\t%s\t%.0f\n", $1, $2, $6/1048576; else printf "%s\t%s\t?\n", $1, $2 }'
}

# Kennt der Host diesen Storage (unabhängig vom Inhaltstyp)?
storage_exists() {
  pvesm status 2>/dev/null | awk 'NR>1 {print $1}' | grep -qxF "$1"
}

# Alle Storages als Klartext – für Fehlermeldungen.
storage_overview() {
  pvesm status 2>/dev/null | sed 's/^/    /' || true
}

# Füllt STORAGE_TAGS/STORAGE_LABELS mit den aktiven Storages; STORAGE_FIRST = erster.
storage_choices() {
  STORAGE_TAGS=(); STORAGE_LABELS=(); STORAGE_FIRST=""
  local name type free
  while IFS=$'\t' read -r name type free; do
    [[ -n "$name" ]] || continue
    STORAGE_TAGS+=("$name")
    STORAGE_LABELS+=("$name ($type, $free GiB frei)")
    [[ -n "$STORAGE_FIRST" ]] || STORAGE_FIRST="$name"
  done < <(list_storages "${1:-rootdir}")
}

# Fragt den Storage für die Container-Disk ab. Kein Vorbelegen: der Storage wird
# aus den Storages DIESES Hosts gewählt, es ist keiner fest eingebaut.
ask_storage() {
  local i chosen name try=0
  storage_choices rootdir
  if [[ ${#STORAGE_TAGS[@]} -eq 0 ]]; then
    die "Kein Storage mit Inhalt \"rootdir\" gefunden.
  Datacenter -> Storage -> gewünschten Storage bearbeiten -> Inhalt \"Disk image\" aktivieren.
  Vorhandene Storages:
$(storage_overview)"
  fi

  local args=()
  for i in "${!STORAGE_TAGS[@]}"; do
    args+=("${STORAGE_TAGS[$i]}" "${STORAGE_LABELS[$i]}")
  done
  args+=(manual "Anderen Storage-Namen eingeben")

  while :; do
    try=$((try + 1))
    # Nur ein ausdrücklich gesetzter STORAGE wird vorbelegt – sonst nichts.
    chosen="$(ask_menu "Auf welchem Storage soll der Container liegen?" "${STORAGE_ENV:-}" "${args[@]}")" || die "Abgebrochen."
    if [[ "$chosen" == "manual" || -z "$chosen" ]]; then
      name="$(ask_input "Storage-Name für die Container-Disk" "")" || die "Abgebrochen."
    else
      name="$chosen"
    fi
    if [[ -n "$name" ]] && storage_exists "$name"; then
      STORAGE="$name"
      info "Disk-Storage:   $STORAGE"
      return 0
    fi
    warn "\"$name\" ist auf diesem Host kein Storage. Vorhandene Storages:"
    storage_overview >&2 || true
    [[ $try -lt 3 ]] || die "Kein gültiger Storage gewählt."
  done
}

find_ctid_by_hostname() {
  local h="$1" f
  for f in "${PVE_LXC_DIR:-/etc/pve/lxc}"/*.conf; do
    [[ -f "$f" ]] || continue
    if grep -Eq "^hostname: *${h}\$" "$f"; then
      basename "$f" .conf
      return 0
    fi
  done
  return 1
}

get_token() {
  if [[ -n "$TOKEN" ]]; then
    printf '%s' "$TOKEN"
    return 0
  fi
  if [[ "$ASSUME_DEFAULTS" -eq 1 || "$DRY_RUN" -eq 1 ]]; then
    printf '%s' ""
    return 0
  fi
  local t
  if [[ "$HAVE_WHIPTAIL" -eq 1 ]]; then
    t="$(wt --passwordbox "GitHub-Token für $APP_REPO (nur lesen, wird nicht gespeichert):" 10 70 3>&1 1>&2 2>&3)" || return 1
  else
    printf '\n  GitHub-Token für %s (nur lesen, wird nicht gespeichert): ' "$APP_REPO" >&2
    read -rs t || return 1
    printf '\n' >&2
  fi
  printf '%s' "$t"
}

api_status() { # $1 = Pfad ab api.github.com → HTTP-Status (000 bei Netzfehler)
  local code
  code="$(curl -s -o /dev/null --max-time 20 -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com$1" 2>/dev/null || true)"
  printf '%s' "${code:-000}"
}

token_hint() {
  cat >&2 <<HINT

  So bekommst du einen passenden Token (2 Minuten):
    1. https://github.com/settings/personal-access-tokens  (Fine-grained tokens)
    2. "Generate new token" – Name z. B. familienplan-installer
    3. Repository access:  Only select repositories → $APP_REPO
    4. Permissions → Repository permissions → "Contents" = Read-only
    5. Generate token, dann den Wert (beginnt mit github_pat_) hier einfügen

  Vorhandenen Token reparieren: in derselben Liste den Token anklicken →
  Repository access bzw. Contents ergänzen → "Save". Der Wert bleibt derselbe.
  Alternativ: GH_TOKEN=<token> vor den Befehl setzen.
HINT
}

# Prüft VOR dem Download, ob der Token das Repository überhaupt sieht.
preflight_access() {
  say "Zugriff auf $APP_REPO prüfen"
  local code
  code="$(api_status "/repos/$APP_REPO")"
  case "$code" in
    200)
      local exp
      exp="$(curl -s -o /dev/null -D - --max-time 20 \
        -H "Authorization: Bearer $TOKEN" \
        -H 'Accept: application/vnd.github+json' \
        https://api.github.com/user 2>/dev/null \
        | awk -F': ' 'tolower($1)=="github-authentication-token-expiration" {print $2}' \
        | tr -d '\r' || true)"
      info "Token passt (endet auf …${TOKEN: -4}${exp:+, gültig bis $exp})"
      ;;
    401)
      printf '\n\033[1;31m!! Der GitHub-Token ist ungültig oder abgelaufen.\033[0m\n' >&2
      token_hint
      exit 1
      ;;
    404)
      printf '\n\033[1;31m!! Der GitHub-Token hat keinen Zugriff auf %s.\033[0m\n' "$APP_REPO" >&2
      printf '   GitHub antwortet absichtlich mit 404, wenn ein Fine-grained Token\n' >&2
      printf '   das Repository nicht umfasst (oder der Name falsch ist).\n' >&2
      token_hint
      exit 1
      ;;
    403)
      printf '\n\033[1;31m!! GitHub verweigert den Zugriff (403) – meist ein Rate-Limit.\033[0m\n' >&2
      printf '   Kurz warten oder einen anderen Token verwenden.\n' >&2
      exit 1
      ;;
    000) die "api.github.com ist von diesem Host nicht erreichbar – Internet/DNS prüfen." ;;
    *)   die "GitHub antwortet mit HTTP $code – Token und Repository-Name prüfen." ;;
  esac
}

download_app() { # → Pfad zum Tarball
  local out="$WORK_DIR/app.tar.gz" code
  if [[ -n "$TOKEN" ]]; then
    code="$(curl -sS -L --max-time 300 -o "$out" -w '%{http_code}' \
      -H "Authorization: Bearer $TOKEN" \
      -H 'Accept: application/vnd.github+json' \
      "https://api.github.com/repos/$APP_REPO/tarball/$APP_REF" 2>/dev/null || true)"
    if [[ "$code" != "200" || ! -s "$out" ]]; then
      printf '\n\033[1;31m!! Download aus %s fehlgeschlagen (HTTP %s).\033[0m\n' "$APP_REPO" "${code:-000}" >&2
      token_hint
      exit 1
    fi
  else
    if ! curl -fsSL --max-time 300 -o "$out" \
        "https://github.com/$APP_REPO/archive/refs/heads/$APP_REF.tar.gz"; then
      printf '\n\033[1;31m!! %s ist privat (oder offline) – ohne Token geht es nicht.\033[0m\n' "$APP_REPO" >&2
      token_hint
      exit 1
    fi
  fi
  printf '%s' "$out"
}

# ------------------------------------------------------------------- Ablauf ---
if [[ "$UPDATE_ONLY" -eq 1 ]]; then
  CTID="${CTID:-$(find_ctid_by_hostname "$CT_HOSTNAME" || true)}"
  [[ -n "$CTID" ]] || die "Kein Container mit Hostname \"$CT_HOSTNAME\" gefunden (CTID=… setzen)."
  say "Update von Container $CTID ($CT_HOSTNAME)"
fi

TARGET_CTID="${CTID:-$(free_ctid)}"
# Nur ein ausdrücklich gesetzter STORAGE dient als Vorbelegung – es gibt keinen
# eingebauten Standard-Storage.
STORAGE_ENV="${STORAGE:-}"
if [[ -n "$STORAGE_ENV" ]] && ! storage_exists "$STORAGE_ENV"; then
  die "Storage \"$STORAGE_ENV\" existiert auf diesem Host nicht. Vorhandene Storages:
$(storage_overview)"
fi

TOKEN="$(get_token)" || die "Ohne Token lässt sich das private Repository nicht laden."
[[ "$DRY_RUN" -eq 1 ]] || preflight_access

# -------------------------------------------------------------- Rückfragen ---
if [[ "$UPDATE_ONLY" -eq 0 && "$ASSUME_DEFAULTS" -eq 0 && "$DRY_RUN" -eq 0 ]]; then
  show_msg "Der Familienplan wird als eigener Container installiert.

  Debian $DEBIAN_MAJOR, Node.js (neueste LTS)
  $CT_MEMORY MB RAM, $CT_CORES vCPU, $CT_DISK GB Disk
  Startseite danach: https://<IP-Adresse>

  Quelle: $APP_REPO ($APP_REF)"

  MODE="$(ask_menu "Wie soll installiert werden?" "standard" \
    standard "Standard – nur Container-ID und Netzwerk" \
    advanced "Erweitert – Speicher, Größe, Ports, Node-Version" \
    cancel   "Abbrechen")" || die "Abgebrochen."
  [[ "$MODE" == "cancel" ]] && { echo "Abgebrochen."; exit 0; }
  [[ "$MODE" == "advanced" ]] && ADVANCED=1

  ctid_in="$(ask_input "Container-ID" "$TARGET_CTID")" || die "Abgebrochen."
  TARGET_CTID="${ctid_in:-$TARGET_CTID}"

  ask_storage

  network="$(ask_menu "Netzwerk für Container $TARGET_CTID" "dhcp" \
    dhcp "DHCP – IP wird nach dem Start automatisch erkannt" \
    static "Feste IP-Adresse eingeben")" || die "Abgebrochen."
  if [[ "$network" == "static" ]]; then
    ip_in="$(ask_input "IP-Adresse mit Maske (z. B. 192.168.1.50/24)" "192.168.1.50/24")" || die "Abgebrochen."
    IP_CIDR="${ip_in:-192.168.1.50/24}"
    gw_in="$(ask_input "Gateway" "192.168.1.1")" || die "Abgebrochen."
    GATEWAY="${gw_in:-192.168.1.1}"
  else
    IP_CIDR="dhcp"
  fi

  if [[ "$ADVANCED" -eq 1 ]]; then
    host_in="$(ask_input "Hostname" "$CT_HOSTNAME")" || die "Abgebrochen."
    CT_HOSTNAME="${host_in:-$CT_HOSTNAME}"
    mem_in="$(ask_input "RAM in MB" "$CT_MEMORY")" || die "Abgebrochen."
    CT_MEMORY="${mem_in:-$CT_MEMORY}"
    cores_in="$(ask_input "CPU-Kerne" "$CT_CORES")" || die "Abgebrochen."
    CT_CORES="${cores_in:-$CT_CORES}"
    disk_in="$(ask_input "Disk in GB" "$CT_DISK")" || die "Abgebrochen."
    CT_DISK="${disk_in:-$CT_DISK}"
    port_in="$(ask_input "HTTPS-Port" "$HTTPS_PORT")" || die "Abgebrochen."
    HTTPS_PORT="${port_in:-$HTTPS_PORT}"
    node_in="$(ask_input "Node.js (lts, current oder Nummer)" "$NODE_VERSION")" || die "Abgebrochen."
    NODE_VERSION="${node_in:-$NODE_VERSION}"
  fi

  summary="Container $TARGET_CTID \"$CT_HOSTNAME\"
  Netzwerk:  $([[ "$IP_CIDR" == "dhcp" ]] && echo "DHCP" || echo "$IP_CIDR via $GATEWAY")
  Disk:      $STORAGE, $CT_DISK GB
  RAM/CPU:   $CT_MEMORY MB, $CT_CORES vCPU
  Ports:     $HTTPS_PORT (HTTPS) / $HTTP_PORT (HTTP-Weiterleitung)
  Quelle:    $APP_REPO @ $APP_REF

Jetzt installieren?"
  ask_yesno "$summary" || { echo "Abgebrochen."; exit 0; }
fi

# Ohne Rückfragen (--defaults/--update) wird der Storage automatisch bestimmt,
# aber nie ein Name fest angenommen.
if [[ -z "$STORAGE" ]]; then
  STORAGE="$(first_storage rootdir)"
  [[ -n "$STORAGE" ]] || die "Kein Storage für Container-Disks gefunden. Vorhandene Storages:
$(storage_overview)
  Inhalt \"Disk image\" aktivieren oder mit STORAGE=<Name> einen vorgeben."
fi
if [[ -z "$TEMPLATE_STORAGE" ]]; then
  TEMPLATE_STORAGE="$(first_storage vztmpl)"
  [[ -n "$TEMPLATE_STORAGE" ]] || die "Kein Storage für Container-Templates gefunden. Vorhandene Storages:
$(storage_overview)
  Inhalt \"Container template\" aktivieren oder mit TEMPLATE_STORAGE=<Name> einen vorgeben."
fi

say "Einstellungen"
info "Container-ID:   $TARGET_CTID"
info "Hostname:       $CT_HOSTNAME"
info "Debian:         $DEBIAN_MAJOR (Template)"
info "Netzwerk:       $([[ "$IP_CIDR" == "dhcp" ]] && echo "DHCP" || echo "$IP_CIDR (Gateway $GATEWAY)")"
info "Storage:        $STORAGE (Template: $TEMPLATE_STORAGE)"
info "Größe:          ${CT_MEMORY} MB RAM, ${CT_CORES} vCPU, ${CT_DISK} GB Disk"
if [[ "$UNPRIVILEGED" == "1" ]]; then
  info "Container-Typ:  unprivilegiert (empfohlen)"
else
  info "Container-Typ:  privilegiert (PRIVILEGED=1)"
fi
if [[ "$APPARMOR_UNCONFINED" == "1" ]]; then
  info "Features:       ${FEATURES:-keine}, AppArmor unconfined"
else
  info "Features:       ${FEATURES:-keine}"
fi
info "Ports:          ${HTTPS_PORT} HTTPS, ${HTTP_PORT} HTTP"
info "Node.js:        $NODE_VERSION"
info "Quelle:         $APP_REPO @ $APP_REF"

if [[ "$DRY_RUN" -eq 1 ]]; then
  say "Probelauf – es wird nichts verändert"
  info "Download: https://api.github.com/repos/$APP_REPO/tarball/$APP_REF"
  info "Aufruf:   deploy/proxmox-create-lxc.sh mit CTID=$TARGET_CTID IP_CIDR=$IP_CIDR"
  exit 0
fi

WORK_DIR="$(mktemp -d)"
mkdir -p "$WORK_DIR/src"

say "App herunterladen ($APP_REPO)"
TARBALL="$(download_app)"
info "Paket: $(du -h "$TARBALL" | cut -f1)"

say "Paket entpacken"
tar -xzf "$TARBALL" -C "$WORK_DIR/src"
SRC="$(find "$WORK_DIR/src" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
[[ -n "$SRC" && -f "$SRC/server.mjs" ]] || die "Im Paket fehlt server.mjs – Repository-Aufbau prüfen."
[[ -f "$SRC/deploy/proxmox-create-lxc.sh" ]] || die "Im Paket fehlt deploy/proxmox-create-lxc.sh."

say "Container einrichten und App installieren"
CTID="$TARGET_CTID" \
IP_CIDR="$IP_CIDR" \
GATEWAY="$GATEWAY" \
CT_HOSTNAME="$CT_HOSTNAME" \
STORAGE="$STORAGE" \
TEMPLATE_STORAGE="$TEMPLATE_STORAGE" \
BRIDGE="$BRIDGE" \
CT_MEMORY="$CT_MEMORY" \
CT_CORES="$CT_CORES" \
CT_DISK="$CT_DISK" \
HTTPS_PORT="$HTTPS_PORT" \
HTTP_PORT="$HTTP_PORT" \
NODE_VERSION="$NODE_VERSION" \
DEBIAN_MAJOR="$DEBIAN_MAJOR" \
UNPRIVILEGED="$UNPRIVILEGED" \
FEATURES="$FEATURES" \
APPARMOR_UNCONFINED="$APPARMOR_UNCONFINED" \
SWAP="$SWAP" \
APP_TARBALL="$TARBALL" \
bash "$SRC/deploy/proxmox-create-lxc.sh"

cat <<INFO

Konten im Familienplan (Startpasswort jeweils "blaschke", beim ersten Login ändern):
  markus  (Admin)   babsi (Admin)   julia (Kind)   manuel (Kind)

Eigene Aufgabenlisten übernehmen:
  1. Auf dem alten Gerät: Zahnrad → Archiv → "Sicherung herunterladen".
  2. Im neuen Container: anmelden, Zahnrad → Archiv → Datei importieren.
     (Konten und Passwörter werden dabei nie überschrieben.)

Nützliche Befehle auf dem Host:
  pct enter $TARGET_CTID                        # in den Container
  journalctl -u family-home -f                  # Logs (im Container)
  bash -c "\$(curl -fsSL $SCRIPT_URL)" --update  # später: Code erneuern, Daten bleiben
INFO