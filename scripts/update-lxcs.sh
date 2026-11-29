#!/usr/bin/env bash
set -uo pipefail

if [[ -f /opt/proxmox-autoupdate/config.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source /opt/proxmox-autoupdate/config.env 2>/dev/null || true
    set +a
fi

EXCLUDED_CTIDS="${EXCLUDED_CTIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte Silent-Updates für LXC-Container..."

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
        echo "-> LXC $ctid ist exkludiert. Überspringe."
        continue
    fi

    STATUS=$(pct status "$ctid" 2>/dev/null | awk '{print $2}')
    if [[ "$STATUS" != "running" ]]; then
        echo "-> LXC $ctid ist gestoppt ($STATUS). Überspringe."
        continue
    fi

    HOSTNAME=$(pct config "$ctid" 2>/dev/null | awk '/^hostname:/ {print $2}')
    echo "-> Aktualisiere LXC $ctid (${HOSTNAME:-unbekannt})..."

    if pct exec "$ctid" -- /bin/sh -c '
        if [ -f /etc/os-release ]; then
            . /etc/os-release
        fi
        case "${ID:-}" in
            debian|ubuntu|devuan)
                export DEBIAN_FRONTEND=noninteractive
                apt-get update -qq && \
                apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" dist-upgrade -y -qq && \
                apt-get autoremove -y -qq && \
                apt-get autoclean -y -qq
                ;;
            alpine)
                apk -U upgrade --no-cache
                ;;
            fedora|rhel|rocky|almalinux|centos)
                dnf upgrade -y -q && dnf autoremove -y -q
                ;;
            arch|cachyos|endeavouros)
                pacman -Syu --noconfirm
                ;;
            opensuse*|sles)
                zypper --non-interactive refresh && zypper --non-interactive update
                ;;
            *)
                echo "Nicht unterstütztes OS (${ID:-unbekannt}) – überspringe."
                exit 0
                ;;
        esac
    '; then
        echo "-> LXC $ctid (${HOSTNAME:-unbekannt}) erfolgreich aktualisiert."
    else
        echo "WARNUNG: Update in LXC $ctid (${HOSTNAME:-unbekannt}) meldete einen Fehler."
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] LXC-Updates abgeschlossen."
