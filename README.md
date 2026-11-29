# Proxmox Auto-Update Suite

Automated update system for Proxmox VE hosts, LXC container operating systems, and installed Proxmox VE Helper-Scripts applications — **without unintended major release upgrades** (e.g., no automatic upgrade from Debian 13 to 14 or Proxmox VE 9 to 10).

> **Note:** This repository and its scripts were created with the assistance of AI.

---

## Installation (One-Liner on the Proxmox Host)

Run this command as `root` on your Proxmox host:

```bash
bash -c "$(curl -fsSL [https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh](https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh))"
```

---

## How It Works & Major-Upgrade Protection

* **Proxmox Host (`update-host.sh`):** Runs `apt-get update && apt-get dist-upgrade`. Since `/etc/apt/sources.list` remains untouched and the major version of `pve-manager` is actively verified beforehand, only minor and security updates are installed.
* **LXC Operating Systems (`update-lxcs.sh`):** Updates running containers (`debian`, `ubuntu`, `alpine`, `rocky`, `almalinux`, `fedora`) via their native package managers (`apt-get upgrade`, `apk upgrade`, `dnf upgrade`) without changing release branches. Arch Linux is skipped to prevent rolling-release breaking changes.
* **LXC Applications (`update-apps.sh`):** Detects containers installed via Proxmox VE Helper-Scripts (`/usr/bin/update`) and executes the application update non-interactively.
* **Automation (`cron`):** Sets up a weekly cron job under `/etc/cron.d/proxmox-autoupdate` (Sundays at 03:00 AM).

---

## Configuration (`/opt/proxmox-autoupdate/config.env`)

All settings are stored in `/opt/proxmox-autoupdate/config.env` and will be preserved if you re-run `install.sh`.

Edit the configuration file:
```bash
nano /opt/proxmox-autoupdate/config.env
```

### Example Configuration (Excluding Specific Containers)

```bash
# Container IDs to exclude completely from updates (space-separated)
# Example: CT 100 (e.g., critical database) and CT 105 will be skipped
EXCLUDED_CTIDS="100 105"

# Enable Proxmox VE host updates (true/false)
UPDATE_HOST="true"

# Enable OS updates inside LXC containers (true/false)
UPDATE_LXC_OS="true"

# Enable Proxmox VE Helper-Scripts application updates (/usr/bin/update) (true/false)
UPDATE_LXC_APPS="true"
```

---

## Customizing Update Schedules (Cron Job)

By default, updates run **every Sunday at 03:00 AM**. To change the schedule, edit the cron file:

```bash
nano /etc/cron.d/proxmox-autoupdate
```

The line follows the standard `Minute Hour Day Month Weekday User Command` format:

| Desired Schedule | Cron Line |
| :--- | :--- |
| **Default:** Sundays at 03:00 AM | `0 3 * * 0 root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |
| **Daily** at 04:30 AM | `30 4 * * * root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |
| **Wednesdays & Sundays** at 02:00 AM | `0 2 * * 3,0 root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |
| **Monthly** (1st of month at 03:00 AM) | `0 3 1 * * root /opt/proxmox-autoupdate/run-all-updates.sh >> /var/log/proxmox-autoupdate.log 2>&1` |

*(Note: After saving `/etc/cron.d/proxmox-autoupdate`, `cron` automatically picks up the changes without requiring a service restart. Make sure to keep a trailing newline at the end of the file.)*

---

## Logs, Troubleshooting & Conflict Checks

### 1. Manual Run & Live Output
To test immediately whether all scripts run cleanly without conflicts:
```bash
/opt/proxmox-autoupdate/run-all-updates.sh | tee -a /var/log/proxmox-autoupdate.log
```

### 2. Inspecting Update Logs
* **View the full log:** `cat /var/log/proxmox-autoupdate.log`
* **Filter for warnings and errors only:**
  ```bash
  grep -iE "warnung|warning|error|err:|failed|fehlgeschlagen|abgebrochen" /var/log/proxmox-autoupdate.log
  ```

### 3. Checking Cron Execution & Lock File (`flock`)
* **Verify that `cron` triggered the job:**
  ```bash
  grep "proxmox-autoupdate" /var/log/syslog
  ```
* **Overlap protection (`flock`):** `run-all-updates.sh` uses `/var/run/proxmox-autoupdate.lock` to ensure two update runs never overlap. If a manual run exits with an active-process warning, check `ps aux | grep run-all-updates` to see if
