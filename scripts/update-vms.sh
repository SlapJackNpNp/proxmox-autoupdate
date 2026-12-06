#!/usr/bin/env bash
set -uo pipefail

INSTALL_DIR="/opt/proxmox-autoupdate"
CONFIG_FILE="${INSTALL_DIR}/config.env"
LOG_FILE="/var/log/proxmox-autoupdate.log"

if [[ -f "${CONFIG_FILE}" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}"
    set +a
fi

CLEANUP_CACHES="${CLEANUP_CACHES:-true}"
EXCLUDED_VMIDS="${EXCLUDED_VMIDS:-}"
INCLUDED_VMIDS="${INCLUDED_VMIDS:-}"
ARCH_AUR_USERS="${ARCH_AUR_USERS:-}"
AUTO_START_STOPPED_VMS="${AUTO_START_STOPPED_VMS:-false}"
VM_BOOT_TIMEOUT="${VM_BOOT_TIMEOUT:-120}"
VM_BOOT_GRACE_SEC="${VM_BOOT_GRACE_SEC:-10}"
CREATE_VZDUMP="${CREATE_VZDUMP:-false}"
BACKUP_STORAGE_ID="${BACKUP_STORAGE_ID:-}"
CREATE_SNAPSHOTS="${CREATE_SNAPSHOTS:-false}"
MAX_SNAPSHOTS="${MAX_SNAPSHOTS:-1}"

REINSTALL_CMD='curl -fsSL -H "Cache-Control: no-cache" "https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main/install.sh?nocache=$(date +%s)" -o /tmp/install.sh && bash -n /tmp/install.sh && bash /tmp/install.sh && rm -f /tmp/install.sh'

log_msg() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "${LOG_FILE}"
}

qga_out() {
    python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    sys.stdout.write(data.get("out-data", ""))
except Exception:
    pass
' 2>/dev/null || true
}

# Supports both legacy "vmid:user" and "vmid:user:helper"
get_aur_config_for_vm() {
    local target_vmid="$1"
    for entry in ${ARCH_AUR_USERS}; do
        local e_vmid="${entry%%:*}"
        if [[ "${e_vmid}" == "${target_vmid}" ]]; then
            local rest="${entry#*:}"
            local e_user="${rest%%:*}"
            local e_helper=""
            if [[ "${rest}" == *:* ]]; then
                e_helper="${rest#*:}"
            fi
            printf '%s|%s\n' "${e_user}" "${e_helper}"
            return 0
        fi
    done
    printf '|\n'
}

is_appliance_vm() {
    local vmid="$1"
    local vm_name="${2:-}"
    local cfg_dump
    cfg_dump=$(qm config "$vmid" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
    local combined="${vm_name,,} ${cfg_dump}"
    echo "$combined" | grep -qiE 'truenas|haos|home[-_]?assistant|opnsense|pfsense|openwrt|unifi|umbrel|casaos|hassos|appliance'
}

wait_for_qga() {
    local vmid="$1"
    local timeout_sec="${2:-120}"
    local elapsed=0
    while [[ ${elapsed} -lt ${timeout_sec} ]]; do
        if qm agent "${vmid}" ping >/dev/null 2>&1; then
            return 0
        fi
        sleep 3
        elapsed=$((elapsed + 3))
    done
    return 1
}

if [[ "${UPDATE_VMS:-true}" != "true" ]]; then
    log_msg "[VMs] VM updates disabled in config.env – skipping."
    exit 0
fi

if ! command -v qm >/dev/null 2>&1; then
    exit 0
fi

log_msg "--- Starting QEMU VM Updates (via QEMU Guest Agent, boot_timeout=${VM_BOOT_TIMEOUT}s, grace=${VM_BOOT_GRACE_SEC}s) ---"

while read -r vmid status; do
    [[ -z "${vmid}" ]] && continue
    vname=$(qm config "${vmid}" 2>/dev/null | awk -F': ' '/^name:/ {print $2; exit}')
    vname="${vname:-vm-${vmid}}"

    skip=0
    for ex in ${EXCLUDED_VMIDS}; do
        [[ "${vmid}" == "${ex}" ]] && skip=1 && break
    done
    if [[ -n "${INCLUDED_VMIDS}" ]]; then
        in_incl=0
        for inc in ${INCLUDED_VMIDS}; do
            [[ "${vmid}" == "${inc}" ]] && in_incl=1 && break
        done
        [[ ${in_incl} -eq 0 ]] && skip=1
    fi
    if [[ ${skip} -eq 1 ]]; then
        log_msg "[VM ${vmid} - ${vname}] Excluded – skipping."
        continue
    fi

    if is_appliance_vm "${vmid}" "${vname}"; then
        log_msg "[VM ${vmid} - ${vname}] Appliance detected – skipping guest OS update."
        continue
    fi

    was_stopped=0
    if [[ "${status}" != "running" ]]; then
        if [[ "${AUTO_START_STOPPED_VMS}" == "true" ]]; then
            log_msg "[VM ${vmid} - ${vname}] VM stopped – starting and waiting up to ${VM_BOOT_TIMEOUT}s for boot & QGA..."
            if qm start "${vmid}" >/dev/null 2>&1; then
                was_stopped=1
                if [[ "${VM_BOOT_GRACE_SEC}" =~ ^[0-9]+$ ]] && [[ "${VM_BOOT_GRACE_SEC}" -gt 0 ]]; then
                    sleep "${VM_BOOT_GRACE_SEC}"
                fi
            else
                log_msg "ERROR: [VM ${vmid} - ${vname}] Could not start VM."
                continue
            fi
        else
            log_msg "[VM ${vmid} - ${vname}] VM stopped – skipping."
            continue
        fi
    fi

    qga_ok=0
    if wait_for_qga "${vmid}" "${VM_BOOT_TIMEOUT}"; then
        qga_ok=1
    fi

    if [[ ${qga_ok} -eq 0 ]]; then
        log_msg "WARNING: [VM ${vmid} - ${vname}] QEMU Guest Agent not reachable after ${VM_BOOT_TIMEOUT}s – skipping."
        [[ ${was_stopped} -eq 1 ]] && qm shutdown "${vmid}" >/dev/null 2>&1 || true
        continue
    fi

    IFS='|' read -r aur_user aur_helper <<< "$(get_aur_config_for_vm "${vmid}")"

    guest_diag=$(qm guest exec "${vmid}" -- /bin/bash -c '
        has_script="no"
        script_v2="no"
        detected_helper=""
        if [ -x /usr/local/bin/pve-vm-update.sh ]; then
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
    eff_helper="${aur_helper:-${detected_helper}}"

    if [[ -n "${detected_helper}" ]] && { [[ "${script_v2}" != "yes" ]] || [[ -z "${aur_user}" ]]; }; then
        log_msg "WARNING: [VM ${vmid} - ${vname}] Arch-basiertes System mit '${detected_helper}' erkannt, aber das Gast-Skript oder der AUR-Benutzer ist auf diesem Server noch nicht aktualisiert – AUR-Updates konnten NICHT ausgeführt werden. Bitte install.sh auf diesem Proxmox-Host neu ausführen, um die neuen Optionen einzurichten: ${REINSTALL_CMD}"
    fi

    if [[ "${has_script}" != "yes" ]]; then
        log_msg "WARNING: [VM ${vmid} - ${vname}] /usr/local/bin/pve-vm-update.sh fehlt – bitte install.sh auf diesem Proxmox-Host ausführen: ${REINSTALL_CMD}"
        [[ ${was_stopped} -eq 1 ]] && qm shutdown "${vmid}" >/dev/null 2>&1 || true
        continue
    fi

    if [[ "${CREATE_VZDUMP}" == "true" && -n "${BACKUP_STORAGE_ID}" ]]; then
        log_msg "[VM ${vmid} - ${vname}] Creating pre-update vzdump backup on '${BACKUP_STORAGE_ID}'..."
        vzdump "${vmid}" --storage "${BACKUP_STORAGE_ID}" --mode snapshot --compress zstd --notification-mode legacy-sendmail --mailnotification failure >/dev/null 2>&1 || \
            log_msg "WARNING: [VM ${vmid} - ${vname}] Pre-update vzdump backup failed."
    elif [[ "${CREATE_SNAPSHOTS}" == "true" ]]; then
        snap_name="pre-autoupdate-$(date '+%Y%m%d-%H%M%S')"
        log_msg "[VM ${vmid} - ${vname}] Creating snapshot '${snap_name}'..."
        qm snapshot "${vmid}" "${snap_name}" --description "Automatic pre-update snapshot" >/dev/null 2>&1 || \
            log_msg "WARNING: [VM ${vmid} - ${vname}] Snapshot creation failed."
    fi

    log_msg "[VM ${vmid} - ${vname}] Triggering guest update (cleanup=${CLEANUP_CACHES}, aur_user=${aur_user:-none}, helper=${eff_helper:-none})..."
    if qm guest exec "${vmid}" -- /usr/local/bin/pve-vm-update.sh "${CLEANUP_CACHES}" "${aur_user}" "${eff_helper}" >/dev/null 2>&1; then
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
            log_msg "ERROR: [VM ${vmid} - ${vname}] Guest OS update failed (rc=${rc_val:-unknown})."
            guest_log=$(qm guest exec "${vmid}" -- /bin/sh -c 'tail -n 30 /tmp/pve-vm-update.log 2>/dev/null || true' 2>/dev/null | qga_out)
            [[ -n "${guest_log}" ]] && printf '%s\n' "${guest_log}" >> "${LOG_FILE}"
        fi
    else
        log_msg "ERROR: [VM ${vmid} - ${vname}] Failed to execute /usr/local/bin/pve-vm-update.sh."
    fi

    if [[ ${was_stopped} -eq 1 ]]; then
        log_msg "[VM ${vmid} - ${vname}] Shutting down temporarily started VM..."
        qm shutdown "${vmid}" >/dev/null 2>&1 || true
    fi
done < <(qm list 2>/dev/null | awk 'NR>1 {print $1, $3}')

log_msg "--- QEMU VM Updates Completed ---"
