#!/usr/bin/env bash
set -uo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
EXCLUDED_CTIDS=""
CREATE_SNAPSHOTS="true"
MAX_SNAPSHOTS="3"
CLEANUP_CACHES="true"

if [[ -f "${CONFIG_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}"
fi

is_excluded() {
    local target="$1"
    for id in ${EXCLUDED_CTIDS}; do
        if [[ "$id" == "$target" ]]; then
            return 0
        fi
    done
    return 1
}

has_external_backup_storage() {
    pvesm status --content backup 2>/dev/null | awk 'NR>1 && $3=="active" && ($2=="pbs" || $2=="nfs" || $2=="cifs" || $2=="glusterfs") {found=1} END {exit !found}'
}

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Starting Silent LXC Container OS Updates ---"

EXTERNAL_BACKUP_AVAILABLE="false"
if has_external_backup_storage; then
    EXTERNAL_BACKUP_AVAILABLE="true"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] External backup storage detected – retaining up to ${MAX_SNAPSHOTS} snapshots per LXC."
else
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] No external backup storage detected – temporary snapshots will be deleted after successful updates."
fi

CTIDS=$(pct list | awk 'NR>1 {print $1}')

for ctid in ${CTIDS}; do
    if is_excluded "${ctid}"; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Excluded via config.env – skipping."
        continue
    fi

    status=$(pct status "${ctid}" | awk '{print $2}')
    if [[ "${status}" != "running" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Not running (${status}) – skipping."
        continue
    fi

    hostname=$(pct config "${ctid}" | awk '/^hostname:/ {print $2}')
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid} - ${hostname:-unknown}] Starting OS update..."

    created_snap=""
    if [[ "${CREATE_SNAPSHOTS}" == "true" ]]; then
        snap_name="pre-autoupdate-$(date '+%Y%m%d-%H%M%S')"
        if pct snapshot "${ctid}" "${snap_name}" --description "Auto-snapshot before proxmox-autoupdate" >/dev/null 2>&1; then
            created_snap="${snap_name}"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Snapshot '${snap_name}' created."
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Storage does not support snapshots – continuing without snapshot."
        fi
    fi

    if ! pct exec "${ctid}" -- /bin/sh -c '
        set -e
        CLEANUP="'"${CLEANUP_CACHES}"'"
        if command -v apt-get >/dev/null 2>&1; then
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq
            apt-get \
              -o Dpkg::Options::="--force-confdef" \
              -o Dpkg::Options::="--force-confold" \
              dist-upgrade -y -qq
            if [ "${CLEANUP}" = "true" ]; then
                apt-get autoremove --purge -y -qq
                apt-get autoclean -y -qq
                apt-get clean
            fi
        elif command -v apk >/dev/null 2>&1; then
            apk -U upgrade --no-interactive
            if [ "${CLEANUP}" = "true" ]; then
                apk cache clean >/dev/null 2>&1 || true
            fi
        elif command -v dnf >/dev/null 2>&1; then
            dnf upgrade -y -q
            if [ "${CLEANUP}" = "true" ]; then
                dnf autoremove -y -q
                dnf clean all -q
            fi
        elif command -v pacman >/dev/null 2>&1; then
            pacman -Syu --noconfirm
            if [ "${CLEANUP}" = "true" ]; then
                if command -v paccache >/dev/null 2>&1; then
                    paccache -rk1 >/dev/null 2>&1 || true
                else
                    yes | pacman -Sc >/dev/null 2>&1 || true
                fi
            fi
        elif command -v zypper >/dev/null 2>&1; then
            zypper --non-interactive --quiet update
            if [ "${CLEANUP}" = "true" ]; then
                zypper clean --all >/dev/null 2>&1 || true
            fi
        else
            echo "No supported package manager found – skipping."
        fi

        if [ "${CLEANUP}" = "true" ] && command -v journalctl >/dev/null 2>&1; then
            journalctl --vacuum-time=7d >/dev/null 2>&1 || true
        fi
    '; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] WARNING: OS update returned a non-zero exit code (keeping snapshot '${created_snap:-none}' for rollback)."
    else
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] OS update completed."
        if [[ -n "${created_snap}" ]]; then
            if [[ "${EXTERNAL_BACKUP_AVAILABLE}" == "true" ]]; then
                if [[ "${MAX_SNAPSHOTS}" =~ ^[1-9][0-9]*$ ]]; then
                    mapfile -t snaps < <(pct listsnapshot "${ctid}" 2>/dev/null | grep -oE 'pre-autoupdate-[0-9]{8}-[0-9]{6}' | sort)
                    count=${#snaps[@]}
                    if [[ ${count} -gt ${MAX_SNAPSHOTS} ]]; then
                        remove_count=$((count - MAX_SNAPSHOTS))
                        for ((i = 0; i < remove_count; i++)); do
                            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Removing old snapshot '${snaps[$i]}' (keeping max ${MAX_SNAPSHOTS})."
                            pct delsnapshot "${ctid}" "${snaps[$i]}" >/dev/null 2>&1 || true
                        done
                    fi
                fi
            else
                echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Removing local snapshot '${created_snap}' (no external backup storage configured)."
                pct delsnapshot "${ctid}" "${created_snap}" >/dev/null 2>&1 || true
            fi
        fi
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- LXC Container OS Updates Completed ---"
