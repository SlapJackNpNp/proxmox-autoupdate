# Proxmox Auto-Update Suite

Automated, unattended update system for **Proxmox VE hosts**, **LXC containers** (operating systems & applications), and **QEMU Virtual Machines** (including **CachyOS**, Arch Linux, Debian, Ubuntu, and Fedora/RHEL via QEMU Guest Agent) — **without unintended major release upgrades** (e.g., no automatic upgrade from Debian 13 to 14 or Proxmox VE 9 to 10).

Includes **script self-updates**, **smart pre-update snapshots**, **free disk space verification**, **post-update cache/orphan cleanup**, **flexible log retention**, **SMTP error email alerts**, and **automated host reboots**.

> **Note:** This repository and its scripts were created with the assistance of AI.

---


## Installation (Interactive One-Liner on the Proxmox Host)

Run this command as `root` on any new or existing Proxmox VE host:

```bash
curl -fsSL -H "Cache-Control: no-cache" "https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh?t=$(date +%s)" -o /tmp/install.sh && bash -n /tmp/install.sh && bash /tmp/install.sh && rm -f /tmp/install.sh
```

### Smart Re-Install & What the Installer Does
1. **Downloads Core Scripts:** Installs or updates all scripts in `/opt/proxmox-autoupdate/`.
2. **Validates Existing Configuration:** Checks `/opt/proxmox-autoupdate/config.env` for syntax validity and completeness:
   - **If valid and complete:** Displays a summary of all existing settings and lets you confirm them with a single keypress (`[Y/n]`) without re-entering SMTP passwords or container selections.
   - **If missing, incomplete, or declined:** Launches the full interactive setup wizard (pre-filling any existing values as defaults).
3. **Server Identification:** Prompts for a friendly `SERVER_NAME` (e.g., `Lisa Proxmox`) used in logs, email sender display names, and alert subjects.
4. **Discovers LXC Containers & VMs:** Lists all LXC containers (status, hostname, detected services) and QEMU VMs (status, name, QEMU Guest Agent status) and lets you choose which LXCs to exclude and which VMs to actively update.
5. **Automated VM & QGA Provisioning:** For every selected Linux VM, the installer automatically:
   - Enables `agent: 1` in the Proxmox VM hardware options (`qm set <vmid> --agent 1`) if not already active.
   - Deploys a systemd drop-in (`Restart=always`) for `qemu-guest-agent.service` inside the guest so the agent recovers automatically after package updates.
   - Installs the decoupled guest helper script (`/usr/local/bin/pve-vm-update.sh`) via `qm guest exec` and optionally verifies connectivity with a clean VM reboot.
6. **Maintenance, Snapshot, Log & Reboot Policies:** Lets you configure script self-updates, snapshot retention, post-update disk cleanup, log retention (`0` = clear before each run, or keep `X` days), and automatic host reboots.
7. **SMTP Email Alerting (`msmtp`):** Optionally installs `msmtp`, validates the recipient email address, offers presets for common providers (Gmail, GMX, Web.de, Outlook, Mailbox.org, iCloud, or Custom SMTP), stores credentials securely in `/etc/msmtprc` (`root:root`, `chmod 600`), and sends a test email with interactive delivery confirmation.

---

## Core Features & Major-Upgrade Protection

- **Automatic Self-Update (`SELF_UPDATE`):** Before starting updates, `run-all-updates.sh` checks GitHub for newer script versions, verifies syntax with `bash -n`, updates changed scripts in `/opt/proxmox-autoupdate/`, and seamlessly restarts itself while keeping `config.env` and `/etc/msmtprc` untouched.
- **Proxmox Host (`update-host.sh`):** Runs `apt-get update && apt-get dist-upgrade` non-interactively (`DEBIAN_FRONTEND=noninteractive`, `--force-confold`). Because `/etc/apt/sources.list` remains untouched, only minor and security updates within the current Proxmox VE major release are installed.
- **Silent LXC OS Updates (`update-lxcs.sh`):** Executes non-interactive OS updates inside all running, non-excluded LXC containers via `pct exec` without `whiptail` prompts or release-branch changes (supports Debian/Ubuntu, Alpine, Fedora/RHEL/Rocky/Alma, Arch/CachyOS, and openSUSE).
- **LXC Applications (`update-apps.sh`):** Automatically detects and updates **Docker** images & Compose stacks, **Home Assistant Core** (`venv`), and **Pi-hole** inside running, non-excluded LXC containers.
- **Timeout-Free VM Updates (`update-vms.sh`):** Uses `qm guest exec` via the **QEMU Guest Agent** to trigger `/usr/local/bin/pve-vm-update.sh` inside selected VMs. Long-running updates (`pacman -Syu --noconfirm` on CachyOS/Arch, `apt-get dist-upgrade` on Debian/Ubuntu, `dnf upgrade` on Fedora/RHEL) are decoupled via `systemd-run --no-block` and polled via `/tmp/pve-vm-update.rc` to prevent Proxmox's 10-second `guest-exec` socket timeout.
- **Smart Storage-Aware Snapshots (`CREATE_SNAPSHOTS` & `MAX_SNAPSHOTS`):** Creates a timestamped `pre-autoupdate-YYYYMMDD-HHMMSS` snapshot before updating each LXC/VM (skipped gracefully if storage does not support snapshots).
  - If an **external backup storage** (`pbs`, `nfs`, `cifs`, or `glusterfs`) is active on the node, up to `MAX_SNAPSHOTS` (default: `3`) are retained and older ones are pruned.
  - If **no external backup storage** is configured, local snapshots are automatically deleted immediately after a successful update to prevent local storage exhaustion (while being preserved if an update fails so you can roll back).
- **Comprehensive Post-Update Cleanup (`CLEANUP_CACHES`):** Purges orphaned packages, package manager caches (`apt autoremove --purge && apt clean`, `paccache -rk1` / `pacman -Sc`, `dnf clean all`, `apk cache clean`), old systemd journals (`journalctl --vacuum-time=7d`), and unused Docker images/build caches across the host, LXCs, and VMs.
- **Disk Space Guard & Error Email Alerts (`MIN_FREE_DISK_MB` & `NOTIFY_ON_ERROR`):** Verifies available root disk space before running. If disk space is low or any module logs an error or warning, an email alert is sent via `msmtp` identifying the `SERVER_NAME` along with the relevant log excerpt.
- **Scheduled Host Reboot (`REBOOT_HOST_AFTER_UPDATE`):** Optionally triggers a clean `shutdown -r +1` after all updates and error notifications have completed so new kernels take effect immediately.

---

## Execution Workflow (Visual Overview)

The following flowchart illustrates the complete execution pipeline of `run-all-updates.sh`:

```mermaid
flowchart TD
    Start([Cronjob / Manual Start<br/>run-all-updates.sh]) --> Lock{Acquire flock<br/>/var/run/proxmox-autoupdate.lock}
    Lock -- Locked --> ExitBusy([Abort: Already Running])
    Lock -- Acquired --> LoadCfg[Load /opt/proxmox-autoupdate/config.env]

    LoadCfg --> SelfUpd{SELF_UPDATE == true?}
    SelfUpd -- Yes --> FetchGH[Download scripts from GitHub &<br/>verify syntax via bash -n]
    FetchGH -- Changes detected --> ExecNew([Replace scripts, keep config.env<br/>& restart run-all-updates.sh])
    FetchGH -- Up to date / Offline --> LogPolicy
    SelfUpd -- No --> LogPolicy

    LogPolicy[Apply Log Retention Policy<br/>LOG_RETENTION_DAYS = 0 or X days] --> DiskCheck{Free space on / >=<br/>MIN_FREE_DISK_MB?}
    DiskCheck -- Insufficient --> FlagErr1[Log ERROR & Flag Error]
    FlagErr1 --> ErrorCheck

    DiskCheck -- Passed --> HostUpd[1. Proxmox Host Update<br/>update-host.sh<br/>apt dist-upgrade + cleanup]
    HostUpd --> LxcOS[2. LXC OS Updates<br/>update-lxcs.sh]

    subgraph LXC_VM_Cycle [Per Running LXC & Selected VM]
        SnapCheck{CREATE_SNAPSHOTS == true?}
        SnapCheck -- Yes --> CreateSnap[Create timestamped snapshot<br/>pre-autoupdate-YYYYMMDD-HHMMSS]
        SnapCheck -- No --> RunPkg
        CreateSnap --> RunPkg[Run non-interactive OS/App updates<br/>& post-update cache/journal cleanup]
        RunPkg --> UpdateOK{Update Succeeded?}
        UpdateOK -- Failed --> KeepRollback[Keep snapshot for rollback<br/>& log WARNING]
        UpdateOK -- Success --> ExtBackup{External Backup Storage<br/>PBS / NFS / CIFS active?}
        ExtBackup -- Yes --> RotateSnap[Retain last MAX_SNAPSHOTS<br/>& delete older ones]
        ExtBackup -- No --> DelLocalSnap[Delete local snapshot immediately<br/>to save local disk space]
    end

    LxcOS --> LxcApps[3. LXC App Updates<br/>update-apps.sh<br/>Docker, Home Assistant, Pi-hole]
    LxcApps --> VmUpd[4. QEMU VM Updates<br/>update-vms.sh via QGA<br/>Decoupled systemd-run]
    VmUpd --> ErrorCheck{Any Errors or<br/>Warnings Detected?}

    ErrorCheck -- Yes & NOTIFY_ON_ERROR=true --> SendMail[Send SMTP Alert via msmtp<br/>with SERVER_NAME & log excerpt]
    ErrorCheck -- No --> RebootCheck
    SendMail --> RebootCheck

    RebootCheck{REBOOT_HOST_AFTER_UPDATE<br/>== true?}
    RebootCheck -- Yes --> RebootHost([Schedule Proxmox Host Reboot<br/>shutdown -r +1])
    RebootCheck -- No --> Done([Update Run Completed])
```

---

## Configuration & Usage (`/opt/proxmox-autoupdate/config.env`)

All non-secret settings are stored in `/opt/proxmox-autoupdate/config.env`. SMTP credentials are stored separately in `/etc/msmtprc` (`root:root`, `chmod 600`).

Edit the configuration file anytime:
```bash
nano /opt/proxmox-autoupdate/config.env
```

### Complete Example Configuration

```bash
# Proxmox Auto-Update Configuration

# Friendly server identifier included in logs and email alerts
SERVER_NAME="Proxmox-Main"

# Email alerting settings (SMTP credentials are stored in /etc/msmtprc)
NOTIFY_ON_ERROR="true"
NOTIFY_EMAIL="admin@example.com"

# Automatically update scripts from GitHub before running updates (keeps config.env intact)
SELF_UPDATE="true"

# Minimum free disk space in MB required on / before running updates
MIN_FREE_DISK_MB="2048"

# Log retention in days (0 = clear log before every run; >0 = keep entries from the last X days)
LOG_RETENTION_DAYS="0"

# Create timestamped 'pre-autoupdate-*' snapshots before updating LXCs/VMs (true/false)
CREATE_SNAPSHOTS="true"

# Maximum number of 'pre-autoupdate-*' snapshots to retain when external backup storage exists
# (If no external backup storage is configured, local snapshots are deleted after successful updates)
MAX_SNAPSHOTS="3"

# Clean package caches, orphaned packages, old journals & unused Docker images after updates (true/false)
CLEANUP_CACHES="true"

# Reboot the entire Proxmox host automatically after all updates finish (true/false)
REBOOT_HOST_AFTER_UPDATE="true"

# Container IDs to exclude completely from OS and app updates (space-separated)
EXCLUDED_CTIDS="105"

# VM IDs to exclude completely from updates (space-separated)
# Example: VM 101 (e.g., Home Assistant OS managed via UI) will be skipped
EXCLUDED_VMIDS="101"

# Actively managed VM IDs (informational reference generated by install.sh)
INCLUDED_VMIDS="102"

# Enable Proxmox VE host updates (true/false)
UPDATE_HOST="true"

# Enable silent OS updates inside LXC containers (true/false)
UPDATE_LXC_OS="true"

# Enable application updates (Docker, Home Assistant Core, Pi-hole) inside LXC containers (true/false)
UPDATE_LXC_APPS="true"

# Enable VM updates (incl. CachyOS / Arch / Debian / Ubuntu / Fedora) via QEMU Guest Agent (true/false)
UPDATE_VMS="true"
```

### Common SMTP Settings for `install.sh`

| Provider | SMTP Host | Port | Note |
| :--- | :--- | :--- | :--- |
| **Gmail / Google Workspace** | `smtp.gmail.com` | `587` | Requires a 16-character Google App Password (with 2FA enabled) |
| **GMX** | `mail.gmx.net` | `587` | Enable POP3/IMAP/SMTP access in GMX account settings |
| **Web.de** | `smtp.web.de` | `587` | Enable POP3/IMAP/SMTP access in Web.de account settings |
| **Outlook / Microsoft 365** | `smtp-mail.outlook.com` | `587` | Standard or app-specific credentials |
| **Mailbox.org** | `smtp.mailbox.org` | `587` | Standard account credentials |
| **iCloud Mail** | `smtp.mail.me.com` | `587` | Requires an app-specific password generated at appleid.apple.com |

### Running Modules Manually

- **Run the entire update suite (with self-update, logging, error alerts & optional reboot):**
  ```bash
  /opt/proxmox-autoupdate/run-all-updates.sh
  ```
- **Run without triggering the GitHub self-update check:**
  ```bash
  /opt/proxmox-autoupdate/run-all-updates.sh --no-self-update
  ```
- **Run individual modules separately:**
  - Proxmox Host only: `/opt/proxmox-autoupdate/update-host.sh`
  - LXC Operating Systems only: `/opt/proxmox-autoupdate/update-lxcs.sh`
  - LXC Applications only: `/opt/proxmox-autoupdate/update-apps.sh`
  - Virtual Machines only: `/opt/proxmox-autoupdate/update-vms.sh`

---

## Customizing Update Schedules (Cron Job)

By default, updates run **every Sunday at 03:00 AM**. To change the schedule, edit the cron file:

```bash
nano /etc/cron.d/proxmox-autoupdate
```

The line follows the standard `Minute Hour Day Month Weekday User Command` format (logging is handled internally by `run-all-updates.sh` according to `LOG_RETENTION_DAYS`):

| Desired Schedule | Cron Line |
| :--- | :--- |
| **Default:** Sundays at 03:00 AM | `0 3 * * 0 root /opt/proxmox-autoupdate/run-all-updates.sh` |
| **Daily** at 04:30 AM | `30 4 * * * root /opt/proxmox-autoupdate/run-all-updates.sh` |
| **Wednesdays & Sundays** at 02:00 AM | `0 2 * * 3,0 root /opt/proxmox-autoupdate/run-all-updates.sh` |
| **Monthly** (1st of month at 03:00 AM) | `0 3 1 * * root /opt/proxmox-autoupdate/run-all-updates.sh` |

*(Note: After saving `/etc/cron.d/proxmox-autoupdate`, `cron` automatically picks up the changes without requiring a service restart. Make sure to keep a trailing newline at the end of the file.)*

---

## Logs, Troubleshooting & Conflict Checks

### 1. Inspecting Update & SMTP Logs
- **View the latest update log:**
  ```bash
  cat /var/log/proxmox-autoupdate.log
  ```
- **Filter update logs for warnings and errors only:**
  ```bash
  grep -iE "warnung|warning|error|err:|failed|fehlgeschlagen|abgebrochen" /var/log/proxmox-autoupdate.log
  ```
- **Check SMTP mail delivery logs (`msmtp`):**
  ```bash
  cat /var/log/msmtp.log
  ```

### 2. Checking Cron Execution & Lock File (`flock`)
- **Verify that `cron` triggered the job:**
  ```bash
  grep "proxmox-autoupdate" /var/log/syslog
  ```
- **Overlap protection (`flock`):** `run-all-updates.sh` uses `/var/run/proxmox-autoupdate.lock` to ensure two update runs never overlap. If a manual run exits with an active-process warning, check `ps aux | grep run-all-updates` to see if a background run is currently in progress.

### 3. Re-Running Setup or Updating Configuration
To update all scripts to the latest version from GitHub or verify/reconfigure your settings, run the installation command again on your Proxmox host:
```bash
curl -fsSL -H "Cache-Control: no-cache" "https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh?t=$(date +%s)" -o /tmp/install.sh && bash -n /tmp/install.sh && bash /tmp/install.sh && rm -f /tmp/install.sh
```
If `/opt/proxmox-autoupdate/config.env` is already complete and valid, you will be shown a summary of your current configuration and asked whether to keep it (`[Y/n]`) or walk through the interactive wizard again.
