# Familienplan – Ein-Befehl-Installation für Proxmox VE

Ein Befehl auf dem Proxmox-Host, danach läuft die Familien-Startseite als eigener
LXC-Container mit allem, was sie braucht:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
```

Das Skript fragt Container-ID und Netzwerk ab, holt die App aus dem (privaten)
Quell-Repository `acdcnow/family-home`, legt einen **Debian-13-Container** an und
installiert **Node.js in der neuesten LTS-Version**, Dienstbenutzer, Datenordner,
selbstsigniertes Zertifikat und einen `systemd`-Dienst mit Autostart und
Healthcheck. Am Ende steht die Adresse im Heimnetz.

## Token

Der Quellcode liegt in einem privaten Repository, deshalb braucht der Download
einmalig ein GitHub-Token:

GitHub → *Settings → Developer settings → Personal access tokens →
**Fine-grained tokens** → Generate new token*: Repository-Zugriff nur
`family-home`, Berechtigung **Contents: Read-only**, Gültigkeit z. B. 90 Tage.

Das Skript fragt den Token ab (Eingabe bleibt unsichtbar) und speichert ihn
nicht. Alternativ vorab setzen:

```bash
export GH_TOKEN=<token>
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
```

## Optionen

```bash
# ohne jede Rückfrage (Container-ID automatisch, DHCP, Standardgröße)
… install.sh --defaults

# nur zeigen, was passieren würde
… install.sh --dry-run

# später: Code und Dienst erneuern, Daten bleiben erhalten
… install.sh --update

# anderes Repository oder anderer Zweig
… install.sh --repo owner/name --ref main

# Hilfe
… install.sh --help
```

Umgebungsvariablen (statt Rückfragen): `CTID`, `CT_HOSTNAME`, `IP_CIDR`
(`dhcp` oder z. B. `192.168.1.50/24`), `GATEWAY`, `STORAGE`, `CT_MEMORY`,
`CT_CORES`, `CT_DISK`, `HTTPS_PORT`, `HTTP_PORT`, `NODE_VERSION`,
`DEBIAN_MAJOR`, `BRIDGE`.

```bash
# Beispiel: feste IP, mehr RAM, Port 8443
CTID=131 IP_CIDR=192.168.1.51/24 GATEWAY=192.168.1.1 CT_MEMORY=1024 HTTPS_PORT=8443 \
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
```

## Was danach zu tun ist

1. **Startpasswort ändern** – Konten `markus`, `babsi` (Admin), `julia`, `manuel`
   (Kinder); Startpasswort ist `blaschke`.
2. **Eigene Aufgabenlisten einspielen**: auf dem alten Gerät Zahnrad → *Archiv* →
   Sicherung herunterladen, im Container anmelden und dort importieren.
   Konten und Passwörter werden dabei nie überschrieben.
3. **Zertifikat**: das selbstsignierte Zertifikat erzeugt im Browser eine Warnung.
   Für warnungsfreien Zugriff die Zertifikatsdateien nach `/etc/family-home/certs`
   kopieren (`server.pem`, `server-key.pem`) und `systemctl restart family-home`.
4. **Feste Adresse**: im Router eine DHCP-Reservierung für die Container-MAC
   eintragen oder mit `IP_CIDR`/`GATEWAY` eine feste IP vergeben.

## Wie es funktioniert

`install.sh` ist eine Hülle um den Deploy-Ordner des Quell-Repositories:

1. Paket herunterladen (`api.github.com/repos/<repo>/tarball/<branch>`, mit Token)
   und im Temp-Verzeichnis entpacken – nach dem Lauf wird es gelöscht.
2. `deploy/proxmox-create-lxc.sh` mit den gewählten Werten aufrufen: Template
   suchen/laden, `pct create` (unprivileged, `onboot=1`), App nach
   `/opt/family-home` entpacken, IP ermitteln (DHCP oder fest).
3. `deploy/install-in-lxc.sh` im Container: Node.js-LTS über NodeSource,
   Benutzer `familienplan`, `/var/lib/family-home`, `/etc/family-home/certs`,
   `family-home.service`, Healthcheck.

Der Container braucht **512 MB RAM, 1 vCPU, 4 GB Disk**; die App selbst hat
**keine** npm-Abhängigkeiten.

## Wenn etwas klemmt

| Symptom | Ursache / Lösung |
| --- | --- |
| `curl: (22) … 404` oder „Download fehlgeschlagen" | Token fehlt/abgelaufen oder ohne Zugriff auf das Repository |
| `pct create … storage 'local-lvm' does not exist` | `STORAGE=<name>` setzen (`pvesm status` zeigt die Namen) |
| Container bekommt keine DHCP-Adresse | im Router nachsehen oder `IP_CIDR=192.168.x.y/24 GATEWAY=…` setzen |
| `debian-13-standard` nicht gefunden | `pveam update`; ältere Hosts: `DEBIAN_MAJOR=12` |
| Node.js-Installation scheitert | `NODE_VERSION=24` setzen (NodeSource hat noch kein Repository für die neueste Version) |
| Oberfläche meldet Zertifikatswarnung | erwartet bei selbstsigniertem Zertifikat (siehe oben) |

## Dateien

| Datei | Zweck |
| --- | --- |
| `install.sh` | Ein-Befehl-Installer für den Proxmox-Host (dieses Repository) |

Der eigentliche Code, die Tests und die ausführliche Anleitung liegen im
privaten Repository `acdcnow/family-home` (dort: `deploy/README.md`).
