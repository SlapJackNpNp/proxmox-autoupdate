#!/usr/bin/env bash
set -euo pipefail

REPO_RAW="https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main"
INSTALL_DIR="/opt/proxmox-autoupdate"
CONFIG_FILE="${INSTALL_DIR}/config.env"
CRON_FILE="/etc/cron.d/proxmox-autoupdate"
LOG_FILE="/var/log/proxmox-autoupdate.log"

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

msg_info() { echo -e " ${INFO}${BL}$1...${CL}"; }
msg_ok()   { echo -e " ${CM}${GN}$1${CL}"; }
msg_warn() { echo -e " ${WARN}${YW}$1${CL}"; }
msg_err()  { echo -e " ${CROSS}${RD}$1${CL}"; }

header() {
    clear 2>/dev/null || true
    echo -e "${BL}=====================================================================${CL}"
    echo -e "${BOLD}   🚀 Proxmox VE Auto-Update Suite – Interactive Installer${CL}"
    echo -e "${BL}=====================================================================${CL}"
    echo ""
}

if [[ $EUID -ne 0 ]]; then
    msg_err "This script must be run as root on the Proxmox host."
    exit 1
fi

header

# ---------------------------------------------------------------------------
# 1. Download scripts
# ---------------------------------------------------------------------------
msg_info "Creating installation directory ${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}"
msg_ok "Directory ready"

SCRIPTS=(
    "update-host.sh"
    "update-lxcs.sh"
    "update-apps.sh"
    "update-vms.sh"
    "run-all-updates.sh"
)

for script in "${SCRIPTS[@]}"; do
    msg_info "Downloading ${script}"
    curl -fsSL "${REPO_RAW}/scripts/${script}?nocache=$(date +%s)" -o "${INSTALL_DIR}/${script}"
    chmod +x "${INSTALL_DIR}/${script}"
    msg_ok "${script} installed"
done

echo ""
echo -e "${BL}---------------------------------------------------------------------${CL}"
echo -e "${BOLD}   📦 Detected LXC Containers on this Host${CL}"
echo -e "${BL}---------------------------------------------------------------------${CL}"

CTIDS=$(pct list 2>/dev/null | awk 'NR>1 {print $1}')
if [[ -z "${CTIDS}" ]]; then
    msg_warn "No LXC containers found."
else
    printf " %-6s | %-10s | %-22s | %-25s\n" "CTID" "Status" "Hostname" "Detected Services/Apps"
    echo "--------+------------+------------------------+--------------------------"
    for ctid in ${CTIDS}; do
        status=$(pct status "$ctid" 2>/dev/null | awk '{print $2}')
        hostname=$(pct config "$ctid" 2>/dev/null | awk '/^hostname:/ {print $2}')
        apps=""
        if [[ "$status" == "running" ]]; then
            detected=$(pct exec "$ctid" -- /bin/sh -c '
                found=""
                command -v docker >/dev/null 2>&1 && found="${found}Docker "
                [ -d /srv/homeassistant ] || pgrep -f "homeassistant" >/dev/null 2>&1 && found="${found}HomeAssistant "
                [ -f /var/www/nextcloud/occ ] || [ -f /var/www/html/nextcloud/occ ] && found="${found}Nextcloud "
                systemctl is-active pihole-FTL >/dev/null 2>&1 && found="${found}Pi-hole "
                echo "$found"
            ' 2>/dev/null || true)
            apps="${detected:-Standard OS}"
        else
            apps="(stopped)"
        fi
        printf " %-6s | %-10s | %-22s | %-25s\n" "$ctid" "$status" "${hostname:-unknown}" "$apps"
    done
fi

echo ""
read -rp "Which LXC CTIDs should be EXCLUDED from auto-updates? (space-separated, Enter = none): " EXCLUDED_CTIDS

echo ""
echo -e "${BL}---------------------------------------------------------------------${CL}"
echo -e "${BOLD}   🖥️  Detected Virtual Machines (VMs) on this Host${CL}"
echo -e "${BL}---------------------------------------------------------------------${CL}"

VMIDS=$(qm list 2>/dev/null | awk 'NR>1 {print $1}')
ALL_VMIDS_ARRAY=()
if [[ -z "${VMIDS}" ]]; then
    msg_warn "No VMs found."
else
    printf " %-6s | %-10s | %-22s | %-25s\n" "VMID" "Status" "Name" "QEMU Guest Agent (QGA)"
    echo "--------+------------+------------------------+--------------------------"
    for vmid in ${VMIDS}; do
        ALL_VMIDS_ARRAY+=("$vmid")
        status=$(qm status "$vmid" 2>/dev/null | awk '{print $2}')
        name=$(qm config "$vmid" 2>/dev/null | awk '/^name:/ {print $2}')
        agent_cfg=$(qm config "$vmid" 2>/dev/null | grep -E "^agent:" || true)
        if [[ "$status" != "running" ]]; then
            qga_state="VM stopped"
        elif [[ -z "$agent_cfg" \vert{}\vert{} "$agent_cfg" == *"0"* ]]; then
            qga_state="Disabled in Proxmox"
        elif qm agent "$vmid" ping >/dev/null 2>&1; then
            qga_state="Active & reachable"
        else
            qga_state="Unreachable / missing"
        fi
        printf " %-6s | %-10s | %-22s | %-25s\n" "$vmid" "$status" "${name:-unknown}" "$qga_state"
    done
fi

echo ""
read -rp "Which VMIDs should be ACTIVELY updated via auto-update? (space-separated, e.g., 106, Enter = none): " INCLUDED_VMIDS

# Calculate EXCLUDED_VMIDS from all VMs minus INCLUDED_VMIDS
EXCLUDED_VMIDS=""
for vmid in "${ALL_VMIDS_ARRAY[@]:-}"; do
    [[ -z "$vmid" ]] && continue
    keep=0
    for inc in $INCLUDED_VMIDS; do
        if [[ "$vmid" == "$inc" ]]; then
            keep=1
            break
        fi
    done
    if [[ $keep -eq 0 ]]; then
        EXCLUDED_VMIDS="${EXCLUDED_VMIDS}${vmid}"
    fi
done
EXCLUDED_VMIDS=$(echo "${EXCLUDED_VMIDS}" | xargs)

# ---------------------------------------------------------------------------
# 2. Configure & verify selected VMs
# ---------------------------------------------------------------------------
if [[ -n "${INCLUDED_VMIDS}" ]]; then
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   🔧 Configuration & Verification of Selected VMs${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"

    # Base64 payload for the local guest update script (/usr/local/bin/pve-vm-update.sh)
    GUEST_SCRIPT_B64=$(cat <<'GScript' | base64 -w 0
#!/usr/bin/env bash
exec </dev/null >/dev/null 2>&1
rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log
systemctl reset-failed pve-autoupdate.service 2>/dev/null || true
systemd-run --no-block --unit=pve-autoupdate /bin/bash -c '
    if grep -qiE "cachyos|arch" /etc/os-release 2>/dev/null; then
        echo "Detected: CachyOS / Arch Linux" >/tmp/pve-vm-update.log 2>&1
        pacman -Syu --noconfirm >>/tmp/pve-vm-update.log 2>&1
        echo $? > /tmp/pve-vm-update.rc
    elif grep -qiE "debian|ubuntu" /etc/os-release 2>/dev/null; then
        echo "Detected: Debian / Ubuntu" >/tmp/pve-vm-update.log 2>&1
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq >>/tmp/pve-vm-update.log 2>&1 && \
        apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" dist-upgrade -y -qq >>/tmp/pve-vm-update.log 2>&1 && \
        apt-get autoremove -y -qq >>/tmp/pve-vm-update.log 2>&1
        echo $? > /tmp/pve-vm-update.rc
    elif grep -qiE "fedora|rhel|rocky|almalinux" /etc/os-release 2>/dev/null; then
        echo "Detected: Fedora / RHEL" >/tmp/pve-vm-update.log 2>&1
        dnf upgrade -y -q >>/tmp/pve-vm-update.log 2>&1
        echo $? > /tmp/pve-vm-update.rc
    else
        echo "Unsupported OS in VM – skipping." >/tmp/pve-vm-update.log 2>&1
        echo 0 > /tmp/pve-vm-update.rc
    fi
'
exit 0
GScript
)

    for vmid in ${INCLUDED_VMIDS}; do
        echo ""
        msg_info "Checking configuration for VM ${vmid}"

        # 2a. Check & enable Proxmox VM option agent: 1
        agent_cfg=$(qm config "$vmid" 2>/dev/null | grep -E "^agent:" || true)
        need_reboot=0
        if [[ -z "$agent_cfg" \vert{}\vert{} "$agent_cfg" == *"0"* ]]; then
            msg_warn "QEMU Guest Agent is disabled in Proxmox for VM ${vmid}. Enabling agent=1"
            qm set "$vmid" --agent 1 >/dev/null
            msg_ok "Proxmox option 'agent: 1' enabled (VM reboot required)"
            need_reboot=1
        else
            msg_ok "Proxmox option 'agent: 1' is active"
        fi

        status=$(qm status "$vmid" 2>/dev/null | awk '{print $2}')
        if [[ "$status" != "running" ]]; then
            msg_info "Starting VM ${vmid} to perform guest setup"
            qm start "$vmid" >/dev/null
            need_reboot=0
        elif [[ $need_reboot -eq 1 ]]; then
            msg_info "Restarting VM ${vmid} to apply hardware change (QGA)"
            qm stop "$vmid" >/dev/null && qm start "$vmid" >/dev/null
        fi

        # 2b. Wait for QGA ping
