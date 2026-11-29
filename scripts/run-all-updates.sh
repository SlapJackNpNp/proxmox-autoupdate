#!/usr/bin/env bash
set -uo pipefail

REPO_RAW="https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main"
INSTALL_DIR="/opt/proxmox-autoupdate"
CONFIG_FILE="${INSTALL_DIR}/config.env"
LOG_FILE="/var/log/proxmox-autoupdate.log"
LOCK_FILE="/var/run/proxmox-autoupdate.lock"

SKIP_SELF_UPDATE=0
if [[ "${1:-}" == "--no-self-update" ]]; then
    SKIP_SELF_UPDATE=1
fi

exec 200>"${LOCK_FILE}"
if ! flock -n 200; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARNING: Another proxmox-autoupdate instance is already running (${LOCK_FILE}). Aborting." | tee -a "${LOG_FILE}"
    exit 1
fi

if [[ -f "${CONFIG_FILE}" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}" 2>/dev/null || true
    set +a
fi

SELF_UPDATE="${SELF_UPDATE:-true}"
SERVER_NAME="${SERVER_NAME:-$(hostname)}"
NOTIFY_EMAIL="${NOTIFY_EMAIL:-}"
NOTIFY_ON_ERROR="${NOTIFY_ON_ERROR:-false}"
MIN_FREE_DISK_MB="${MIN_FREE_DISK_MB:-2048}"
LOG_RETENTION_DAYS="${LOG_RETENTION_DAYS:-0}"
REBOOT_HOST_AFTER_UPDATE="${REBOOT_HOST_AFTER_UPDATE:-false}"

UPDATE_HOST="${UPDATE_HOST:-true}"
UPDATE_LXC_OS="${UPDATE_LXC_OS:-true}"
UPDATE_LXC_APPS="${UPDATE_LXC_APPS:-true}"
UPDATE_VMS="${UPDATE_VMS:-true}"

# ---------------------------------------------------------------------------
# 1. Self-Update Check (preserves config.env & /etc/msmtprc)
# ---------------------------------------------------------------------------
if [[ "${SELF_UPDATE}" == "true" && ${SKIP_SELF_UPDATE} -eq 0 ]]; then
    TMP_UPD_DIR=$(mktemp -d /tmp/pve-selfupdate.XXXXXX)
    SCRIPTS_TO_CHECK=(
        "run-all-updates.sh"
        "update-host.sh"
        "update-lxcs.sh"
        "update-apps.sh"
        "update-vms.sh"
    )
    ANY_UPDATED=0
    DOWNLOAD_FAILED=0

    for script in "${SCRIPTS_TO_CHECK[@]}"; do
        if curl -fsSL --connect-timeout 10 --max-time 30 -H "Cache-Control: no-cache" \
            "${REPO_RAW}/scripts/${script}?nocache=$(date +%s)" -o "${TMP_UPD_DIR}/${script}" 2>/dev/null; then
            if bash -n "${TMP_UPD_DIR}/${script}" 2>/dev/null; then
                if [[ ! -f "${INSTALL_DIR}/${script}" ]] || ! cmp -s "${TMP_UPD_DIR}/${script}" "${INSTALL_DIR}/${script}"; then
                    install -m 0755 "${TMP_UPD_DIR}/${script}" "${INSTALL_DIR}/${script}"
                    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [Self-Update] Updated ${script} from GitHub (config.env preserved)."
                    ANY_UPDATED=1
                fi
            else
                echo "[$(date '+%Y-%m-%d %H:%M:%S')] [Self-Update] WARNING: Downloaded ${script} failed syntax check – keeping local version."
                DOWNLOAD_FAILED=1
            fi
        else
            DOWNLOAD_FAILED=1
        fi
    done

    rm -rf "${TMP_UPD_DIR}"

    if [[ ${DOWNLOAD_FAILED} -eq 1 && ${ANY_UPDATED} -eq 0 ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [Self-Update] Could not reach GitHub or skipped – continuing with installed local scripts."
    fi

    if [[ ${ANY_UPDATED} -eq 1 ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [Self-Update] Restarting updated run-all-updates.sh..."
        exec "${INSTALL_DIR}/run-all-updates.sh" --no-self-update
    fi
fi

# ---------------------------------------------------------------------------
# 2. Log Retention Policy
# ---------------------------------------------------------------------------
if [[ "${LOG_RETENTION_DAYS}" -le 0 ]] 2>/dev/null; then
    : > "${LOG_FILE}"
elif [[ -f "${LOG_FILE}" ]]; then
    CUTOFF_DATE=$(date -d "${LOG_RETENTION_DAYS} days ago" '+%Y-%m-%d' 2>/dev/null || true)
    if [[ -n "${CUTOFF_DATE}" ]]; then
        awk -v cutoff="${CUTOFF_DATE}" '
            BEGIN { keep = 1 }
            /^\[[0-9]{4}-[0-9]{2}-[0-9]{2}/ {
                d = substr($0, 2, 10)
                keep = (d >= cutoff)
            }
            keep { print }
        ' "${LOG_FILE}" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "${LOG_FILE}"
    fi
fi

RUN_LOG=$(mktemp /tmp/pve-update-run.XXXXXX)
trap 'rm -f "${RUN_LOG}"' EXIT

HAS_ERROR=0

send_error_email() {
    if [[ "${NOTIFY_ON_ERROR}" == "true" && -n "${NOTIFY_EMAIL}" ]]; then
        if command -v msmtp >/dev/null 2>&1; then
            local sender_addr error_lines
            sender_addr=$(awk '/^from[[:space:]]+/ {print $2; exit}' /etc/msmtprc 2>/dev/null || true)
            error_lines=$(grep -iE -C 2 "WARNUNG:|WARNING:|ERROR:|FAILED|E: |dpkg: error|pacman: error" "${RUN_LOG}" | tail -n 60 || true)
            {
                echo "To: ${NOTIFY_EMAIL}"
                if [[ -n "${sender_addr}" ]]; then
                    echo "From: \"${SERVER_NAME}\" <${sender_addr}>"
                fi
                echo "Subject: [Proxmox Auto-Update][${SERVER_NAME}] Update error or warning detected"
                echo "Content-Type: text/plain; charset=UTF-8"
                echo ""
                echo "Server: ${SERVER_NAME} ($(hostname -f 2>/dev/null || hostname))"
                echo "Date:   $(date '+%Y-%m-%d %H:%M:%S')"
                echo ""
                echo "An error or warning occurred during the automated update run."
                echo ""
                echo "--- Relevant Log Excerpt ---"
                echo "${error_lines}"
                echo ""
                echo "Full log available on the host at: ${LOG_FILE}"
            } | msmtp "${NOTIFY_EMAIL}"
        fi
    fi
}

# ---------------------------------------------------------------------------
# 3. Execute Update Modules
# ---------------------------------------------------------------------------
{
    echo "====================================================================="
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${SERVER_NAME}] Starting full Proxmox auto-update run"
    echo "====================================================================="

    FREE_MB=$(df -Pm / | awk 'NR==2 {print $4}')
    if [[ -n "${FREE_MB}" && "${FREE_MB}" -lt "${MIN_FREE_DISK_MB}" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: Insufficient free disk space on / (${FREE_MB} MB available, minimum ${MIN_FREE_DISK_MB} MB required). Aborting updates."
        HAS_ERROR=1
    else
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Disk space check passed (${FREE_MB} MB free on /)."

        if [[ "${UPDATE_HOST}" == "true" ]]; then
            if ! "${INSTALL_DIR}/update-host.sh"; then
                HAS_ERROR=1
            fi
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Proxmox host updates disabled (UPDATE_HOST=false). Skipping."
        fi

        if [[ "${UPDATE_LXC_OS}" == "true" ]]; then
            if ! "${INSTALL_DIR}/update-lxcs.sh"; then
                HAS_ERROR=1
            fi
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] LXC OS updates disabled (UPDATE_LXC_OS=false). Skipping."
        fi

        if [[ "${UPDATE_LXC_APPS}" == "true" ]]; then
            if ! "${INSTALL_DIR}/update-apps.sh"; then
                HAS_ERROR=1
            fi
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] LXC application updates disabled (UPDATE_LXC_APPS=false). Skipping."
        fi

        if [[ "${UPDATE_VMS}" == "true" ]]; then
            if ! "${INSTALL_DIR}/update-vms.sh"; then
                HAS_ERROR=1
            fi
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] VM updates disabled (UPDATE_VMS=false). Skipping."
        fi
    fi

    echo "====================================================================="
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${SERVER_NAME}] Full update run completed"
    echo "====================================================================="
} 2>&1 | tee -a "${LOG_FILE}" "${RUN_LOG}"

if grep -qiE "WARNUNG:|WARNING:|ERROR:|FAILED|E: |dpkg: error|pacman: error" "${RUN_LOG}"; then
    HAS_ERROR=1
fi

if [[ "${HAS_ERROR}" -eq 1 ]]; then
    send_error_email
fi

# ---------------------------------------------------------------------------
# 4. Optional Proxmox Host Reboot
# ---------------------------------------------------------------------------
if [[ "${REBOOT_HOST_AFTER_UPDATE}" == "true" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${SERVER_NAME}] Scheduling full Proxmox host reboot in 1 minute..." | tee -a "${LOG_FILE}"
    shutdown -r +1 "Proxmox Auto-Update completed – scheduled host reboot" >/dev/null 2>&1 || systemctl reboot
fi
