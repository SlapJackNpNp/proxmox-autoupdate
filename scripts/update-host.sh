#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte Proxmox VE Host-Update..."

# Nur paketbasierte Minor/Security-Updates innerhalb des aktuellen Releases (z.B. PVE 8.x -> 8.y, Debian 12.x -> 12.y).
# Keine Änderung an /etc/apt/sources.list, daher kein Major-Release-Upgrade (wie PVE 8->9 oder 9->10).
apt-get update -qq

# Prüfen, ob ein Major-Sprung im pve-manager ansteht (reine Sicherheitsabfrage)
CURRENT_PVE_MAJOR=$(pveversion | awk -F'[/.-]' '{print $3}')
CANDIDATE_PVE_MAJOR=$(apt-cache policy pve-manager | awk '/Candidate:/ {print $2}' | awk -F'[.-]' '{print $1}')

if [[ -n "$CURRENT_PVE_MAJOR" && -n "$CANDIDATE_PVE_MAJOR" && "$CANDIDATE_PVE_MAJOR" -gt "$CURRENT_PVE_MAJOR" ]]; then
    echo "WARNUNG: Major-Release-Sprung für Proxmox VE erkannt ($CURRENT_PVE_MAJOR -> $CANDIDATE_PVE_MAJOR). Breche Host-Update sicherheitshalber ab!"
    exit 0
fi

apt-get dist-upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"
apt-get autoremove -y -qq
apt-get autoclean -y -qq

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Proxmox VE Host-Update abgeschlossen."
