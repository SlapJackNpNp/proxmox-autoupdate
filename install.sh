#!/usr/bin/env bash
set -euo pipefail

SCRIPT_VERSION="261206_2"
REPO_SLUG="SlapJackNpNp/proxmox-autoupdate"
REPO_RAW="https://raw.githubusercontent.com/${REPO_SLUG}/main"
INSTALL_DIR="/opt/proxmox-autoupdate"
CONFIG_FILE="${INSTALL_DIR}/config.env"
CRON_FILE="/etc/cron.d/proxmox-autoupdate"
LOG_FILE="/var/log/proxmox-autoupdate.log"
MSMTP_CONF="/etc/msmtprc"

# Colors & Formatting (Proxmox Community-Scripts style)
BL="\033[36m"
RD="\033[01;31m"
GN="\033[1;92m"
YW="\033[33m"
BOLD="\033[1m"
CL="\033[m"

CM="${GN}✔️${CL}"
CROSS="${RD}✖️${CL}"
INFO="${BL}ℹ️${CL}"
WARN="${YW}⚠️${CL}"

msg_info() { echo -e " ${INFO} ${BL}$1...${CL}"; }
msg_ok()   { echo -e " ${CM} ${GN}$1${CL}"; }
msg_warn() { echo -e " ${WARN} ${YW}$1${CL}"; }
msg_err()  { echo -e " ${CROSS} ${RD}$1${CL}"; }

# Fetch latest short commit SHA from GitHub API for immediate version verification
REMOTE_COMMIT=$(curl -fsSL --connect-timeout 3 --max-time 5 \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/${REPO_SLUG}/commits/main" 2>/dev/null \
    | sed -n 's/^[[:space:]]*"sha":[[:space:]]*"\([0-9a-f]\{7\}\).*/\1/p' | head -n 1 || true)
VERSION_TAG="${SCRIPT_VERSION}${REMOTE_COMMIT:+ | Commit: ${REMOTE_COMMIT}}"

is_valid_email() {
    local email="$1"
    if [[ "$email" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
        return 0
    fi
    return 1
}

is_appliance_vm() {
    local vmid="$1"
    local vm_name="${2:-}"
    local cfg_dump
    cfg_dump=$(qm config "$vmid" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
    local combined="${vm_name,,} ${cfg_dump}"
    if echo "$combined" | grep -qiE 'truenas|haos|home[-_]?assistant|opnsense|pfsense|openwrt|unifi|umbrel|casaos|hassos|appliance'; then
        return 0
    fi
    return 1
}

detect_lxc_apps() {
    local ctid="$1"
    pct exec "$ctid" -- /bin/sh -c '
        found=""
        add_app() {
            case " $found " in
                *" $1 "*) ;;
                *) found="${found}${found:+ }$1" ;;
            esac
        }

        # Containers & Management
        if command -v docker >/dev/null 2>&1; then add_app "Docker"; fi
        if command -v podman >/dev/null 2>&1; then add_app "Podman"; fi
        if [ -d /opt/portainer ] || systemctl is-active portainer >/dev/null 2>&1; then add_app "Portainer"; fi
        if [ -d /opt/komodo ] || systemctl is-active komodo >/dev/null 2>&1; then add_app "Komodo"; fi
        if [ -d /opt/dockge ] || systemctl is-active dockge >/dev/null 2>&1; then add_app "Dockge"; fi

        # Smart Home & IoT
        if [ -x /srv/homeassistant/bin/hass ] || systemctl is-active homeassistant >/dev/null 2>&1; then add_app "HomeAssistant"; fi
        if command -v evcc >/dev/null 2>&1 || systemctl is-active evcc >/dev/null 2>&1; then add_app "evcc"; fi
        if command -v node-red >/dev/null 2>&1 || systemctl is-active nodered >/dev/null 2>&1; then add_app "Node-RED"; fi
        if [ -d /opt/zigbee2mqtt ] || systemctl is-active zigbee2mqtt >/dev/null 2>&1; then add_app "Zigbee2MQTT"; fi
        if command -v mosquitto >/dev/null 2>&1 || systemctl is-active mosquitto >/dev/null 2>&1; then add_app "Mosquitto"; fi
        if [ -d /opt/iobroker ] || systemctl is-active iobroker >/dev/null 2>&1; then add_app "ioBroker"; fi
        if [ -d /opt/esphome ] || systemctl is-active esphome >/dev/null 2>&1; then add_app "ESPHome"; fi
        if [ -d /opt/zwave-js-ui ] || systemctl is-active zwave-js-ui >/dev/null 2>&1; then add_app "Z-Wave-JS-UI"; fi
        if [ -d /opt/frigate ] || systemctl is-active frigate >/dev/null 2>&1; then add_app "Frigate"; fi
        if [ -d /opt/go2rtc ] || systemctl is-active go2rtc >/dev/null 2>&1; then add_app "go2rtc"; fi
        if [ -d /opt/scrypted ] || systemctl is-active scrypted >/dev/null 2>&1; then add_app "Scrypted"; fi

        # Networking, DNS, VPN & Proxies
        if [ -d /opt/AdGuardHome ] || systemctl is-active AdGuardHome >/dev/null 2>&1; then add_app "AdGuardHome"; fi
        if systemctl is-active pihole-FTL >/dev/null 2>&1 || command -v pihole >/dev/null 2>&1; then add_app "Pi-hole"; fi
        if [ -d /etc/technitium ] || systemctl is-active technitium-dns >/dev/null 2>&1; then add_app "Technitium-DNS"; fi
        if command -v blocky >/dev/null 2>&1 || systemctl is-active blocky >/dev/null 2>&1; then add_app "Blocky"; fi
        if [ -d /app ] && [ -f /app/index.js ] && grep -qi "nginx-proxy-manager" /app/package.json 2>/dev/null; then add_app "NginxProxyManager"; fi
        if command -v caddy >/dev/null 2>&1 || systemctl is-active caddy >/dev/null 2>&1; then add_app "Caddy"; fi
        if command -v traefik >/dev/null 2>&1 || systemctl is-active traefik >/dev/null 2>&1; then add_app "Traefik"; fi
        if command -v tailscale >/dev/null 2>&1 || systemctl is-active tailscaled >/dev/null 2>&1; then add_app "Tailscale"; fi
        if command -v wg >/dev/null 2>&1 || systemctl is-active wg-quick@wg0 >/dev/null 2>&1; then add_app "WireGuard"; fi
        if command -v cloudflared >/dev/null 2>&1 || systemctl is-active cloudflared >/dev/null 2>&1; then add_app "Cloudflared"; fi
        if [ -d /usr/lib/unifi ] || systemctl is-active unifi >/dev/null 2>&1; then add_app "UniFi"; fi
        if [ -d /opt/tplink/EAPController ] || systemctl is-active tpeap >/dev/null 2>&1; then add_app "Omada"; fi

        # Monitoring, Databases & Dashboards
        if command -v influxd >/dev/null 2>&1 || systemctl is-active influxdb >/dev/null 2>&1 || systemctl is-active influxd >/dev/null 2>&1; then add_app "InfluxDB"; fi
        if command -v grafana-server >/dev/null 2>&1 || systemctl is-active grafana-server >/dev/null 2>&1; then add_app "Grafana"; fi
        if command -v prometheus >/dev/null 2>&1 || systemctl is-active prometheus >/dev/null 2>&1; then add_app "Prometheus"; fi
        if [ -d /opt/uptime-kuma ] || systemctl is-active uptime-kuma >/dev/null 2>&1; then add_app "Uptime-Kuma"; fi
        if command -v zabbix_server >/dev/null 2>&1 || systemctl is-active zabbix-server >/dev/null 2>&1; then add_app "Zabbix"; fi
        if [ -d /opt/homepage ] || systemctl is-active homepage >/dev/null 2>&1; then add_app "Homepage"; fi
        if [ -d /opt/homarr ] || systemctl is-active homarr >/dev/null 2>&1; then add_app "Homarr"; fi
        if [ -d /opt/heimdall ] || systemctl is-active heimdall >/dev/null 2>&1; then add_app "Heimdall"; fi

        # Media, Photos & Documents
        if command -v jellyfin >/dev/null 2>&1 || systemctl is-active jellyfin >/dev/null 2>&1; then add_app "Jellyfin"; fi
        if systemctl is-active plexmediaserver >/dev/null 2>&1; then add_app "Plex"; fi
        if systemctl is-active emby-server >/dev/null 2>&1; then add_app "Emby"; fi
        if [ -d /opt/immich ] || systemctl is-active immich-web >/dev/null 2>&1 || systemctl is-active immich-server >/dev/null 2>&1; then add_app "Immich"; fi
        if [ -d /opt/paperless ] || systemctl is-active paperless-webserver >/dev/null 2>&1; then add_app "Paperless-ngx"; fi
        if [ -f /var/www/nextcloud/occ ] || [ -f /var/www/html/nextcloud/occ ]; then add_app "Nextcloud"; fi
        if [ -d /opt/vaultwarden ] || systemctl is-active vaultwarden >/dev/null 2>&1; then add_app "Vaultwarden"; fi
        if [ -d /opt/mealie ] || systemctl is-active mealie >/dev/null 2>&1; then add_app "Mealie"; fi
        if [ -d /opt/tandoor ] || systemctl is-active tandoor >/dev/null 2>&1; then add_app "Tandoor"; fi
        if [ -d /var/www/bookstack ]; then add_app "BookStack"; fi
        if [ -d /opt/stirling-pdf ] || systemctl is-active stirlingpdf >/dev/null 2>&1; then add_app "Stirling-PDF"; fi
        if [ -d /opt/vikunja ] || systemctl is-active vikunja >/dev/null 2>&1; then add_app "Vikunja"; fi
        if command -v syncthing >/dev/null 2>&1 || systemctl is-active syncthing@root >/dev/null 2>&1; then add_app "Syncthing"; fi

        # Automation, Auth & AI
        if command -v n8n >/dev/null 2>&1 || systemctl is-active n8n >/dev/null 2>&1; then add_app "n8n"; fi
        if [ -d /opt/authentik ] || systemctl is-active authentik-server >/dev/null 2>&1; then add_app "Authentik"; fi
        if [ -d /opt/keycloak ] || systemctl is-active keycloak >/dev/null 2>&1; then add_app "Keycloak"; fi
        if command -v ollama >/dev/null 2>&1 || systemctl is-active ollama >/dev/null 2>&1; then add_app "Ollama"; fi
        if [ -d /opt/open-webui ] || systemctl is-active open-webui >/dev/null 2>&1; then add_app "Open-WebUI"; fi
        if [ -d /opt/gotify ] || systemctl is-active gotify >/dev/null 2>&1; then add_app "Gotify"; fi
        if command -v ntfy >/dev/null 2>&1 || systemctl is-active ntfy >/dev/null 2>&1; then add_app "ntfy"; fi

        # *arr Stack & Downloaders
        if [ -d /opt/Sonarr ] || systemctl is-active sonarr >/dev/null 2>&1; then add_app "Sonarr"; fi
        if [ -d /opt/Radarr ] || systemctl is-active radarr >/dev/null 2>&1; then add_app "Radarr"; fi
        if [ -d /opt/Prowlarr ] || systemctl is-active prowlarr >/dev/null 2>&1; then add_app "Prowlarr"; fi
        if [ -d /opt/Lidarr ] || systemctl is-active lidarr >/dev/null 2>&1; then add_app "Lidarr"; fi
        if [ -d /opt/Bazarr ] || systemctl is-active bazarr >/dev/null 2>&1; then add_app "Bazarr"; fi
        if [ -d /opt/overseerr ] || systemctl is-active overseerr >/dev/null 2>&1; then add_app "Overseerr"; fi
        if [ -d /opt/jellyseerr ] || systemctl is-active jellyseerr >/dev/null 2>&1; then add_app "Jellyseerr"; fi
        if command -v qbittorrent-nox >/dev/null 2>&1 || systemctl is-active qbittorrent-nox >/dev/null 2>&1; then add_app "qBittorrent"; fi
        if [ -d /opt/sabnzbd ] || systemctl is-active sabnzbd >/dev/null 2>&1; then add_app "SABnzbd"; fi

        # Generic Community-Scripts fallback: inspect custom systemd units in /etc/systemd/system
        if [ -z "$found" ] && [ -d /etc/systemd/system ]; then
            for unit in /etc/systemd/system/*.service; do
                [ -f "$unit" ] || continue
                uname=$(basename "$unit" .service)
                case "$uname" in
                    *getty*|*ssh*|*cron*|*systemd*|*dbus*|*networking*|*rsyslog*|*lxc*|*apparmor*|*apt*|*dpkg*|*fstrim*|*e2scrub*|*postfix*)
                        continue
                        ;;
                esac
                if systemctl is-active "$uname" >/dev/null 2>&1; then
                    add_app "$uname"
                fi
            done
        fi

        echo "$found"
    ' 2>/dev/null || true
}

# Helper: Extract out-data from qm guest exec JSON output
qga_out_data() {
    python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    sys.stdout.write(data.get("out-data", ""))
except Exception:
    pass
' 2>/dev/null || true
}

# Helper: Configure Arch/CachyOS AUR user (paru) + sudoers + deploy pve-vm-update.sh into a VM
configure_arch_aur_for_vm() {
    local vmid="$1"
    local existing_map="${2:-}"
    local vm_name
    vm_name=$(qm config "$vmid" 2>/dev/null | awk '/^name:/ {print $2}')
    vm_name="${vm_name:-vm-${vmid}}"

    if ! qm agent "$vmid" ping >/dev/null 2>&1; then
        msg_warn "VM ${vmid} (${vm_name}) is not reachable via QGA – skipping AUR user detection."
        return 0
    fi

    # Check if VM is Arch / CachyOS and has paru installed
    local arch_check
    arch_check=$(qm guest exec "$vmid" -- /bin/bash -c '
        if grep -qiE "cachyos|arch" /etc/os-release 2>/dev/null; then
            if command -v paru >/dev/null 2>&1; then
                echo "ARCH_PARU"
            else
                echo "ARCH_NOPARU"
            fi
        else
            echo "OTHER_OS"
        fi
    ' 2>/dev/null | qga_out_data | tr -d '[:space:]')

    if [[ "${arch_check}" != "ARCH_PARU" ]]; then
        return 0
    fi

    echo ""
    msg_info "CachyOS / Arch Linux with 'paru' detected in VM ${vmid} (${vm_name})"

    # Check if an AUR user was already saved for this VMID
    local prev_user=""
    for entry in ${existing_map}; do
        if [[ "${entry%%:*}" == "${vmid}" ]]; then
            prev_user="${entry#*:}"
            break
        fi
    done

    # Scan non-root users (UID >= 1000, != nobody) inside the VM
    local raw_users
    raw_users=$(qm guest exec "$vmid" -- /bin/bash -c '
        awk -F: '\''$3 >= 1000 && $1 != "nobody" {print $1}'\'' /etc/passwd
    ' 2>/dev/null | qga_out_data)

    local users_arr=()
    while IFS= read -r u; do
        u=$(echo "$u" | tr -d '[:space:]')
        [[ -n "$u" ]] && users_arr+=("$u")
    done <<< "${raw_users}"

    if [[ ${#users_arr[@]} -eq 0 ]]; then
        msg_warn "No non-root users (UID >= 1000) found in VM ${vmid} – AUR updates via paru cannot be enabled."
        return 0
    fi

    echo -e " ${INFO} Available users in VM ${vmid} (${BOLD}${vm_name}${CL}) for ${BOLD}paru${CL} AUR updates:"
    local idx=1
    local default_idx="1"
    for u in "${users_arr[@]}"; do
        if [[ -n "${prev_user}" && "${u}" == "${prev_user}" ]]; then
            default_idx="${idx}"
            echo "   ${idx}) ${u} (current)"
        else
            echo "   ${idx}) ${u}"
        fi
        ((idx++))
    done
    echo "   0) Disable paru AUR updates for VM ${vmid}"

    local choice
    read -rp "   Select user for paru updates in VM ${vmid} [0-$((idx - 1)), default: ${default_idx}]: " choice
    choice="${choice:-${default_idx}}"

    local selected_user=""
    if [[ "${choice}" == "0" ]]; then
        msg_info "paru AUR updates disabled for VM ${vmid}"
        return 0
    elif [[ "${choice}" =~ ^[0-9]+$ ]] && [[ "${choice}" -ge 1 ]] && [[ "${choice}" -le "${#users_arr[@]}" ]]; then
        selected_user="${users_arr[$((choice - 1))]}"
    else
        msg_warn "Invalid choice – skipping paru setup for VM ${vmid}."
        return 0
    fi

    # Ask for password once to verify and configure passwordless sudo for pacman/paru
    while true; do
        local user_pass=""
        read -rsp "   Enter password for '${selected_user}' in VM ${vmid} (only used once to configure sudoers, NOT stored): " user_pass
        echo ""

        local pass_b64
        pass_b64=$(printf '%s\n' "${user_pass}" | base64 -w 0)
        unset user_pass

        local sudo_res
        sudo_res=$(qm guest exec "$vmid" -- /bin/bash -c "
            if printf '%s' '${pass_b64}' | base64 -d | runuser -u '${selected_user}' -- sudo -S -v >/dev/null 2>&1; then
                mkdir -p /etc/sudoers.d
                printf '%s ALL=(root) NOPASSWD: /usr/bin/pacman, /usr/bin/paru\n' '${selected_user}' > /etc/sudoers.d/pve-autoupdate
                chmod 0440 /etc/sudoers.d/pve-autoupdate
                if visudo -cf /etc/sudoers.d/pve-autoupdate >/dev/null 2>&1; then
                    echo 'SUDO_OK'
                else
                    rm -f /etc/sudoers.d/pve-autoupdate
                    echo 'VISUDO_FAIL'
                fi
            else
                echo 'PASS_FAIL'
            fi
        " 2>/dev/null | qga_out_data | tr -d '[:space:]')
        unset pass_b64

        if [[ "${sudo_res}" == "SUDO_OK" ]]; then
            msg_ok "Password verified & passwordless sudo for pacman/paru configured for '${selected_user}' in VM ${vmid}"
            echo "${vmid}:${selected_user}"
            return 0
        else
            msg_err "Password verification failed for '${selected_user}' in VM ${vmid} (${sudo_res:-unknown})."
            local retry_pw
            read -rp "   Try password again? [Y/N, default: Y]: " retry_pw
            if [[ ! "${retry_pw:-Y}" =~ ^[JjYy]$ ]]; then
                msg_warn "Skipping paru AUR setup for VM ${vmid}."
                return 0
            fi
        fi
    done
}

# Deploy /usr/local/bin/pve-vm-update.sh into a VM from the downloaded scripts directory
deploy_guest_script_to_vm() {
    local vmid="$1"
    local guest_src="${INSTALL_DIR}/pve-vm-update.sh"

    if [[ ! -f "${guest_src}" ]]; then
        msg_err "Local source ${guest_src} not found – cannot deploy guest script."
        return 1
    fi

    local script_b64
    script_b64=$(base64 -w 0 "${guest_src}")

    if qm guest exec "$vmid" -- /bin/bash -c "
        mkdir -p /etc/systemd/system/qemu-guest-agent.service.d
        printf '[Service]\nRestart=always\nRestartSec=2\n\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/qemu-guest-agent.service.d/override.conf
        systemctl daemon-reload
        systemctl enable qemu-guest-agent >/dev/null 2>&1 || true
        echo '${script_b64}' | base64 -d > /usr/local/bin/pve-vm-update.sh
        chmod 0755 /usr/local/bin/pve-vm-update.sh
    " >/dev/null 2>&1; then
        msg_ok "Updated /usr/local/bin/pve-vm-update.sh in VM ${vmid}"
        return 0
    else
        msg_err "Failed to deploy /usr/local/bin/pve-vm-update.sh into VM ${vmid}"
        return 1
    fi
}

audit_existing_cronjobs() {
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   🕒 Audit of Existing Custom Cronjobs on this Server${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"

    local found_any=0

    # 1. Check root user crontab
    local root_cron_lines
    root_cron_lines=$(crontab -l 2>/dev/null | grep -vE '^[[:space:]]*(#|$)' || true)
    if [[ -n "${root_cron_lines}" ]]; then
        found_any=1
        echo -e " ${WARN} Active entries found in ${BOLD}root user crontab${CL}:"
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            echo -e "    ${YW}→ ${line}${CL}"
            read -rp "      Keep this crontab entry? [Y/N, default: Y]: " KEEP_LINE
            if [[ "${KEEP_LINE:-Y}" =~ ^[Nn]$ ]]; then
                (crontab -l 2>/dev/null | grep -vxF "$line" || true) | crontab -
                msg_ok "Removed entry from root crontab"
            else
                msg_info "Kept entry in root crontab"
            fi
        done <<< "${root_cron_lines}"
    fi

    # 2. Check custom files in /etc/cron.d/
    for f in /etc/cron.d/*; do
        [[ -f "$f" ]] || continue
        local bname
        bname=$(basename "$f")
        case "$bname" in
            proxmox-autoupdate|e2scrub_all|zfsutils-linux|pve*|sysstat|mdadm|certbot|.placeholder)
                continue
                ;;
        esac
        found_any=1
        echo ""
        echo -e " ${WARN} Custom cron file found: ${BOLD}${f}${CL}"
        grep -vE '^[[:space:]]*(#|$)' "$f" | sed 's/^/    /' || true
        read -rp "    Keep this cron file (${bname})? [Y/N, default: Y]: " KEEP_CROND
        if [[ "${KEEP_CROND:-Y}" =~ ^[Nn]$ ]]; then
            rm -f "$f"
            msg_ok "Deleted ${f}"
        else
            msg_info "Kept ${f}"
        fi
    done

    # 3. Check custom scripts in /etc/cron.{hourly,daily,weekly,monthly}/
    for dir in /etc/cron.hourly /etc/cron.daily /etc/cron.weekly /etc/cron.monthly; do
        [[ -d "$dir" ]] || continue
        for f in "$dir"/*; do
            [[ -f "$f" ]] || continue
            local bname
            bname=$(basename "$f")
            case "$bname" in
                .placeholder|apt-compat|bsdmainutils|dpkg|logrotate|man-db|passwd|pve*|zfs*|mlocate|plocate|sysstat|mdadm|popularity-contest)
                    continue
                    ;;
            esac
            found_any=1
            echo ""
            echo -e " ${WARN} Custom cron script found: ${BOLD}${f}${CL}"
            read -rp "    Keep this cron script (${bname})? [Y/N, default: Y]: " KEEP_SCRIPT
            if [[ "${KEEP_SCRIPT:-Y}" =~ ^[Nn]$ ]]; then
                rm -f "$f"
                msg_ok "Deleted ${f}"
            else
                msg_info "Kept ${f}"
            fi
        done
    done

    if [[ $found_any -eq 0 ]]; then
        msg_ok "No old custom cronjobs found on this server."
    fi
}

header() {
    if command -v clear >/dev/null 2>&1; then
        clear
    fi
    echo -e "${BL}=====================================================================${CL}"
    echo -e "${BOLD}   🚀 Proxmox VE Auto-Update Suite – Interactive Installer${CL}"
    echo -e "   ${GN}Version: ${VERSION_TAG}${CL}"
    echo -e "${BL}=====================================================================${CL}"
    echo ""
}

if [[ $EUID -ne 0 ]]; then
    msg_err "This script must be run as root on the Proxmox host."
    exit 1
fi

header

# ---------------------------------------------------------------------------
# 1. Download / Update core scripts
# ---------------------------------------------------------------------------
msg_info "Preparing installation directory ${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}"
msg_ok "Directory ready"

SCRIPTS=(
    "update-host.sh"
    "update-lxcs.sh"
    "update-apps.sh"
    "update-vms.sh"
    "pve-vm-update.sh"
    "run-all-updates.sh"
)

for script in "${SCRIPTS[@]}"; do
    msg_info "Downloading ${script}"
    curl -fsSL -H "Cache-Control: no-cache" "${REPO_RAW}/scripts/${script}?nocache=$(date +%s)" -o "${INSTALL_DIR}/${script}"
    chmod +x "${INSTALL_DIR}/${script}"
    msg_ok "${script} installed"
done

# ---------------------------------------------------------------------------
# 2. Validate existing config.env (full vs. delta upgrade vs. fresh setup)
# ---------------------------------------------------------------------------
CONFIG_COMPLETE="false"
CONFIG_DELTA_ONLY="false"
CONFIG_REASON="No existing configuration found"

CORE_NON_EMPTY=(
    "SERVER_NAME"
    "SELF_UPDATE"
    "NOTIFY_ON_ERROR"
    "MIN_FREE_DISK_MB"
    "LOG_RETENTION_DAYS"
    "CREATE_SNAPSHOTS"
    "MAX_SNAPSHOTS"
    "CLEANUP_CACHES"
    "REBOOT_HOST_AFTER_UPDATE"
    "UPDATE_HOST"
    "UPDATE_LXC_OS"
    "UPDATE_LXC_APPS"
    "UPDATE_VMS"
)
CORE_DEFINED=(
    "NOTIFY_EMAIL"
    "EXCLUDED_CTIDS"
    "EXCLUDED_VMIDS"
    "INCLUDED_VMIDS"
)
NEW_NON_EMPTY=(
    "NOTIFY_MODE"
    "CREATE_VZDUMP"
    "AUTO_START_STOPPED_VMS"
)
NEW_DEFINED=(
    "BACKUP_STORAGE_ID"
    "BACKUP_PRUNE_RULE"
    "ARCH_AUR_USERS"
)

missing_core=()
missing_new=()

if [[ -f "${CONFIG_FILE}" ]]; then
    if bash -n "${CONFIG_FILE}" 2>/dev/null; then
        set -a
        # shellcheck disable=SC1090
        source "${CONFIG_FILE}" 2>/dev/null || true
        set +a

        for var in "${CORE_NON_EMPTY[@]}"; do
            if [[ -z "${!var:-}" ]]; then
                missing_core+=("$var")
            fi
        done
        for var in "${CORE_DEFINED[@]}"; do
            if [[ ! -v "$var" ]]; then
                missing_core+=("$var")
            fi
        done

        for var in "${NEW_NON_EMPTY[@]}"; do
            if [[ -z "${!var:-}" ]]; then
                missing_new+=("$var")
            fi
        done
        for var in "${NEW_DEFINED[@]}"; do
            if [[ ! -v "$var" ]]; then
                missing_new+=("$var")
            fi
        done

        if [[ ${#missing_core[@]} -gt 0 ]]; then
            CONFIG_REASON="Incomplete core configuration (missing: ${missing_core[*]})"
        elif [[ "${NOTIFY_ON_ERROR}" == "true" ]] && { ! is_valid_email "${NOTIFY_EMAIL:-}" || [[ ! -s "${MSMTP_CONF}" ]]; }; then
            CONFIG_REASON="Email alerting enabled, but recipient email or ${MSMTP_CONF} is missing/invalid"
        elif [[ ${#missing_new[@]} -gt 0 ]]; then
            CONFIG_DELTA_ONLY="true"
            CONFIG_COMPLETE="true"
            CONFIG_REASON="Existing core config valid; new options to configure: ${missing_new[*]}"
        else
            CONFIG_COMPLETE="true"
        fi
    else
        CONFIG_REASON="Syntax error in existing ${CONFIG_FILE}"
    fi
fi

USE_EXISTING_CONFIG="false"
echo ""
if [[ "${CONFIG_COMPLETE}" == "true" ]]; then
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   📋 Existing Configuration Detected (${CONFIG_FILE})${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    printf " • %-24s : %s\n" "Installer Version" "${VERSION_TAG}"
    printf " • %-24s : %s\n" "Server Name" "${SERVER_NAME}"
    printf " • %-24s : %s\n" "Self-Update Scripts" "${SELF_UPDATE}"
    printf " • %-24s : %s\n" "Excluded LXC CTIDs" "${EXCLUDED_CTIDS:-none}"
    printf " • %-24s : %s\n" "Active VMIDs" "${INCLUDED_VMIDS:-none}"
    printf " • %-24s : %s\n" "Excluded VMIDs" "${EXCLUDED_VMIDS:-none}"
    printf " • %-24s : %s\n" "Arch/CachyOS AUR Users" "${ARCH_AUR_USERS:-none (new)}"
    printf " • %-24s : %s\n" "Auto-Start Stopped VMs" "${AUTO_START_STOPPED_VMS:-false (new)}"
    printf " • %-24s : %s (Storage: %s)\n" "Pre-Update vzdump" "${CREATE_VZDUMP:-false (new)}" "${BACKUP_STORAGE_ID:-none}"
    printf " • %-24s : %s (max %s)\n" "Pre-Update Snapshots" "${CREATE_SNAPSHOTS}" "${MAX_SNAPSHOTS}"
    printf " • %-24s : %s\n" "Post-Update Cleanup" "${CLEANUP_CACHES}"
    printf " • %-24s : %s days (0 = clear before run)\n" "Log Retention" "${LOG_RETENTION_DAYS}"
    printf " • %-24s : %s MB\n" "Min. Free Disk Space" "${MIN_FREE_DISK_MB}"
    printf " • %-24s : %s\n" "Reboot Host After Update" "${REBOOT_HOST_AFTER_UPDATE}"
    printf " • %-24s : %s (%s | Mode: %s)\n" "Email Notifications" "${NOTIFY_ON_ERROR}" "${NOTIFY_EMAIL:-disabled}" "${NOTIFY_MODE:-errors (new)}"
    echo ""

    if [[ "${CONFIG_DELTA_ONLY}" == "true" ]]; then
        msg_info "New options detected (${missing_new[*]}) – keeping existing settings and asking only for new options"
        read -rp "Keep existing settings and only configure the new options? [Y = only new options / N = edit everything from scratch, default: Y]: " KEEP_CFG
        if [[ "${KEEP_CFG:-Y}" =~ ^[JjYy]$ ]]; then
            USE_EXISTING_CONFIG="true"

            if [[ ! -v BACKUP_STORAGE_ID || ! -v BACKUP_PRUNE_RULE ]]; then
                EXT_BACKUP_INFO=$(awk '
                    /^(pbs|nfs|cifs|glusterfs):/ {
                        split($0, a, ": ")
                        st_type = a[1]
                        st_id = a[2]
                        is_backup = 0
                        disabled = 0
                        prune = ""
                        next
                    }
                    /^[a-z]+:/ {
                        if (st_id != "" && is_backup == 1 && disabled == 0) {
                            print st_id "|" st_type "|" prune
                        }
                        st_id = ""
                        next
                    }
                    /^[[:space:]]+content[[:space:]]+/ && $0 ~ /backup/ { is_backup = 1 }
                    /^[[:space:]]+disable[[:space:]]+1/ { disabled = 1 }
                    /^[[:space:]]+prune-backups[[:space:]]+/ {
                        sub(/^[[:space:]]+prune-backups[[:space:]]+/, "", $0)
                        prune = $0
                    }
                    END {
                        if (st_id != "" && is_backup == 1 && disabled == 0) {
                            print st_id "|" st_type "|" prune
                        }
                    }
                ' /etc/pve/storage.cfg 2>/dev/null | head -n 1 || true)
                BACKUP_STORAGE_ID=""
                BACKUP_PRUNE_RULE=""
                DETECTED_KEEP_LAST=""
                if [[ -n "${EXT_BACKUP_INFO}" ]]; then
                    IFS='|' read -r BKP_ID BKP_TYPE BKP_PRUNE <<< "${EXT_BACKUP_INFO}"
                    BACKUP_STORAGE_ID="${BKP_ID}"
                    BACKUP_PRUNE_RULE="${BKP_PRUNE}"
                    DETECTED_KEEP_LAST=$(echo "${BKP_PRUNE}" | grep -oE 'keep-last=[0-9]+' | cut -d= -f2 || true)
                fi
            fi

            if [[ -z "${CREATE_VZDUMP:-}" ]]; then
                if [[ -n "${BACKUP_STORAGE_ID:-}" ]]; then
                    read -rp "Run a silent vzdump backup to '${BACKUP_STORAGE_ID}' before updating each LXC/VM? [Y/N, default: Y]: " ASK_VZDUMP
                    if [[ "${ASK_VZDUMP:-Y}" =~ ^[JjYy]$ ]]; then
                        CREATE_VZDUMP="true"
                        CREATE_SNAPSHOTS="false"
                        MAX_SNAPSHOTS="${DETECTED_KEEP_LAST:-3}"
                    else
                        CREATE_VZDUMP="false"
                    fi
                else
                    CREATE_VZDUMP="false"
                fi
            fi

            if [[ -z "${AUTO_START_STOPPED_VMS:-}" ]]; then
                read -rp "Start stopped non-appliance VMs temporarily during update and stop them afterwards? [Y/N, default: N]: " ASK_START_STOPPED
                if [[ "${ASK_START_STOPPED:-N}" =~ ^[JjYy]$ ]]; then
                    AUTO_START_STOPPED_VMS="true"
                else
                    AUTO_START_STOPPED_VMS="false"
                fi
            fi

            if [[ -z "${NOTIFY_MODE:-}" ]]; then
                echo "   When should an email summary be sent?"
                echo "   1) Only when errors or warnings occur (default)"
                echo "   2) Always after every update run (both on success AND on errors/warnings)"
                read -rp "   Choose notification mode [1-2, default: 1]: " MAIL_MODE_CHOICE
                if [[ "${MAIL_MODE_CHOICE}" == "2" ]]; then
                    NOTIFY_MODE="always"
                else
                    NOTIFY_MODE="errors"
                fi
            fi

            if [[ ! -v ARCH_AUR_USERS ]]; then
                ARCH_AUR_USERS=""
                for vmid in ${INCLUDED_VMIDS:-}; do
                    aur_entry=$(configure_arch_aur_for_vm "${vmid}" "${ARCH_AUR_USERS}")
                    if [[ -n "${aur_entry}" ]]; then
                        ARCH_AUR_USERS="${ARCH_AUR_USERS} ${aur_entry}"
                    fi
                    deploy_guest_script_to_vm "${vmid}" || true
                done
                ARCH_AUR_USERS=$(echo "${ARCH_AUR_USERS}" | xargs)
            fi

            for kv in \
                "NOTIFY_MODE=\"${NOTIFY_MODE}\"" \
                "CREATE_VZDUMP=\"${CREATE_VZDUMP}\"" \
                "BACKUP_STORAGE_ID=\"${BACKUP_STORAGE_ID:-}\"" \
                "BACKUP_PRUNE_RULE=\"${BACKUP_PRUNE_RULE:-}\"" \
                "AUTO_START_STOPPED_VMS=\"${AUTO_START_STOPPED_VMS}\"" \
                "ARCH_AUR_USERS=\"${ARCH_AUR_USERS:-}\""
            do
                key="${kv%%=*}"
                if ! grep -qE "^${key}=" "${CONFIG_FILE}"; then
                    echo "${kv}" >> "${CONFIG_FILE}"
                fi
            done
            msg_ok "New options saved to ${CONFIG_FILE}; existing settings preserved!"
        else
            msg_info "Starting full interactive reconfiguration (existing values pre-filled as defaults)"
        fi
    else
        read -rp "Keep and apply these existing settings? [Y/N, default: Y]: " KEEP_CFG
        if [[ "${KEEP_CFG:-Y}" =~ ^[JjYy]$ ]]; then
            USE_EXISTING_CONFIG="true"
            # Even when keeping config, update pve-vm-update.sh inside active VMs if reachable
            for vmid in ${INCLUDED_VMIDS:-}; do
                if qm agent "$vmid" ping >/dev/null 2>&1; then
                    deploy_guest_script_to_vm "${vmid}" || true
                fi
            done
            msg_ok "Existing configuration confirmed and retained!"
        else
            msg_info "Starting full interactive reconfiguration (existing values pre-filled as defaults)"
        fi
    fi
else
    msg_warn "${CONFIG_REASON} – starting full interactive setup."
fi

# ---------------------------------------------------------------------------
# 3. Full Interactive Setup (runs if config missing/invalid or user declined)
# ---------------------------------------------------------------------------
if [[ "${USE_EXISTING_CONFIG}" != "true" ]]; then
    # -----------------------------------------------------------------------
    # 3a. Server Identification
    # -----------------------------------------------------------------------
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   🏷️  Server Identification${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    DEFAULT_SERVER_NAME="${SERVER_NAME:-$(hostname)}"
    read -rp "Enter a friendly name for this Proxmox server [${DEFAULT_SERVER_NAME}]: " INPUT_SERVER_NAME
    SERVER_NAME="${INPUT_SERVER_NAME:-${DEFAULT_SERVER_NAME}}"
    msg_ok "Server name set to: ${SERVER_NAME}"

    # -----------------------------------------------------------------------
    # 3b. LXC Discovery & Selection
    # -----------------------------------------------------------------------
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   📦 Detected LXC Containers on this Host${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"

    CTIDS=$(pct list 2>/dev/null | awk 'NR>1 {print $1}')
    if [[ -z "${CTIDS}" ]]; then
        msg_warn "No LXC containers found – skipping LXC exclusion prompt and disabling LXC OS & app updates."
        EXCLUDED_CTIDS=""
        UPDATE_LXC_OS="false"
        UPDATE_LXC_APPS="false"
    else
        UPDATE_LXC_OS="${UPDATE_LXC_OS:-true}"
        UPDATE_LXC_APPS="${UPDATE_LXC_APPS:-true}"
        printf " %-6s | %-10s | %-22s | %-25s\n" "CTID" "Status" "Hostname" "Detected Services/Apps"
        echo "--------+------------+------------------------+--------------------------"
        for ctid in ${CTIDS}; do
            status=$(pct status "$ctid" 2>/dev/null | awk '{print $2}')
            hostname=$(pct config "$ctid" 2>/dev/null | awk '/^hostname:/ {print $2}')
            apps=""
            if [[ "$status" == "running" ]]; then
                detected=$(detect_lxc_apps "$ctid")
                apps="${detected:-Standard OS}"
            else
                apps="(stopped)"
            fi
            printf " %-6s | %-10s | %-22s | %-25s\n" "$ctid" "$status" "${hostname:-unknown}" "$apps"
        done

        echo ""
        DEFAULT_EXCL_CTIDS="${EXCLUDED_CTIDS:-}"
        read -rp "Which LXC CTIDs should be EXCLUDED from auto-updates? [${DEFAULT_EXCL_CTIDS:-none}] ('none' = clear): " INPUT_EXCL_CTIDS
        if [[ "${INPUT_EXCL_CTIDS}" == "none" ]]; then
            EXCLUDED_CTIDS=""
        elif [[ -n "${INPUT_EXCL_CTIDS}" ]]; then
            EXCLUDED_CTIDS=$(echo "${INPUT_EXCL_CTIDS}" | xargs)
        else
            EXCLUDED_CTIDS="${DEFAULT_EXCL_CTIDS}"
        fi
        if [[ -n "${EXCLUDED_CTIDS}" ]]; then
            msg_ok "Excluded LXC CTIDs (will be skipped): ${EXCLUDED_CTIDS}"
        else
            msg_ok "No LXC containers excluded (all running LXCs will be updated)"
        fi
    fi

    # -----------------------------------------------------------------------
    # 3c. VM Discovery & Selection
    # -----------------------------------------------------------------------
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   🖥️  Detected Virtual Machines (VMs) on this Host${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"

    VMIDS=$(qm list 2>/dev/null | awk 'NR>1 {print $1}')
    ALL_VMIDS_ARRAY=()
    APPLIANCE_VMIDS=""
    if [[ -z "${VMIDS}" ]]; then
        msg_warn "No VMs found."
    else
        printf " %-6s | %-10s | %-22s | %-30s\n" "VMID" "Status" "Name" "Type / QEMU Guest Agent (QGA)"
        echo "--------+------------+------------------------+--------------------------------"
        for vmid in ${VMIDS}; do
            ALL_VMIDS_ARRAY+=("$vmid")
            status=$(qm status "$vmid" 2>/dev/null | awk '{print $2}')
            name=$(qm config "$vmid" 2>/dev/null | awk '/^name:/ {print $2}')
            if is_appliance_vm "$vmid" "${name:-}"; then
                APPLIANCE_VMIDS="${APPLIANCE_VMIDS} ${vmid}"
                qga_state="Appliance (no guest OS update)"
            elif [[ "$status" != "running" ]]; then
                qga_state="VM stopped"
            else
                agent_cfg=$(qm config "$vmid" 2>/dev/null | awk '/^agent:/ {print $2}')
                case "${agent_cfg}" in
                    ""|0*)
                        qga_state="Disabled in Proxmox"
                        ;;
                    *)
                        if qm agent "$vmid" ping >/dev/null 2>&1; then
                            qga_state="Active & reachable"
                        else
                            qga_state="Unreachable / missing"
                        fi
                        ;;
                esac
            fi
            printf " %-6s | %-10s | %-22s | %-30s\n" "$vmid" "$status" "${name:-unknown}" "$qga_state"
        done
    fi
    APPLIANCE_VMIDS=$(echo "${APPLIANCE_VMIDS}" | xargs)
    if [[ -n "${APPLIANCE_VMIDS}" ]]; then
        echo ""
        msg_warn "Detected Appliance VMs (locked against guest OS updates): ${APPLIANCE_VMIDS}"
    fi

    echo ""
    DEFAULT_INCL_VMIDS="${INCLUDED_VMIDS:-}"
    read -rp "Which VMIDs should be ACTIVELY updated via auto-update? [${DEFAULT_INCL_VMIDS:-none}] ('none' = clear): " INPUT_INCL_VMIDS
    if [[ "${INPUT_INCL_VMIDS}" == "none" ]]; then
        INCLUDED_VMIDS=""
    elif [[ -n "${INPUT_INCL_VMIDS}" ]]; then
        INCLUDED_VMIDS=$(echo "${INPUT_INCL_VMIDS}" | xargs)
    else
        INCLUDED_VMIDS="${DEFAULT_INCL_VMIDS}"
    fi

    FILTERED_INCL_VMIDS=""
    for vmid in $INCLUDED_VMIDS; do
        is_app=0
        for app_id in $APPLIANCE_VMIDS; do
            if [[ "$vmid" == "$app_id" ]]; then
                is_app=1
                msg_warn "VM ${vmid} is an Appliance and cannot be updated via guest script – excluded automatically."
                break
            fi
        done
        if [[ $is_app -eq 0 ]]; then
            FILTERED_INCL_VMIDS="${FILTERED_INCL_VMIDS} ${vmid}"
        fi
    done
    INCLUDED_VMIDS=$(echo "${FILTERED_INCL_VMIDS}" | xargs)

    EXCLUDED_VMIDS=""
    for vmid in "${ALL_VMIDS_ARRAY[@]:-}"; do
        if [[ -z "$vmid" ]]; then
            continue
        fi
        keep=0
        for inc in $INCLUDED_VMIDS; do
            if [[ "$vmid" == "$inc" ]]; then
                keep=1
                break
            fi
        done
        if [[ $keep -eq 0 ]]; then
            EXCLUDED_VMIDS="${EXCLUDED_VMIDS} ${vmid}"
        fi
    done
    EXCLUDED_VMIDS=$(echo "${EXCLUDED_VMIDS}" | xargs)

    AUTO_START_STOPPED_VMS="false"
    if [[ -n "${INCLUDED_VMIDS}" ]]; then
        msg_ok "Active VMs (will be updated): ${INCLUDED_VMIDS}"
        if [[ -n "${EXCLUDED_VMIDS}" ]]; then
            msg_info "Excluded VMs (will be skipped): ${EXCLUDED_VMIDS}"
        fi
        read -rp "Start stopped non-appliance VMs temporarily during update and stop them afterwards? [Y/N, default: N]: " ASK_START_STOPPED
        if [[ "${ASK_START_STOPPED:-N}" =~ ^[JjYy]$ ]]; then
            AUTO_START_STOPPED_VMS="true"
            msg_ok "Temporary start/stop for stopped VMs enabled"
        else
            msg_info "Stopped VMs will remain stopped and be skipped"
        fi
    else
        msg_ok "No VMs selected for updates (all VMs will be skipped)"
    fi

    # -----------------------------------------------------------------------
    # 3d. Maintenance, Backups/Snapshots, Logs & Reboot Options
    # -----------------------------------------------------------------------
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   ⚙️  Maintenance, Backups/Snapshots, Logs & Reboot Options${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"

    read -rp "Automatically update the Proxmox Auto-Update scripts from GitHub before each run (keeps config.env)? [Y/N, default: Y]: " ASK_SELF_UPDATE
    if [[ "${ASK_SELF_UPDATE:-Y}" =~ ^[JjYy]$ ]]; then
        SELF_UPDATE="true"
        msg_ok "Automatic script self-update enabled"
    else
        SELF_UPDATE="false"
        msg_info "Automatic script self-update disabled"
    fi

    EXT_BACKUP_INFO=$(awk '
        /^(pbs|nfs|cifs|glusterfs):/ {
            split($0, a, ": ")
            st_type = a[1]
            st_id = a[2]
            is_backup = 0
            disabled = 0
            prune = ""
            next
        }
        /^[a-z]+:/ {
            if (st_id != "" && is_backup == 1 && disabled == 0) {
                print st_id "|" st_type "|" prune
            }
            st_id = ""
            next
        }
        /^[[:space:]]+content[[:space:]]+/ && $0 ~ /backup/ { is_backup = 1 }
        /^[[:space:]]+disable[[:space:]]+1/ { disabled = 1 }
        /^[[:space:]]+prune-backups[[:space:]]+/ {
            sub(/^[[:space:]]+prune-backups[[:space:]]+/, "", $0)
            prune = $0
        }
        END {
            if (st_id != "" && is_backup == 1 && disabled == 0) {
                print st_id "|" st_type "|" prune
            }
        }
    ' /etc/pve/storage.cfg 2>/dev/null | head -n 1 || true)

    BACKUP_STORAGE_ID=""
    BACKUP_PRUNE_RULE=""
    DETECTED_KEEP_LAST=""

    if [[ -n "${EXT_BACKUP_INFO}" ]]; then
        IFS='|' read -r BKP_ID BKP_TYPE BKP_PRUNE <<< "${EXT_BACKUP_INFO}"
        BACKUP_STORAGE_ID="${BKP_ID}"
        BACKUP_PRUNE_RULE="${BKP_PRUNE}"
        msg_ok "External backup storage detected: ${BKP_ID} (${BKP_TYPE})"
        if [[ -n "${BKP_PRUNE}" ]]; then
            PRUNE_DISPLAY=$(echo "${BKP_PRUNE}" | sed -E 's/keep-last=/Last: /g; s/keep-daily=/Daily: /g; s/keep-weekly=/Weekly: /g; s/keep-monthly=/Monthly: /g; s/keep-yearly=/Yearly: /g; s/keep-hourly=/Hourly: /g; s/,/, /g')
            DETECTED_KEEP_LAST=$(echo "${BKP_PRUNE}" | grep -oE 'keep-last=[0-9]+' | cut -d= -f2 || true)
            echo -e " ${INFO} Configured Proxmox Backup Retention on '${BOLD}${BKP_ID}${CL}': ${GN}${PRUNE_DISPLAY}${CL}"
        fi
    else
        msg_warn "No external backup storage (PBS/NFS/CIFS) detected – local temporary snapshots will be used."
    fi

    if [[ -n "${BACKUP_STORAGE_ID}" ]]; then
        read -rp "Run a silent vzdump backup to '${BACKUP_STORAGE_ID}' before updating each LXC/VM? [Y/N, default: Y]: " ASK_VZDUMP
        if [[ "${ASK_VZDUMP:-Y}" =~ ^[JjYy]$ ]]; then
            CREATE_VZDUMP="true"
            CREATE_SNAPSHOTS="false"
            MAX_SNAPSHOTS="${DETECTED_KEEP_LAST:-3}"
            msg_ok "Pre-update vzdump backup to '${BACKUP_STORAGE_ID}' enabled (vzdump emails suppressed)"
        else
            CREATE_VZDUMP="false"
            read -rp "Create local 'pre-autoupdate' snapshots instead? [Y/N, default: Y]: " ASK_SNAP
            if [[ "${ASK_SNAP:-Y}" =~ ^[JjYy]$ ]]; then
                CREATE_SNAPSHOTS="true"
                MAX_SNAPSHOTS="${DETECTED_KEEP_LAST:-3}"
                msg_ok "Local pre-update snapshots enabled (keep last ${MAX_SNAPSHOTS})"
            else
                CREATE_SNAPSHOTS="false"
                MAX_SNAPSHOTS="0"
                msg_info "Pre-update backups and snapshots disabled"
            fi
        fi
    else
        CREATE_VZDUMP="false"
        read -rp "Create temporary local 'pre-autoupdate' snapshots before updating LXCs/VMs? [Y/N, default: Y]: " ASK_SNAP
        if [[ "${ASK_SNAP:-Y}" =~ ^[JjYy]$ ]]; then
            CREATE_SNAPSHOTS="true"
            MAX_SNAPSHOTS="1"
            msg_ok "Temporary local pre-update snapshots enabled (auto-deleted after successful update)"
        else
            CREATE_SNAPSHOTS="false"
            MAX_SNAPSHOTS="0"
            msg_info "Automatic pre-update snapshots disabled"
        fi
    fi

    read -rp "Clean package caches, orphaned packages, old journals & unused Docker images after updates? [Y/N, default: Y]: " ASK_CLEANUP
    if [[ "${ASK_CLEANUP:-Y}" =~ ^[JjYy]$ ]]; then
        CLEANUP_CACHES="true"
        msg_ok "Comprehensive post-update disk cleanup enabled (Host, LXCs & VMs)"
    else
        CLEANUP_CACHES="false"
        msg_info "Post-update disk cleanup disabled"
    fi

    echo ""
    echo -e " ${INFO} Log retention options for ${LOG_FILE}:"
    echo "   1) Clear log before every update run (keep only latest run)"
    echo "   2) Keep log entries from the last X days"
    read -rp "   Choose log retention mode [1-2, default: 1]: " LOG_MODE
    if [[ "${LOG_MODE}" == "2" ]]; then
        read -rp "   How many days of logs should be kept? [14]: " INPUT_LOG_DAYS
        LOG_RETENTION_DAYS="${INPUT_LOG_DAYS:-14}"
        if ! [[ "${LOG_RETENTION_DAYS}" =~ ^[1-9][0-9]*$ ]]; then
            LOG_RETENTION_DAYS=14
        fi
        msg_ok "Log retention set to keep the last ${LOG_RETENTION_DAYS} days"
    else
        LOG_RETENTION_DAYS="0"
        msg_ok "Log will be cleared before every update run"
    fi

    echo ""
    read -rp "Reboot the entire Proxmox host automatically after updates complete? [Y/N, default: Y]: " ASK_REBOOT
    if [[ "${ASK_REBOOT:-Y}" =~ ^[JjYy]$ ]]; then
        REBOOT_HOST_AFTER_UPDATE="true"
        msg_ok "Full Proxmox host reboot after update run enabled"
    else
        REBOOT_HOST_AFTER_UPDATE="false"
        msg_info "Automatic Proxmox host reboot disabled"
    fi

    MIN_FREE_DISK_MB="${MIN_FREE_DISK_MB:-2048}"
    UPDATE_HOST="${UPDATE_HOST:-true}"
    UPDATE_LXC_OS="${UPDATE_LXC_OS:-true}"
    UPDATE_LXC_APPS="${UPDATE_LXC_APPS:-true}"
    UPDATE_VMS="${UPDATE_VMS:-true}"

    # -----------------------------------------------------------------------
    # 3e. Configure & verify selected VMs (incl. CachyOS / Arch AUR user)
    # -----------------------------------------------------------------------
    PREV_ARCH_AUR_USERS="${ARCH_AUR_USERS:-}"
    ARCH_AUR_USERS=""
    if [[ -n "${INCLUDED_VMIDS}" ]]; then
        echo ""
        echo -e "${BL}---------------------------------------------------------------------${CL}"
        echo -e "${BOLD}   🔧 Configuration & Verification of Selected VMs${CL}"
        echo -e "${BL}---------------------------------------------------------------------${CL}"

        for vmid in ${INCLUDED_VMIDS}; do
            echo ""
            msg_info "Checking configuration for VM ${vmid}"

            agent_cfg=$(qm config "$vmid" 2>/dev/null | awk '/^agent:/ {print $2}')
            need_reboot=0
            case "${agent_cfg}" in
                ""|0*)
                    msg_warn "QEMU Guest Agent is disabled in Proxmox VM hardware options for VM ${vmid}. Enabling it now"
                    qm set "$vmid" --agent 1 >/dev/null
                    msg_ok "QEMU Guest Agent enabled in Proxmox VM hardware options (VM reboot required)"
                    need_reboot=1
                    ;;
                *)
                    msg_ok "QEMU Guest Agent is enabled in Proxmox VM hardware options"
                    ;;
            esac

            status=$(qm status "$vmid" 2>/dev/null | awk '{print $2}')
            if [[ "$status" != "running" ]]; then
                msg_info "Starting VM ${vmid} to perform guest setup"
                qm start "$vmid" >/dev/null
                need_reboot=0
            elif [[ $need_reboot -eq 1 ]]; then
                msg_info "Restarting VM ${vmid} to apply hardware change (QGA)"
                qm stop "$vmid" >/dev/null
                qm start "$vmid" >/dev/null
            fi

            msg_info "Waiting for QEMU Guest Agent in VM ${vmid} (max. 45s)"
            qga_ready=0
            for _ in $(seq 1 15); do
                if qm agent "$vmid" ping >/dev/null 2>&1; then
                    qga_ready=1
                    break
                fi
                sleep 3
            done

            if [[ $qga_ready -eq 0 ]]; then
                msg_err "QGA in VM ${vmid} is not responding. Please install 'qemu-guest-agent' manually in the guest OS."
                continue
            fi
            msg_ok "QEMU Guest Agent in VM ${vmid} is reachable"

            # Check for CachyOS / Arch Linux + paru and configure AUR user & sudoers
            aur_entry=$(configure_arch_aur_for_vm "${vmid}" "${PREV_ARCH_AUR_USERS}")
            if [[ -n "${aur_entry}" ]]; then
                ARCH_AUR_USERS="${ARCH_AUR_USERS} ${aur_entry}"
            fi

            msg_info "Installing local update script & systemd autostart in VM ${vmid}"
            deploy_guest_script_to_vm "${vmid}" || continue

            read -rp "Do you want to reboot VM ${vmid} now to verify the QGA connection? [Y/N, default: Y]: " DO_VM_TEST
            if [[ "${DO_VM_TEST:-Y}" =~ ^[JjYy]$ ]]; then
                msg_info "Rebooting VM ${vmid} for verification test"
                qm stop "$vmid" >/dev/null
                qm start "$vmid" >/dev/null
                test_ok=0
                for _ in $(seq 1 20); do
                    if qm agent "$vmid" ping >/dev/null 2>&1; then
                        if qm guest exec "$vmid" -- /usr/bin/test -x /usr/local/bin/pve-vm-update.sh >/dev/null 2>&1; then
                            test_ok=1
                            break
                        fi
                    fi
                    sleep 3
                done
                if [[ $test_ok -eq 1 ]]; then
                    msg_ok "Verification successful: VM ${vmid} is reachable via QGA after reboot and ready!"
                else
                    msg_err "Verification failed: VM ${vmid} did not respond in time after reboot."
                fi
            fi
        done
    fi
    ARCH_AUR_USERS=$(echo "${ARCH_AUR_USERS}" | xargs)

    # -----------------------------------------------------------------------
    # 3f. Email Notification Setup & Verification (SMTP / msmtp)
    # -----------------------------------------------------------------------
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   📧 Email Notifications (SMTP / msmtp)${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"

    NOTIFY_ON_ERROR="false"
    NOTIFY_MODE="errors"
    NOTIFY_EMAIL="${NOTIFY_EMAIL:-}"

    read -rp "Do you want to configure email notifications for update runs? [Y/N, default: N]: " SETUP_EMAIL
    if [[ "${SETUP_EMAIL:-N}" =~ ^[JjYy]$ ]]; then
        echo ""
        echo -e " ${INFO} When should an email summary be sent?"
        echo "   1) Only when errors or warnings occur (default)"
        echo "   2) Always after every update run (both on success AND on errors/warnings)"
        read -rp "   Choose notification mode [1-2, default: 1]: " MAIL_MODE_CHOICE
        if [[ "${MAIL_MODE_CHOICE}" == "2" ]]; then
            NOTIFY_MODE="always"
            msg_ok "Notification mode: Always send summary email (success & errors)"
        else
            NOTIFY_MODE="errors"
            msg_ok "Notification mode: Only send email on errors or warnings"
        fi

        if ! command -v msmtp >/dev/null 2>&1; then
            msg_info "Installing msmtp and ca-certificates on Proxmox host"
            DEBIAN_FRONTEND=noninteractive apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq msmtp msmtp-mta ca-certificates
            msg_ok "msmtp installed"
        else
            msg_ok "msmtp is already installed"
        fi

        while true; do
            echo ""
            while true; do
                read -rp "   Recipient Email Address [${NOTIFY_EMAIL}]: " INPUT_NOTIFY_EMAIL
                NOTIFY_EMAIL=$(echo "${INPUT_NOTIFY_EMAIL:-${NOTIFY_EMAIL}}" | xargs)
                if is_valid_email "${NOTIFY_EMAIL}"; then
                    msg_ok "Valid recipient email address: ${NOTIFY_EMAIL}"
                    break
                else
                    msg_err "Invalid email format '${NOTIFY_EMAIL}'. Please enter a valid address (e.g., user@example.com)."
                fi
            done

            echo ""
            echo -e " ${INFO} Select your outgoing SMTP email provider:"
            echo "   1) Gmail / Google Workspace  (smtp.gmail.com, Port 587)"
            echo "   2) GMX                       (mail.gmx.net, Port 587)"
            echo "   3) Web.de                    (smtp.web.de, Port 587)"
            echo "   4) Outlook / Microsoft 365   (smtp-mail.outlook.com, Port 587)"
            echo "   5) Mailbox.org               (smtp.mailbox.org, Port 587)"
            echo "   6) iCloud Mail               (smtp.mail.me.com, Port 587)"
            echo "   7) Manual / Custom SMTP Server"
            read -rp "   Choose provider [1-7]: " PROVIDER_CHOICE

            PROVIDER_HINT=""
            case "${PROVIDER_CHOICE}" in
                1)
                    SMTP_HOST="smtp.gmail.com"
                    SMTP_PORT="587"
                    PROVIDER_HINT="Note: Gmail requires a 16-character Google App Password (with 2FA enabled)."
                    ;;
                2)
                    SMTP_HOST="mail.gmx.net"
                    SMTP_PORT="587"
                    PROVIDER_HINT="Note: Ensure POP3/IMAP/SMTP access is enabled in your GMX account settings."
                    ;;
                3)
                    SMTP_HOST="smtp.web.de"
                    SMTP_PORT="587"
                    PROVIDER_HINT="Note: Ensure POP3/IMAP/SMTP access is enabled in your Web.de account settings."
                    ;;
                4)
                    SMTP_HOST="smtp-mail.outlook.com"
                    SMTP_PORT="587"
                    ;;
                5)
                    SMTP_HOST="smtp.mailbox.org"
                    SMTP_PORT="587"
                    ;;
                6)
                    SMTP_HOST="smtp.mail.me.com"
                    SMTP_PORT="587"
                    PROVIDER_HINT="Note: iCloud requires an app-specific password generated at appleid.apple.com."
                    ;;
                *)
                    read -rp "   SMTP Host (e.g., mail.yourdomain.com): " SMTP_HOST
                    read -rp "   SMTP Port [587]: " SMTP_PORT
                    SMTP_PORT="${SMTP_PORT:-587}"
                    ;;
            esac

            msg_ok "SMTP server configured: ${SMTP_HOST} (Port ${SMTP_PORT})"
            if [[ -n "${PROVIDER_HINT}" ]]; then
                echo -e " ${INFO} ${YW}${PROVIDER_HINT}${CL}"
            fi

            read -rp "   SMTP Username (your sender email address): " SMTP_USER
            SMTP_USER=$(echo "${SMTP_USER}" | xargs)
            read -rsp "   SMTP Password / App Password (input hidden): " SMTP_PASS
            echo ""

            TLS_STARTTLS="on"
            if [[ "${SMTP_PORT}" == "465" ]]; then
                TLS_STARTTLS="off"
            fi

            msg_info "Writing secure SMTP configuration to ${MSMTP_CONF}"
            cat <<EOF > "${MSMTP_CONF}"
defaults
auth           on
tls            on
tls_starttls   ${TLS_STARTTLS}
tls_trust_file /etc/ssl/certs/ca-certificates.crt
logfile        /var/log/msmtp.log

account        default
host           ${SMTP_HOST}
port           ${SMTP_PORT}
from           ${SMTP_USER}
user           ${SMTP_USER}
password       ${SMTP_PASS}
EOF
            chown root:root "${MSMTP_CONF}"
            chmod 600 "${MSMTP_CONF}"
            unset SMTP_PASS
            msg_ok "SMTP configuration saved securely (${MSMTP_CONF})"

            echo ""
            msg_info "Sending test email to ${NOTIFY_EMAIL}"
            TEST_TIME=$(date '+%Y-%m-%d %H:%M:%S')
            if printf "To: %s\nFrom: \"%s\" <%s>\nSubject: [Proxmox Auto-Update][%s] Test Notification\nContent-Type: text/plain; charset=UTF-8\n\nHello,\n\nThis is an automated test email from your Proxmox Auto-Update Suite.\n\nServer Name : %s\nHostname    : %s\nNotify Mode : %s\nTimestamp   : %s\n\nIf you can read this message, notifications are working properly!\n" \
                "${NOTIFY_EMAIL}" "${SERVER_NAME}" "${SMTP_USER}" "${SERVER_NAME}" "${SERVER_NAME}" "$(hostname -f 2>/dev/null || hostname)" "${NOTIFY_MODE}" "${TEST_TIME}" | msmtp -v "${NOTIFY_EMAIL}" >/tmp/msmtp-test.log 2>&1; then
                msg_ok "SMTP server accepted the test email!"
                echo -e " ${INFO} Please check your inbox (and spam folder) for ${BOLD}${NOTIFY_EMAIL}${CL}."
                read -rp "Did the test email arrive in your inbox? [Y/N, default: Y]: " MAIL_ARRIVED
                if [[ "${MAIL_ARRIVED:-Y}" =~ ^[JjYy]$ ]]; then
                    NOTIFY_ON_ERROR="true"
                    rm -f /tmp/msmtp-test.log
                    msg_ok "Email delivery verified and enabled for server '${SERVER_NAME}'!"
                    break
                else
                    msg_warn "Email was sent by SMTP, but not confirmed in inbox (check spam folder or settings)."
                fi
            else
                msg_err "Failed to send test email via SMTP!"
                echo -e "${YW}--- Last SMTP Debug Output (/tmp/msmtp-test.log) ---${CL}"
                tail -n 12 /tmp/msmtp-test.log || true
                echo -e "${YW}----------------------------------------------------${CL}"
            fi

            rm -f /tmp/msmtp-test.log
            read -rp "Do you want to re-enter the SMTP settings and try again? [Y/N, default: Y]: " RETRY_MAIL
            if [[ ! "${RETRY_MAIL:-Y}" =~ ^[JjYy]$ ]]; then
                NOTIFY_ON_ERROR="false"
                msg_warn "Email alerting disabled due to unverified SMTP delivery."
                break
            fi
        done
    else
        msg_info "Email notifications skipped."
    fi

    # -----------------------------------------------------------------------
    # 3g. Write configuration file (/opt/proxmox-autoupdate/config.env)
    # -----------------------------------------------------------------------
    echo ""
    msg_info "Writing configuration to ${CONFIG_FILE}"
    cat <<EOF > "${CONFIG_FILE}"
# Proxmox Auto-Update Configuration
# Generated by installer ${VERSION_TAG} on $(date '+%Y-%m-%d %H:%M:%S')

# Friendly server identifier included in logs and email alerts
SERVER_NAME="${SERVER_NAME}"

# Email notification settings (SMTP credentials are stored in /etc/msmtprc)
NOTIFY_ON_ERROR="${NOTIFY_ON_ERROR}"
NOTIFY_MODE="${NOTIFY_MODE}"
NOTIFY_EMAIL="${NOTIFY_EMAIL}"

# Automatically update scripts from GitHub before running updates (keeps config.env intact)
SELF_UPDATE="${SELF_UPDATE}"

# Minimum free disk space in MB required on / before running updates
MIN_FREE_DISK_MB="${MIN_FREE_DISK_MB}"

# Log retention in days (0 = clear log before every run; >0 = keep entries from the last X days)
LOG_RETENTION_DAYS="${LOG_RETENTION_DAYS}"

# Run full vzdump backup to external backup storage before updating LXCs/VMs (true/false)
CREATE_VZDUMP="${CREATE_VZDUMP}"

# Target storage ID for pre-update vzdump backups (e.g., nas-backup)
BACKUP_STORAGE_ID="${BACKUP_STORAGE_ID}"

# Proxmox prune-backups rule read from storage.cfg (e.g., keep-last=3,keep-daily=1)
BACKUP_PRUNE_RULE="${BACKUP_PRUNE_RULE}"

# Create timestamped 'pre-autoupdate-*' snapshots before updating LXCs/VMs (true/false)
CREATE_SNAPSHOTS="${CREATE_SNAPSHOTS}"

# Maximum number of 'pre-autoupdate-*' snapshots to retain when external backup storage exists
MAX_SNAPSHOTS="${MAX_SNAPSHOTS}"

# Clean package caches, orphaned packages, old journals & unused Docker images after updates (true/false)
CLEANUP_CACHES="${CLEANUP_CACHES}"

# Reboot the entire Proxmox host automatically after all updates finish (true/false)
REBOOT_HOST_AFTER_UPDATE="${REBOOT_HOST_AFTER_UPDATE}"

# Temporarily start stopped non-appliance VMs for updates and stop them afterwards (true/false)
AUTO_START_STOPPED_VMS="${AUTO_START_STOPPED_VMS}"

# Container IDs to exclude completely from OS and app updates (space-separated)
EXCLUDED_CTIDS="${EXCLUDED_CTIDS}"

# VM IDs to exclude completely from updates (space-separated)
EXCLUDED_VMIDS="${EXCLUDED_VMIDS}"

# Actively managed VM IDs (informational reference)
INCLUDED_VMIDS="${INCLUDED_VMIDS}"

# Space-separated VMID:USERNAME pairs for CachyOS/Arch AUR updates via paru (e.g., "106:cachyos")
ARCH_AUR_USERS="${ARCH_AUR_USERS}"

# Enable Proxmox VE host updates (true/false)
UPDATE_HOST="${UPDATE_HOST}"

# Enable silent OS updates inside LXC containers (true/false)
UPDATE_LXC_OS="${UPDATE_LXC_OS}"

# Enable application updates inside LXC containers (true/false)
UPDATE_LXC_APPS="${UPDATE_LXC_APPS}"

# Enable VM updates (incl. CachyOS / Arch / Debian / Ubuntu / Fedora) via QEMU Guest Agent (true/false)
UPDATE_VMS="${UPDATE_VMS}"
EOF
    msg_ok "Configuration saved (${CONFIG_FILE})"
fi

# ---------------------------------------------------------------------------
# 4. Audit Existing Cronjobs & Configure Proxmox Auto-Update Cronjob
# ---------------------------------------------------------------------------
audit_existing_cronjobs

echo ""
if [[ "${USE_EXISTING_CONFIG}" == "true" && -f "${CRON_FILE}" ]]; then
    msg_ok "Existing weekly cronjob preserved (${CRON_FILE})"
else
    read -rp "Enable automatic Proxmox Auto-Update cronjob (every Sunday at 03:00 AM)? [Y/N, default: Y]: " ENABLE_CRON
    if [[ "${ENABLE_CRON:-Y}" =~ ^[JjYy]$ ]]; then
        cat <<EOF > "${CRON_FILE}"
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 3 * * 0 root ${INSTALL_DIR}/run-all-updates.sh
EOF
        chmod 644 "${CRON_FILE}"
        msg_ok "Cronjob configured (${CRON_FILE})"
    else
        rm -f "${CRON_FILE}"
        msg_warn "Cronjob was not enabled."
    fi
fi

echo ""
echo -e "${BL}=====================================================================${CL}"
echo -e "${GN}${BOLD}   ✔️ Installation & Setup Completed Successfully!${CL}"
echo -e "${BL}=====================================================================${CL}"
echo -e " • Installer Version     : ${BOLD}${VERSION_TAG}${CL}"
echo -e " • Server Name           : ${BOLD}${SERVER_NAME}${CL}"
echo -e " • Install Path          : ${BOLD}${INSTALL_DIR}${CL}"
echo -e " • Configuration         : ${BOLD}${CONFIG_FILE}${CL}"
echo -e " • Self-Update           : ${BOLD}${SELF_UPDATE}${CL}"
echo -e " • Auto-Start Stopped VMs: ${BOLD}${AUTO_START_STOPPED_VMS}${CL}"
echo -e " • Arch/CachyOS AUR Users: ${BOLD}${ARCH_AUR_USERS:-none}${CL}"
echo -e " • Pre-vzdump Backup     : ${BOLD}${CREATE_VZDUMP} (${BACKUP_STORAGE_ID:-none})${CL}"
echo -e " • Pre-Snapshots         : ${BOLD}${CREATE_SNAPSHOTS} (max ${MAX_SNAPSHOTS})${CL}"
echo -e " • Disk Cleanup          : ${BOLD}${CLEANUP_CACHES}${CL}"
echo -e " • Log Retention         : ${BOLD}${LOG_RETENTION_DAYS} days (0 = clear before run)${CL}"
echo -e " • Host Reboot After     : ${BOLD}${REBOOT_HOST_AFTER_UPDATE}${CL}"
echo -e " • Email Alerts          : ${BOLD}${NOTIFY_ON_ERROR} (${NOTIFY_EMAIL:-disabled} | Mode: ${NOTIFY_MODE})${CL}"
echo -e " • Log File              : ${BOLD}${LOG_FILE}${CL}"
echo -e " • Manual Execution      : ${BOLD}${INSTALL_DIR}/run-all-updates.sh${CL}"
echo ""

# ---------------------------------------------------------------------------
# 5. Prompt: Run full system update now?
# ---------------------------------------------------------------------------
read -rp "Would you like to run a full update of the entire system right now? [Y/N, default: N]: " RUN_NOW
if [[ "${RUN_NOW:-N}" =~ ^[JjYy]$ ]]; then
    echo ""
    msg_info "Starting full system update (Proxmox Host, LXCs, Apps & selected VMs)"
    "${INSTALL_DIR}/run-all-updates.sh"
    msg_ok "Full system update completed!"
else
    msg_info "All set. You can trigger the update anytime via '${INSTALL_DIR}/run-all-updates.sh'."
fi
