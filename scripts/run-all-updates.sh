#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="/opt/proxmox-autoupdate"
LOCK_FILE="/var/run/proxmox-autoupdate.lock"

exec 200>"$LOCK_FILE"
flock -n 200 || { echo "Ein Update-Prozess läuft bereits. Breche ab."; exit 1; }

if [[ -f "$INSTALL_DIR/config.env" ]]; then
    # shellcheck disable=SC1091
    source "$INSTALL_DIR/config.env"
fi

export EXCLUDED_CTIDS="${EXCLUDED_CTIDS:-}"
export EXCLUDED_VMIDS="${EXCLUDED_VMIDS:-}"

echo "================================================================="
echo "Starte automatischen Proxmox Wartungslauf: $(date '+%Y-%m-%d %H:%M:%S')"
echo "================================================================="

if [[ "${UPDATE_HOST:-true}" == "true" ]]; then
    "$INSTALL_DIR/update-host.sh"
fi

if [[ "${UPDATE_LXC_OS:-true}" == "true" ]]; then
    "$INSTALL_DIR/update-lxcs.sh"
fi

if [[ "${UPDATE_LXC_APPS:-true}" == "true" ]]; then
    "$INSTALL_DIR/update-apps.sh"
fi

if [[ "${UPDATE_VMS:-true}" == "true" ]]; then
    "$INSTALL_DIR/update-vms.sh"
fi

echo "================================================================="
echo "Wartungslauf beendet: $(date '+%Y-%m-%d %H:%M:%S')"
echo "================================================================="
