#!/usr/bin/env bash
set -euo pipefail

EXCLUDED_CTIDS="${EXCLUDED_CTIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte Applikations-Updates (Community-Scripts) in LXC-Containern..."

is_excluded() {
    local ctid="$1"
    for ex in $EXCLUDED_CTIDS; do
        if [[ "$ctid" == "$ex" ]]; then
            return 0
        fi
    done
    return 1
}

CTIDS=$(pct list | awk 'NR>1 {print $1}')

for ctid in $CTIDS; do
    if is_excluded "$ctid"; then
        echo "-> Container $ctid ist exkludiert. Überspringe."
        continue
    fi

    STATUS=$(pct status "$ctid" | awk '{print $2}')
    if [[ "$STATUS" != "running" ]]; then
        continue
    fi

    # Prüfen, ob im Container ein Community-Script Update-Befehl hinterlegt ist (/usr/bin/update)
    if pct exec "$ctid" -- test -x /usr/bin/update; then
        echo "-> Führe App-Update in Container $ctid aus (/usr/bin/update)..."
        # Nicht-interaktive Ausführung mit Standard-Antworten (yes / Enter)
        pct exec "$ctid" -- bash -c 'yes "" | /usr/bin/update' || echo "WARNUNG: App-Update in Container $ctid meldete einen Fehler."
    else
        echo "-> Container $ctid hat kein /usr/bin/update Skript. Überspringe App-Update."
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Applikations-Updates abgeschlossen."
