#!/usr/bin/env bash
set -uo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
EXCLUDED_VMIDS=""
AUTO_START_STOPPED_VMS="false"
CREATE_VZDUMP="false"
BACKUP_STORAGE_ID=""
BACKUP_PRUNE_RULE=""
CREATE_SNAPSHOTS="true"
MAX_SNAPSHOTS="3"
CLEANUP_CACHES="true"
MAX_WAIT_SECONDS=1800

if [[ -f "${CONFIG_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}"
fi

is_excluded() {
    local target="$1"
    for id in ${EXCLUDED_VMIDS}; do
        if [[ "$id" == "$target" ]]; then
            return 0
        fi
    done
    return 1
}

is_appliance_vm() {
    local vmid="$1"
    local vm_name="${2:-}"
    local cfg_dump
    cfg_dump=$(qm config "$vmid" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
    local combined="${vm_name,,} ${cfg_dump}"
    if echo "$combined" | grep -qiE 'truenas|haos|home[-_]?assistant|opnsense|pfsense|openwrt|unifi|umbrel|casaos|hassos|appliance'; then
        return 0
    fi
    return 1
}

run_pre_update_vm_backup_or_snapshot() {
    local vmid="$1"
    CREATED_SNAP=""

    if [[ "${CREATE_VZDUMP}" == "true" && -n "${BACKUP_STORAGE_ID}" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Creating vzdump backup on '${BACKUP_STORAGE_ID}'..."
        local prune_args=()
        if [[ -n "${BACKUP_PRUNE_RULE}" ]]; then
            prune_args=(--prune-backups "${BACKUP_PRUNE_RULE}")
        fi
        if vzdump "${vmid}" --storage "${BACKUP_STORAGE_ID}" --mode snapshot --compress zstd --notification-mode legacy-sendmail --mailnotification failure --notes-template "pre-autoupdate ({{guestname}})" "${prune_args[@]}" >/dev/null 2>&1; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] vzdump backup completed on '${BACKUP_STORAGE_ID}'."
            return 0
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: vzdump backup failed – aborting update for this VM for safety."
            return 1
        fi
    fi

    if [[ "${CREATE_SNAPSHOTS}" == "true" ]]; then
        local snap_name="pre-autoupdate-$(date '+%Y%m%d-%H%M%S')"
        if qm snapshot "${vmid}" "${snap_name}" --description "Auto-snapshot before proxmox-autoupdate" >/dev/null 2>&1; then
            CREATED_SNAP="${snap_name}"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Temporary local snapshot '${snap_name}' created."
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Storage does not support snapshots – continuing without snapshot."
        fi
    fi
    return 0
}

stop_vm_gracefully() {
    local vmid="$1"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Shutting down VM (was stopped before update)..."
    qm shutdown "${vmid}" --timeout 90 >/dev/null 2>&1 || qm stop "${vmid}" >/dev/null 2>&1 || true
}

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Starting QEMU VM Updates (via QEMU Guest Agent) ---"

VMIDS=$(qm list | awk 'NR>1 {print $1}')

for vmid in ${VMIDS}; do
    name=$(qm config "${vmid}" 2>/dev/null | awk '/^name:/ {print $2}')

    if is_appliance_vm "${vmid}" "${name:-}"; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid} - ${name:-unknown}] Appliance detected – skipping guest OS update."
        continue
    fi

    if is_excluded "${vmid}"; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid} - ${name:-unknown}] Excluded via config.env – skipping."
        continue
    fi

    status=$(qm status "${vmid}" | awk '{print $2}')
    started_by_script=0

    if [[ "${status}" != "running" ]]; then
        if [[ "${AUTO_START_STOPPED_VMS}" == "true" ]]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid} - ${name:-unknown}] Stopped (${status}) – starting temporarily for update..."
            if qm start "${vmid}" >/dev/null 2>&1; then
                started_by_script=1
                qga_up=0
                for _ in $(seq 1 30); do
                    if qm agent "${vmid}" ping >/dev/null 2>&1; then
                        qga_up=1
                        break
                    fi
                    sleep 3
                done
                if [[ ${qga_up} -eq 0 ]]; then
                    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: QEMU Guest Agent not reachable after start – skipping."
                    stop_vm_gracefully "${vmid}"
                    continue
                fi
            else
                echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: Failed to start VM – skipping."
                continue
            fi
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid} - ${name:-unknown}] Not running (${status}) – skipping."
            continue
        fi
    fi

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid} - ${name:-unknown}] Checking QEMU Guest Agent..."

    if ! qm agent "${vmid}" ping >/dev/null 2>&1; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: QEMU Guest Agent not reachable – skipping."
        [[ ${started_by_script} -eq 1 ]] && stop_vm_gracefully "${vmid}"
        continue
    fi

    CREATED_SNAP=""
    if ! run_pre_update_vm_backup_or_snapshot "${vmid}"; then
        [[ ${started_by_script} -eq 1 ]] && stop_vm_gracefully "${vmid}"
        continue
    fi

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Triggering decoupled guest update (/usr/local/bin/pve-vm-update.sh)..."
    if ! qm guest exec "${vmid}" -- /usr/local/bin/pve-vm-update.sh "${CLEANUP_CACHES}" >/dev/null 2>&1; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: Failed to trigger /usr/local/bin/pve-vm-update.sh."
        [[ ${started_by_script} -eq 1 ]] && stop_vm_gracefully "${vmid}"
        continue
    fi

    elapsed=0
    rc=""
    while [[ ${elapsed} -lt ${MAX_WAIT_SECONDS} ]]; do
        sleep 10
        elapsed=$((elapsed + 10))
        out=$(qm guest exec "${vmid}" -- /bin/cat /tmp/pve-vm-update.rc 2>/dev/null || true)
        if echo "${out}" | grep -q '"exitcode"[[:space:]]*:[[:space:]]*0'; then
            rc=$(echo "${out}" | sed -n 's/.*"out-data"[[:space:]]*:[[:space:]]*"\([0-9]*\).*/\1/p')
            break
        fi
    done

    if [[ -z "${rc}" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: Update timed out after ${MAX_WAIT_SECONDS}s (keeping snapshot '${CREATED_SNAP:-none}')."
    elif [[ "${rc}" == "0" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Guest OS update completed successfully."
        if [[ -n "${CREATED_SNAP}" ]]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Removing temporary local snapshot '${CREATED_SNAP}'."
            qm delsnapshot "${vmid}" "${CREATED_SNAP}" >/dev/null 2>&1 || true
        fi
    else
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: Guest OS update exited with code ${rc} (keeping snapshot '${CREATED_SNAP:-none}' for rollback)."
    fi

    if [[ ${started_by_script} -eq 1 ]]; then
        stop_vm_gracefully "${vmid}"
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- QEMU VM Updates Completed ---"
