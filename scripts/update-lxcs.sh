#!/usr/bin/env bash
set -euo pipefail

EXCLUDED_CTIDS="${EXCLUDED_CTIDS:-}"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starte LXC OS-Updates über offizielles Community-Script..."

EXCLUDE_CSV=$(echo "$EXCLUDED_CTIDS" | xargs | tr ' ' ',')

export var_unattended="yes"
export var_skip_confirm="yes"
export var_container="all_running"
export var_exclude="$EXCLUDE_CSV"

bash -c "$(curl -fsSL https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/tools/pve/update-lxcs.sh)" < /dev/null

echo "[$(date '+%Y-%m-%d %H:%M:%S')] LXC OS-Updates abgeschlossen."
