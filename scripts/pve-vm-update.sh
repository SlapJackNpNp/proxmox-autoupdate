#!/usr/bin/env bash
# PVE-VM-UPDATE-VERSION: 2
set -uo pipefail

if [ "${1:-}" != "--worker" ]; then
    CLEANUP="${1:-true}"
    AUR_USER="${2:-}"
    AUR_HELPER="${3:-}"

    exec </dev/null >/dev/null 2>&1
    rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log
    systemctl reset-failed pve-autoupdate.service 2>/dev/null || true

    systemd-run --no-block --unit=pve-autoupdate -p PrivateTmp=no \
        /usr/local/bin/pve-vm-update.sh --worker "${CLEANUP}" "${AUR_USER}" "${AUR_HELPER}"
    exit $?
fi

LOG="/tmp/pve-vm-update.log"
RC_FILE="/tmp/pve-vm-update.rc"
CLEANUP="${2:-true}"
AUR_USER="${3:-}"
AUR_HELPER="${4:-}"

cleanup_common() {
    if command -v journalctl >/dev/null 2>&1; then
        journalctl --vacuum-time=7d >>"${LOG}" 2>&1 || true
    fi
    if command -v docker >/dev/null 2>&1; then
        docker image prune -af >>"${LOG}" 2>&1 || true
        docker builder prune -af >>"${LOG}" 2>&1 || true
    fi
}

resolve_helper() {
    if [ -n "${AUR_HELPER}" ] && command -v "${AUR_HELPER}" >/dev/null 2>&1; then
        printf "%s\n" "${AUR_HELPER}"
        return 0
    fi
    if command -v paru >/dev/null 2>&1; then
        printf "paru\n"
        return 0
    fi
    if command -v yay >/dev/null 2>&1; then
        printf "yay\n"
        return 0
    fi
    printf "\n"
}

if grep -qiE "^ID=(cachyos|arch|endeavouros|garuda|manjaro)" /etc/os-release 2>/dev/null || \
   grep -qiE "^ID_LIKE=.*arch" /etc/os-release 2>/dev/null; then
    echo "Erkannt: Arch-basiertes System (CachyOS / Arch / Derivat)" >"${LOG}" 2>&1
    pacman -Syu --noconfirm >>"${LOG}" 2>&1
    rc=$?

    HELPER=$(resolve_helper)
    if [ -n "${HELPER}" ]; then
        if [ -n "${AUR_USER}" ] && id "${AUR_USER}" >/dev/null 2>&1; then
            AUR_HOME=$(getent passwd "${AUR_USER}" | cut -d: -f6)
            echo "--- AUR-Updates via ${HELPER} (Benutzer: ${AUR_USER}) ---" >>"${LOG}" 2>&1
            runuser -u "${AUR_USER}" -- env HOME="${AUR_HOME}" "${HELPER}" -Sua --noconfirm >>"${LOG}" 2>&1
            aur_rc=$?
            if [ ${aur_rc} -ne 0 ]; then
                echo "ERROR: AUR Updates fehlgeschlagen (Helper=${HELPER}, User=${AUR_USER}, rc=${aur_rc}). Bitte pruefen ob '${AUR_USER}' passwortloses sudo fuer pacman/${HELPER} hat und AUR-Pakete gueltig sind." >>"${LOG}" 2>&1
                if [ ${rc} -eq 0 ]; then
                    rc=${aur_rc}
                fi
            fi
        else
            echo "ERROR: AUR Updates fehlgeschlagen, da AUR User fehlt. Bitte install Skript neu installieren und User anlegen." >>"${LOG}" 2>&1
            if [ ${rc} -eq 0 ]; then
                rc=1
            fi
        fi
    fi

    if [ "${CLEANUP}" = "true" ]; then
        echo "--- Cache-Bereinigung ---" >>"${LOG}" 2>&1
        if command -v paccache >/dev/null 2>&1; then
            paccache -rk1 >>"${LOG}" 2>&1 || true
        fi
        pacman -Sc --noconfirm >>"${LOG}" 2>&1 || true
        if [ -n "${HELPER}" ] && [ -n "${AUR_USER}" ] && id "${AUR_USER}" >/dev/null 2>&1; then
            AUR_HOME=$(getent passwd "${AUR_USER}" | cut -d: -f6)
            runuser -u "${AUR_USER}" -- env HOME="${AUR_HOME}" "${HELPER}" -Scc --noconfirm >>"${LOG}" 2>&1 || true
        fi
        cleanup_common
    fi

    printf "%s\n" "${rc}" >"${RC_FILE}"

elif grep -qiE "debian|ubuntu" /etc/os-release 2>/dev/null; then
    echo "Erkannt: Debian / Ubuntu" >"${LOG}" 2>&1
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq >>"${LOG}" 2>&1 && \
    apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" dist-upgrade -y -qq >>"${LOG}" 2>&1
    rc=$?
    if [ ${rc} -eq 0 ] && [ "${CLEANUP}" = "true" ]; then
        apt-get autoremove --purge -y -qq >>"${LOG}" 2>&1 || true
        apt-get autoclean -y -qq >>"${LOG}" 2>&1 || true
        apt-get clean >>"${LOG}" 2>&1 || true
        cleanup_common
    fi
    printf "%s\n" "${rc}" >"${RC_FILE}"

elif grep -qiE "fedora|rhel|rocky|almalinux" /etc/os-release 2>/dev/null; then
    echo "Erkannt: Fedora / RHEL" >"${LOG}" 2>&1
    dnf upgrade -y -q >>"${LOG}" 2>&1
    rc=$?
    if [ ${rc} -eq 0 ] && [ "${CLEANUP}" = "true" ]; then
        dnf autoremove -y -q >>"${LOG}" 2>&1 || true
        dnf clean all -y -q >>"${LOG}" 2>&1 || true
        cleanup_common
    fi
    printf "%s\n" "${rc}" >"${RC_FILE}"

else
    echo "Nicht unterstütztes Gast-OS – übersprungen." >"${LOG}" 2>&1
    printf "0\n" >"${RC_FILE}"
fi
