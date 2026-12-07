#!/usr/bin/env bash
# PVE-VM-UPDATE-VERSION: 2
set -uo pipefail

if [ "${1:-}" != "--worker" ]; then
    CLEANUP="${1:-true}"
    AUR_USER="${2:-}"
    AUR_HELPER="${3:-}"

    exec </dev/null >/dev/null 2>&1
    rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log
    systemctl reset-failed pve-autoupdate.service 2>/dev/null || true

    systemd-run --no-block --unit=pve-autoupdate -p PrivateTmp=no \
        /usr/local/bin/pve-vm-update.sh --worker "${CLEANUP}" "${AUR_USER}" "${AUR_HELPER}"
    exit $?
fi

LOG="/tmp/pve-vm-update.log"
RC_FILE="/tmp/pve-vm-update.rc"
CLEANUP="${2:-true}"
AUR_USER="${3:-}"
AUR_HELPER="${4:-}"

cleanup_common() {
    if command -v journalctl >/dev/null 2>&1; then
        journalctl --vacuum-time=7d >>"${LOG}" 2>&1 || true
    fi
    if command -v docker >/dev/null 2>&1; then
        docker image prune -af >>"${LOG}" 2>&1 || true
        docker builder prune -af >>"${LOG}" 2>&1 || true
    fi
}

resolve_helper() {
    if [ -n "${AUR_HELPER}" ] && command -v "${AUR_HELPER}" >/dev/null 2>&1; then
        printf "%s\n" "${AUR_HELPER}"
        return 0
    fi
    if command -v paru >/dev/null 2>&1; then
        printf "paru\n"
        return 0
    fi
    if command -v yay >/dev/null 2>&1; then
        printf "yay\n"
        return 0
    fi
    printf "\n"
}

if grep -qiE "^ID=(cachyos|arch|endeavouros|garuda|manjaro)" /etc/os-release 2>/dev/null || \
   grep -qiE "^ID_LIKE=.*arch" /etc/os-release 2>/dev/null; then
    echo "Erkannt: Arch-basiertes System (CachyOS / Arch / Derivat)" >"${LOG}" 2>&1
    pacman -Syu --noconfirm >>"${LOG}" 2>&1
    rc=$?

    HELPER=$(resolve_helper)
    if [ -n "${HELPER}" ]; then
        if [ -n "${AUR_USER}" ] && id "${AUR_USER}" >/dev/null 2>&1; then
            AUR_HOME=$(getent passwd "${AUR_USER}" | cut -d: -f6)
            echo "--- AUR-Updates via ${HELPER} (Benutzer: ${AUR_USER}) ---" >>"${LOG}" 2>&1
            runuser -u "${AUR_USER}" -- env HOME="${AUR_HOME}" "${HELPER}" -Sua --noconfirm >>"${LOG}" 2>&1
            aur_rc=$?
            if [ ${aur_rc} -ne 0 ]; then
                echo "ERROR: AUR Updates fehlgeschlagen (Helper=${HELPER}, User=${AUR_USER}, rc=${aur_rc}). Bitte pruefen ob '${AUR_USER}' passwortloses sudo fuer pacman/${HELPER} hat und AUR-Pakete gueltig sind." >>"${LOG}" 2>&1
                if [ ${rc} -eq 0 ]; then
                    rc=${aur_rc}
                fi
            fi
        else
            echo "ERROR: AUR Updates fehlgeschlagen, da AUR User fehlt. Bitte install Skript neu installieren und User anlegen." >>"${LOG}" 2>&1
            if [ ${rc} -eq 0 ]; then
                rc=1
            fi
        fi
    fi

    if [ "${CLEANUP}" = "true" ]; then
        echo "--- Cache-Bereinigung ---" >>"${LOG}" 2>&1
        if command -v paccache >/dev/null 2>&1; then
            paccache -rk1 >>"${LOG}" 2>&1 || true
        fi
        pacman -Sc --noconfirm >>"${LOG}" 2>&1 || true
        if [ -n "${HELPER}" ] && [ -n "${AUR_USER}" ] && id "${AUR_USER}" >/dev/null 2>&1; then
            AUR_HOME=$(getent passwd "${AUR_USER}" | cut -d: -f6)
            runuser -u "${AUR_USER}" -- env HOME="${AUR_HOME}" "${HELPER}" -Scc --noconfirm >>"${LOG}" 2>&1 || true
        fi
        cleanup_common
    fi

    printf "%s\n" "${rc}" >"${RC_FILE}"

elif grep -qiE "debian|ubuntu" /etc/os-release 2>/dev/null; then
    echo "Erkannt: Debian / Ubuntu" >"${LOG}" 2>&1
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq >>"${LOG}" 2>&1 && \
    apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" dist-upgrade -y -qq >>"${LOG}" 2>&1
    rc=$?
    if [ ${rc} -eq 0 ] && [ "${CLEANUP}" = "true" ]; then
        apt-get autoremove --purge -y -qq >>"${LOG}" 2>&1 || true
        apt-get autoclean -y -qq >>"${LOG}" 2>&1 || true
        apt-get clean >>"${LOG}" 2>&1 || true
        cleanup_common
    fi
    printf "%s\n" "${rc}" >"${RC_FILE}"

elif grep -qiE "fedora|rhel|rocky|almalinux" /etc/os-release 2>/dev/null; then
    echo "Erkannt: Fedora / RHEL" >"${LOG}" 2>&1
    dnf upgrade -y -q >>"${LOG}" 2>&1
    rc=$?
    if [ ${rc} -eq 0 ] && [ "${CLEANUP}" = "true" ]; then
        dnf autoremove -y -q >>"${LOG}" 2>&1 || true
        dnf clean all -y -q >>"${LOG}" 2>&1 || true
        cleanup_common
    fi
    printf "%s\n" "${rc}" >"${RC_FILE}"

else
    echo "Nicht unterstütztes Gast-OS – übersprungen." >"${LOG}" 2>&1
    printf "0\n" >"${RC_FILE}"
fi
```[cite: 1]

### `update-vms.sh`

```bash
#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
LOG_FILE="/var/log/proxmox-autoupdate.log"
HOST_GUEST_SCRIPT="/opt/proxmox-autoupdate/pve-vm-update.sh"
GUEST_SCRIPT_PATH="/usr/local/bin/pve-vm-update.sh"

[[ -f "${CONFIG_FILE}" ]] && source "${CONFIG_FILE}"

CLEANUP_CACHES="${CLEANUP_CACHES:-true}"
CREATE_VZDUMP="${CREATE_VZDUMP:-false}"
CREATE_SNAPSHOTS="${CREATE_SNAPSHOTS:-true}"
BACKUP_STORAGE_ID="${BACKUP_STORAGE_ID:-}"
VM_EXCLUDE_IDS="${VM_EXCLUDE_IDS:-}"
EXCLUDED_VMIDS="${EXCLUDED_VMIDS:-}"
VM_START_STOPPED="${VM_START_STOPPED:-${AUTO_START_STOPPED_VMS:-false}}"
VM_BOOT_TIMEOUT="${VM_BOOT_TIMEOUT:-120}"
VM_SHUTDOWN_GRACE="${VM_SHUTDOWN_GRACE:-${VM_BOOT_GRACE_SEC:-10}}"
ARCH_AUR_USERS="${ARCH_AUR_USERS:-}"
ARCH_AUR_HELPER="${ARCH_AUR_HELPER:-}"
SYNC_GUEST_SCRIPT="${SYNC_GUEST_SCRIPT:-true}"

log_msg() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "${LOG_FILE}"
}

qga_out() {
    python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    print(data.get("out-data", ""), end="")
except Exception:
    pass
'
}

is_excluded() {
    local id="$1"
    for ex in ${EXCLUDED_VMIDS:-} ${VM_EXCLUDE_IDS:-}; do
        [[ "${id}" == "${ex}" ]] && return 0
    done
    return 1
}

get_aur_config_for_vm() {
    local vmid="$1"
    local user="" helper=""
    for entry in ${ARCH_AUR_USERS}; do
        local vid="${entry%%:*}"
        local rest="${entry#*:}"
        if [[ "${vid}" == "${vmid}" ]]; then
            if [[ "${rest}" == *:* ]]; then
                user="${rest%%:*}"
                helper="${rest#*:}"
            else
                user="${rest}"
            fi
            break
        fi
    done
    printf '%s|%s\n' "${user}" "${helper}"
}

sync_guest_script_if_needed() {
    local vmid="$1"
    local vname="$2"

    [[ "${SYNC_GUEST_SCRIPT}" != "true" ]] && return 0
    [[ -f "${HOST_GUEST_SCRIPT}" ]] || return 0

    local host_sha guest_sha
    host_sha=$(sha256sum "${HOST_GUEST_SCRIPT}" | awk '{print $1}')
    guest_sha=$(qm guest exec "${vmid}" -- /bin/sh -c "sha256sum '${GUEST_SCRIPT_PATH}' 2>/dev/null | awk '{print \$1}'" 2>/dev/null | qga_out | tr -d '[:space:]')

    if [[ -n "${host_sha}" && "${host_sha}" == "${guest_sha}" ]]; then
        return 0
    fi

    log_msg "[VM ${vmid} - ${vname}] Syncing ${GUEST_SCRIPT_PATH} from host..."
    local b64_payload
    b64_payload=$(base64 -w 0 "${HOST_GUEST_SCRIPT}")

    if qm guest exec "${vmid}" -- /bin/bash -c "printf '%s' '${b64_payload}' | base64 -d > '${GUEST_SCRIPT_PATH}' && chmod 0755 '${GUEST_SCRIPT_PATH}'" >/dev/null 2>&1; then
        log_msg "[VM ${vmid} - ${vname}] Guest script updated successfully."
    else
        log_msg "WARNING: [VM ${vmid} - ${vname}] Failed to sync ${GUEST_SCRIPT_PATH} into guest. Hinweis: Pruefen ob QEMU Guest Agent im Gast laeuft und Schreibrechte auf /usr/local/bin bestehen."
    fi
}

log_msg "--- Starting QEMU VM Updates (via QEMU Guest Agent, boot_timeout=${VM_BOOT_TIMEOUT}s, grace=${VM_SHUTDOWN_GRACE}s) ---"

while read -r vmid vname; do
    [[ -z "${vmid}" ]] && continue

    if is_excluded "${vmid}"; then
        log_msg "[VM ${vmid} - ${vname}] Excluded – skipping."
        continue
    fi

    status=$(qm status "${vmid}" 2>/dev/null | awk '{print $2}')
    was_stopped=0

    if [[ "${status}" != "running" ]]; then
        if [[ "${VM_START_STOPPED}" == "true" ]]; then
            log_msg "[VM ${vmid} - ${vname}] Starting stopped VM..."
            qm start "${vmid}" >/dev/null 2>&1 || {
                log_msg "ERROR: [VM ${vmid} - ${vname}] Failed to start VM. Hinweis: VM-Konfiguration, Storage und Proxmox-Task-Log pruefen."
                continue
            }
            was_stopped=1
            elapsed=0
            while ! qm agent "${vmid}" ping >/dev/null 2>&1; do
                sleep 2
                elapsed=$((elapsed + 2))
                if [[ ${elapsed} -ge ${VM_BOOT_TIMEOUT} ]]; then
                    log_msg "WARNING: [VM ${vmid} - ${vname}] QEMU Guest Agent did not respond within ${VM_BOOT_TIMEOUT}s. Hinweis: Pruefen ob 'qemu-guest-agent' im Gast installiert und aktiv ist sowie 'agent: 1' in der VM gesetzt ist."
                    break
                fi
            done
            sleep "${VM_SHUTDOWN_GRACE}"
        else
            log_msg "[VM ${vmid} - ${vname}] VM is not running (${status}) – skipping."
            continue
        fi
    fi

    if ! qm agent "${vmid}" ping >/dev/null 2>&1; then
        log_msg "WARNING: [VM ${vmid} - ${vname}] QEMU Guest Agent not reachable – skipping guest update. Hinweis: 'qemu-guest-agent' im Gast installieren/starten und ggf. VM neu starten."
        if [[ ${was_stopped} -eq 1 ]]; then
            qm shutdown "${vmid}" >/dev/null 2>&1 || true
        fi
        continue
    fi

    sync_guest_script_if_needed "${vmid}" "${vname}"

    guest_diag=$(qm guest exec "${vmid}" -- /bin/bash -c '
        has_script="no"
        script_v2="no"
        detected_helper=""
        if [[ -x /usr/local/bin/pve-vm-update.sh ]]; then
            has_script="yes"
            if grep -q "PVE-VM-UPDATE-VERSION: 2" /usr/local/bin/pve-vm-update.sh 2>/dev/null; then
                script_v2="yes"
            fi
        fi
        if grep -qiE "^ID=(cachyos|arch|endeavouros|garuda|manjaro)" /etc/os-release 2>/dev/null || \
           grep -qiE "^ID_LIKE=.*arch" /etc/os-release 2>/dev/null; then
            if command -v paru >/dev/null 2>&1; then
                detected_helper="paru"
            elif command -v yay >/dev/null 2>&1; then
                detected_helper="yay"
            fi
        fi
        echo "${has_script}|${script_v2}|${detected_helper}"
    ' 2>/dev/null | qga_out | tr -d '[:space:]')

    IFS='|' read -r has_script script_v2 detected_helper <<< "${guest_diag}"
    IFS='|' read -r aur_user vm_aur_helper <<< "$(get_aur_config_for_vm "${vmid}")"
    eff_helper="${vm_aur_helper:-${ARCH_AUR_HELPER:-${detected_helper}}}"

    if [[ -n "${detected_helper}" ]] && [[ "${script_v2}" != "yes" ]]; then
        log_msg "WARNING: [VM ${vmid} - ${vname}] Arch-based guest with '${detected_helper}' detected, but script v2 is missing. Hinweis: Skripte auf GitHub/Host aktualisieren und run-all-updates.sh ausfuehren."
    fi

    if [[ -n "${detected_helper}" ]] && [[ -z "${aur_user}" ]]; then
        log_msg "ERROR: [VM ${vmid} - ${vname}] AUR Updates fehlgeschlagen, da AUR User fehlt. Bitte install Skript neu installieren und User anlegen."
    fi

    if [[ "${has_script}" != "yes" ]]; then
        log_msg "WARNING: [VM ${vmid} - ${vname}] ${GUEST_SCRIPT_PATH} missing in guest – skipping. Hinweis: install.sh auf dem Proxmox-Host ausfuehren oder SYNC_GUEST_SCRIPT=true aktivieren."
        [[ ${was_stopped} -eq 1 ]] && qm shutdown "${vmid}" >/dev/null 2>&1 || true
        continue
    fi

    if [[ "${CREATE_VZDUMP}" == "true" && -n "${BACKUP_STORAGE_ID}" ]]; then
        log_msg "[VM ${vmid} - ${vname}] Creating pre-update vzdump backup on '${BACKUP_STORAGE_ID}'..."
        vzdump "${vmid}" --storage "${BACKUP_STORAGE_ID}" --mode snapshot --compress zstd --notification-mode legacy-sendmail --mailnotification failure >/dev/null 2>&1 || \
            log_msg "WARNING: [VM ${vmid} - ${vname}] Pre-update vzdump backup failed. Hinweis: Backup-Storage '${BACKUP_STORAGE_ID}', freien Speicher und Netzwerk/Mount pruefen."
    elif [[ "${CREATE_SNAPSHOTS}" == "true" ]]; then
        snap_name="pre-autoupdate-$(date '+%Y%m%d-%H%M%S')"
        log_msg "[VM ${vmid} - ${vname}] Creating snapshot '${snap_name}'..."
        qm snapshot "${vmid}" "${snap_name}" --description "Automatic pre-update snapshot" >/dev/null 2>&1 || \
            log_msg "WARNING: [VM ${vmid} - ${vname}] Snapshot creation failed. Hinweis: Storage-Snapshot-Unterstuetzung und freien Speicher der VM pruefen."
    fi

    log_msg "[VM ${vmid} - ${vname}] Triggering guest update (cleanup=${CLEANUP_CACHES}, aur_user=${aur_user:-none}, helper=${eff_helper:-none})..."
    if qm guest exec "${vmid}" -- "${GUEST_SCRIPT_PATH}" "${CLEANUP_CACHES}" "${aur_user}" "${eff_helper}" >/dev/null 2>&1; then
        sleep 8
        for _ in $(seq 1 90); do
            st=$(qm guest exec "${vmid}" -- /bin/sh -c 'systemctl is-active pve-autoupdate.service 2>/dev/null || true' 2>/dev/null | qga_out | tr -d '[:space:]')
            [[ "${st}" != "active" ]] && break
            sleep 5
        done

        rc_val=$(qm guest exec "${vmid}" -- /bin/sh -c 'cat /tmp/pve-vm-update.rc 2>/dev/null || true' 2>/dev/null | qga_out | tr -d '[:space:]')
        if [[ "${rc_val}" == "0" ]]; then
            log_msg "[VM ${vmid} - ${vname}] Guest OS update completed successfully."
        else
            log_msg "ERROR: [VM ${vmid} - ${vname}] Guest OS update failed (rc=${rc_val:-unknown}). Hinweis: Wenn rc=unknown, pve-autoupdate.service im Gast pruefen (v2 mit --worker auf Host/Gast syncen)."
            guest_log=$(qm guest exec "${vmid}" -- /bin/sh -c 'tail -n 30 /tmp/pve-vm-update.log 2>/dev/null || true' 2>/dev/null | qga_out)
            [[ -n "${guest_log}" ]] && printf '%s\n' "${guest_log}" >> "${LOG_FILE}"
        fi
    else
        log_msg "ERROR: [VM ${vmid} - ${vname}] Failed to execute ${GUEST_SCRIPT_PATH}. Hinweis: Ausfuehrungsrechte (chmod +x) und QEMU Guest Agent im Gast pruefen."
    fi

    if [[ ${was_stopped} -eq 1 ]]; then
        log_msg "[VM ${vmid} - ${vname}] Shutting down temporarily started VM..."
        qm shutdown "${vmid}" >/dev/null 2>&1 || true
    fi
done < <(qm list 2>/dev/null | awk 'NR>1 {print $1, $2}')

log_msg "--- QEMU VM Updates Completed ---"
```[cite: 3]

### `run-all-updates.sh`

```bash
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
trap 'rm -f "${RUN_LOG}"' EXIT

HAS_ERROR=0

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
        add_hint "AUR Updates fehlgeschlagen, da AUR User fehlt. Bitte install Skript neu installieren und User anlegen."
    fi
    if grep -q "AUR Updates fehlgeschlagen (Helper=" "${log_src}" 2>/dev/null; then
        add_hint "AUR-Update im Gast fehlgeschlagen: Bitte AUR-Benutzer, Helper (paru/yay) sowie NOPASSWD-sudoers-Regel im Gast pruefen."
    fi
    if grep -q "rc=unknown" "${log_src}" 2>/dev/null; then
        add_hint "Guest OS update lieferte rc=unknown: Bitte pve-vm-update.sh (Version 2 mit --worker) auf Host und Gast synchronisieren und systemctl status pve-autoupdate.service im Gast pruefen."
    fi
    if grep -qiE "QEMU Guest Agent not reachable|QEMU Guest Agent did not respond" "${log_src}" 2>/dev/null; then
        add_hint "QEMU Guest Agent nicht erreichbar: Bitte qemu-guest-agent im Gast installieren/starten, 'agent: 1' in der VM aktivieren und die VM ggf. neu starten."
    fi
    if grep -q "missing in guest" "${log_src}" 2>/dev/null; then
        add_hint "Gast-Skript /usr/local/bin/pve-vm-update.sh fehlt im Gast: Bitte install.sh auf dem Host ausfuehren oder den Gast-Sync pruefen."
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
        hints_block=$(build_actionable_hints "${RUN_LOG}")
        log_excerpt=$(grep -E -C 2 "[Ww][Aa][Rr][Nn][Uu][Nn][Gg]:|[Ww][Aa][Rr][Nn][Ii][Nn][Gg]:|[Ee][Rr][Rr][Oo][Rr]:|[Ff][Aa][Ii][Ll][Ee][Dd]|^E: |dpkg: error|pacman: error|Hinweis:" "${RUN_LOG}" | tail -n 80 || true)
    else
        subject_tag="OK"
        body_intro="All scheduled Proxmox host, LXC container, application, and VM updates completed successfully without errors."
        hints_block=""
        log_excerpt=$(cat "${RUN_LOG}")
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

if grep -E "[Ww][Aa][Rr][Nn][Uu][Nn][Gg]:|[Ww][Aa][Rr][Nn][Ii][Nn][Gg]:|[Ee][Rr][Rr][Oo][Rr]:|[Ff][Aa][Ii][Ll][Ee][Dd]|^E: |dpkg: error|pacman: error" "${RUN_LOG}"; then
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
