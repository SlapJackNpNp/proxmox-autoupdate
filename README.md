# Proxmox Auto-Update Suite

Automatisiertes Update-System für Proxmox VE Hosts, LXC-Container-Betriebssysteme und installierte Community-Scripts-Applikationen – **ohne ungewollte Major-Release-Sprünge** (z. B. kein automatisches Upgrade von Debian 13 auf 14 oder Proxmox VE 9 auf 10).

---

## Installation (Einzeiler auf dem Proxmox-Host)

Führe diesen Befehl als `root` auf dem Proxmox-Host aus:

```bash
bash -c "$(curl -fsSL [https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh](https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh))"
```

---

## Funktionsweise & Schutz vor Major-Upgrades

* **Proxmox Host (`update-host.sh`):** Führt `apt-get update && apt-get dist-upgrade` aus. Da `/etc/apt/sources.list` unverändert bleibt und zusätzlich die Major-Version von `pve-manager` geprüft wird, werden ausschließlich Minor- und Sicherheitsupdates installiert.
* **LXC Betriebssysteme (`update-lxcs.sh`):** Aktualisiert laufende Container (`debian`, `ubuntu`, `alpine`, `rocky`, `almalinux`, `fedora`) über deren Paketmanager (`apt-get upgrade`, `apk upgrade`, `dnf upgrade`) ohne Release-Wechsel. Arch Linux wird wegen Rolling-Release-Risiken übersprungen.
* **LXC Applikationen (`update-apps.sh`):** Erkennt Container, die über Proxmox Community-Scripts installiert wurden (`/usr/bin/update`), und aktualisiert die jeweilige Anwendung nicht-interaktiv.
* **Automatisierung (`cron`):** Richtet unter `/etc/cron.d/proxmox-autoupdate` einen wöchentlichen Job (Sonntag, 03:00 Uhr) ein.

---

## Konfiguration (`/opt/proxmox-autoupdate/config.env`)

Alle Einstellungen befinden sich in `/opt/proxmox-autoupdate/config.env` und bleiben bei einer erneuten Ausführung von `install.sh` erhalten.

Datei bearbeiten:
```bash
nano /opt/proxmox-autoupdate/config.env
```

### Beispiel-Konfiguration (mit Container-Ausschluss)

```bash
# Container-IDs, die komplett übersprungen werden sollen (mit Leerzeichen trennen)
# Beispiel: CT 100 (z. B. kritische Datenbank) und CT 105 werden nicht aktualisiert
EXCLUDED_CTIDS="100 105"

# Proxmox VE Host-Updates aktivieren (true/false)
UPDATE_HOST="true"

# Betriebssystem-Updates in LXC-Containern aktivieren (true/false)
UPDATE_LXC_OS="true"

# Community-Script Applikations-Updates (/usr/bin/update) aktivieren (true/false)
UPDATE_LXC_APPS="true"
```

---

## Update-Zeiten anpassen (Cronjob)

Standardmäßig läuft das Update **jeden Sonntag um 03:00 Uhr**. Zum Ändern bearbeitest du die Cron-Datei:

```bash
nano /etc/cron.d/proxmox-autoupdate
```

Der Aufbau der Zeile folgt dem Schema `Minute Stunde Tag Monat Wochentag Benutzer Befehl`:

| Gewünschter Zeitplan | Cron-Zeile |
| :--- | :--- |
| **Standard:** Sonntag um 03:00 Uhr | `0 3 * * 0 root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |
| **Täglich** um 04:30 Uhr | `30 4 * * * root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |
| **Mittwoch & Sonntag** um 02:00 Uhr | `0 2 * * 3,0 root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |
| **Monatlich** (am 1. um 03:00 Uhr) | `0 3 1 * * root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |

*(Hinweis: Nach dem Speichern von `/etc/cron.d/proxmox-autoupdate` übernimmt `cron` die Änderung automatisch – ein Neustart ist nicht nötig. Achte auf eine leere Zeile am Dateiende.)*

---

## Logs, Fehlersuche & Konfliktprüfung

### 1. Manueller Lauf & Live-Ausgabe
Um sofort zu testen, ob alle Skripte ohne Konflikte durchlaufen:
```bash
/opt/proxmox-autoupdate/run-all-updates.sh | tee -a /var/log/proxmox-autoupdate.log
```

### 2. Update-Logs prüfen
* **Gesamtes Log einsehen:** `cat /var/log/proxmox-autoupdate.log`
* **Nur Warnungen und Fehler filtern:**
  ```bash
  grep -iE "warnung|error|err:|failed|fehlgeschlagen|abgebrochen" /var/log/proxmox-autoupdate.log
  ```

### 3. Cron-Ausführung & Sperrdatei (`flock`) prüfen
* **Prüfen, ob der Cronjob vom System ausgeführt wurde:**
  ```bash
  grep "proxmox-autoupdate" /var/log/syslog
  ```
* **Konfliktschutz (`flock`):** `run-all-updates.sh` nutzt `/var/run/
