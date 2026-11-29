# Proxmox Auto-Update Suite

Automated update system for Proxmox VE hosts, LXC containers (leveraging official Proxmox VE Helper-Scripts), and QEMU Virtual Machines (including **CachyOS**, Arch, Debian, Ubuntu, and Fedora via QEMU Guest Agent) — **without unintended major release upgrades** (e.g., no automatic upgrade from Debian 13 to 14 or Proxmox VE 9 to 10).

> **Note:** This repository and its scripts were created with the assistance of AI.

---

## Installation (One-Liner on the Proxmox Host)

Run this command as `root` on your Proxmox host:

```bash
bash -c "$(curl -fsSL [https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh](https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh))"
```

---

## How It Works & Major-Upgrade Protection

- **Proxmox Host (`update-host.sh`):** Runs `apt-get update && apt-get dist-upgrade`. Since `/etc/apt/sources.list` remains untouched and the major version of `pve-manager` is actively verified beforehand, only minor and security updates are installed.
- **LXC Operating Systems (`update-lxcs.sh`):** Directly invokes the official Proxmox VE Helper-Scripts [`update-lxcs.sh`](https://github.com/community-scripts/ProxmoxVE/blob/main/tools/pve/update-lxcs.sh) in unattended mode for all running containers without changing release branches.
- **LXC Applications (`update-apps.sh`):** Directly invokes the official Proxmox VE Helper-Scripts [`update-apps.sh`](https://github.com/community-scripts/ProxmoxVE/blob/main/tools/pve/update-apps.sh) in unattended mode (`var_unattended=yes`, `var_backup=no`, `var_auto_reboot=no`).
- **Virtual Machines / CachyOS (`update-vms.sh`):** Uses `qm guest exec` via the **QEMU Guest Agent** to detect the guest OS and run `pacman -Syu --noconfirm` on CachyOS/Arch VMs (as well as `apt-get upgrade` on Debian/Ubuntu and `dnf upgrade` on Fedora/RHEL). *(Requires `qemu-guest-agent` enabled in the VM and Proxmox VM Options).*
- **Automation (`cron`):** Sets up a weekly cron job under `/etc/cron.d/proxmox-autoupdate` (Sundays at 03:00 AM).

---

## Configuration (`/opt/proxmox-autoupdate/config.env`)

All settings are stored in `/opt/proxmox-autoupdate/config.env` and will be preserved if you re-run `install.sh`.

Edit the configuration file:
```bash
nano /opt/proxmox-autoupdate/config.env
```

### Example Configuration (Excluding Specific Containers & VMs)

```bash
# Container IDs to exclude completely from updates (uncomment and space-separate to use)
# Example: CT 100 (e.g., critical database) and CT 105 will be skipped
#EXCLUDED_CTIDS="100 105"

# VM IDs to exclude completely from updates (uncomment and space-separate to use)
# Example: VM 200 and VM 205 will be skipped
#EXCLUDED_VMIDS="200 205"

# Enable Proxmox VE host updates (true/false)
UPDATE_HOST="true"

# Enable OS updates inside LXC containers via official Community-Script (true/false)
UPDATE_LXC_OS="true"

# Enable Proxmox VE Helper-Scripts application updates via official Community-Script (true/false)
UPDATE_LXC_APPS="true"

# Enable VM updates (incl. CachyOS / Arch / Debian / Ubuntu / Fedora) via QEMU Guest Agent (true/false)
UPDATE_VMS="true"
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
- **View the full log:** `cat /var/log/proxmox-autoupdate.log`
- **Filter for warnings and errors only:**
  ```bash
  grep -iE "warnung|warning|error|err:|failed|fehlgeschlagen|abgebrochen" /var/log/proxmox-autoupdate.log
  ```

### 3. Checking Cron Execution & Lock File (`flock`)
- **Verify that `cron` triggered the job:**
  ```bash
  grep "proxmox-autoupdate" /var/log/syslog
  ```
- **Overlap protection (`flock`):** `run-all-updates.sh` uses `/var/run/proxmox-autoupdate.lock` to ensure two update runs never overlap. If a manual run exits with an active-process warning, check `ps aux | grep run-all-updates` to see if a background run is currently in progress.

### 4. Updating to the Latest Script Version
Whenever you update the scripts in this repository, simply re-run the installation one-liner on your Proxmox host. Your existing `config.env` will **not** be overwritten.
