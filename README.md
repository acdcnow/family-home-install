# Familienplan – Ein-Befehl-Installation für Proxmox VE

Ein Befehl auf dem Proxmox-Host, danach läuft die Familien-Startseite als eigener
LXC-Container mit allem, was sie braucht:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
```

Das Skript fragt Container-ID, **Storage für die Disk** und Netzwerk ab, holt die
App aus dem (privaten) Quell-Repository `acdcnow/family-home`, legt einen
**Debian-13-Container** an (auf Proxmox VE 8 und älter automatisch Debian 12) und
installiert **Node.js in der neuesten LTS-Version**, Dienstbenutzer, Datenordner,
selbstsigniertes Zertifikat und einen `systemd`-Dienst mit Autostart und
Healthcheck. Am Ende steht die Adresse im Heimnetz.

Bei der Storage-Frage stehen **alle Storages dieses Hosts** mit Typ und freiem
Platz zur Auswahl, z. B. `local-zfs (zfspool, 99 GiB frei)` oder
`local-btrfs (btrfs, 199 GiB frei)`. Es ist **kein** Storage eingebaut und keiner
vorbelegt – die Auswahl kommt ausschließlich aus `pvesm status`. Ein Name, der
nicht in der Liste steht, lässt sich über *Anderen Storage-Namen eingeben*
eintragen; er wird geprüft, und bei einem Tippfehler kommt die Liste erneut.

Nur wenn `STORAGE=<Name>` ausdrücklich gesetzt ist, ist dieser Wert im Menü
vorbelegt (und wird vorher geprüft). Ohne Rückfragen (`--defaults`) wird der
erste aktive Storage mit Inhalt *Disk image* genommen – auch das ist eine
Erkennung des Hosts, kein fester Name.

## Token

Der Quellcode liegt in einem privaten Repository, deshalb braucht der Download
einmalig ein GitHub-Token. Das Skript fragt ihn ab (Eingabe bleibt unsichtbar),
prüft **vor** dem Download den Zugriff und speichert ihn nicht.

**So bekommst du ihn:**

1. https://github.com/settings/personal-access-tokens öffnen →
   *Fine-grained tokens* → **Generate new token**
2. Name z. B. `familienplan-installer`, Gültigkeit z. B. 90 Tage
3. **Repository access** → *Only select repositories* → `acdcnow/family-home`
4. **Permissions → Repository permissions → Contents: Read-only**
   (sonst nichts nötig)
5. *Generate token* → Wert kopieren (beginnt mit `github_pat_`)

**Schon vorhandenen Token reparieren** (Wert bleibt gleich): in derselben Liste
auf den Token klicken, unter *Repository access* das Repository ergänzen bzw.
*Contents* auf *Read-only* stellen, **Save**.

> **404 beim Download?** Fine-grained Tokens antworten für Repositories, die sie
> nicht umfassen, absichtlich mit `404` (nicht mit `403`). Der Installer sagt das
> jetzt vor dem Download an, samt Hinweis, was fehlt. `401` heißt: Token
> ungültig oder abgelaufen.

Alternativ vorab setzen (z. B. in einem Skript):

```bash
export GH_TOKEN=<token>
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
```

## Optionen

```bash
# ohne jede Rückfrage (Container-ID automatisch, DHCP, Standardgröße)
… install.sh --defaults

# nur prüfen, ob der Host Container starten kann (ohne Token, ohne Download)
… install.sh --probe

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
(`dhcp` oder z. B. `192.168.1.50/24`), `GATEWAY`, `STORAGE`, `TEMPLATE_STORAGE`,
`CT_MEMORY`, `CT_CORES`, `CT_DISK`, `HTTPS_PORT`, `HTTP_PORT`, `NODE_VERSION`,
`DEBIAN_MAJOR`, `BRIDGE`, `PRIVILEGED=1`, `APPARMOR_UNCONFINED=1`, `FEATURES`,
`SWAP`.

```bash
# Beispiel: feste IP, mehr RAM, Port 8443
CTID=131 IP_CIDR=192.168.1.51/24 GATEWAY=192.168.1.1 CT_MEMORY=1024 HTTPS_PORT=8443 \
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"

# Beispiel: Disk fix auf den btrfs-Pool, ohne Rückfragen
STORAGE=local-btrfs \
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)" --defaults
```

## Wenn der Container nicht startet

Meldungen wie

```
sync_wait: 34 An error occurred in another process (expected sequence number 7)
__lxc_start: 2288 Failed to spawn container "130"
startup for container '130' failed
```

heißen: der Container ist angelegt, aber das **Hostsystem** konnte ihn nicht
starten – nicht die App. Der Installer erkennt das, bricht kontrolliert ab und
druckt automatisch `pct config`, den Dienststatus, das Journal, die letzten
Kernel-Meldungen – und, wenn ein bekanntes Muster im Journal steht, die passende
Ursache samt Fix.

### Erst diagnostizieren (ein Befehl, ohne Token, ändert nichts)

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/diagnose.sh)"
```

Das Skript liest nur und zeigt: Proxmox-Version, Kernel, Architektur,
AppArmor-Status, User-Namespaces, LXC-Version, alle Storages, die Konfiguration
des Containers **inklusive Dateisystem der Wurzel-Disk**, das Journal von
`pve-container@<ID>`, die letzten Kernel-Meldungen und am Ende ein Fazit mit den
konkreten nächsten Schritten. Andere Container-ID als Argument:
`… diagnose.sh 131`.

### Die drei echten Ursachen

**1. Proxmox VE älter als 9** (bei ARM-Boards und älteren Installationen üblich):
Debian 13 bringt systemd 257, das kann erst Proxmox VE 9 starten. Auf PVE 8 und
älter endet der Start genau mit `sync_wait: 34 … Failed to spawn`. Der Installer
prüft `pveversion` seit dieser Version selbst und nimmt dann **automatisch
Debian 12** – die App ist identisch. Manuell erzwingen:

```bash
pct destroy 130 && DEBIAN_MAJOR=12 bash -c "$(curl -fsSL …/install.sh)"
```

**2. Storage kann keine Container-Disks** (z. B. USB-Platte mit NTFS/exFAT,
CIFS-Freigabe): Container brauchen `chown`, `mknod` und xattrs. `diagnose.sh`
zeigt das Dateisystem der Wurzel-Disk. Lösung: auf `local-btrfs`, `local-lvm`
oder `local-zfs` installieren (der Installer fragt den Storage ab).

**3. AppArmor/User-Namespaces fehlen** (typisch ARM-Boards): dann
`APPARMOR_UNCONFINED=1` bzw. `PRIVILEGED=1` beim Bauen setzen.

### WARN: Systemd 257 detected

Kommt zusätzlich

```
WARN: Systemd 257 detected. You may need to enable nesting.
```

fehlt das Container-Feature `nesting`. Es ist seit dieser Version **Standard**;
nur mit `FEATURES=` (leer) wird es abgeschaltet.

Reparieren – ein Versuch pro Zeile, der Container wird dabei neu gebaut:

```bash
pct destroy 130 && bash -c "$(curl -fsSL …/install.sh)"                     # nesting ist Standard
pct destroy 130 && PRIVILEGED=1 bash -c "$(curl -fsSL …/install.sh)"        # ohne User-Namespace
pct destroy 130 && APPARMOR_UNCONFINED=1 bash -c "$(curl -fsSL …/install.sh)"  # ohne AppArmor-Profil
```

Weitere Stellschrauben:

| Variable / Option | Wirkung |
| --- | --- |
| `FEATURES` | Standard `nesting=1` (systemd 257); `FEATURES=` leer schaltet es ab, `FEATURES=keyctl=1` ist eine Alternative |
| `DEBIAN_MAJOR` | `13` – wird bei Proxmox VE < 9 automatisch auf `12` gestellt |
| `PRIVILEGED=1` bzw. `--privileged` | Container ohne User-Namespace – wenn der Host keine User-Namespaces kann |
| `APPARMOR_UNCONFINED=1` bzw. `--no-apparmor` | schreibt `lxc.apparmor.profile: unconfined` in die Container-Config |
| `STORAGE=<Name>` | Disk-Storage fest vorgeben (wird geprüft, sonst Liste der vorhandenen) |
| `SWAP=<MB>` | eigenes Swap-Limit setzen (Standard: Proxmox-Vorgabe) |
| `pvesm status`, `df -h` | Storage aktiv? Platz vorhanden? |

Erst prüfen, dann bauen:

```bash
bash -c "$(curl -fsSL …/install.sh)" --probe
```

`--probe` braucht **keinen Token**: es zeigt Kernel, Proxmox-Version,
AppArmor-Status, User-Namespaces, LXC-Version, Architektur und alle Storages samt
Inhaltstypen – und ein Fazit, ob der Host Container starten kann.

Diagnose nachträglich (auf dem Host, im entpackten Repository):

```bash
bash deploy/proxmox-create-lxc.sh --diagnose 130
```

### Wenn es auch privilegiert nicht startet

Dann liegt es am Host, nicht am Installer. `diagnose.sh` (oben) sammelt alles
Nötige. Manuell sind das diese Befehle:

```bash
uname -r                                  # Kernel
pveversion -v                              # welche Proxmox-Version genau?
journalctl -u pve-container@130 -n 80      # LXC-Fehler im Klartext
dmesg | tail -30                           # Kernel-/AppArmor-Meldungen
```

Typische Befunde:

- **`pveversion` meldet 8.x oder älter** → Debian 13 kann dort nicht starten;
  `DEBIAN_MAJOR=12` verwenden (macht der Installer inzwischen selbst).
- **`pveversion` schlägt fehl** → das ist kein vollständiges Proxmox VE (z. B.
  Proxmox auf einem ARM-Board). Dort fehlen oft AppArmor-Profile und LXC-Hooks;
  Container starten dann unabhängig von der App nicht.
- **`apparmor` nicht aktiv** (`aa-status`) → AppArmor im Host aktivieren oder
  `APPARMOR_UNCONFINED=1` beim Bauen setzen.
- **Wurzel-Disk auf `ntfs`/`exfat`/`cifs`** → anderer Storage nötig
  (`local-btrfs`, `local-lvm`, `local-zfs`).

Wenn LXC auf dem Host grundsätzlich nicht funktioniert, läuft die App genauso gut
**ohne Container**: eine Debian-VM (13 oder 12) anlegen und dort im entpackten
Repository

```bash
bash deploy/install-in-lxc.sh
```

ausführen – das Skript installiert Node.js, Dienstbenutzer, Zertifikate und den
systemd-Dienst; der Name kommt nur vom Container, nicht vom Skript.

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
| „Der GitHub-Token hat keinen Zugriff auf …" (404) | Fine-grained Token umfasst das Repository nicht → *Repository access* bzw. *Contents: Read-only* ergänzen |
| „Der GitHub-Token ist ungültig oder abgelaufen" (401) | neuen Token erzeugen |
| `pct create … does not exist` | Storage-Namen prüfen – `pvesm status` zeigt alle Namen; der Installer prüft `STORAGE` bereits vorher und listet die vorhandenen auf |
| Container bekommt keine DHCP-Adresse | im Router nachsehen oder `IP_CIDR=192.168.x.y/24 GATEWAY=…` setzen |
| `debian-13-standard` nicht gefunden | `pveam update`; ältere Hosts: `DEBIAN_MAJOR=12` |
| Node.js-Installation scheitert | `NODE_VERSION=24` setzen (NodeSource hat noch kein Repository für die neueste Version) |
| Oberfläche meldet Zertifikatswarnung | erwartet bei selbstsigniertem Zertifikat (siehe oben) |

## Dateien

| Datei | Zweck |
| --- | --- |
| `install.sh` | Ein-Befehl-Installer für den Proxmox-Host (dieses Repository) |
| `diagnose.sh` | liest nur: Host, Proxmox-Version, Storages, Container-Config, Journal, Fazit |

Der eigentliche Code, die Tests und die ausführliche Anleitung liegen im
privaten Repository `acdcnow/family-home` (dort: `deploy/README.md`).
