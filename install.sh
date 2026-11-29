#!/usr/bin/env bash
set -euo pipefail

REPO_RAW="https://raw.githubusercontent.com/SlapJackNpNp/proxmox-autoupdate/main"
INSTALL_DIR="/opt/proxmox-autoupdate"
CONFIG_FILE="${INSTALL_DIR}/config.env"
CRON_FILE="/etc/cron.d/proxmox-autoupdate"
LOG_FILE="/var/log/proxmox-autoupdate.log"

# Farben & Formatierung (Community-Scripts Stil)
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

header() {
    clear 2>/dev/null || true
    echo -e "${BL}=====================================================================${CL}"
    echo -e "${BOLD}   🚀 Proxmox VE Auto-Update Suite – Interaktiver Installer${CL}"
    echo -e "${BL}=====================================================================${CL}"
    echo ""
}

if [[ $EUID -ne 0 ]]; then
    msg_err "Dieses Skript muss als root auf dem Proxmox-Host ausgeführt werden."
    exit 1
fi

header

# ---------------------------------------------------------------------------
# 1. Skripte herunterladen
# ---------------------------------------------------------------------------
msg_info "Erstelle Installationsverzeichnis ${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}"
msg_ok "Verzeichnis bereit"

SCRIPTS=(
    "update-host.sh"
    "update-lxcs.sh"
    "update-apps.sh"
    "update-vms.sh"
    "run-all-updates.sh"
)

for script in "${SCRIPTS[@]}"; do
    msg_info "Lade ${script} herunter"
    curl -fsSL "${REPO_RAW}/scripts/${script}?nocache=$(date +%s)" -o "${INSTALL_DIR}/${script}"
    chmod +x "${INSTALL_DIR}/${script}"
    msg_ok "${script} installiert"
done

echo ""
echo -e "${BL}---------------------------------------------------------------------${CL}"
echo -e "${BOLD}   📦 Erkannte LXC-Container auf diesem Host${CL}"
echo -e "${BL}---------------------------------------------------------------------${CL}"

CTIDS=$(pct list 2>/dev/null | awk 'NR>1 {print $1}')
if [[ -z "${CTIDS}" ]]; then
    msg_warn "Keine LXC-Container gefunden."
else
    printf " %-6s | %-10s | %-22s | %-25s\n" "CTID" "Status" "Hostname" "Erkannte Dienste/Apps"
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
            apps="${detected:-Standard-OS}"
        else
            apps="(gestoppt)"
        fi
        printf " %-6s | %-10s | %-22s | %-25s\n" "$ctid" "$status" "${hostname:-unbekannt}" "$apps"
    done
fi

echo ""
read -rp "Welche LXC-CTIDs sollen vom Auto-Update AUSGESCHLOSSEN werden? (Leerzeichen-getrennt, Enter = keine): " EXCLUDED_CTIDS

echo ""
echo -e "${BL}---------------------------------------------------------------------${CL}"
echo -e "${BOLD}   🖥️  Erkannte Virtuelle Maschinen (VMs) auf diesem Host${CL}"
echo -e "${BL}---------------------------------------------------------------------${CL}"

VMIDS=$(qm list 2>/dev/null | awk 'NR>1 {print $1}')
ALL_VMIDS_ARRAY=()
if [[ -z "${VMIDS}" ]]; then
    msg_warn "Keine VMs gefunden."
else
    printf " %-6s | %-10s | %-22s | %-25s\n" "VMID" "Status" "Name" "QEMU Guest Agent (QGA)"
    echo "--------+------------+------------------------+--------------------------"
    for vmid in ${VMIDS}; do
        ALL_VMIDS_ARRAY+=("$vmid")
        status=$(qm status "$vmid" 2>/dev/null | awk '{print $2}')
        name=$(qm config "$vmid" 2>/dev/null | awk '/^name:/ {print $2}')
        agent_cfg=$(qm config "$vmid" 2>/dev/null | grep -E "^agent:" || true)
        if [[ "$status" != "running" ]]; then
            qga_state="VM gestoppt"
        elif [[ -z "$agent_cfg" || "$agent_cfg" == *"0"* ]]; then
            qga_state="In Proxmox deaktiviert"
        elif qm agent "$vmid" ping >/dev/null 2>&1; then
            qga_state="Aktiv & erreichbar"
        else
            qga_state="Nicht erreichbar / fehlt"
        fi
        printf " %-6s | %-10s | %-22s | %-25s\n" "$vmid" "$status" "${name:-unbekannt}" "$qga_state"
    done
fi

echo ""
read -rp "Welche VMIDs sollen AKTIV über das Auto-Update aktualisiert werden? (Leerzeichen-getrennt, z.B. 106, Enter = keine): " INCLUDED_VMIDS

# Berechne EXCLUDED_VMIDS aus allen VMs minus INCLUDED_VMIDS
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
        EXCLUDED_VMIDS="${EXCLUDED_VMIDS} ${vmid}"
    fi
done
EXCLUDED_VMIDS=$(echo "${EXCLUDED_VMIDS}" | xargs)

# ---------------------------------------------------------------------------
# 2. Ausgewählte VMs prüfen, einrichten und testen
# ---------------------------------------------------------------------------
if [[ -n "${INCLUDED_VMIDS}" ]]; then
    echo ""
    echo -e "${BL}---------------------------------------------------------------------${CL}"
    echo -e "${BOLD}   🔧 Einrichtung & Verifikation der ausgewählten VMs${CL}"
    echo -e "${BL}---------------------------------------------------------------------${CL}"

    # Base64-Payload für das lokale Gast-Update-Skript (/usr/local/bin/pve-vm-update.sh)
    GUEST_SCRIPT_B64=$(cat <<'GScript' | base64 -w 0
#!/usr/bin/env bash
exec </dev/null >/dev/null 2>&1
rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log
systemctl reset-failed pve-autoupdate.service 2>/dev/null || true
systemd-run --no-block --unit=pve-autoupdate /bin/bash -c '
    if grep -qiE "cachyos|arch" /etc/os-release 2>/dev/null; then
        echo "Erkannt: CachyOS / Arch Linux" >/tmp/pve-vm-update.log 2>&1
        pacman -Syu --noconfirm >>/tmp/pve-vm-update.log 2>&1
        echo $? > /tmp/pve-vm-update.rc
    elif grep -qiE "debian|ubuntu" /etc/os-release 2>/dev/null; then
        echo "Erkannt: Debian / Ubuntu" >/tmp/pve-vm-update.log 2>&1
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq >>/tmp/pve-vm-update.log 2>&1 && \
        apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" dist-upgrade -y -qq >>/tmp/pve-vm-update.log 2>&1 && \
        apt-get autoremove -y -qq >>/tmp/pve-vm-update.log 2>&1
        echo $? > /tmp/pve-vm-update.rc
    elif grep -qiE "fedora|rhel|rocky|almalinux" /etc/os-release 2>/dev/null; then
        echo "Erkannt: Fedora / RHEL" >/tmp/pve-vm-update.log 2>&1
        dnf upgrade -y -q >>/tmp/pve-vm-update.log 2>&1
        echo $? > /tmp/pve-vm-update.rc
    else
        echo "Unbekanntes OS in VM – überspringe." >/tmp/pve-vm-update.log 2>&1
        echo 0 > /tmp/pve-vm-update.rc
    fi
'
exit 0
GScript
)

    for vmid in ${INCLUDED_VMIDS}; do
        echo ""
        msg_info "Prüfe Konfiguration für VM ${vmid}"

        # 2a. Proxmox VM-Option agent: 1 prüfen & aktivieren
        agent_cfg=$(qm config "$vmid" 2>/dev/null | grep -E "^agent:" || true)
        need_reboot=0
        if [[ -z "$agent_cfg" || "$agent_cfg" == *"0"* ]]; then
            msg_warn "QEMU Guest Agent ist in Proxmox für VM ${vmid} nicht aktiviert. Aktiviere agent=1"
            qm set "$vmid" --agent 1 >/dev/null
            msg_ok "Proxmox-Option 'agent: 1' gesetzt (Neustart der VM erforderlich)"
            need_reboot=1
        else
            msg_ok "Proxmox-Option 'agent: 1' ist aktiv"
        fi

        status=$(qm status "$vmid" 2>/dev/null | awk '{print $2}')
        if [[ "$status" != "running" ]]; then
            msg_info "Starte VM ${vmid}, um Gast-Einrichtung durchzuführen"
            qm start "$vmid" >/dev/null
            need_reboot=0
        elif [[ $need_reboot -eq 1 ]]; then
            msg_info "Starte VM ${vmid} neu, damit Hardware-Änderung (QGA) greift"
            qm stop "$vmid" >/dev/null && qm start "$vmid" >/dev/null
        fi

        # 2b. Auf QGA-Ping warten
        msg_info "Warte auf QEMU Guest Agent in VM ${vmid} (max. 45s)"
        qga_ready=0
        for _ in $(seq 1 15); do
            if qm agent "$vmid" ping >/dev/null 2>&1; then
                qga_ready=1
                break
            fi
            sleep 3
        done

        if [[ $qga_ready -eq 0 ]]; then
            msg_err "QGA in VM ${vmid} antwortet nicht. Bitte installiere 'qemu-guest-agent' manuell im Gast-OS (z.B. 'sudo pacman -S qemu-guest-agent' oder 'sudo apt install qemu-guest-agent')."
            continue
        fi
        msg_ok "QEMU Guest Agent in VM ${vmid} ist erreichbar"

        # 2c. Systemd-Override (Restart=always) & lokales Update-Skript in VM injizieren
        msg_info "Installiere lokales Update-Skript & Systemd-Autostart in VM ${vmid}"
        if qm guest exec "$vmid" -- /bin/bash -c "
            mkdir -p /etc/systemd/system/qemu-guest-agent.service.d
            printf '[Service]\nRestart=always\nRestartSec=2\n\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/qemu-guest-agent.service.d/override.conf
            systemctl daemon-reload
            systemctl enable qemu-guest-agent >/dev/null 2>&1 || true
            echo '${GUEST_SCRIPT_B64}' | base64 -d > /usr/local/bin/pve-vm-update.sh
            chmod +x /usr/local/bin/pve-vm-update.sh
        " >/dev/null 2>&1; then
            msg_ok "Lokales Update-Skript (/usr/local/bin/pve-vm-update.sh) in VM ${vmid} eingerichtet"
        else
            msg_err "Fehler beim Schreiben der Dateien in VM ${vmid}"
            continue
        fi

        # 2d. Test mit sauberem VM-Neustart & QGA-Re-Check
        read -rp "Soll VM ${vmid} jetzt zum Verifizieren der QGA-Verbindung einmal neu gestartet und getestet werden? [J/n]: " DO_VM_TEST
        if [[ "${DO_VM_TEST:-J}" =~ ^[JjYy]$ ]]; then
            msg_info "Starte VM ${vmid} für Verifikationstest neu"
            qm stop "$vmid" >/dev/null && qm start "$vmid" >/dev/null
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
                msg_ok "Verifikation erfolgreich: VM ${vmid} ist nach Neustart per QGA erreichbar und bereit!"
            else
                msg_err "Verifikation fehlgeschlagen: VM ${vmid} antwortete nach Neustart nicht rechtzeitig."
            fi
        fi
    done
fi

# ---------------------------------------------------------------------------
# 3. Konfiguration speichern & Cronjob einrichten
# ---------------------------------------------------------------------------
echo ""
msg_info "Schreibe Konfiguration nach ${CONFIG_FILE}"
cat <<EOF > "${CONFIG_FILE}"
# Proxmox Auto-Update Konfiguration
# Generiert am $(date '+%Y-%m-%d %H:%M:%S')

# Ausgeschlossene LXC-Container-IDs (Leerzeichen-getrennt)
EXCLUDED_CTIDS="${EXCLUDED_CTIDS}"

# Ausgeschlossene VM-IDs (Leerzeichen-getrennt)
EXCLUDED_VMIDS="${EXCLUDED_VMIDS}"

# Aktiv verwaltete VM-IDs (zur Dokumentation)
INCLUDED_VMIDS="${INCLUDED_VMIDS}"
EOF
msg_ok "Konfiguration gespeichert (EXCLUDED_CTIDS='${EXCLUDED_CTIDS}', EXCLUDED_VMIDS='${EXCLUDED_VMIDS}')"

read -rp "Soll der automatische Cronjob (jeden Sonntag um 03:00 Uhr) aktiviert werden? [J/n]: " ENABLE_CRON
if [[ "${ENABLE_CRON:-J}" =~ ^[JjYy]$ ]]; then
    cat <<EOF > "${CRON_FILE}"
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 3 * * 0 root ${INSTALL_DIR}/run-all-updates.sh >> ${LOG_FILE} 2>&1
EOF
    chmod 644 "${CRON_FILE}"
    msg_ok "Cronjob eingerichtet (${CRON_FILE})"
else
    rm -f "${CRON_FILE}"
    msg_warn "Cronjob wurde nicht aktiviert."
fi

echo ""
echo -e "${BL}=====================================================================${CL}"
echo -e "${GN}${BOLD}   ✔️ Installation & Einrichtung erfolgreich abgeschlossen!${CL}"
echo -e "${BL}=====================================================================${CL}"
echo -e " • Installationspfad : ${BOLD}${INSTALL_DIR}${CL}"
echo -e " • Konfiguration     : ${BOLD}${CONFIG_FILE}${CL}"
echo -e " • Logdatei          : ${BOLD}${LOG_FILE}${CL}"
echo -e " • Manueller Start   : ${BOLD}${INSTALL_DIR}/run-all-updates.sh${CL}"
echo ""

# ---------------------------------------------------------------------------
# 4. Abfrage: Gesamtes System-Update jetzt ausführen?
# ---------------------------------------------------------------------------
read -rp "Möchtest du jetzt sofort ein vollständiges Update des gesamten Systems starten? [j/N]: " RUN_NOW
if [[ "${RUN_NOW:-N}" =~ ^[JjYy]$ ]]; then
    echo ""
    msg_info "Starte vollständiges System-Update (Proxmox Host, LXCs, Apps & ausgewählte VMs)"
    "${INSTALL_DIR}/run-all-updates.sh"
    msg_ok "Gesamtes System-Update abgeschlossen!"
else
    msg_info "Alles bereit. Du kannst das Update jederzeit über '${INSTALL_DIR}/run-all-updates.sh' starten."
fi
