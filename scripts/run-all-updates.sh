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
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARNING: Another proxmox-autoupdate instance is already running (${LOCK_FILE}). Aborting. Hinweis: Laufenden Update-Lauf abwarten oder verwaiste Lock-Datei pruefen." | tee -a "${LOG_FILE}"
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
NOTIFY_MODE="${NOTIFY_MODE:-errors}"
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
        "pve-vm-update.sh"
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
                echo "[$(date '+%Y-%m-%d %H:%M:%S')] [Self-Update] WARNING: Downloaded ${script} failed syntax check – keeping local version. Hinweis: Syntax der Datei '${script}' im GitHub-Repository pruefen."
                DOWNLOAD_FAILED=1
            fi
        else
            DOWNLOAD_FAILED=1
        fi
    done

    rm -rf "${TMP_UPD_DIR}"

    if [[ ${DOWNLOAD_FAILED} -eq 1 && ${ANY_UPDATED} -eq 0 ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [Self-Update] WARNING: Could not reach GitHub or download scripts – continuing with installed local scripts. Hinweis: Netzwerk-/DNS-/GitHub-Erreichbarkeit auf dem Proxmox-Host pruefen."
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
FILTERED_LOG=$(mktemp /tmp/pve-update-filtered.XXXXXX)
trap 'rm -f "${RUN_LOG}" "${FILTERED_LOG}"' EXIT

HAS_ERROR=0

filter_report_noise() {
    grep -vE '^dpkg: warning: unable to delete old directory .*: Directory not empty$' || true
}

build_actionable_hints() {
    local log_src="$1"
    local hints=""

    add_hint() {
        local h="$1"
        if ! printf '%s\n' "${hints}" | grep -qxF -- "${h}"; then
            hints="${hints}- ${h}"$'\n'
        fi
    }

    if grep -q "AUR User fehlt" "${log_src}" 2>/dev/null; then
        add_hint "AUR Updates fehlgeschlagen, da AUR User fehlt. Bitte install.sh ausfuehren und User anlegen."
    fi
    if grep -q "AUR Updates fehlgeschlagen (Helper=" "${log_src}" 2>/dev/null; then
        add_hint "AUR-Update im Gast fehlgeschlagen: Bitte AUR-Benutzer, Helper (paru/yay) sowie NOPASSWD-sudoers-Regel im Gast pruefen."
    fi
    if grep -q "rc=unknown" "${log_src}" 2>/dev/null; then
        add_hint "Hinweis: Moegliche Skript-/Strukturaenderung bei VM-Updates (v2 mit --worker). Bitte pve-vm-update.sh / update-vms.sh aktualisieren oder install.sh erneut ausfuehren (und systemctl status pve-autoupdate.service im Gast pruefen)."
    fi
    if grep -q "script v2 is missing" "${log_src}" 2>/dev/null; then
        add_hint "Hinweis: Neue Skriptversion (v2) erforderlich – auf dem Gast fehlt die aktuelle pve-vm-update.sh. Bitte Skripte auf Host/Gast aktualisieren oder install.sh erneut ausfuehren."
    fi
    if grep -qiE "QEMU Guest Agent not reachable|QEMU Guest Agent did not respond" "${log_src}" 2>/dev/null; then
        add_hint "QEMU Guest Agent nicht erreichbar: Bitte qemu-guest-agent im Gast installieren/starten, 'agent: 1' in der VM aktivieren und die VM ggf. neu starten."
    fi
    if grep -q "missing in guest" "${log_src}" 2>/dev/null; then
        add_hint "Gast-Skript /usr/local/bin/pve-vm-update.sh fehlt im Gast: Bitte install.sh auf dem Proxmox-Host ausfuehren oder den Gast-Sync pruefen."
    fi
    if grep -q "VM is locked" "${log_src}" 2>/dev/null; then
        add_hint "VM-Lock erkannt: Pruefen ob Backup/Snapshot laeuft, ggf. Snapshot bereinigen und 'qm unlock <VMID>' ausfuehren."
    fi
    if grep -q "HA service vm:" "${log_src}" 2>/dev/null; then
        add_hint "HA-Fehlerzustand bei VM erkannt: Mit 'ha-manager status' und 'ha-manager set vm:<VMID> --state disabled' pruefen und bereinigen."
    fi
    if grep -qiE "apt/dpkg lock|dpkg frontend lock|Could not get lock" "${log_src}" 2>/dev/null; then
        add_hint "APT-/dpkg-Sperre erkannt: Laufende apt/dpkg-Prozesse pruefen (keine Lock-Dateien blind loeschen)."
    fi
    if grep -qiE "Insufficient free disk space" "${log_src}" 2>/dev/null; then
        add_hint "Zu wenig freier Speicherplatz auf /: Bitte Speicher freigeben oder MIN_FREE_DISK_MB in config.env anpassen."
    fi
    if grep -qiE "Could not reach GitHub" "${log_src}" 2>/dev/null; then
        add_hint "GitHub-Self-Update fehlgeschlagen: Bitte Internetzugang, DNS und Repository-URL pruefen oder SELF_UPDATE=false setzen."
    fi
    if grep -qiE "vzdump backup failed|Snapshot creation failed" "${log_src}" 2>/dev/null; then
        add_hint "Pre-Update-Backup oder Snapshot fehlgeschlagen: Bitte Storage-Verfuegbarkeit, Berechtigungen und freien Speicher pruefen."
    fi
    if [[ -z "${hints}" ]]; then
        add_hint "Ein oder mehrere Schritte meldeten Warnungen oder Fehler: Bitte die Log-Auszuege unten sowie ${LOG_FILE} pruefen."
    fi

    printf '%s' "${hints}"
}

send_notification_email() {
    local status_flag="$1"
    if [[ "${NOTIFY_ON_ERROR}" != "true" || -z "${NOTIFY_EMAIL}" ]]; then
        return 0
    fi
    if [[ "${status_flag}" -eq 0 && "${NOTIFY_MODE}" != "always" ]]; then
        return 0
    fi
    if ! command -v msmtp >/dev/null 2>&1; then
        return 0
    fi

    local sender_addr subject_tag body_intro log_excerpt hints_block
    sender_addr=$(awk '/^from[[:space:]]+/ {print $2; exit}' /etc/msmtprc 2>/dev/null || true)

    if [[ "${status_flag}" -eq 1 ]]; then
        subject_tag="ERROR / WARNING"
        body_intro="An error or warning occurred during the automated update run."
        hints_block=$(build_actionable_hints "${FILTERED_LOG}")
        log_excerpt=$(grep -E -C 2 "[Ww][Aa][Rr][Nn][Uu][Nn][Gg]:|[Ww][Aa][Rr][Nn][Ii][Nn][Gg]:|[Ee][Rr][Rr][Oo][Rr]:|[Ff][Aa][Ii][Ll][Ee][Dd]|^E: |dpkg: error|pacman: error|Hinweis:" "${FILTERED_LOG}" | tail -n 80 || true)
    else
        subject_tag="OK"
        body_intro="All scheduled Proxmox host, LXC container, application, and VM updates completed successfully without errors."
        hints_block=""
        log_excerpt=$(cat "${FILTERED_LOG}")
    fi

    {
        echo "To: ${NOTIFY_EMAIL}"
        if [[ -n "${sender_addr}" ]]; then
            echo "From: \"${SERVER_NAME}\" <${sender_addr}>"
        fi
        echo "Subject: [Proxmox Auto-Update][${SERVER_NAME}][${subject_tag}] Update Run Summary"
        echo "Content-Type: text/plain; charset=UTF-8"
        echo ""
        echo "Server: ${SERVER_NAME} ($(hostname -f 2>/dev/null || hostname))"
        echo "Status: ${subject_tag}"
        echo "Date:   $(date '+%Y-%m-%d %H:%M:%S')"
        echo ""
        echo "${body_intro}"
        if [[ -n "${hints_block}" ]]; then
            echo ""
            echo "--- Problem- & Handlungshinweise ---"
            printf '%s' "${hints_block}"
        fi
        echo ""
        echo "--- Update Run Log ---"
        echo "${log_excerpt}"
        echo ""
        echo "Full log available on the host at: ${LOG_FILE}"
    } | msmtp "${NOTIFY_EMAIL}" || echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARNING: Failed to send notification email via msmtp. Hinweis: /etc/msmtprc und /var/log/msmtp.log pruefen." >> "${LOG_FILE}"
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

filter_report_noise < "${RUN_LOG}" > "${FILTERED_LOG}"

if grep -qE "[Ww][Aa][Rr][Nn][Uu][Nn][Gg]:|[Ww][Aa][Rr][Nn][Ii][Nn][Gg]:|[Ee][Rr][Rr][Oo][Rr]:|[Ff][Aa][Ii][Ll][Ee][Dd]|^E: |dpkg: error|pacman: error" "${FILTERED_LOG}"; then
    HAS_ERROR=1
fi

send_notification_email "${HAS_ERROR}"

# ---------------------------------------------------------------------------
# 4. Optional Proxmox Host Reboot
# ---------------------------------------------------------------------------
if [[ "${REBOOT_HOST_AFTER_UPDATE}" == "true" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${SERVER_NAME}] Scheduling full Proxmox host reboot in 1 minute..." | tee -a "${LOG_FILE}"
    shutdown -r +1 "Proxmox Auto-Update completed – scheduled host reboot" >/dev/null 2>&1 || systemctl reboot
fi
