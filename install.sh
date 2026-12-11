#!/usr/bin/env bash
# Familienplan – Installation in einem fertigen Debian-Container (oder -Server).
#
# Auf dem DEBIAN-SYSTEM als root ausführen (nicht auf dem Proxmox-Host):
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
#
# Das Skript holt die App aus dem (privaten) Repository, installiert die Pakete,
# richtet Node.js in der neuesten LTS-Version, Dienstbenutzer, Datenordner,
# Zertifikat und den systemd-Dienst ein und prüft am Ende die Erreichbarkeit.
#
# Optionen: --probe, --dry-run, --token <PAT>, --repo, --ref, --https-port,
#           --http-port, --node-version, --update, --help
set -euo pipefail

APP_REPO="${APP_REPO:-acdcnow/family-home}"
APP_REF="${APP_REF:-main}"
SCRIPT_URL="${SCRIPT_URL:-https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh}"

APP_DIR="${APP_DIR:-/opt/family-home}"
DATA_DIR="${DATA_DIR:-/var/lib/family-home}"
CERT_DIR="${CERT_DIR:-/etc/family-home/certs}"
SERVICE_USER="${SERVICE_USER:-familienplan}"
HTTPS_PORT="${HTTPS_PORT:-443}"
HTTP_PORT="${HTTP_PORT:-80}"
NODE_VERSION="${NODE_VERSION:-lts}"

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
PROBE_ONLY=0
DRY_RUN=0
UPDATE_ONLY=0

WORK_DIR=""
# return 0 ist wichtig: ein fehlschlagender Befehl im EXIT-Trap würde den
# Erfolgs-Status des Skripts auf 1 setzen.
cleanup() { [[ -n "$WORK_DIR" ]] && rm -rf "$WORK_DIR"; return 0; }
trap cleanup EXIT

say() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '\033[1;33m  %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }
kv() { printf '  %-22s %s\n' "$1" "$2"; }

# Erlaubt "bash -c \"$(curl …)\" --update": dort landet die Option in $0.
[[ "${0:-}" == -* ]] && set -- "$0" "$@"

usage() {
  cat <<'TEXT'
Familienplan – Installation im Debian-Container

  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"

Optionen:
  --probe             nur prüfen, ob dieses System für die App passt (ohne Token)
  --dry-run           zeigen, was passieren würde – ohne Änderungen
  --update            Code und Dienst erneuern, Daten bleiben erhalten
  --token <PAT>       GitHub-Token (sonst $GH_TOKEN, $GITHUB_TOKEN oder Abfrage)
  --repo <owner/name> anderes Quell-Repository (Standard: acdcnow/family-home)
  --ref <branch>      anderer Zweig (Standard: main)
  --https-port <n>    Port für HTTPS (Standard: 443)
  --http-port <n>     Port für die HTTP-Weiterleitung (Standard: 80)
  --node-version <x>  lts (Standard), current oder eine Nummer wie 24
  --help

Umgebung: APP_DIR, DATA_DIR, CERT_DIR, SERVICE_USER, HTTPS_PORT, HTTP_PORT,
  NODE_VERSION
TEXT
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --probe|--check) PROBE_ONLY=1 ;;
    --dry-run|--dry) DRY_RUN=1 ;;
    --update) UPDATE_ONLY=1 ;;
    --token) TOKEN="${2:-}"; shift ;;
    --token=*) TOKEN="${1#*=}" ;;
    --repo) APP_REPO="${2:-}"; shift ;;
    --repo=*) APP_REPO="${1#*=}" ;;
    --ref) APP_REF="${2:-}"; shift ;;
    --ref=*) APP_REF="${1#*=}" ;;
    --https-port) HTTPS_PORT="${2:-}"; shift ;;
    --https-port=*) HTTPS_PORT="${1#*=}" ;;
    --http-port) HTTP_PORT="${2:-}"; shift ;;
    --http-port=*) HTTP_PORT="${1#*=}" ;;
    --node-version) NODE_VERSION="${2:-}"; shift ;;
    --node-version=*) NODE_VERSION="${1#*=}" ;;
    --help|-h) usage; exit 0 ;;
    *) die "Unbekannte Option: $1 (--help zeigt alle)" ;;
  esac
  shift
done

if [[ "$HTTPS_PORT" =~ ^[0-9]+$ && "$HTTP_PORT" =~ ^[0-9]+$ ]]; then
  [[ "$HTTPS_PORT" != "$HTTP_PORT" ]] || die "HTTPS- und HTTP-Port dürfen nicht gleich sein."
else
  die "Ports müssen Zahlen sein (HTTPS_PORT=$HTTPS_PORT, HTTP_PORT=$HTTP_PORT)."
fi

# ------------------------------------------------------------ Systemprüfung ---
debian_major() {
  [[ -r /etc/debian_version ]] || return 0
  sed -n 's/^\([0-9][0-9]*\).*/\1/p' /etc/debian_version | head -n1
}
free_mb() { df -Pm "$1" 2>/dev/null | awk 'NR==2 {print $4}' || true; }
port_busy() { ss -H -tln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1\$"; }

probe_system() {
  local major
  major="$(debian_major)"
  printf '\n\033[1;36m== Systemprüfung: passt dieses System für die App?\033[0m\n'
  kv "Debian" "${major:-unbekannt} ($(cat /etc/debian_version 2>/dev/null || echo '?'))"
  kv "Architektur" "$(dpkg --print-architecture 2>/dev/null || uname -m)"
  kv "Kernel" "$(uname -r)"
  kv "systemd" "$(systemctl --version 2>/dev/null | head -n1 || echo 'fehlt')"
  kv "RAM gesamt" "$(awk '/MemTotal/ {printf "%d MB", $2/1024}' /proc/meminfo 2>/dev/null || echo '?')"
  kv "Platz in /opt" "$(free_mb /opt) MB"
  kv "Platz in /var" "$(free_mb /var) MB"
  kv "Node.js" "$(node --version 2>/dev/null || echo 'nicht installiert (wird eingerichtet)')"
  if port_busy "$HTTPS_PORT"; then
    kv "Port $HTTPS_PORT" "belegt"
  else
    kv "Port $HTTPS_PORT" "frei"
  fi
  if port_busy "$HTTP_PORT"; then
    kv "Port $HTTP_PORT" "belegt"
  else
    kv "Port $HTTP_PORT" "frei"
  fi

  printf '\n'
  local ok=1
  if [[ -z "$major" ]]; then
    warn "Kein Debian erkennbar – das Skript ist für Debian 12/13 gedacht."
    ok=0
  elif [[ "$major" -lt 12 ]]; then
    warn "Debian $major ist älter als 12 – Node.js-LTS läuft dort nicht mehr sauber. Debian 13 empfohlen."
    ok=0
  fi
  if [[ ! -d /run/systemd/system ]]; then
    warn "systemd läuft hier nicht (PID 1 ist nicht systemd) – der Dienst kann nicht eingerichtet werden."
    ok=0
  fi
  if [[ "$(free_mb /opt)" =~ ^[0-9]+$ ]] && [[ "$(free_mb /opt)" -lt 500 ]]; then
    warn "Unter 500 MB frei in /opt – das ist knapp (Node.js + Pakete)."
    ok=0
  fi
  if [[ "$ok" == "1" ]]; then
    printf '\033[1;32mFazit: System passt – Installation kann starten.\033[0m\n'
  else
    printf '\033[1;31mFazit: Bitte die Punkte oben klären.\033[0m\n'
  fi
  return 0
}

if [[ "$PROBE_ONLY" -eq 1 ]]; then
  probe_system
  exit 0
fi

# --------------------------------------------------------------- Grundlagen ---
# FH_ALLOW_NONROOT/FH_SKIP_SYSTEMD sind nur für die Stub-Tests gedacht
# (tools/installer-check.mjs), nicht für den echten Betrieb.
if [[ "${FH_ALLOW_NONROOT:-0}" != "1" ]]; then
  [[ $EUID -eq 0 ]] || die "Bitte als root im Debian-Container ausführen."
fi
command -v apt-get >/dev/null || die "apt-get fehlt – das Skript ist für Debian gedacht."
if [[ "${FH_SKIP_SYSTEMD:-0}" != "1" && ! -d /run/systemd/system ]]; then
  die "systemd läuft nicht – ohne systemd kann der Dienst nicht eingerichtet werden."
fi
for tool in curl tar; do
  command -v "$tool" >/dev/null || die "$tool fehlt – 'apt-get install -y $tool' ausführen."
done

DEB_MAJOR="$(debian_major)"
if [[ -n "$DEB_MAJOR" && "$DEB_MAJOR" -lt 12 ]]; then
  warn "Debian $DEB_MAJOR erkannt – empfohlen ist Debian 13 (12 funktioniert ebenfalls)."
fi

say "Pakete einrichten (curl, CA-Zertifikate, openssl, gnupg)"
export DEBIAN_FRONTEND=noninteractive
if [[ "$DRY_RUN" -eq 0 ]]; then
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl gnupg openssl >/dev/null
fi
info "erledigt"

# -------------------------------------------------------------------- Token ---
api_status() { # $1 = API-Pfad → HTTP-Code (000 bei Netzfehler)
  curl -sS -o /dev/null -w '%{http_code}' --max-time 20 \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com$1" 2>/dev/null || true
}

token_hint() {
  cat >&2 <<'HINT'

   Token erstellen (einmalig, 2 Minuten):
     1. https://github.com/settings/personal-access-tokens  -> Fine-grained token
     2. Repository access: "Only select repositories" -> acdcnow/family-home
     3. Permissions -> Repository permissions -> Contents: Read-only
     4. Generate token -> Wert kopieren (beginnt mit github_pat_)

   Der Token wird nur für diesen Download benutzt und nirgends gespeichert.
HINT
}

preflight_access() {
  local code
  code="$(api_status "/repos/$APP_REPO")"
  case "$code" in
    200) info "Zugriff auf $APP_REPO bestätigt" ;;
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
    000) die "api.github.com ist nicht erreichbar – Internet/DNS im Container prüfen." ;;
    *)   die "GitHub antwortet mit HTTP $code – Token und Repository-Name prüfen." ;;
  esac
}

get_token() {
  if [[ -n "$TOKEN" ]]; then
    printf '%s' "$TOKEN"
    return 0
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf '%s' ""
    return 0
  fi
  local t
  printf '\n  GitHub-Token für %s (Eingabe bleibt unsichtbar): ' "$APP_REPO" >&2
  if ! read -rs t; then
    printf '\n' >&2
    return 1
  fi
  printf '\n' >&2
  printf '%s' "$t"
}

download_app() { # setzt SRC auf das entpackte Verzeichnis
  local tarball="$WORK_DIR/app.tar.gz" code src
  mkdir -p "$WORK_DIR"
  SRC=""
  say "App herunterladen ($APP_REPO @ $APP_REF)"
  if [[ -n "$TOKEN" ]]; then
    code="$(curl -sS -L --max-time 300 -o "$tarball" -w '%{http_code}' \
      -H "Authorization: Bearer $TOKEN" \
      -H 'Accept: application/vnd.github+json' \
      "https://api.github.com/repos/$APP_REPO/tarball/$APP_REF" 2>/dev/null || true)"
    if [[ "$code" != "200" || ! -s "$tarball" ]]; then
      printf '\n\033[1;31m!! Download aus %s fehlgeschlagen (HTTP %s).\033[0m\n' "$APP_REPO" "${code:-000}" >&2
      token_hint
      exit 1
    fi
  else
    if ! curl -fsSL --max-time 300 -o "$tarball" \
        "https://github.com/$APP_REPO/archive/refs/heads/$APP_REF.tar.gz"; then
      printf '\n\033[1;31m!! %s ist privat (oder offline) – ohne Token geht es nicht.\033[0m\n' "$APP_REPO" >&2
      token_hint
      exit 1
    fi
  fi
  info "Paket: $(du -h "$tarball" | cut -f1)"

  say "Paket entpacken"
  mkdir -p "$WORK_DIR/src"
  tar -xzf "$tarball" -C "$WORK_DIR/src"
  src="$(find "$WORK_DIR/src" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [[ -n "$src" && -f "$src/server.mjs" ]] || die "Im Paket fehlt server.mjs – Repository-Aufbau prüfen."
  [[ -f "$src/deploy/install-in-lxc.sh" ]] || die "Im Paket fehlt deploy/install-in-lxc.sh."
  SRC="$src"
}

# --------------------------------------------------------------- Version ---
# Notiert den installierten Commit, damit "family-home-update --check" sofort
# sagen kann, ob es etwas Neues gibt. Ohne Token/API bleibt der Eintrag weg.
write_install_info() { # nur nach einer echten Installation
  [[ -d /etc/family-home ]] || return 0
  local sha
  sha="$(curl -fsS --max-time 20 \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/$APP_REPO/commits/$APP_REF" 2>/dev/null \
    | tr ',' '\n' \
    | sed -n 's/.*"sha"[[:space:]]*:[[:space:]]*"\([0-9a-f]\{7,40\}\)".*/\1/p' \
    | head -n 1)"
  [[ -n "$sha" ]] || return 0
  {
    printf 'sha=%s\n' "$sha"
    printf 'ref=%s\n' "$APP_REF"
    printf 'repo=%s\n' "$APP_REPO"
    printf 'installed=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  } > /etc/family-home/install-info
  chmod 0644 /etc/family-home/install-info
  info "Stand: ${sha:0:12} in /etc/family-home/install-info"
  return 0
}

# --------------------------------------------------------------- Installation ---
if [[ "$UPDATE_ONLY" -eq 1 ]]; then
  [[ -f "$APP_DIR/server.mjs" ]] || die "$APP_DIR enthält keine Installation (server.mjs fehlt)."
  say "Update der bestehenden Installation in $APP_DIR"
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
  say "Probelauf – es wird nichts verändert"
  info "Repository:  $APP_REPO @ $APP_REF"
  info "Ziel:        $APP_DIR"
  info "Daten:       $DATA_DIR"
  info "Zertifikat:  $CERT_DIR"
  info "Dienst:      family-home.service (Benutzer $SERVICE_USER)"
  info "Ports:       $HTTPS_PORT HTTPS, $HTTP_PORT HTTP"
  info "Node.js:     $NODE_VERSION"
  info "Aufruf:      deploy/install-in-lxc.sh mit diesen Werten"
  exit 0
fi

TOKEN="$(get_token)" || die "Ohne Token lässt sich das private Repository nicht laden."
preflight_access
WORK_DIR="$(mktemp -d)"
download_app
[[ -n "$SRC" ]] || die "App-Paket konnte nicht entpackt werden."

say "App nach $APP_DIR kopieren"
install -d -m 0755 -o root -g root "$APP_DIR"
if [[ "$UPDATE_ONLY" -eq 1 ]]; then
  # deploy/ und Doku mitnehmen, Daten und Zertifikate bleiben unberührt.
  cp -a "$SRC"/. "$APP_DIR"/
else
  find "$APP_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
  cp -a "$SRC"/. "$APP_DIR"/
fi
info "$(find "$APP_DIR" -maxdepth 1 -type f | wc -l) Dateien im App-Verzeichnis"

say "Abhängigkeiten installieren und Dienst einrichten"
if [[ "${FH_SKIP_INSTALL:-0}" == "1" ]]; then
  # Nur für die Stub-Tests (tools/installer-check.mjs).
  info "FH_SKIP_INSTALL=1 – Aufruf wird nur angezeigt"
  info "env APP_DIR=$APP_DIR DATA_DIR=$DATA_DIR CERT_DIR=$CERT_DIR HTTPS_PORT=$HTTPS_PORT HTTP_PORT=$HTTP_PORT NODE_VERSION=$NODE_VERSION bash $APP_DIR/deploy/install-in-lxc.sh"
else
  export APP_DIR DATA_DIR CERT_DIR SERVICE_USER HTTPS_PORT HTTP_PORT NODE_VERSION
  bash "$APP_DIR/deploy/install-in-lxc.sh"
  write_install_info
fi

cat <<INFO

Konten im Familienplan (Startpasswort jeweils "blaschke", beim ersten Login ändern):
  markus  (Admin)   babsi (Admin)   julia (Kind)   manuel (Kind)

Eigene Aufgabenlisten übernehmen:
  1. Auf dem alten Gerät: Einstellungen -> Archiv -> "Sicherung herunterladen".
  2. Hier anmelden, Einstellungen -> Archiv -> Datei importieren.

Später aktualisieren (Daten bleiben erhalten):
  family-home-update                 # auf dem Server, lädt den neuesten Stand
  family-home-update --check         # nur nachsehen, ob es etwas Neues gibt

  bash -c "\$(curl -fsSL $SCRIPT_URL)" --update

Wenn etwas klemmt:
  bash -c "\$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/diagnose.sh)"

Hilfe zu allen Optionen:  $SCRIPT_URL --help
INFO
