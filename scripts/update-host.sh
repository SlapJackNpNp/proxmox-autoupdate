#!/usr/bin/env bash
set -uo pipefail

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte Proxmox VE Host-Update..."

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" dist-upgrade -y -qq
apt-get autoremove -y -qq
apt-get autoclean -y -qq

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Proxmox VE Host-Update abgeschlossen."
