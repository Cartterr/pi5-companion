#!/bin/bash
# Installs the Pi companion, or brings it up to date. Run as root on the Pi from an unpacked copy of this folder.
# It touches nothing of the X1202 and nothing of Tailscale. uninstall.sh takes everything off again.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin LC_ALL=C.UTF-8
umask 022
cd "$(dirname "$(readlink -f "$0")")"
LIB=/usr/local/lib/pi5-companion
OWN=($LIB /etc/{sysusers,tmpfiles}.d/pi5-companion.conf /etc/systemd/system/pi5-companion-{helper,sampler,web}.service /etc/systemd/user/pi5-companion-{identify,glance}.service)
SERVICES="pi5-companion-helper.service pi5-companion-sampler.service pi5-companion-web.service"
BACKUP=/var/backups/pi5-companion/$(date +%Y%m%d-%H%M%S)
undo='' changed=''
desktop=''; [ ! -x /usr/bin/labwc ] || desktop=yes  # the system on the microSD card has none

stop() { echo "$*" >&2; exit 1; }

# mode, source, target
put() {
    local said
    said=$(install -C -D -v -m "$1" -o root -g root "$2" "$3")
    [ -z "$said" ] || { changed=yes; echo "wrote     $3"; }
}

reload() {
    systemctl daemon-reload
    [ -n "$desktop" ] || return 0
    systemctl --user --machine="$person@.host" daemon-reload || echo "WARNING   $person's own service manager did not answer. The desktop commands need it."
}

# When this script fails or is cut off, the version that was there before goes back.
back() {
    [ -n "$undo" ] || return 0
    trap '' HUP INT TERM PIPE
    set +e
    for path in "${OWN[@]}"; do
        rm -rf "$path"
        [ ! -e "$BACKUP$path" ] || cp -a "$BACKUP$path" "$path"
    done
    reload
    systemctl restart $SERVICES
    echo "The version from before is in its place again and was started. The phones and the history were not touched." >&2
}
trap back EXIT
trap 'exit 1' HUP INT TERM PIPE

[ "$(id -u)" = 0 ] || stop "Run this with sudo."
grep -aq 'Raspberry Pi 5' /proc/device-tree/model || stop "This is not a Raspberry Pi 5."
person=$(id -nu 1000) || stop "The account with the number 1000 is missing."
# The address the phone calls. The web service answers to no other name.
host=${PI5C_HOST:-$(tailscale status --json | /usr/bin/python3 -I -c 'import json, sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip(".") + ":8446")')} || host=''
[[ "$host" =~ ^[A-Za-z0-9.-]+\.ts\.net:[0-9]+$ ]] || stop "Tailscale does not say the name of this Pi. Start it, or set PI5C_HOST=name.your-tailnet.ts.net:8446"
[ -f /usr/local/lib/x1202/power.py ] || stop "The X1202 software (/usr/local/lib/x1202/power.py) is missing."
/usr/bin/python3 -I -c 'import cryptography, gpiod, smbus2, sqlite3' || stop "Install python3-cryptography, python3-libgpiod and python3-smbus2 first."
for group in i2c gpio video; do getent group $group > /dev/null || stop "The group $group is missing."; done
systemctl is-active -q pi5-companion-web.service || [ -z "$(ss -Hltn 'sport = :8095')" ] || stop "Another program listens on port 8095."
for folder in /usr/local /usr/local/lib /usr/local/sbin; do
    [ "$(stat -c %u $folder)" = 0 ] || echo "WARNING   $folder belongs to account $(stat -c %u $folder), who could replace programs that run as root. Better: chown root:root $folder"
done

# Built first, by whoever owns this copy, so a failure changes nothing on the Pi.
if [ -n "$desktop" ] && [ -f desktop/Makefile ]; then
    owner=$(stat -c %U desktop)
    [ "$owner" != UNKNOWN ] || owner=root
    runuser -u "$owner" -- make -s -C desktop build/identify
fi

if [ -e $LIB/web.py ]; then
    mkdir -p "$BACKUP"
    for path in "${OWN[@]}"; do [ ! -e "$path" ] || cp -a --parents "$path" "$BACKUP"; done
    undo=yes
fi

if [ -z "$desktop" ]; then
    echo "This system has no desktop, so there are no ripples on a screen, no glance and no meter."
elif [ -f desktop/Makefile ]; then
    put 755 desktop/build/identify $LIB/identify
    put 755 desktop/glance.sh $LIB/glance.sh
else
    echo "WARNING   desktop is not in this copy, so the ripples on the screen and the glance will not work."
fi
for file in common cells devices sampler helper web; do put 644 lib/$file.py $LIB/$file.py; done
put 755 lib/cli.py $LIB/cli.py
[ "$(cat $LIB/host 2> /dev/null)" = "$host" ] || { echo "$host" > $LIB/host; changed=yes; echo "wrote     $LIB/host"; }
put 755 uninstall.sh $LIB/uninstall.sh
ln -sfn ../lib/pi5-companion/cli.py /usr/local/sbin/pi5-companion

put 644 units/pi5-companion.sysusers /etc/sysusers.d/pi5-companion.conf
put 644 units/pi5-companion.tmpfiles /etc/tmpfiles.d/pi5-companion.conf
for unit in $SERVICES; do put 644 "units/$unit" "/etc/systemd/system/$unit"; done
[ -z "$desktop" ] || for unit in identify glance; do put 644 "units/pi5-companion-$unit.service" "/etc/systemd/user/pi5-companion-$unit.service"; done
systemd-sysusers /etc/sysusers.d/pi5-companion.conf
systemd-tmpfiles --create /etc/tmpfiles.d/pi5-companion.conf
install -d -m 700 /etc/pi5-companion
[ ! -d /var/lib/x1202-charge-20261224 ] || [ -e /etc/pi5-companion/charge-earlier.csv ] || put 600 charge-earlier.csv /etc/pi5-companion/charge-earlier.csv

reload
systemctl enable $SERVICES
begun=$(date +%s)
systemctl restart $SERVICES
echo "started   $SERVICES"

for _ in $(seq 60); do
    if curl -fso /dev/null http://127.0.0.1:8095/v1/health && [ "$(stat -c %Y /run/pi5-companion/live/live.json 2> /dev/null || echo 0)" -ge "$begun" ] \
        && answer=$(/usr/local/sbin/pi5-companion status 2> /dev/null); then
        undo=
        if [ -z "$changed" ]; then rm -rf "$BACKUP"; elif [ -d "$BACKUP" ]; then echo "kept      $BACKUP"; fi
        printf '\n%s\n\n' "$answer"
        echo "Pair a phone      sudo pi5-companion pair"
        echo "Take it off       sudo $LIB/uninstall.sh"
        exit
    fi
    sleep 0.5
done
systemctl --no-pager --lines=15 status $SERVICES || true
[ -n "$undo" ] || echo "Take it off with $LIB/uninstall.sh" >&2
stop "The new version does not answer after 30 seconds."
