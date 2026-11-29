# Proxmox Auto-Update Suite

Automated, unattended update system for **Proxmox VE hosts**, **LXC containers** (operating systems & applications), and **QEMU Virtual Machines** (including **CachyOS**, Arch Linux, Debian, Ubuntu, and Fedora/RHEL via QEMU Guest Agent) — **without unintended major release upgrades** (e.g., no automatic upgrade from Debian 13 to 14 or Proxmox VE 9 to 10).

Includes **script self-updates**, **smart pre-update `vzdump` backups or snapshots**, **appliance VM protection**, **optional temporary start/stop for stopped VMs**, **cronjob auditing**, **free disk space verification**, **post-update cache/orphan cleanup**, **flexible log retention**, **consolidated SMTP email notifications (`errors` or `always`)**, and **automated host reboots**.

> **Note:** This repository and its scripts were created with the assistance of AI.

---

## Installation (Interactive One-Liner on the Proxmox Host)

Run this command as `root` on any new or existing Proxmox VE host to install the Script:

```bash
curl -fsSL -H "Accept: application/vnd.github.raw+json" "https://api.github.com/repos/SlapJackNpNp/proxmox-autoupdate/contents/install.sh" -o /tmp/install.sh && bash -n /tmp/install.sh && bash /tmp/install.sh && rm -f /tmp/install.sh
```

To trigger the updates manually after install:

```bash
/opt/proxmox-autoupdate/run-all-updates.sh
```

Or without Updating them from Github first:

```bash
/opt/proxmox-autoupdate/run-all-updates.sh --no-self-update
```


### Version Verification (`YYMMDD_X` + GitHub Commit) & What the Installer Does
1. **Immediate Version Visibility:** The installer uses a `YYMMDD_X` version tag (e.g., `261129_4`) and queries the latest short commit SHA on `main` via the GitHub API so you can immediately see in the header and summary whether the latest version is running.
2. **Downloads Core Scripts:** Installs or updates all scripts in `/opt/proxmox-autoupdate/` (`update-host.sh`, `update-lxcs.sh`, `update-apps.sh`, `update-vms.sh`, `run-all-updates.sh`).
3. **Smart Re-Install & Delta Configuration Upgrade:** Checks `/opt/proxmox-autoupdate/config.env` for syntax validity and completeness:
   - **If valid and complete:** Displays a summary of your current settings and lets you confirm them (`[Y/n]`) without re-entering SMTP passwords or container/VM selections.
   - **If only new configuration keys were added:** Prompts **only** for the newly introduced options (such as `NOTIFY_MODE`, `CREATE_VZDUMP`, `BACKUP_STORAGE_ID`, `BACKUP_PRUNE_RULE`, or `AUTO_START_STOPPED_VMS`), appends them to `config.env`, and keeps all existing values intact.
   - **If missing, incomplete, or declined:** Starts the full interactive setup wizard (pre-filling existing values as defaults).
4. **Server Identification:** Prompts for a friendly `SERVER_NAME` (e.g., `Lisa Proxmox`, `Benny Proxmox`, `Manz Proxmox`) used in logs, email sender display names, and alert subjects.
5. **Discovers LXC Containers & Handles Empty LXC Hosts:** Lists all LXC containers (status, hostname, detected services) and asks which CTIDs to exclude. If **no LXC containers** are found on the host, the prompt is skipped automatically and `UPDATE_LXC_OS` / `UPDATE_LXC_APPS` are set to `false`.
6. **Discovers VMs, Protects Appliances & Configures Stopped VMs:** Lists all QEMU VMs and detects non-updatable appliances (such as **TrueNAS** and **Home Assistant OS / HAOS**), marking them as `Appliance (no guest OS update)` and locking them out of guest OS updates. For selected updatable VMs, you can also enable `AUTO_START_STOPPED_VMS` to temporarily start stopped VMs for updates and shut them down again afterward.
7. **Automated VM & QGA Provisioning:** For every selected updatable VM, the installer automatically:
   - Enables `agent: 1` in the Proxmox VM hardware options (`qm set <vmid> --agent 1`) if not already active.
   - Deploys a systemd drop-in (`Restart=always`) for `qemu-guest-agent.service` inside the guest so the agent recovers automatically after package updates.
   - Installs the decoupled guest helper script (`/usr/local/bin/pve-vm-update.sh`) via `qm guest exec` and optionally verifies connectivity with a VM reboot.
8. **Maintenance, `vzdump`/Snapshot, Log & Reboot Policies:** Lets you configure script self-updates, `vzdump` backups to external storage (with `vzdump` success emails suppressed so you only get consolidated reports) or local pre-update snapshots, post-update disk cleanup, log retention (`0` = clear before each run, or keep `X` days), and automatic host reboots.
9. **Cronjob Audit & Cleanup:** Scans root's `crontab`, `/etc/cron.d/`, and `/etc/cron.{hourly,daily,weekly,monthly}/` for leftover custom or experimental cronjobs (excluding standard Proxmox/system jobs) and asks per entry whether to keep or delete it before writing `/etc/cron.d/proxmox-autoupdate`.
10. **SMTP Email Notifications (`msmtp`):** Optionally installs `msmtp`, lets you choose between sending emails **only on errors/warnings** (`NOTIFY_MODE="errors"`) or **always after every run** (`NOTIFY_MODE="always"`), validates the recipient address, offers presets for common providers (Gmail, GMX, Web.de, Outlook, Mailbox.org, iCloud, or Custom SMTP), stores credentials securely in `/etc/msmtprc` (`root:root`, `chmod 600`), and sends a test email with delivery confirmation.

---

## Core Features & Major-Upgrade Protection

- **Automatic Self-Update (`SELF_UPDATE`):** Before starting updates, `run-all-updates.sh` checks GitHub for newer script versions, verifies syntax with `bash -n`, updates changed scripts in `/opt/proxmox-autoupdate/`, and restarts itself while preserving `config.env` and `/etc/msmtprc`.
- **Proxmox Host (`update-host.sh`):** Runs `apt-get update && apt-get dist-upgrade` non-interactively (`DEBIAN_FRONTEND=noninteractive`, `--force-confold`). Because APT repositories remain within the current major release branch, no unintended major OS/Proxmox upgrades occur.
- **Silent LXC OS Updates (`update-lxcs.sh`):** Executes non-interactive OS updates inside running, non-excluded LXC containers via `pct exec` without interactive prompts or release-branch changes (supports Debian/Ubuntu, Alpine, Fedora/RHEL/Rocky/Alma, Arch/CachyOS, and openSUSE).
- **LXC Applications (`update-apps.sh`):** Detects and updates applications/services inside running, non-excluded LXC containers (such as Docker/Compose stacks, Node-RED, Home Assistant Core, and Pi-hole).
- **Appliance Protection & Optional Start/Stop for Stopped VMs (`update-vms.sh`):**
  - Automatically skips detected appliances (e.g., TrueNAS, Home Assistant OS) so their managed appliance OS is never touched by generic guest update scripts.
  - If `AUTO_START_STOPPED_VMS="true"`, non-appliance VMs that were `stopped` before the run are started temporarily, updated via QEMU Guest Agent, and shut down again once finished.
- **Timeout-Free VM Updates (`update-vms.sh`):** Uses `qm guest exec` via the **QEMU Guest Agent** to trigger `/usr/local/bin/pve-vm-update.sh` inside selected VMs. Long-running updates (`pacman -Syu --noconfirm` on CachyOS/Arch, `apt-get dist-upgrade` on Debian/Ubuntu, `dnf upgrade` on Fedora/RHEL) are decoupled via `systemd-run --no-block` and polled via `/tmp/pve-vm-update.rc`.
- **Pre-Update `vzdump` Backups & Storage-Aware Snapshots (`CREATE_VZDUMP`, `CREATE_SNAPSHOTS`, `MAX_SNAPSHOTS`):**
  - When an external backup storage (`pbs`, `nfs`, `cifs`, `glusterfs`) is available and `CREATE_VZDUMP="true"`, creates a `vzdump` backup prior to updating each LXC/VM with `vzdump` success emails suppressed (`--notification-mode legacy-sendmail --mailnotification failure`) so you do not get flooded with individual backup emails.
  - Alternatively or as fallback, creates timestamped `pre-autoupdate-YYYYMMDD-HHMMSS` snapshots (`CREATE_SNAPSHOTS="true"`), keeping up to `MAX_SNAPSHOTS` when external backup storage exists, or deleting temporary local snapshots after a successful update when no external backup storage is configured.
- **Comprehensive Post-Update Cleanup (`CLEANUP_CACHES`):** Purges orphaned packages, package manager caches (`apt autoremove --purge && apt clean`, `paccache -rk1` / `pacman -Sc`, `dnf clean all`, `apk cache clean`), old systemd journals (`journalctl --vacuum-time=7d`), and unused Docker images/build caches across the host, LXCs, and VMs.
- **Disk Space Guard & Consolidated Email Notifications (`MIN_FREE_DISK_MB`, `NOTIFY_ON_ERROR`, `NOTIFY_MODE`):** Checks free space on `/` before running. Sends **one** consolidated summary email per update run via `msmtp` either only when errors/warnings occur (`NOTIFY_MODE="errors"`) or always after every run (`NOTIFY_MODE="always"`).
- **Scheduled Host Reboot (`REBOOT_HOST_AFTER_UPDATE`):** Optionally triggers a clean `shutdown -r +1` after updates and notifications finish so kernel and host updates take effect.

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
        BkpCheck{CREATE_VZDUMP == true<br/>& Storage set?}
        BkpCheck -- Yes --> RunVzdump[Run vzdump backup<br/>without success emails]
        BkpCheck -- No --> SnapCheck{CREATE_SNAPSHOTS == true?}
        SnapCheck -- Yes --> CreateSnap[Create timestamped snapshot<br/>pre-autoupdate-YYYYMMDD-HHMMSS]
        SnapCheck -- No --> RunPkg
        RunVzdump --> RunPkg[Run non-interactive OS/App updates<br/>& post-update cache/journal cleanup]
        CreateSnap --> RunPkg
        RunPkg --> UpdateOK{Update Succeeded?}
        UpdateOK -- Failed --> KeepRollback[Keep snapshot for rollback<br/>& log WARNING]
        UpdateOK -- Success --> ExtBackup{External Backup Storage<br/>PBS / NFS / CIFS active?}
        ExtBackup -- Yes --> RotateSnap[Retain last MAX_SNAPSHOTS<br/>& delete older ones]
        ExtBackup -- No --> DelLocalSnap[Delete local snapshot immediately<br/>to save local disk space]
    end

    LxcOS --> LxcApps[3. LXC App Updates<br/>update-apps.sh]
    LxcApps --> VmUpd[4. QEMU VM Updates<br/>update-vms.sh via QGA<br/>Appliance check & optional start/stop]
    VmUpd --> ErrorCheck{Any Errors or<br/>Warnings Detected?}

    ErrorCheck -- Match NOTIFY_MODE & NOTIFY_ON_ERROR=true --> SendMail[Send Single Summary Email via msmtp<br/>with SERVER_NAME & log details]
    ErrorCheck -- No Match --> RebootCheck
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

# Email notification settings (SMTP credentials are stored in /etc/msmtprc)
NOTIFY_ON_ERROR="true"
NOTIFY_MODE="always"
NOTIFY_EMAIL="admin@example.com"

# Automatically update scripts from GitHub before running updates (keeps config.env intact)
SELF_UPDATE="true"

# Minimum free disk space in MB required on / before running updates
MIN_FREE_DISK_MB="2048"

# Log retention in days (0 = clear log before every run; >0 = keep entries from the last X days)
LOG_RETENTION_DAYS="0"

# Run full vzdump backup to external backup storage before updating LXCs/VMs (true/false)
CREATE_VZDUMP="true"

# Target storage ID for pre-update vzdump backups (e.g., PBS-Truenas)
BACKUP_STORAGE_ID="PBS-Truenas"

# Proxmox prune-backups rule read from storage.cfg (e.g., keep-last=3,keep-daily=1)
BACKUP_PRUNE_RULE="keep-last=3"

# Create timestamped 'pre-autoupdate-*' snapshots before updating LXCs/VMs (true/false)
CREATE_SNAPSHOTS="false"

# Maximum number of 'pre-autoupdate-*' snapshots to retain when external backup storage exists
MAX_SNAPSHOTS="3"

# Clean package caches, orphaned packages, old journals & unused Docker images after updates (true/false)
CLEANUP_CACHES="true"

# Reboot the entire Proxmox host automatically after all updates finish (true/false)
REBOOT_HOST_AFTER_UPDATE="true"

# Temporarily start stopped non-appliance VMs for updates and stop them afterwards (true/false)
AUTO_START_STOPPED_VMS="false"

# Container IDs to exclude completely from OS and app updates (space-separated)
EXCLUDED_CTIDS="105"

# VM IDs to exclude completely from updates (space-separated)
EXCLUDED_VMIDS="100 101"

# Actively managed VM IDs (informational reference generated by install.sh)
INCLUDED_VMIDS="111"

# Enable Proxmox VE host updates (true/false)
UPDATE_HOST="true"

# Enable silent OS updates inside LXC containers (true/false)
UPDATE_LXC_OS="true"

# Enable application updates inside LXC containers (true/false)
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

- **Run the entire update suite (with self-update, logging, email notifications & optional reboot):**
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

## Logs, Troubleshooting, FAQ & Conflict Checks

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

### 2. Troubleshooting QEMU Guest Agent (QGA) Issues
If a VM is reported as `Unreachable / missing` or `QGA in VM <VMID> is not responding` during installation or updates, work through these steps:

1. **Check the Proxmox VM hardware setting (`agent: 1`):**
   ```bash
   qm config <VMID> | grep -i "^agent:"
   ```
   If missing or `0`, enable it and perform a **full VM stop + start** (not just a guest OS reboot, as QEMU virtio-serial channel changes require a full VM power cycle):
   ```bash
   qm set <VMID> --agent 1
   qm stop <VMID> && qm start <VMID>
   ```

2. **Install and enable the guest agent inside the VM:**
   - **Debian / Ubuntu:**
     ```bash
     apt-get update && apt-get install -y qemu-guest-agent
     systemctl enable --now qemu-guest-agent
     ```
   - **CachyOS / Arch Linux:**
     ```bash
     pacman -Syu --needed qemu-guest-agent
     systemctl enable --now qemu-guest-agent
     ```
   - **Fedora / RHEL / Rocky / Alma:**
     ```bash
     dnf install -y qemu-guest-agent
     systemctl enable --now qemu-guest-agent
     ```

3. **Check the guest service status & virtio serial device inside the VM:**
   ```bash
   systemctl status qemu-guest-agent --no-pager
   ls -la /dev/virtio-ports/org.qemu.guest_agent.0 2>/dev/null || true
   ```
   If the service is `inactive` or `failed`, restart it (`systemctl restart qemu-guest-agent`) and inspect `journalctl -u qemu-guest-agent -n 30 --no-pager`.

4. **Test communication directly from the Proxmox host:**
   ```bash
   qm agent <VMID> ping
   qm agent <VMID> get-osinfo
   ```
   If `qm agent <VMID> ping` returns an error right after installing `qemu-guest-agent` inside an already running VM, stop and start the VM once (`qm stop <VMID> && qm start <VMID>`) so QEMU attaches the guest agent channel cleanly.

5. **Appliance VMs (TrueNAS, Home Assistant OS, etc.):**
   Appliances are intentionally excluded from guest OS updates (`Appliance (no guest OS update)`). Even if QGA is active in the VM for Proxmox shutdown/backup integration, do not force `/usr/local/bin/pve-vm-update.sh` onto appliance systems — update them via their own appliance UI or system mechanism.

### 3. Checking Cron Execution & Lock File (`flock`)
- **Verify that `cron` triggered the job:**
  ```bash
  journalctl -u cron --since "today 02:55" --until "today 03:30" --no-pager
  ```
- **Overlap protection (`flock`):** `run-all-updates.sh` uses `/var/run/proxmox-autoupdate.lock` to ensure two update runs never overlap. If a manual run exits with an active-process warning, check `ps aux | grep run-all-updates` to see if a background run is currently in progress.

### 4. Re-Running Setup or Updating Configuration
To update all scripts to the latest version from GitHub or apply new configuration options, run the installation command again on your Proxmox host:
```bash
curl -fsSL -H "Accept: application/vnd.github.raw+json" "https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh" -o /tmp/install.sh && bash -n /tmp/install.sh && bash /tmp/install.sh && rm -f /tmp/install.sh
```
If `/opt/proxmox-autoupdate/config.env` is already complete and valid, you will be shown a summary of your current configuration and asked whether to keep it (`[Y/n]`). If new configuration keys exist, `install.sh` can ask only for those new options while keeping your existing settings.
