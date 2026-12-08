#!/usr/bin/env bash
# Prüft eine bestehende Familienplan-Installation im Debian-Container.
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/diagnose.sh)"
#
# Das Skript ändert nichts, es liest nur: Dienststatus, Journal, Ports,
# Zertifikat, Daten, Node.js, Platz – und sagt am Ende, was zu tun ist.
set -uo pipefail

APP_DIR="${APP_DIR:-/opt/family-home}"
DATA_DIR="${DATA_DIR:-/var/lib/family-home}"
CERT_DIR="${CERT_DIR:-/etc/family-home/certs}"
SERVICE="family-home.service"
HTTPS_PORT="${HTTPS_PORT:-443}"

head2() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
kv() { printf '  %-22s %s\n' "$1" "$2"; }
has() { command -v "$1" >/dev/null 2>&1; }
try() {
  if has "$1"; then
    "$@" 2>&1 || true
  else
    printf '  (%s ist nicht vorhanden)\n' "$1"
  fi
}

head2 "Familienplan – Diagnose"
kv "Datum" "$(date -Is 2>/dev/null || date)"
kv "Host" "$(hostname 2>/dev/null || echo unbekannt)"
kv "Debian" "$(cat /etc/debian_version 2>/dev/null || echo unbekannt)"
kv "Architektur" "$(dpkg --print-architecture 2>/dev/null || uname -m)"
kv "Kernel" "$(uname -r)"
kv "systemd" "$(systemctl --version 2>/dev/null | head -n1 || echo 'fehlt')"
kv "Node.js" "$(node --version 2>/dev/null || echo 'nicht installiert')"
kv "App-Verzeichnis" "$([[ -f $APP_DIR/server.mjs ]] && echo "ok ($APP_DIR)" || echo "FEHLT: $APP_DIR/server.mjs")"
kv "Daten" "$([[ -f $DATA_DIR/state.json ]] && echo "$(du -h "$DATA_DIR/state.json" 2>/dev/null | cut -f1) in $DATA_DIR" || echo "noch keine ($DATA_DIR)")"
kv "Platz /opt" "$(df -Pm /opt 2>/dev/null | awk 'NR==2 {print $4" MB frei"}' || echo '?')"

head2 "Dienst $SERVICE"
if has systemctl; then
  systemctl --no-pager --full status "$SERVICE" 2>&1 | head -n 18 || true
  printf '\n  aktiv: %s / %s\n' \
    "$(systemctl is-active "$SERVICE" 2>/dev/null || echo unbekannt)" \
    "$(systemctl is-enabled "$SERVICE" 2>/dev/null || echo unbekannt)"
else
  printf '  systemctl fehlt – ohne systemd gibt es keinen Dienst.\n'
fi

head2 "Journal (letzte 40 Zeilen)"
try journalctl -u "$SERVICE" -n 40 --no-pager

head2 "Ports"
if has ss; then
  ss -tlnp 2>/dev/null | grep -E ":(${HTTPS_PORT}|80|8080) " || printf '  (nichts auf %s/80/8080)\n' "$HTTPS_PORT"
else
  printf '  (ss fehlt – iproute2 installieren)\n'
fi

head2 "Zertifikat"
if [[ -f "$CERT_DIR/server.pem" ]]; then
  kv "Datei" "$CERT_DIR/server.pem"
  if has openssl; then
    kv "Gültig bis" "$(openssl x509 -enddate -noout -in "$CERT_DIR/server.pem" 2>/dev/null | cut -d= -f2 || echo '?')"
    kv "Aussteller" "$(openssl x509 -issuer -noout -in "$CERT_DIR/server.pem" 2>/dev/null | cut -d= -f2- || echo '?')"
  fi
  if [[ -f "$CERT_DIR/server-key.pem" ]]; then
    kv "Schlüssel" "vorhanden"
  else
    kv "Schlüssel" "FEHLT"
  fi
else
  kv "Datei" "FEHLT: $CERT_DIR/server.pem"
fi

head2 "Healthcheck"
if has curl; then
  out="$(curl -sk --max-time 8 "https://127.0.0.1:${HTTPS_PORT}/api/health" 2>&1 || true)"
  printf '  %s\n' "${out:-keine Antwort}"
else
  printf '  (curl fehlt)\n'
fi

head2 "Fazit"
hint() { printf '  - %s\n' "$*"; }
active="$(systemctl is-active "$SERVICE" 2>/dev/null || true)"
if [[ ! -f "$APP_DIR/server.mjs" ]]; then
  hint "App fehlt unter $APP_DIR – Installation ausführen:"
  hint "  bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)\""
fi
if [[ "$active" != "active" ]]; then
  hint "Der Dienst läuft nicht (Status: ${active:-unbekannt}) – Ursache steht im Journal oben."
  hint "Neu starten: systemctl restart $SERVICE"
fi
if [[ -f "$CERT_DIR/server.pem" ]] && has openssl; then
  if ! openssl x509 -checkend 2592000 -noout -in "$CERT_DIR/server.pem" >/dev/null 2>&1; then
    hint "Das Zertifikat läuft in unter 30 Tagen ab – neu erzeugen oder ersetzen."
  fi
fi
if has ss && ! ss -H -tln 2>/dev/null | grep -qE "[:.]${HTTPS_PORT}\$"; then
  hint "Auf Port $HTTPS_PORT lauscht nichts – Dienst gestoppt oder anderer Port."
fi
hint "Wenn nichts hilft: komplette Ausgabe weitergeben."

cat <<'INFO'

  Installation oder Update:
    bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)" --update

  Anderer HTTPS-Port (z. B. wenn 443 belegt ist):
    HTTPS_PORT=8443 bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
INFO
