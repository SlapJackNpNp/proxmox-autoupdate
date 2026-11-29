#!/usr/bin/env bash
set -uo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
EXCLUDED_VMIDS=""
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

has_external_backup_storage() {
    pvesm status --content backup 2>/dev/null | awk 'NR>1 && $3=="active" && ($2=="pbs" || $2=="nfs" || $2=="cifs" || $2=="glusterfs") {found=1} END {exit !found}'
}

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Starting QEMU VM Updates (via QEMU Guest Agent) ---"

EXTERNAL_BACKUP_AVAILABLE="false"
if has_external_backup_storage; then
    EXTERNAL_BACKUP_AVAILABLE="true"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] External backup storage detected – retaining up to ${MAX_SNAPSHOTS} snapshots per VM."
else
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] No external backup storage detected – temporary snapshots will be deleted after successful updates."
fi

VMIDS=$(qm list | awk 'NR>1 {print $1}')

for vmid in ${VMIDS}; do
    if is_excluded "${vmid}"; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Excluded via config.env – skipping."
        continue
    fi

    status=$(qm status "${vmid}" | awk '{print $2}')
    if [[ "${status}" != "running" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Not running (${status}) – skipping."
        continue
    fi

    name=$(qm config "${vmid}" | awk '/^name:/ {print $2}')
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid} - ${name:-unknown}] Checking QEMU Guest Agent..."

    if ! qm agent "${vmid}" ping >/dev/null 2>&1; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: QEMU Guest Agent not reachable – skipping."
        continue
    fi

    created_snap=""
    if [[ "${CREATE_SNAPSHOTS}" == "true" ]]; then
        snap_name="pre-autoupdate-$(date '+%Y%m%d-%H%M%S')"
        if qm snapshot "${vmid}" "${snap_name}" --description "Auto-snapshot before proxmox-autoupdate" >/dev/null 2>&1; then
            created_snap="${snap_name}"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Snapshot '${snap_name}' created."
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Storage does not support snapshots – continuing without snapshot."
        fi
    fi

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Triggering decoupled guest update (/usr/local/bin/pve-vm-update.sh)..."
    if ! qm guest exec "${vmid}" -- /usr/local/bin/pve-vm-update.sh "${CLEANUP_CACHES}" >/dev/null 2>&1; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: Failed to trigger /usr/local/bin/pve-vm-update.sh."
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
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: Update timed out after ${MAX_WAIT_SECONDS}s (keeping snapshot '${created_snap:-none}')."
    elif [[ "${rc}" == "0" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Guest OS update completed successfully."
        if [[ -n "${created_snap}" ]]; then
            if [[ "${EXTERNAL_BACKUP_AVAILABLE}" == "true" ]]; then
                if [[ "${MAX_SNAPSHOTS}" =~ ^[1-9][0-9]*$ ]]; then
                    mapfile -t snaps < <(qm listsnapshot "${vmid}" 2>/dev/null | grep -oE 'pre-autoupdate-[0-9]{8}-[0-9]{6}' | sort)
                    count=${#snaps[@]}
                    if [[ ${count} -gt ${MAX_SNAPSHOTS} ]]; then
                        remove_count=$((count - MAX_SNAPSHOTS))
                        for ((i = 0; i < remove_count; i++)); do
                            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Removing old snapshot '${snaps[$i]}' (keeping max ${MAX_SNAPSHOTS})."
                            qm delsnapshot "${vmid}" "${snaps[$i]}" >/dev/null 2>&1 || true
                        done
                    fi
                fi
            else
                echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] Removing local snapshot '${created_snap}' (no external backup storage configured)."
                qm delsnapshot "${vmid}" "${created_snap}" >/dev/null 2>&1 || true
            fi
        fi
    else
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [VM ${vmid}] WARNING: Guest OS update exited with code ${rc} (keeping snapshot '${created_snap:-none}' for rollback)."
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- QEMU VM Updates Completed ---"
