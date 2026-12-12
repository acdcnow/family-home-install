#!/usr/bin/env bash
# Familienplan – Update-Werkzeug einrichten und ausführen.
#
# Auf dem DEBIAN-System (Container/Server) als root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/update.sh)"
#
# Der Einzeiler ist für bestehende Installationen gedacht: er holt das
# Update-Werkzeug (deploy/family-home-update.sh) aus dem Quell-Repository,
# legt es als /usr/local/sbin/family-home-update ab und startet es sofort.
# Ist das Werkzeug schon vorhanden, wird es direkt ausgeführt – ohne Download.
#
# Optionen: --token <PAT>, --repo, --ref, --refresh, --help
# Alle anderen Optionen gehen an family-home-update (--check, --force,
# --no-restart, --save-token).
set -euo pipefail

APP_REPO="${APP_REPO:-acdcnow/family-home}"
APP_REF="${APP_REF:-main}"
APP_DIR="${APP_DIR:-/opt/family-home}"
CONFIG_DIR="${CONFIG_DIR:-/etc/family-home}"
TOOL_DIR="${TOOL_DIR:-/usr/local/lib/family-home}"
TOOL="$TOOL_DIR/family-home-update.sh"
WRAPPER="${WRAPPER:-/usr/local/sbin/family-home-update}"
TOKEN_FILE="$CONFIG_DIR/github-token"

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
REFRESH=0
FORWARD=()
WORK_DIR=""
SRC=""

cleanup() { [[ -n "$WORK_DIR" ]] && rm -rf "$WORK_DIR"; return 0; }
trap cleanup EXIT

say() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
die() { printf '\n\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }

[[ "${0:-}" == -* ]] && set -- "$0" "$@"

usage() {
  cat <<'TEXT'
Familienplan – Update-Werkzeug einrichten und ausführen

  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/update.sh)"

Optionen:
  --token <PAT>        GitHub-Token (sonst $GH_TOKEN, /etc/family-home/github-token oder Abfrage)
  --repo <owner/name>  anderes Quell-Repository
  --ref <branch>       anderer Zweig (Standard: main)
  --refresh            Werkzeug neu holen, auch wenn es schon installiert ist
  --help

Weitere Optionen gehen an family-home-update:
  --check              nur prüfen, ob eine neue Version bereitliegt
  --force              auch installieren, wenn der Stand gleich ist
  --no-restart         Dateien tauschen, Dienst nicht neu starten
  --save-token         Token in /etc/family-home/github-token ablegen
TEXT
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --token) TOKEN="${2:-}"; FORWARD+=("--token" "${2:-}"); shift ;;
    --token=*) TOKEN="${1#*=}"; FORWARD+=("$1") ;;
    --repo) APP_REPO="${2:-}"; shift ;;
    --repo=*) APP_REPO="${1#*=}" ;;
    --ref) APP_REF="${2:-}"; shift ;;
    --ref=*) APP_REF="${1#*=}" ;;
    --refresh) REFRESH=1 ;;
    --help|-h) usage; exit 0 ;;
    *) FORWARD+=("$1") ;;
  esac
  shift
done

# --------------------------------------------------------------- Grundlagen ---
if [[ "${FH_ALLOW_NONROOT:-0}" != "1" ]]; then
  [[ $EUID -eq 0 ]] || die "Bitte als root ausführen (sudo bash -c \"\$(curl -fsSL …/update.sh)\")."
fi
for tool in curl tar; do
  command -v "$tool" >/dev/null || die "$tool fehlt – 'apt-get install -y $tool' ausführen."
done
[[ -f "$APP_DIR/server.mjs" ]] || die "$APP_DIR enthält keine Installation – zuerst install.sh ausführen."

run_tool() {
  if [[ "$TOKEN" != "${GH_TOKEN:-}" ]]; then
    export GH_TOKEN="$TOKEN"
  fi
  if (( ${#FORWARD[@]} > 0 )); then
    exec bash "$TOOL" "${FORWARD[@]}"
  fi
  exec bash "$TOOL"
}

if [[ -f "$TOOL" && "$REFRESH" -eq 0 ]]; then
  say "Update-Werkzeug ist vorhanden"
  info "Neu holen: update.sh --refresh"
  run_tool
fi

# -------------------------------------------------------------------- Token ---
if [[ -z "$TOKEN" && -f "$TOKEN_FILE" ]]; then
  TOKEN="$(tr -d '\r\n' < "$TOKEN_FILE")"
fi
if [[ -z "$TOKEN" ]]; then
  printf '\n  GitHub-Token für %s (Eingabe bleibt unsichtbar): ' "$APP_REPO" >&2
  read -rs TOKEN || true
  printf '\n' >&2
fi
[[ -n "$TOKEN" ]] || die "Ohne Token lässt sich das private Repository nicht laden."

api_code() {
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
HINT
}

# --------------------------------------------------------------- Herunterladen ---
say "Update-Werkzeug holen ($APP_REPO @ $APP_REF)"
code="$(api_code "/repos/$APP_REPO")"
case "$code" in
  200) info "Zugriff bestätigt" ;;
  401) printf '\n\033[1;31m!! Der GitHub-Token ist ungültig oder abgelaufen.\033[0m\n' >&2; token_hint; exit 1 ;;
  404) printf '\n\033[1;31m!! Der GitHub-Token hat keinen Zugriff auf %s.\033[0m\n' "$APP_REPO" >&2
       printf '   Fine-grained Tokens antworten in dem Fall absichtlich mit 404.\n' >&2
       token_hint; exit 1 ;;
  403) die "GitHub verweigert den Zugriff (403) – meist ein Rate-Limit. Kurz warten." ;;
  000) die "api.github.com ist nicht erreichbar – Internet/DNS prüfen." ;;
  *)   die "GitHub antwortet mit HTTP ${code:-?} – Token und Repository prüfen." ;;
esac

WORK_DIR="$(mktemp -d)"
TARBALL="$WORK_DIR/app.tar.gz"
dl_code="$(curl -sS -L --max-time 300 -o "$TARBALL" -w '%{http_code}' \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Accept: application/vnd.github+json' \
  "https://api.github.com/repos/$APP_REPO/tarball/$APP_REF" 2>/dev/null || true)"
if [[ "$dl_code" != "200" || ! -s "$TARBALL" ]]; then
  die "Download aus $APP_REPO fehlgeschlagen (HTTP ${dl_code:-000}) – Token prüfen."
fi
info "Paket: $(du -h "$TARBALL" | cut -f1)"

mkdir -p "$WORK_DIR/src"
tar -xzf "$TARBALL" -C "$WORK_DIR/src"
SRC="$(find "$WORK_DIR/src" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
[[ -n "$SRC" && -f "$SRC/deploy/family-home-update.sh" ]] \
  || die "Im Paket fehlt deploy/family-home-update.sh – Repository-Aufbau prüfen."

# --------------------------------------------------------------- Einrichten ---
say "Update-Werkzeug einrichten"
install -d -m 0755 "$TOOL_DIR"
install -m 0755 "$SRC/deploy/family-home-update.sh" "$TOOL"
install -d -m 0755 "$(dirname "$WRAPPER")"
cat > "$WRAPPER" <<WRAP
#!/usr/bin/env bash
exec bash "$TOOL" "\$@"
WRAP
chmod 0755 "$WRAPPER"
info "Befehl: family-home-update (Kopie: $TOOL)"

say "Update starten"
run_tool
