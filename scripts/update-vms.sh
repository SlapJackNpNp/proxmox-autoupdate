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

check_vm_preconditions() {
    local vmid="$1"
    local vname="$2"
    local cfg
    cfg=$(qm config "${vmid}" 2>/dev/null || true)

    if printf '%s\n' "${cfg}" | grep -qE "^lock:"; then
        local lock_val
        lock_val=$(printf '%s\n' "${cfg}" | awk -F': ' '/^lock:/ {print $2; exit}')
        log_msg "ERROR: [VM ${vmid} - ${vname}] VM is locked (lock=${lock_val}). Hinweis: Lock pruefen ('qm config ${vmid}'), ggf. Snapshot bereinigen und 'qm unlock ${vmid}' ausfuehren."
        return 1
    fi

    if command -v ha-manager >/dev/null 2>&1; then
        if ha-manager status 2>/dev/null | grep -qE "service vm:${vmid} .*\berror\b"; then
            log_msg "ERROR: [VM ${vmid} - ${vname}] HA service vm:${vmid} is in error state. Hinweis: Mit 'ha-manager set vm:${vmid} --state disabled' pruefen und bereinigen."
            return 1
        fi
    fi

    return 0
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

    if ! check_vm_preconditions "${vmid}" "${vname}"; then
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
