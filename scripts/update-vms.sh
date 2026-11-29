#!/usr/bin/env bash
set -uo pipefail

if [[ -f /opt/proxmox-autoupdate/config.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source /opt/proxmox-autoupdate/config.env 2>/dev/null || true
    set +a
fi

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

wait_for_qga() {
    local vmid="$1"
    local i
    for i in 1 2 3; do
        if qm agent "$vmid" ping >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    return 1
}

VMIDS=$(qm list | awk 'NR>1 {print $1}')

for vmid in $VMIDS; do
    if is_excluded "$vmid"; then
        echo "-> VM $vmid ist exkludiert. Überspringe."
        continue
    fi

    STATUS=$(qm status "$vmid" 2>/dev/null | awk '{print $2}')
    if [[ "$STATUS" != "running" ]]; then
        echo "-> VM $vmid ist gestoppt ($STATUS). Überspringe."
        continue
    fi

    if ! wait_for_qga "$vmid"; then
        echo "-> VM $vmid: QEMU Guest Agent nicht aktiv oder nicht erreichbar. Überspringe."
        continue
    fi

    echo "-> Starte Update in VM $vmid über QEMU Guest Agent..."

    # Startet das Update über systemd-run komplett entkoppelt im Gast (< 50 ms, verhindert 10s-Timeout)
    EXEC_OUT=$(qm guest exec "$vmid" -- /bin/sh -c '
        rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log
        systemctl reset-failed pve-autoupdate.service 2>/dev/null || true
        systemd-run --unit=pve-autoupdate /bin/sh -c "
            if grep -qiE \"cachyos|arch\" /etc/os-release 2>/dev/null; then
                echo \"Erkannt: CachyOS / Arch Linux\"
                pacman -Syu --noconfirm
            elif grep -qiE \"debian|ubuntu\" /etc/os-release 2>/dev/null; then
                echo \"Erkannt: Debian / Ubuntu\"
                export DEBIAN_FRONTEND=noninteractive
                apt-get update -qq && apt-get upgrade -y -o Dpkg::Options::=\"--force-confdef\" -o Dpkg::Options::=\"--force-confold\" && apt-get autoremove -y -qq
            elif grep -qiE \"fedora|rhel|rocky|almalinux\" /etc/os-release 2>/dev/null; then
                echo \"Erkannt: Fedora / RHEL\"
                dnf upgrade -y -q
            else
                echo \"Unbekanntes OS in VM – überspringe.\"
            fi
            echo \$? > /tmp/pve-vm-update.rc
        " >/tmp/pve-vm-update.log 2>&1
    ' 2>&1) || {
        echo "WARNUNG: VM $vmid meldete einen Fehler beim Start ($EXEC_OUT). Überspringe."
        continue
    }

    # Warten, bis /tmp/pve-vm-update.rc geschrieben wurde (max. 30 Minuten)
    TIMEOUT=1800
    ELAPSED=0
    while [[ $ELAPSED -lt $TIMEOUT ]]; do
        CHECK_OUT=$(qm guest exec "$vmid" -- /bin/sh -c '
            if [ -f /tmp/pve-vm-update.rc ]; then
                RC=$(cat /tmp/pve-vm-update.rc)
                echo "DONE:$RC"
                cat /tmp/pve-vm-update.log
                rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log
            else
                echo "RUNNING"
            fi
        ' 2>/dev/null || true)

        if echo "$CHECK_OUT" | grep -q "DONE:"; then
            OUTPUT=$(echo "$CHECK_OUT" | python3 -c 'import sys, json; d=json.load(sys.stdin); print(d.get("out-data","").strip())' 2>/dev/null || true)
            EXIT_CODE=$(echo "$OUTPUT" | grep -oE '^DONE:[0-9]+' | cut -d: -f2 || echo "1")
            echo "$OUTPUT" | sed '/^DONE:/d'
            if [[ "$EXIT_CODE" == "0" ]]; then
                echo "-> VM $vmid erfolgreich aktualisiert."
            else
                echo "WARNUNG: Update in VM $vmid endete mit Exit-Code $EXIT_CODE."
            fi
            break
        fi

        sleep 5
        ELAPSED=$((ELAPSED + 5))
    done

    if [[ $ELAPSED -ge $TIMEOUT ]]; then
        echo "WARNUNG: Timeout nach 30 Minuten für VM $vmid."
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] VM-Updates abgeschlossen."
