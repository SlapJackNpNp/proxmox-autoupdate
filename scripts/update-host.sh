#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
CLEANUP_CACHES="true"

if [[ -f "${CONFIG_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}"
fi

export DEBIAN_FRONTEND=noninteractive

run_apt_safe() {
    local tries=0
    local max_tries=20
    local err_file="/tmp/pve-apt-step.err"

    while true; do
        : > "${err_file}"
        if "$@" 2>"${err_file}"; then
            cat "${err_file}"
            rm -f "${err_file}"
            return 0
        fi
        local rc=$?
        if grep -qE "Could not get lock|Unable to acquire the dpkg frontend lock|Unable to lock directory" "${err_file}" 2>/dev/null; then
            tries=$((tries + 1))
            if [[ ${tries} -lt ${max_tries} ]]; then
                sleep 3
                continue
            fi
        fi
        cat "${err_file}" >&2
        rm -f "${err_file}"
        return "${rc}"
    done
}

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Starting Proxmox VE Host Update ---"

run_apt_safe apt-get update -qq
run_apt_safe apt-get \
  -o Dpkg::Options::="--force-confdef" \
  -o Dpkg::Options::="--force-confold" \
  dist-upgrade -y -qq

if [[ "${CLEANUP_CACHES}" == "true" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Cleaning orphaned packages, APT cache & old journals on Proxmox Host..."
    run_apt_safe apt-get autoremove --purge -y -qq
    run_apt_safe apt-get autoclean -y -qq
    run_apt_safe apt-get clean
    if command -v journalctl >/dev/null 2>&1; then
        journalctl --vacuum-time=7d >/dev/null 2>&1 || true
    fi
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Proxmox VE Host Update Completed ---"
