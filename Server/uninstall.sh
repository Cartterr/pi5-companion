#!/bin/bash
# Takes the Pi companion off again and leaves everything else as it was. The history stays, --purge removes that too.
set -uo pipefail
export PATH=/usr/sbin:/usr/bin LC_ALL=C.UTF-8

gone() {
    for path in "$@"; do
        if [ -e "$path" ] || [ -L "$path" ]; then rm -rf "$path" && echo "removed   $path"; fi
    done
}

main() {
    [ "$(id -u)" = 0 ] || { echo "Run this with sudo." >&2; exit 1; }
    [ "$*" = "" ] || [ "$*" = --purge ] || { echo "Usage: uninstall.sh [--purge]" >&2; exit 2; }
    systemctl disable --now pi5-companion-web.service pi5-companion-sampler.service pi5-companion-helper.service
    [ ! -x /usr/bin/labwc ] || systemctl --user --machine="$(id -nu 1000)@.host" stop pi5-companion-identify.service pi5-companion-glance.service
    gone /etc/systemd/system/pi5-companion-{web,sampler,helper}.service /etc/systemd/user/pi5-companion-{identify,glance}.service \
        /etc/tmpfiles.d/pi5-companion.conf /etc/sysusers.d/pi5-companion.conf /usr/local/sbin/pi5-companion /usr/local/lib/pi5-companion \
        /etc/pi5-companion /var/lib/pi5-companion-helper /run/pi5-companion /run/user/1000/pi5-companion
    [ ! -d /etc/sysusers.d ] || rmdir --ignore-fail-on-non-empty /etc/sysusers.d
    systemctl daemon-reload
    [ ! -x /usr/bin/labwc ] || systemctl --user --machine="$(id -nu 1000)@.host" daemon-reload
    systemctl reset-failed 'pi5-companion-*' 2> /dev/null
    if [ "$*" = --purge ]; then
        gone /var/lib/pi5-companion /var/backups/pi5-companion
        for account in pi5c-read pi5c-web; do
            if id $account > /dev/null 2>&1; then userdel $account && echo "removed   account $account"; fi
        done
    else
        echo "kept      /var/lib/pi5-companion with the history, and the locked accounts pi5c-read and pi5c-web that own it"
        [ ! -d /var/backups/pi5-companion ] || echo "kept      /var/backups/pi5-companion with the versions that were replaced"
    fi
    echo "Every phone was forgotten. Tailscale Serve was not touched, close port 8446 there yourself."
    exit
}

main "$@"
