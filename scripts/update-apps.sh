#!/usr/bin/env bash
set -uo pipefail

CONFIG_FILE="/opt/proxmox-autoupdate/config.env"
EXCLUDED_CTIDS=""
CLEANUP_CACHES="true"

if [[ -f "${CONFIG_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${CONFIG_FILE}"
fi

is_excluded() {
    local target="$1"
    for id in ${EXCLUDED_CTIDS}; do
        if [[ "$id" == "$target" ]]; then
            return 0
        fi
    done
    return 1
}

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starting application updates in running LXC containers..."

CTIDS=$(pct list | awk 'NR>1 {print $1}')

for ctid in ${CTIDS}; do
    if is_excluded "${ctid}"; then
        continue
    fi

    status=$(pct status "${ctid}" | awk '{print $2}')
    if [[ "${status}" != "running" ]]; then
        continue
    fi

    # 1. Docker & Docker Compose
    if pct exec "${ctid}" -- /bin/sh -c 'command -v docker >/dev/null 2>&1'; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Updating Docker containers..."
        pct exec "${ctid}" -- /bin/sh -c '
            for dir in /opt /srv /root /home/*; do
                [ -d "$dir" ] || continue
                find "$dir" -maxdepth 3 \( -name "docker-compose.yml" -o -name "docker-compose.yaml" -o -name "compose.yml" -o -name "compose.yaml" \) 2>/dev/null | while read -r f; do
                    d=$(dirname "$f")
                    (cd "$d" && docker compose pull -q && docker compose up -d --remove-orphans) >/dev/null 2>&1 || true
                done
            done
        ' || echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] WARNING: Docker Compose update reported an issue."

        if [[ "${CLEANUP_CACHES}" == "true" ]]; then
            pct exec "${ctid}" -- /bin/sh -c 'docker image prune -af >/dev/null 2>&1 && docker builder prune -af >/dev/null 2>&1' || true
        fi
    fi

    # 2. Home Assistant Core (venv)
    if pct exec "${ctid}" -- /bin/sh -c '[ -x /srv/homeassistant/bin/hass ]'; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Updating Home Assistant Core..."
        if pct exec "${ctid}" -- /bin/sh -c 'sudo -u homeassistant -H /srv/homeassistant/bin/pip install --upgrade homeassistant >/dev/null 2>&1 && systemctl restart home-assistant@homeassistant 2>/dev/null || systemctl restart homeassistant 2>/dev/null || true'; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Home Assistant Core updated."
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] WARNING: Home Assistant Core update failed."
        fi
    fi

    # 3. Pi-hole
    if pct exec "${ctid}" -- /bin/sh -c 'command -v pihole >/dev/null 2>&1'; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Updating Pi-hole..."
        if pct exec "${ctid}" -- /bin/sh -c 'pihole -up >/dev/null 2>&1'; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Pi-hole updated."
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] WARNING: Pi-hole update failed."
        fi
    fi

    # 4. Node-RED (global npm installation)
    if pct exec "${ctid}" -- /bin/sh -c 'command -v node-red >/dev/null 2>&1 && command -v npm >/dev/null 2>&1'; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Updating Node-RED via npm..."
        if pct exec "${ctid}" -- /bin/sh -c 'npm install -g --unsafe-perm node-red >/dev/null 2>&1 && systemctl restart nodered 2>/dev/null || true'; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] Node-RED updated."
        else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [CT ${ctid}] WARNING: Node-RED update failed."
        fi
    fi
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Application updates completed."
