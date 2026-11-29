#!/usr/bin/env bash
set -uo pipefail

if [[ -f /opt/proxmox-autoupdate/config.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source /opt/proxmox-autoupdate/config.env 2>/dev/null || true
    set +a
fi

EXCLUDED_CTIDS="${EXCLUDED_CTIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starting application updates in running LXC containers..."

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
        echo "-> LXC $ctid is excluded. Skipping application check."
        continue
    fi

    STATUS=$(pct status "$ctid" 2>/dev/null | awk '{print $2}')
    if [[ "$STATUS" != "running" ]]; then
        continue
    fi

    HOSTNAME=$(pct config "$ctid" 2>/dev/null | awk '/^hostname:/ {print $2}')

    pct exec "$ctid" -- /bin/sh -c '
        # 1. Update Docker & Docker Compose stacks
        if command -v docker >/dev/null 2>&1; then
            echo "   [LXC '"$ctid"' - '"${HOSTNAME:-unknown}"'] Docker detected – updating images..."
            docker images --format "{{.Repository}}:{{.Tag}}" | grep -v "<none>" | xargs -r -n1 docker pull >/dev/null 2>&1 || true
            for dir in /opt/* /srv/* /root/* /home/*/*; do
                if [ -f "$dir/docker-compose.yml" ] || [ -f "$dir/compose.yml" ]; then
                    (cd "$dir" && docker compose pull -q && docker compose up -d --remove-orphans) >/dev/null 2>&1 || true
                fi
            done
            docker image prune -f >/dev/null 2>&1 || true
        fi

        # 2. Home Assistant Core (Python venv)
        if [ -x /srv/homeassistant/bin/pip ]; then
            echo "   [LXC '"$ctid"' - '"${HOSTNAME:-unknown}"'] Home Assistant Core detected – updating..."
            su - homeassistant -s /bin/bash -c "/srv/homeassistant/bin/pip install --upgrade homeassistant" >/dev/null 2>&1 && systemctl restart home-assistant@homeassistant >/dev/null 2>&1 || true
        fi

        # 3. Pi-hole
        if command -v pihole >/dev/null 2>&1; then
            echo "   [LXC '"$ctid"' - '"${HOSTNAME:-unknown}"'] Pi-hole detected – updating..."
            pihole -up >/dev/null 2>&1 || true
        fi
    ' 2>/dev/null || true
done

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Application updates completed."
