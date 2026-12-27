# Proxmox Auto-Update Suite

Unattended updates for **Proxmox VE hosts**, **LXC containers** (OS & apps), and **QEMU VMs** (**CachyOS**, Arch, Debian, Ubuntu, Fedora/RHEL via QEMU Guest Agent) — **without unintended major release upgrades**.

> **Note:** Created with the assistance of AI.

## Table of Contents

- [Quick Start](#quick-start)
- [Architecture & Update Pipeline](#architecture--update-pipeline)
- [Installer Flow](#installer-flow)
- [Key Features](#key-features)
- [Schedule Management](#schedule-management)
- [Configuration (`config.env`)](#configuration-configenv)
- [SMTP Providers](#smtp-providers)
- [Troubleshooting & Logs](#troubleshooting--logs)

---

## Quick Start

Run as `root` on your Proxmox VE host (`Proxmox-Prod-1`, `Proxmox-Homelab`, `Proxmox-TestEnv`, etc.):

```bash
curl -fsSL -H "Accept: application/vnd.github.raw+json" "https://api.github.com/repos/SlapJackNpNp/proxmox-autoupdate/contents/install.sh" -o /tmp/install.sh && bash -n /tmp/install.sh && bash /tmp/install.sh && rm -f /tmp/install.sh
```

| Action | Command |
| :--- | :--- |
| **Change update days / times** | `proxmox-autoupdate-schedule` (or `pve-schedule`) |
| **Run full update now** | `/opt/proxmox-autoupdate/run-all-updates.sh` |
| **Run without GitHub self-update** | `/opt/proxmox-autoupdate/run-all-updates.sh --no-self-update` |
| **Update Proxmox host only** | `/opt/proxmox-autoupdate/update-host.sh` |
| **Update LXC OS / Apps only** | `/opt/proxmox-autoupdate/update-lxcs.sh` / `update-apps.sh` |
| **Update QEMU VMs only** | `/opt/proxmox-autoupdate/update-vms.sh` |

---

## Architecture & Update Pipeline

```mermaid
flowchart TD
    A[Cron or Manual Start] --> B{Acquire flock}
    B -->|Busy| Z1[Abort: Already Running]
    B -->|OK| C[Load config.env]
    C --> D{SELF_UPDATE?}
    D -->|Yes| E[Sync Scripts incl. pve-vm-update.sh from GitHub]
    D -->|No| F[Apply Log Retention & Check Disk Space]
    E --> F
    F -->|Low Disk| M
    F -->|OK| G[1. Update Proxmox Host]
    G --> H[2. Backup or Snapshot + Update LXC OS]
    H --> I[3. Update LXC Apps]
    I --> J[4. Start/Boot-Wait + Backup/Snapshot + SHA-256 Sync & Update VMs via QGA]
    J --> K{Cleanup Enabled?}
    K -->|Yes| L[Purge Caches, Orphans, Journals & Unused Docker Images]
    K -->|No| M
    L --> M{Send Email?}
    M -->|Match NOTIFY_MODE| N[Send Consolidated Report + Hints via msmtp]
    M -->|Skip| O
    N --> O{Reboot Host?}
    O -->|Yes| P[shutdown -r +1]
    O -->|No| Z2[Done]
```

### Per-Guest Backup & Rollback Logic

```mermaid
flowchart LR
    Start[LXC or VM] --> VZ{CREATE_VZDUMP?}
    VZ -->|Yes| B1[vzdump to External Storage]
    VZ -->|No| SN{CREATE_SNAPSHOTS?}
    SN -->|Yes| B2[Create pre-autoupdate Snapshot]
    SN -->|No| U[Run Updates]
    B1 --> U
    B2 --> U
    U --> OK{Success?}
    OK -->|No| Keep[Keep Snapshot & Log Warning]
    OK -->|Yes| Ext{External Storage?}
    Ext -->|Yes| Rot[Keep Last MAX_SNAPSHOTS]
    Ext -->|No| Del[Delete Local Snapshot]
```

---

## Installer Flow

```mermaid
flowchart TD
    I1[Run install.sh] --> I2[Download Scripts & Install Schedule CLI]
    I2 --> I3{Valid config.env?}
    I3 -->|Complete| I4[Confirm Settings & Reuse Existing AUR Users]
    I3 -->|New Keys Only| I5[Prompt Missing Options & Detect AUR Users]
    I3 -->|Missing or Declined| I6[Full Interactive Setup & Preserve EXCLUDED_VMIDS]
    I4 --> I7[Audit Custom Cronjobs & Ignore Standard vzdump]
    I5 --> I7
    I6 --> I7
    I7 --> I8[Write /etc/cron.d/proxmox-autoupdate]
```

---

## Key Features

- **No Major Release Jumps:** Uses standard package upgrades within the active OS release branch (`apt-get dist-upgrade`, `pacman -Syu`, `dnf upgrade`, `apk upgrade`).
- **Self-Update Including Guest Script:** `run-all-updates.sh` syncs scripts from GitHub (including `pve-vm-update.sh`) before execution while preserving `config.env` and `/etc/msmtprc`.
- **Flexible Schedule & CLI:** Configure days (`sun; wed; fri`, `mon-fri`, `daily`) and times (`03:00; 15:30`) via `proxmox-autoupdate-schedule`.
- **Smart Re-Install & Delta Upgrades:** Reuses valid `ARCH_AUR_USERS` (`VMID:USER:HELPER`) without re-prompting passwords; delta-upgrades detect missing `ARCH_AUR_USERS` across `INCLUDED_VMIDS` (or non-appliance VMs when empty), and interactive setup preserves existing `EXCLUDED_VMIDS` unless actively added to `INCLUDED_VMIDS`.
- **VM & Appliance Handling:** Parses VM names from column 2 of `qm list`, honors `EXCLUDED_VMIDS` (as well as `VM_EXCLUDE_IDS`), skips appliances (TrueNAS, Home Assistant OS), auto-enables QEMU Guest Agent (`agent: 1` + systemd restart override), supports `AUTO_START_STOPPED_VMS`, and waits via `VM_BOOT_GRACE_SEC` / `VM_BOOT_TIMEOUT`.
- **SHA-256 / Base64 Guest Sync & Worker Execution:** `update-vms.sh` compares `/opt/proxmox-autoupdate/pve-vm-update.sh` against `/usr/local/bin/pve-vm-update.sh` via SHA-256 and syncs updates over QGA using base64; `pve-vm-update.sh` (`v2`) re-invokes via `--worker` inside `systemd-run` and records exit codes in `/tmp/pve-vm-update.rc`.
- **Backups, Cleanup & Actionable Email Hints:** Silent `vzdump` backups (success mails suppressed) or auto-pruned local snapshots, post-update cache/journal/Docker cleanup, and automatic troubleshooting hints appended to error/warning email reports.
- **Email Noise Filtering:** `run-all-updates.sh` filters non-fatal `dpkg: warning: unable to delete old directory ...: Directory not empty` messages (common during Grafana upgrades) out of `HAS_ERROR` evaluation and email excerpts via `filter_report_noise`. Real `dpkg: error`, `ERROR:`, `WARNING:`, and failed step exit codes still trigger alerts and include targeted hints for VM locks, HA error states, and APT/dpkg lock contention.
- **Pre-Update VM & APT Checks:** Detects active VM config locks (`lock:`) and Proxmox HA `error` states early before starting or updating VMs, and retries transient APT/dpkg lock contention on the host.

---

## Schedule Management

Run `proxmox-autoupdate-schedule` on the Proxmox host to update `UPDATE_DAYS`, `UPDATE_TIMES`, and `/etc/cron.d/proxmox-autoupdate`:

| Input (`UPDATE_DAYS` / `UPDATE_TIMES`) | Generated Cron Entry |
| :--- | :--- |
| `sun` / `03:00` | `0 3 * * 0 root /opt/proxmox-autoupdate/run-all-updates.sh` |
| `sun; wed` / `03:00` | `0 3 * * 0,3 root /opt/proxmox-autoupdate/run-all-updates.sh` |
| `mon-fri` / `04:30` | `30 4 * * 1-5 root /opt/proxmox-autoupdate/run-all-updates.sh` |
| `daily` / `02:00; 18:00` | `0 2 * * *` and `0 18 * * *` |

---

## Configuration (`config.env`)

Stored in `/opt/proxmox-autoupdate/config.env` (SMTP credentials in `/etc/msmtprc`, `chmod 600`):

```bash
SERVER_NAME="Proxmox-Prod-1"          # Identifier in logs & email subjects (e.g. Proxmox-Homelab, Proxmox-TestEnv)
UPDATE_DAYS="sun; wed"                # 3-letter codes separated by ';' (sun, mon, tue, wed, thu, fri, sat, mon-fri, daily)
UPDATE_TIMES="03:00"                  # 24h HH:MM times separated by ';' (e.g. "03:00; 15:30")

NOTIFY_ON_ERROR="true"                # Enable msmtp email reports (true/false)
NOTIFY_MODE="always"                  # "errors" (only warnings/errors) or "always"
NOTIFY_EMAIL="admin@example.com"      # Recipient email address

SELF_UPDATE="true"                    # Sync scripts from GitHub before running (true/false)
MIN_FREE_DISK_MB="2048"               # Minimum free space on / in MB
LOG_RETENTION_DAYS="0"                # 0 = clear log before run; >0 = keep X days

CREATE_VZDUMP="true"                  # Run silent vzdump before updating guests (true/false)
BACKUP_STORAGE_ID="PBS-Storage"       # External backup storage ID (PBS/NFS/CIFS)
BACKUP_PRUNE_RULE="keep-last=3"       # Retention rule read from storage.cfg
CREATE_SNAPSHOTS="false"              # Use local pre-autoupdate snapshots instead of vzdump (true/false)
MAX_SNAPSHOTS="3"                     # Max retained snapshots when external backup storage exists

CLEANUP_CACHES="true"                 # Clean package caches, journals & unused Docker images (true/false)
REBOOT_HOST_AFTER_UPDATE="true"       # Reboot host cleanly after updates finish (true/false)

AUTO_START_STOPPED_VMS="false"        # Start stopped non-appliance VMs for updates & stop afterward
VM_BOOT_GRACE_SEC="10"                # Seconds to wait after VM start before polling QGA
VM_BOOT_TIMEOUT="120"                 # Max seconds to wait for QGA ping

EXCLUDED_CTIDS="105"                  # Space-separated LXC CTIDs to skip
EXCLUDED_VMIDS="101"                  # Space-separated VMIDs to skip
INCLUDED_VMIDS="102"                  # Space-separated VMIDs to update
ARCH_AUR_USERS="102:cachyos:paru"     # Space-separated VMID:USER[:HELPER] for Arch/CachyOS AUR updates

UPDATE_HOST="true"                    # Update Proxmox VE host
UPDATE_LXC_OS="true"                  # Update LXC operating systems
UPDATE_LXC_APPS="true"                # Update LXC applications (Docker, Pi-hole, Node-RED, Home Assistant)
UPDATE_VMS="true"                     # Update QEMU VMs via QEMU Guest Agent
```

---

## SMTP Providers

| Provider | SMTP Host | Port | Requirement |
| :--- | :--- | :--- | :--- |
| **Gmail / Google Workspace** | `smtp.gmail.com` | `587` | 16-char Google App Password (2FA enabled) |
| **GMX / Web.de** | `mail.gmx.net` / `smtp.web.de` | `587` | Enable POP3/IMAP/SMTP in account settings |
| **Outlook / Microsoft 365** | `smtp-mail.outlook.com` | `587` | Standard or app password |
| **Mailbox.org** | `smtp.mailbox.org` | `587` | Standard credentials |
| **iCloud Mail** | `smtp.mail.me.com` | `587` | App-specific password (`appleid.apple.com`) |

---

## Troubleshooting & Logs

| Task | Command |
| :--- | :--- |
| **View update log** | `cat /var/log/proxmox-autoupdate.log` |
| **Filter warnings/errors** | `grep -iE "warning\|error\|failed" /var/log/proxmox-autoupdate.log` |
| **View SMTP log** | `cat /var/log/msmtp.log` |
| **Check cron execution** | `journalctl -u cron -n 30 --no-pager` |
| **Enable & test QGA on VM** | `qm set <VMID> --agent 1 && qm stop <VMID> && qm start <VMID> && qm agent <VMID> ping` |

- **Missing AUR user:** If an Arch/CachyOS guest reports a missing AUR user, re-run `install.sh` to configure the non-root guest user and verify `ARCH_AUR_USERS` (`VMID:USER[:HELPER]`) is set.
- **AUR update failure:** Verify the user exists in the guest, `paru` or `yay` is installed, and passwordless `sudo` (`NOPASSWD`) is configured for `pacman` and the AUR helper (`/etc/sudoers.d/pve-autoupdate`).
- **`Guest OS update failed (rc=unknown)`:** Verify `pve-vm-update.sh` (`v2` with `--worker`) is synced to `/usr/local/bin/pve-vm-update.sh` inside the guest, and inspect `systemctl status pve-autoupdate.service` as well as `/tmp/pve-vm-update.log` and `/tmp/pve-vm-update.rc`.
- **Guest Agent missing inside VM:** Install `qemu-guest-agent` (`apt install -y qemu-guest-agent`, `pacman -S --needed qemu-guest-agent`, or `dnf install -y qemu-guest-agent`), enable it (`systemctl enable --now qemu-guest-agent`), and power-cycle the VM (`qm stop` + `qm start`).
- **Overlap lock:** `run-all-updates.sh` uses `/var/run/proxmox-autoupdate.lock` (`flock`) to prevent parallel runs.
- **VM locked or HA error state:** Check `qm config <VMID>` and `ha-manager status`. Once no backup or snapshot task is running, clear HA error state (`ha-manager set vm:<VMID> --state disabled`), clean up any stuck snapshot, run `qm unlock <VMID>`, and set the desired HA state again.
- **`dpkg: warning: unable to delete old directory ...: Directory not empty`:** Usually non-fatal leftover files during package upgrades (such as Grafana). Verify service health (`systemctl status <service>` and `dpkg -l | grep <pkg>`); `run-all-updates.sh` filters these lines from email alerts via `filter_report_noise`.
