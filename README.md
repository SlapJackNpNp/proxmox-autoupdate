# Proxmox Auto-Update Suite

Automatisiertes Update-System für Proxmox VE Hosts, LXC-Container-Betriebssysteme und installierte Community-Scripts-Applikationen – **ohne ungewollte Major-Release-Sprünge** (z. B. kein automatisches Upgrade von Debian 13 auf 14 oder Proxmox VE 9 auf 10).

## Installation (Einzeiler auf dem Proxmox-Host)

Ersetze `<DEIN-GITHUB-USER>` durch deinen GitHub-Benutzernamen und führe den Befehl als `root` auf dem Proxmox-Host aus:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/<DEIN-GITHUB-USER>/proxmox-autoupdate/main/install.sh)"
```

## Funktionsweise & Sicherheit gegen Major-Upgrades
- **Proxmox Host (`update-host.sh`):** Führt `apt-get update && apt-get dist-upgrade` aus. Da `/etc/apt/sources.list` unverändert bleibt und zusätzlich die Major-Version von `pve-manager` geprüft wird, werden ausschließlich Minor- und Sicherheitsupdates installiert.
- **LXC Betriebssysteme (`update-lxcs.sh`):** Aktualisiert laufende Container (`debian`, `ubuntu`, `alpine`, `rocky`, `almalinux`, `fedora`) über deren Paketmanager (`apt-get upgrade`, `apk upgrade`, `dnf upgrade`) ohne Release-Wechsel. Arch Linux wird wegen Rolling-Release-Risiken übersprungen.
- **LXC Applikationen (`update-apps.sh`):** Erkennt Container, die über Proxmox Community-Scripts installiert wurden (`/usr/bin/update`), und aktualisiert die jeweilige Anwendung nicht-interaktiv.
- **Automatisierung (`cron`):** Richtet unter `/etc/cron.d/proxmox-autoupdate` einen wöchentlichen Job (Sonntag, 03:00 Uhr) ein. Logs landen in `/var/log/proxmox-autoupdate.log`.

## Konfiguration
Nach der Installation lassen sich einzelne Schritte oder Container-IDs unter `/opt/proxmox-autoupdate/config.env` anpassen:
```bash
EXCLUDED_CTIDS="100 105"
UPDATE_HOST="true"
UPDATE_LXC_OS="true"
UPDATE_LXC_APPS="true"
```
