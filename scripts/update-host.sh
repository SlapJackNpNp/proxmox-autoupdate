#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
CLEANUP_CACHES="true"

if [[ -f "${CONFIG_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}"
fi

export DEBIAN_FRONTEND=noninteractive

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Starting Proxmox VE Host Update ---"

apt-get update -qq
apt-get \
  -o Dpkg::Options::="--force-confdef" \
  -o Dpkg::Options::="--force-confold" \
  dist-upgrade -y -qq

if [[ "${CLEANUP_CACHES}" == "true" ]]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Cleaning orphaned packages, APT cache & old journals on Proxmox Host..."
    apt-get autoremove --purge -y -qq
    apt-get autoclean -y -qq
    apt-get clean
    if command -v journalctl >/dev/null 2>&1; then
        journalctl --vacuum-time=7d >/dev/null 2>&1 || true
    fi
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S')] --- Proxmox VE Host Update Completed ---"
