#!/bin/bash
# Installs the companion into a throwaway root on the Pi and uses it there, as an ordinary user and without touching the Pi.
# A stand in for systemctl starts the three programs with the accounts, rights and writable folders their units name.
#   tests/box.sh FOLDER      (FOLDER is created and removed again)
set -euo pipefail
export PATH=/usr/sbin:/usr/bin PI5C_HOST=pi5.your-tailnet.ts.net:8446  # there is no Tailscale in the box
here=$(dirname "$(readlink -f "$0")")
if [ "$(id -u)" != 0 ]; then
    box=$1 && mkdir -m 755 "$box"  # the other accounts in there have to get through
    trap 'unshare --map-root-user --map-auto rm -rf "$box"' EXIT
    unshare --map-root-user --map-auto --mount --net --pid --fork --kill-child --mount-proc env -u TMPDIR bash "$0" "$box"
    exit
fi

box=$1
umask 022
mount -t tmpfs -o mode=755 tmpfs "$box" && cd "$box"  # the programs look for the drive that / is on
trap '[ $? = 0 ] || cat "$box/journal"' EXIT
mkdir -p usr proc sys dev etc/{sysusers.d,tmpfiles.d,systemd/{system,user}} run/{mount,user/1000,systemd/timesync} var/lib var/backups tmp server local/lib/x1202 local/sbin led
ln -s usr/bin usr/sbin usr/lib .
cp -r /etc/{passwd,group,nsswitch.conf,ld.so.cache,machine-id,login.defs,pam.d,security} etc/ 2> /dev/null || true
touch etc/{shadow,gshadow,passwd-,group-,shadow-,gshadow-,sysusers.d/other.conf} && install -m 600 /dev/null etc/.pwd.lock && ln -s ../usr/lib/os-release etc/os-release
cp /usr/local/lib/x1202/power.py local/lib/x1202/
if [ -d /var/lib/x1202-charge-20261224 ]; then cp -r /var/lib/x1202-charge-20261224 var/lib/ && chown -R 1000:1000 var/lib/x1202-charge-20261224; fi
chown -R 1000:1000 run/user/1000 && chmod 700 run/user/1000
touch run/systemd/timesync/synchronized run/user/1000/wayland-0
echo 'none [mmc0] heartbeat' > led/trigger && echo 0 > led/brightness
for folder in usr proc sys dev; do mount --rbind /$folder $folder; done
mount --bind local usr/local && mount --bind led sys/devices/platform/leds/leds/ACT
cp -r "$here/.." server/Server && rm -rf server/Server/desktop && mkdir server/Server/desktop && cd server/Server
printf 'build/identify:\n\tmkdir -p build && cp /usr/bin/true $@\n' > desktop/Makefile && touch desktop/glance.sh && chown -R 1000 desktop
cd "$box"

cat > systemctl <<'END'
#!/bin/bash
echo "$*" >> /systemctl.log
if [ "$*" = daemon-reload ] && [ -e /cut ]; then rm /cut; kill -HUP $PPID; exit; fi
start() {
    get() { sed -n "s/^$1=//p" "/etc/systemd/system/$unit" | tr '\n' ' '; }
    state=$(get StateDirectory) user=$(get User) group=$(get Group) caps=$(get CapabilityBoundingSet | tr 'A-Z ' 'a-z,' | sed 's/cap_/+/g; s/,*$//')
    [ -z "$state" ] || install -d -m 700 -g "${group% }" "/var/lib/${state% }"
    groups=--clear-groups; [ -z "$(get SupplementaryGroups)" ] || groups=--keep-groups  # those of whoever runs this, the real ones
    writable="/systemctl.log $(get ReadWritePaths) ${state:+/var/lib/$state}" program=$(get ExecStart)
    export writable program
    unshare --mount bash -c 'for p in $writable; do p=$(readlink -f "${p#-}"); mount --bind "$p" "$p"; done
        mount -o remount,ro,bind / && mount -o remount,ro,bind /usr/local
        umask 0027; exec env --default-signal setpriv --reuid "$0" --regid "$1" "$2" --no-new-privs --bounding-set "$3" $program' \
        "${user% }" "$(g=${group% }; echo "${g:-${user% }}")" $groups "-all${caps:+,$caps}" >> /journal 2>&1 < /dev/null &
    echo $! > "/run/$unit.pid"
}
halt() { [ ! -f "/run/$unit.pid" ] || { kill "$(cat "/run/$unit.pid")"; while kill -0 "$(cat "/run/$unit.pid")"; do sleep 0.1; done; rm "/run/$unit.pid"; } 2> /dev/null; }
case "$*" in
    *is-active*) [ -f "/run/${*: -1}.pid" ] ;;
    "restart pi5-companion"*) for unit in "${@:2}"; do halt; start; done ;;
    "disable --now pi5-companion"*) for unit in "${@:3}"; do halt; done ;;
    *Version*) echo Version=257 ;;
    *show*) for unit in "${@: 3}"; do case $unit in *.service) printf 'Id=%s\nActiveState=inactive\n\n' "$unit" ;; esac; done ;;
esac
END
chmod +x systemctl && touch systemctl.log journal && mount --bind systemctl usr/bin/systemctl
ip link set lo up
list() { chroot . find /etc /var /run /usr/local -not -path '*x1202*' -printf '%M %U %G %p\n' | sort -k4; }
sums() { chroot . find /usr/local /etc/{systemd,sysusers.d,tmpfiles.d} -type f -printf '%M %U %G %t ' -exec md5sum {} \; | sort; }
upgrade() { chroot . bash /server/Server/install.sh 2>&1 | grep -E 'wrote|kept|version|Take'; }
works() {
    sums | diff good -
    code=$(chroot . curl -so /dev/null --retry 15 --retry-delay 1 --retry-connrefused -w '%{http_code}' -H "Authorization: Bearer $(cat tmp/token)" http://127.0.0.1:8095/v1/snapshot)
    echo "every file is as before and the phone gets $code" && [ "$code" = 200 ]
}
no() { echo "$*" && exit 1; }

list > before
echo "== first installation" && chroot . bash /server/Server/install.sh
echo "== who owns what" && list | diff before - | grep '^>' || true
echo "== a phone" && chroot . env TMPDIR=/tmp /usr/bin/python3 -B /server/Server/tests/box.py
echo "== again, nothing to do" && upgrade > said
if grep -E 'wrote|kept' said || [ -n "$(ls var/backups/pi5-companion)" ]; then no "Something was written"; fi
sums > good && cp -r server/Server server/good
echo "== a version that cannot start" && echo "(" >> server/Server/lib/web.py && echo "# changed" >> server/Server/lib/helper.py
if upgrade; then no "It was installed"; fi
works
echo "== cut off when every file is written" && touch cut
if upgrade; then no "It was installed"; fi
works
echo "== with a change" && rm -r server/Server && mv server/good server/Server && echo "# changed" >> server/Server/lib/web.py && upgrade
diff -r $(ls -d var/backups/pi5-companion/* | sed -n '1p;$p')  # the version before, complete, as in the two attempts above
echo "== off again" && chroot . /usr/local/lib/pi5-companion/uninstall.sh
list | diff before - | grep -v /backups/ || true
echo "== and the rest" && chroot . bash /server/Server/uninstall.sh --purge
list | diff before - && echo "everything is as before"
echo "== journal" && cat journal
echo "== systemctl was asked for" && sort systemctl.log | uniq -c
