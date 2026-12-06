#!/usr/bin/env bash
set -uo pipefail

exec </dev/null >/dev/null 2>&1
rm -f /tmp/pve-vm-update.rc /tmp/pve-vm-update.log
systemctl reset-failed pve-autoupdate.service 2>/dev/null || true

AUR_USER=""
CLEAN_CACHE="true"
KEEP_VERSIONS="2"
CONF_FILE="/etc/pve-vm-update.conf"

if [[ -f "${CONF_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${CONF_FILE}"
fi

[[ "${CLEAN_CACHE}" == "true" || "${CLEAN_CACHE}" == "false" ]] || CLEAN_CACHE="true"
[[ "${KEEP_VERSIONS}" =~ ^[0-9]+$ ]] || KEEP_VERSIONS="2"

systemd-run --no-block --unit=pve-autoupdate -p PrivateTmp=no /bin/bash -c '
    set -uo pipefail
    LOG_FILE="/tmp/pve-vm-update.log"
    RC_FILE="/tmp/pve-vm-update.rc"
    AUR_USER="'"${AUR_USER}"'"
    CLEAN_CACHE="'"${CLEAN_CACHE}"'"
    KEEP_VERSIONS="'"${KEEP_VERSIONS}"'"

    echo "Erkannt: CachyOS / Arch Linux" > "${LOG_FILE}" 2>&1
    echo "Config: AUR_USER=${AUR_USER:-<none>}, CLEAN_CACHE=${CLEAN_CACHE}, KEEP_VERSIONS=${KEEP_VERSIONS}" >> "${LOG_FILE}"

    pacman -Syu --noconfirm >> "${LOG_FILE}" 2>&1
    rc=$?

    if [[ -n "${AUR_USER}" ]] && command -v paru >/dev/null 2>&1; then
        if id "${AUR_USER}" >/dev/null 2>&1; then
            USER_HOME=$(getent passwd "${AUR_USER}" | cut -d: -f6)
            echo "--- AUR-Updates via paru (${AUR_USER}) ---" >> "${LOG_FILE}"
            runuser -u "${AUR_USER}" -- env HOME="${USER_HOME}" paru -Sua --noconfirm >> "${LOG_FILE}" 2>&1
            aur_rc=$?
            if [[ ${aur_rc} -ne 0 && ${rc} -eq 0 ]]; then
                rc=${aur_rc}
            fi
        else
            echo "FEHLER: AUR_USER '\''${AUR_USER}'\'' existiert nicht." >> "${LOG_FILE}"
            [[ ${rc} -eq 0 ]] && rc=1
        fi
    fi

    if [[ "${CLEAN_CACHE}" == "true" ]]; then
        echo "--- Cache-Bereinigung ---" >> "${LOG_FILE}"
        if command -v paccache >/dev/null 2>&1; then
            paccache -rk"${KEEP_VERSIONS}" >> "${LOG_FILE}" 2>&1 || true
        fi
        pacman -Sc --noconfirm >> "${LOG_FILE}" 2>&1 || true
        if [[ -n "${AUR_USER}" ]] && command -v paru >/dev/null 2>&1 && id "${AUR_USER}" >/dev/null 2>&1; then
            USER_HOME=$(getent passwd "${AUR_USER}" | cut -d: -f6)
            runuser -u "${AUR_USER}" -- env HOME="${USER_HOME}" paru -Scc --noconfirm >> "${LOG_FILE}" 2>&1 || true
        fi
    fi

    printf "%s\n" "${rc}" > "${RC_FILE}"
'
exit 0
