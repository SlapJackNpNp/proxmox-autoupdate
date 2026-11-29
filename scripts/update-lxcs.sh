#!/usr/bin/env bash
set -euo pipefail

EXCLUDED_CTIDS="${EXCLUDED_CTIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte OS-Updates für alle laufenden LXC-Container..."

is_excluded() {
    local ctid="$1"
    for ex in $EXCLUDED_CTIDS; do
        if [[ "$ctid" == "$ex" ]]; then
            return 0
        fi
    done
    return 1
}

# Alle Container-IDs auslesen
CTIDS=$(pct list | awk 'NR>1 {print $1}')

for ctid in $CTIDS; do
    if is_excluded "$ctid"; then
        echo "-> Container $ctid ist exkludiert. Überspringe."
        continue
    fi

    STATUS=$(pct status "$ctid" | awk '{print $2}')
    if [[ "$STATUS" != "running" ]]; then
        echo "-> Container $ctid ist gestoppt ($STATUS). Überspringe."
        continue
    fi

    OS=$(pct config "$ctid" | awk '/^ostype:/ {print $2}')
    echo "-> Aktualisiere Container $ctid (OS: ${OS:-unbekannt})..."

    case "$OS" in
        debian|ubuntu|devuan)
            # apt upgrade / dist-upgrade innerhalb des konfigurierten Codename-Releases (kein do-release-upgrade / sources.list Änderung)
            pct exec "$ctid" -- bash -c '
                export DEBIAN_FRONTEND=noninteractive
                apt-get update -qq &&                 apt-get upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" &&                 apt-get autoremove -y -qq &&                 apt-get autoclean -y -qq
            ' || echo "WARNUNG: Fehler beim Update von Container $ctid"
            ;;
        alpine)
            # apk upgrade aktualisiert nur innerhalb des eingetragenen Alpine-Branches (z.B. v3.20)
            pct exec "$ctid" -- sh -c 'apk update -q && apk upgrade --available' || echo "WARNUNG: Fehler beim Update von Container $ctid"
            ;;
        fedora|centos|rocky|almalinux)
            pct exec "$ctid" -- bash -c 'dnf upgrade -y -q && dnf autoremove -y -q' || echo "WARNUNG: Fehler beim Update von Container $ctid"
            ;;
        archlinux)
            echo "-> Container $ctid ist Arch Linux (Rolling Release). Überspringe automatisches Update zur Vermeidung von Breaking Changes."
            ;;
        *)
            echo "-> Nicht unterstütztes OS ($OS) in Container $ctid. Überspringe."
            ;;
    esac
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] LXC OS-Updates abgeschlossen."
