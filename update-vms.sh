#!/usr/bin/env bash
set -euo pipefail

EXCLUDED_VMIDS="${EXCLUDED_VMIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte VM-Updates über QEMU Guest Agent (inkl. CachyOS)..."

is_excluded() {
    local vmid="$1"
    for ex in $EXCLUDED_VMIDS; do
        if [[ "$vmid" == "$ex" ]]; then
            return 0
        fi
    done
    return 1
}

VMIDS=$(qm list | awk 'NR>1 {print $1}')

for vmid in $VMIDS; do
    if is_excluded "$vmid"; then
        echo "-> VM $vmid ist exkludiert. Überspringe."
        continue
    fi

    STATUS=$(qm status "$vmid" | awk '{print $2}')
    if [[ "$STATUS" != "running" ]]; then
        echo "-> VM $vmid ist gestoppt ($STATUS). Überspringe."
        continue
    fi

    # Prüfen, ob QEMU Guest Agent aktiv und erreichbar ist
    if ! qm agent "$vmid" ping >/dev/null 2>&1; then
        echo "-> VM $vmid: QEMU Guest Agent nicht aktiv oder nicht erreichbar. Überspringe."
        continue
    fi

    echo "-> Aktualisiere VM $vmid über QEMU Guest Agent..."
    qm guest exec "$vmid" -- /bin/bash -c '
        if grep -qiE "cachyos|arch" /etc/os-release 2>/dev/null; then
            echo "Erkannt: CachyOS / Arch Linux"
            pacman -Syu --noconfirm
        elif grep -qiE "debian|ubuntu" /etc/os-release 2>/dev/null; then
            echo "Erkannt: Debian / Ubuntu"
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq && apt-get upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" && apt-get autoremove -y -qq
        elif grep -qiE "fedora|rhel|rocky|almalinux" /etc/os-release 2>/dev/null; then
            echo "Erkannt: Fedora / RHEL"
            dnf upgrade -y -q
        else
            echo "Unbekanntes OS in VM – überspringe."
        fi
    ' || echo "WARNUNG: VM-Update für VM $vmid meldete einen Fehler."
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] VM-Updates abgeschlossen."
