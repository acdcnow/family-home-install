# Familienplan – Ein-Befehl-Installation im Debian-Container

Ein Befehl **im fertigen Debian-Container** (oder auf einem Debian-Server), danach
läuft die Familien-Startseite mit allem, was sie braucht:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
```

Das Skript holt die App aus dem (privaten) Quell-Repository `acdcnow/family-home`,
installiert die nötigen Pakete, **Node.js in der neuesten LTS-Version**,
Dienstbenutzer, Datenordner, selbstsigniertes Zertifikat und einen
`systemd`-Dienst mit Autostart und Healthcheck. Am Ende steht die Adresse im
Heimnetz.

> **Wichtig:** Das Skript läuft **im Container selbst**, nicht auf dem
> Proxmox-Host. Den Debian-13-Container legst du vorher an (Proxmox-Oberfläche →
> *Create CT* oder ein fertiges Template) und öffnest dort die Konsole –
> Container-Konsole in Proxmox oder per SSH.

## Voraussetzungen

| Punkt | Anforderung |
| --- | --- |
| System | Debian 12 oder 13 (getestet: Debian 13), x86_64 oder arm64 |
| Init | `systemd` als PID 1 (bei einem normalen LXC-Container der Fall) |
| Rechte | `root` im Container |
| Netz | Internet für `deb.debian.org` und `deb.nodesource.com` |
| Platz | ca. 500 MB frei in `/opt` und `/var` |
| Ports | 443 (HTTPS) und 80 (HTTP-Weiterleitung) frei |
| Ressourcen | 512 MB RAM, 1 vCPU, 4 GB Disk genügen – die App hat **keine** npm-Abhängigkeiten |

Vorher prüfen, ob das System passt (ohne Token, ohne Änderungen):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)" --probe
```

Ausgabe: Debian-Version, Architektur, Kernel, systemd, RAM, freier Platz,
vorhandenes Node.js, belegte/freie Ports und ein **Fazit**, ob die Installation
starten kann.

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
> nicht umfassen, absichtlich mit `404` (nicht mit `403`). Der Installer prüft
> das vor dem Download und sagt genau, was fehlt. `401` heißt: Token ungültig
> oder abgelaufen.

Alternativ vorab setzen (z. B. in einem Skript):

```bash
export GH_TOKEN=<token>
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/install.sh)"
```

## Optionen

```bash
… install.sh --probe                 # nur prüfen, ob das System passt (ohne Token)
… install.sh --dry-run               # nur zeigen, was passieren würde
… install.sh --update                # Code und Dienst erneuern, Daten bleiben erhalten
… install.sh --repo owner/name       # anderes Quell-Repository
… install.sh --ref main              # anderer Zweig
… install.sh --https-port 8443       # anderer HTTPS-Port
… install.sh --http-port 8080        # anderer HTTP-Port (Weiterleitung)
… install.sh --node-version lts      # lts (Standard), current oder z. B. 24
… install.sh --token <PAT>           # Token direkt mitgeben
… install.sh --help
```

Optionen funktionieren auch hinter dem Ein-Zeilen-Aufruf:

```bash
bash -c "$(curl -fsSL …/install.sh)" --update
```

Umgebungsvariablen statt Optionen: `APP_DIR` (Standard `/opt/family-home`),
`DATA_DIR` (`/var/lib/family-home`), `CERT_DIR` (`/etc/family-home/certs`),
`SERVICE_USER` (`familienplan`), `HTTPS_PORT`, `HTTP_PORT`, `NODE_VERSION`,
`GH_TOKEN` / `GITHUB_TOKEN`.

```bash
# Beispiel: Port 8443 und eigenes App-Verzeichnis
HTTPS_PORT=8443 HTTP_PORT=8080 APP_DIR=/srv/family-home \
  bash -c "$(curl -fsSL …/install.sh)"
```

## Was danach zu tun ist

1. **Startpasswort ändern** – Konten `markus`, `babsi` (Admin), `julia`,
   `manuel` (Kinder); Startpasswort ist `blaschke`. Markus und Babsi können im
   Zahnrad-Dialog unter *Konten* für jedes Konto direkt ein neues Passwort setzen.
2. **Zertifikat**: das selbstsignierte Zertifikat erzeugt im Browser eine
   Warnung („Weiter zu …"). Für warnungsfreien Zugriff die Zertifikatsdateien
   `server.pem` und `server-key.pem` nach `/etc/family-home/certs` kopieren und
   `systemctl restart family-home` ausführen.
3. **Feste Adresse**: im Router eine DHCP-Reservierung für die Container-MAC
   eintragen oder dem Container in Proxmox eine feste IP geben.

Die Adresse steht am Ende der Installation (z. B. `https://192.168.1.50/`).
Im Container selbst zeigt sie `hostname -I`.

## Später aktualisieren

**Auf einem Server, der das Werkzeug noch nicht hat** (z. B. eine Installation von
vor dieser Version) – ein Befehl, der es einrichtet und sofort ausführt:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/update.sh)"
```

`update.sh` holt `deploy/family-home-update.sh` aus dem Quell-Repository, legt es
als `/usr/local/sbin/family-home-update` ab und startet es. Danach liegt auf dem
Server ein eigenes Update-Werkzeug:

```bash
family-home-update            # lädt den neuesten Stand, Daten bleiben erhalten
family-home-update --check     # nur nachsehen, ob es etwas Neues gibt
family-home-update --force     # auch bei gleichem Stand neu installieren
family-home-update --refresh   # (über update.sh) das Werkzeug selbst erneuern
```

Den Token einmalig ablegen, damit nicht jeder Lauf danach fragt:

```bash
family-home-update --token github_pat_xxx --save-token --check
# → /etc/family-home/github-token (chmod 600)
```

Das Skript vergleicht den installierten Stand (`/etc/family-home/install-info`)
mit dem Branch, tauscht Code und `deploy/` in `/opt/family-home`, startet den
Dienst neu und prüft `/api/health`. Startet der Dienst nicht, werden
`server.mjs` und `index.html` aus einer Sicherung zurückgeholt.

Alternativ der Installer: `… install.sh --update`.

## Wie es funktioniert

`install.sh` ist eine Hülle um den Deploy-Ordner des Quell-Repositories:

1. **Grundlagen prüfen** – root, `apt-get`, `systemd`, `curl`, `tar`, Debian-Version.
2. **Pakete installieren** – `ca-certificates`, `curl`, `gnupg`, `openssl`.
3. **Token prüfen** – `api.github.com/repos/acdcnow/family-home` (200/401/404/403/000).
4. **App laden** – `api.github.com/repos/<repo>/tarball/<branch>` mit Token,
   im Temp-Verzeichnis entpacken, gegen `server.mjs` und
   `deploy/install-in-lxc.sh` prüfen, nach `/opt/family-home` kopieren
   (Temp-Verzeichnis wird am Ende gelöscht).
5. **`deploy/install-in-lxc.sh`** – Node.js-LTS über NodeSource, Benutzer
   `familienplan`, `/var/lib/family-home`, `/etc/family-home/certs`,
   selbstsigniertes Zertifikat (3 Jahre), `family-home.service` mit
   `ProtectSystem=strict`, Healthcheck über `/api/health`; richtet
   `family-home-update` unter `/usr/local/sbin` ein.
6. **Stand notieren** – Commit von `main` nach `/etc/family-home/install-info`.
7. **Abschluss** – Konten, Import-Hinweis, Update- und Diagnose-Befehl.

Der Lauf ist **wiederholbar**: `--update` ersetzt den Code, lässt Daten
(`/var/lib/family-home`) und Zertifikate unberührt.

## Wenn etwas klemmt

Erst diagnostizieren – liest nur, ändert nichts:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/family-home-install/main/diagnose.sh)"
```

Das Skript zeigt den Dienststatus, das Journal, die belegten Ports, die
Gültigkeit des Zertifikats, den Datenordner, den Healthcheck und am Ende ein
**Fazit** mit den nächsten Schritten.

| Symptom | Ursache / Lösung |
| --- | --- |
| `Bitte als root im Debian-Container ausführen` | in der Container-Konsole als `root` anmelden (bei Proxmox: Konsole des CT) |
| `systemd läuft nicht` | auf einem System ohne systemd (z. B. `docker run`) lässt sich der Dienst nicht einrichten – Debian-LXC/VM verwenden |
| „Der GitHub-Token hat keinen Zugriff auf …" (404) | Fine-grained Token umfasst das Repository nicht → *Repository access* bzw. *Contents: Read-only* ergänzen |
| „Der GitHub-Token ist ungültig oder abgelaufen" (401) | neuen Token erzeugen |
| `curl: (22) The requested URL returned error: 404` | derselbe Fall: Token ohne Zugriff auf `acdcnow/family-home` |
| `Port 443 ist belegt` | `--https-port 8443 --http-port 8080` verwenden (oder den belegenden Dienst stoppen); danach `https://<ip>:8443/` aufrufen |
| Node.js-Installation scheitert | `--node-version 24` setzen (NodeSource hat noch kein Repository für die allerneueste Hauptversion) |
| Oberfläche meldet Zertifikatswarnung | erwartet bei selbstsigniertem Zertifikat (siehe oben) |
| `apt-get` scheitert (DNS/Proxy) | Netz des Containers prüfen: `getent hosts deb.debian.org` |
| `family-home-update` meldet „Ohne Token" | `family-home-update --token <PAT> --save-token --check` |
| Update, aber Dienst startet nicht | das Werkzeug rollt automatisch zurück und zeigt `journalctl`; Ursache beheben, dann erneut aktualisieren |

Dienst direkt steuern:

```bash
systemctl status family-home
journalctl -u family-home -n 60 --no-pager
systemctl restart family-home
```

## Dateien

| Datei | Zweck |
| --- | --- |
| `install.sh` | Ein-Befehl-Installer, **im Debian-Container** ausführen |
| `update.sh` | Einzeiler für bestehende Installationen: richtet `family-home-update` ein und startet es |
| `diagnose.sh` | liest nur: Dienst, Journal, Ports, Zertifikat, Healthcheck, Fazit |

Auf dem Server selbst liegt nach der Installation `family-home-update`
(`deploy/family-home-update.sh` aus dem App-Repository).

Der eigentliche Code, die Tests und die ausführliche Anleitung liegen im privaten
Repository `acdcnow/family-home` (dort: `deploy/README.md`).
