#!/usr/bin/env bash
# Sammelt alles, was man braucht, wenn ein Proxmox-Container nicht startet.
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/diagnose.sh)"
#   bash -c "$(curl -fsSL …/diagnose.sh)" [CTID]     # anderer Container, Standard 130
#
# Das Skript ändert nichts, es liest nur. Ausgabe komplett kopieren und
# weitergeben – darin steht die Ursache (Proxmox-Version, Storage-Dateisystem,
# AppArmor, User-Namespaces, Journal des Containers).
set -uo pipefail

CTID="${1:-}"
if [[ -z "$CTID" ]]; then
  CTID="$(pct list 2>/dev/null | awk 'NR>1 {print $1}' | head -n1 || true)"
  CTID="${CTID:-130}"
fi

head2() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
kv() { printf '  %-24s %s\n' "$1" "$2"; }
try() {
  if command -v "$1" >/dev/null 2>&1; then
    "$@" 2>&1 || true
  else
    printf '  (%s ist auf diesem System nicht vorhanden)\n' "$1"
  fi
}

head2 "Familienplan – Diagnose für Container $CTID"
kv "Datum" "$(date -Is 2>/dev/null || date)"
kv "Host" "$(hostname 2>/dev/null || echo unbekannt)"
kv "Kernel" "$(uname -r 2>/dev/null || echo unbekannt)"
kv "Architektur" "$(dpkg --print-architecture 2>/dev/null || uname -m 2>/dev/null || echo unbekannt)"
kv "Proxmox" "$(pveversion 2>/dev/null | head -n1 || echo 'pveversion fehlt')"
kv "LXC" "$(lxc-start --version 2>/dev/null || echo unbekannt)"
kv "AppArmor aktiv" "$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null || echo unbekannt)"
kv "User-Namespaces" "$(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo unbekannt)"
kv "cgroup" "$(stat -fc %T /sys/fs/cgroup 2>/dev/null || echo unbekannt)"
kv "Systemd (Host)" "$(systemctl --version 2>/dev/null | head -n1 || echo unbekannt)"

head2 "Proxmox im Detail"
try pveversion -v | head -n 25

head2 "Storages"
try pvesm status

head2 "Container $CTID"
CONF="$(pct config "$CTID" 2>&1 || true)"
printf '%s\n' "$CONF" | sed 's/^/  /'
kv "Status" "$(pct status "$CTID" 2>/dev/null || echo 'unbekannt')"

# Storage der Wurzel-Disk und dessen Dateisystem bestimmen: Container-Disks
# brauchen chown/mknod/xattr, deshalb scheitern NTFS/exFAT/CIFS-Mounts.
ROOTFS_LINE="$(printf '%s\n' "$CONF" | grep -E '^rootfs:' || true)"
VOLID="$(printf '%s\n' "$ROOTFS_LINE" | sed -n 's/.*rootfs: *\([^,]*\).*/\1/p')"
if [[ -n "$VOLID" ]]; then
  head2 "Wurzel-Disk"
  kv "Volume" "$VOLID"
  kv "Storage-Typ" "$(pvesm status 2>/dev/null | awk -v s="${VOLID%%:*}" 'NR>1 && $1==s {print $2}' || true)"
  ROOTPATH="$(pvesm path "$VOLID" 2>/dev/null || true)"
  kv "Pfad" "${ROOTPATH:-unbekannt}"
  if [[ -n "$ROOTPATH" && -e "$ROOTPATH" ]]; then
    kv "Dateisystem" "$(stat -fc '%T' "$ROOTPATH" 2>/dev/null || echo unbekannt)"
    kv "Mount-Optionen" "$(findmnt -no FSTYPE,OPTIONS --target "$ROOTPATH" 2>/dev/null | head -n1 || echo unbekannt)"
  fi
fi

head2 "Journal (pve-container@$CTID)"
try journalctl -u "pve-container@$CTID" -n 80 --no-pager

head2 "Kernel-Meldungen"
try dmesg | tail -n 40

head2 "Fazit"
major="$(pveversion 2>/dev/null | sed -n 's|^pve-manager/\([0-9][0-9]*\).*|\1|p' | head -n1 || true)"
apparmor="$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null || true)"
userns="$(cat /proc/sys/user/max_user_namespaces 2>/dev/null || true)"
fstype=""
if [[ -n "${ROOTPATH:-}" && -e "${ROOTPATH:-}" ]]; then
  fstype="$(stat -fc '%T' "$ROOTPATH" 2>/dev/null || true)"
fi

hint() { printf '  - %s\n' "$*"; }
if [[ -z "$major" ]]; then
  hint "pveversion fehlt: das ist kein vollständiges Proxmox VE. Container-Start ist dort nicht möglich."
elif [[ "$major" -lt 9 ]]; then
  hint "Proxmox VE $major: Debian-13-Container (systemd 257) starten dort NICHT."
  hint "Neu bauen mit Debian 12:  DEBIAN_MAJOR=12 bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)\""
fi
if [[ "$apparmor" == "N" ]]; then
  hint "AppArmor ist deaktiviert -> beim Bauen APPARMOR_UNCONFINED=1 setzen."
fi
if [[ "$userns" =~ ^[0-9]+$ && "$userns" -eq 0 ]]; then
  hint "User-Namespaces gesperrt -> beim Bauen PRIVILEGED=1 setzen."
fi
case "$fstype" in
  ntfs*|exfat*|vfat*|cifs*|smb*|nfs*|fuseblk*)
    hint "Die Wurzel-Disk liegt auf $fstype – dort kann ein Container nicht starten."
    hint "Anderen Storage wählen (local-btrfs, local-lvm, local-zfs) und neu bauen."
    ;;
esac
if printf '%s\n' "$CONF" | grep -q 'features:' && ! printf '%s\n' "$CONF" | grep -q 'features:.*nesting'; then
  hint "Im Container fehlt nesting (Debian 13 braucht es) – mit FEATURES=nesting=1 neu bauen."
fi
hint "Wenn nicht eindeutig: diese komplette Ausgabe weitergeben."

cat <<'INFO'

  Neu bauen (Container wird dabei neu angelegt, Daten im Container gehen verloren):
    pct destroy <CTID> && bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"

  Varianten für die Umgebung davor:
    DEBIAN_MAJOR=12      Debian 12 statt 13 (bei Proxmox VE 8 und älter)
    PRIVILEGED=1         ohne User-Namespace
    APPARMOR_UNCONFINED=1  ohne AppArmor-Profil
INFO
