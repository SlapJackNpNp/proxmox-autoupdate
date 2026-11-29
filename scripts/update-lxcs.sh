#!/usr/bin/env bash
set -uo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
EXCLUDED_CTIDS=""
CREATE_VZDUMP="false"
BACKUP_STORAGE_ID=""
BACKUP_PRUNE_RULE=""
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

run_pre_update_backup_or_snapshot() {
    local ctid="$1"
    CREATED_SNAP=""

    if [[ "${CREATE_VZDUMP}" == "true" && -n "${BACKUP_STORAGE_ID}" ]]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Creating vzdump backup on '${BACKUP_STORAGE_ID}'..."
        local prune_args=()
        if [[ -n "${BACKUP_PRUNE_RULE}" ]]; then
            prune_args=(--prune-backups "${BACKUP_PRUNE_RULE}")
        fi
        # --notification-mode legacy-sendmail + --mailnotification failure suppresses success emails from vzdump
        if vzdump "${ctid}" --storage "${BACKUP_STORAGE_ID}" --mode snapshot --compress zstd --notification-mode legacy-sendmail --mailnotification failure --notes-template "pre-autoupdate ({{guestname}})" "${prune_args[@]}" >/dev/null 2>&1; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] vzdump backup completed on '${BACKUP_STORAGE_ID}'."
            return 0
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] WARNING: vzdump backup failed – aborting update for this container for safety."
            return 1
        fi
    fi

    if [[ "${CREATE_SNAPSHOTS}" == "true" ]]; then
        local snap_name="pre-autoupdate-$(date '+%Y%m%d-%H%M%S')"
        if pct snapshot "${ctid}" "${snap_name}" --description "Auto-snapshot before proxmox-autoupdate" >/dev/null 2>&1; then
            CREATED_SNAP="${snap_name}"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Temporary local snapshot '${snap_name}' created."
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Storage does not support snapshots – continuing without snapshot."
        fi
    fi
    return 0
}

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Starting Silent LXC Container OS Updates ---"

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
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid} - ${hostname:-unknown}] Preparing update..."

    CREATED_SNAP=""
    if ! run_pre_update_backup_or_snapshot "${ctid}"; then
        continue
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
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] WARNING: OS update returned a non-zero exit code (keeping snapshot '${CREATED_SNAP:-none}' for rollback)."
    else
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] OS update completed."
        if [[ -n "${CREATED_SNAP}" ]]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Removing temporary local snapshot '${CREATED_SNAP}'."
            pct delsnapshot "${ctid}" "${CREATED_SNAP}" >/dev/null 2>&1 || true
        fi
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- LXC Container OS Updates Completed ---"
