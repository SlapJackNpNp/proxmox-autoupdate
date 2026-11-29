#!/usr/bin/env bash
set -uo pipefail

if [[ -f /opt/proxmox-autoupdate/config.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source /opt/proxmox-autoupdate/config.env 2>/dev/null || true
    set +a
fi

EXCLUDED_VMIDS="${EXCLUDED_VMIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte VM-Updates über QEMU Guest Agent..."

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
            sleep 1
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

    qm guest exec "$vmid" -- /bin/sh -c 'if [ -x /usr/local/bin/pve-vm-update.sh ]; then /usr/local/bin/pve-vm-update.sh; else rm -f /tmp/pve-vm-update.rc; (apt-get update -qq && apt-get upgrade -y && echo 0 > /tmp/pve-vm-update.rc || echo 1 > /tmp/pve-vm-update.rc) </dev/null >/tmp/pve-vm-update.log 2>&1 & fi' >/dev/null 2>&1 || {
        echo "WARNUNG: VM $vmid meldete einen Fehler beim Start. Überspringe."
        continue
    }

    TIMEOUT=1800
    ELAPSED=0
    while [[ $ELAPSED -lt $TIMEOUT ]]; do
        sleep 5
        ELAPSED=$((ELAPSED + 5))

        RC_JSON=$(qm guest exec "$vmid" -- /bin/cat /tmp/pve-vm-update.rc 2>/dev/null || true)
        if echo "$RC_JSON" | grep -q '"exitcode" *: *0'; then
            EXIT_CODE=$(echo "$RC_JSON" | python3 -c 'import sys, json; print(json.load(sys.stdin).get("out-data","1").strip())' 2>/dev/null || echo "1")
            LOG_JSON=$(qm guest exec "$vmid" -- /bin/cat /tmp/pve-vm-update.log 2>/dev/null || true)
            echo "$LOG_JSON" | python3 -c 'import sys, json; print(json.load(sys.stdin).get("out-data","").strip())' 2>/dev/null || true
            qm guest exec "$vmid" -- /bin/rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log >/dev/null 2>&1 || true

            if [[ "$EXIT_CODE" == "0" ]]; then
                echo "-> VM $vmid erfolgreich aktualisiert."
            else
                echo "WARNUNG: Update in VM $vmid endete mit Exit-Code $EXIT_CODE."
            fi
            break
        fi
    done

    if [[ $ELAPSED -ge $TIMEOUT ]]; then
        echo "WARNUNG: Timeout nach 30 Minuten für VM $vmid."
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] VM-Updates abgeschlossen."
