#!/usr/bin/env bash
set -uo pipefail

INSTALL_DIR="/opt/proxmox-autoupdate"
LOG_FILE="/var/log/proxmox-autoupdate.log"

if [[ -f "${INSTALL_DIR}/config.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "${INSTALL_DIR}/config.env" 2>/dev/null || true
    set +a
fi

{
    echo "====================================================================="
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte vollständigen Proxmox Auto-Update-Durchlauf"
    echo "====================================================================="

    "${INSTALL_DIR}/update-host.sh"
    "${INSTALL_DIR}/update-lxcs.sh"
    "${INSTALL_DIR}/update-apps.sh"
    "${INSTALL_DIR}/update-vms.sh"

    echo "====================================================================="
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Gesamter Durchlauf erfolgreich beendet"
    echo "====================================================================="
} 2>&1 | tee -a "${LOG_FILE}"
