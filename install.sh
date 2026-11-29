#!/usr/bin/env bash
set -euo pipefail

REPO_RAW_URL="https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main"
INSTALL_DIR="/opt/proxmox-autoupdate"
CRON_FILE="/etc/cron.d/proxmox-autoupdate"
LOG_FILE="/var/log/proxmox-autoupdate.log"

if [[ $EUID -ne 0 ]]; then
   echo "Fehler: Dieses Skript muss als root auf dem Proxmox-Host ausgeführt werden."
   exit 1
fi

echo "=== Installiere Proxmox Auto-Update Suite ==="
mkdir -p "$INSTALL_DIR"

for script in update-host.sh update-lxcs.sh update-apps.sh update-vms.sh run-all-updates.sh; do
    echo "Lade $script herunter..."
    curl -fsSL "$REPO_RAW_URL/scripts/$script" -o "$INSTALL_DIR/$script"
    chmod +x "$INSTALL_DIR/$script"
done

# Standard-Konfiguration anlegen, falls nicht vorhanden
if [[ ! -f "$INSTALL_DIR/config.env" ]]; then
    cat << 'EOF' > "$INSTALL_DIR/config.env"
# Exkludierte Container-IDs (Raute # entfernen zum Aktivieren, z.B. EXCLUDED_CTIDS="100 105")
#EXCLUDED_CTIDS=""

# Exkludierte VM-IDs (Raute # entfernen zum Aktivieren, z.B. EXCLUDED_VMIDS="200 205")
#EXCLUDED_VMIDS=""

# Host-Updates aktivieren (true/false)
UPDATE_HOST="true"

# LXC-Betriebssysteme aktualisieren via Community-Script (true/false)
UPDATE_LXC_OS="true"

# Community-Script Applikationen in LXCs aktualisieren via Community-Script (true/false)
UPDATE_LXC_APPS="true"

# Laufende VMs (inkl. CachyOS / Arch / Debian / Ubuntu / Fedora) via QEMU Guest Agent aktualisieren (true/false)
UPDATE_VMS="true"
EOF
fi

# Cronjob einrichten (Jeden Sonntag um 03:00 Uhr)
cat << EOF > "$CRON_FILE"
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 3 * * 0 root $INSTALL_DIR/run-all-updates.sh >> $LOG_FILE 2>&1
EOF
chmod 644 "$CRON_FILE"

touch "$LOG_FILE"
chmod 640 "$LOG_FILE"

echo "=== Installation erfolgreich abgeschlossen ==="
echo "Installationspfad: $INSTALL_DIR"
echo "Cronjob aktiv: Jeden Sonntag um 03:00 Uhr ($CRON_FILE)"
echo "Logdatei: $LOG_FILE"
echo "Manueller Start: $INSTALL_DIR/run-all-updates.sh"
