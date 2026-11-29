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

    echo "-> Starte Update in VM $vmid über QEMU Guest Agent..."

    # Asynchron starten (--synchronous 0), um das 10-Sekunden-Timeout von qm guest exec zu umgehen
    EXEC_OUT=$(qm guest exec "$vmid" --synchronous 0 -- /bin/bash -c '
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
    ' 2>&1) || {
        echo "WARNUNG: VM $vmid unterstützt kein guest-exec (z.B. Home Assistant OS) oder meldete einen Fehler. Überspringe."
        continue
    }

    PID=$(echo "$EXEC_OUT" | grep -oE '"pid"\s*:\s*[0-9]+' | grep -oE '[0-9]+')
    if [[ -z "$PID" ]]; then
        echo "WARNUNG: Konnte PID für VM $vmid nicht ermitteln ($EXEC_OUT)."
        continue
    fi

    # Warten, bis der Update-Prozess in der VM beendet ist (max. 30 Minuten)
    TIMEOUT=1800
    ELAPSED=0
    while [[ $ELAPSED -lt $TIMEOUT ]]; do
        STATUS_JSON=$(qm guest exec-status "$vmid" "$PID" 2>/dev/null || true)
        if echo "$STATUS_JSON" | grep -qE '"exited"\s*:\s*(1|true)'; then
            EXIT_CODE=$(echo "$STATUS_JSON" | grep -oE '"exitcode"\s*:\s*[0-9]+' | grep -oE '[0-9]+' || echo "1")
            echo "$STATUS_JSON" | python3 -c 'import sys, json; d=json.load(sys.stdin); print(d.get("out-data","").strip()); err=d.get("err-data","").strip(); print(err) if err else None' 2>/dev/null || true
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
