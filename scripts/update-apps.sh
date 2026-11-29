#!/usr/bin/env bash
set -euo pipefail

EXCLUDED_CTIDS="${EXCLUDED_CTIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte LXC App-Updates über offizielles Community-Script..."

EXCLUDE_CSV=$(echo "$EXCLUDED_CTIDS" | xargs | tr ' ' ',')

export var_backup="no"
export var_container="all_running"
export var_unattended="yes"
export var_skip_confirm="yes"
export var_auto_reboot="no"
export var_exclude="$EXCLUDE_CSV"

bash -c "$(curl -fsSL https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/tools/pve/update-apps.sh)" < /dev/null

echo "[$(date '+%Y-%m-%d %H:%M:%S')] LXC App-Updates abgeschlossen."
