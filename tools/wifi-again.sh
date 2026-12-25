#!/bin/sh
# Runs as root on the Pi.   wifi-again.sh [ROOT]      ROOT is another system's root folder, empty for the one that runs
#
# One password exchange that times out makes NetworkManager believe the password is wrong. It waits for a new one and
# then gives up until somebody asks again. On 25 December 2026 the USB system stayed offline that way. This asks again.
#
# Undo   systemctl disable --now wifi-again.timer
#        rm /usr/local/sbin/wifi-again /etc/systemd/system/wifi-again.service /etc/systemd/system/wifi-again.timer
set -eu
R="${1:-}"
[ "$(id -u)" = 0 ] || { echo "Run it as root"; exit 1; }
[ -d "$R/etc/systemd/system" ] || { echo "No system in $R"; exit 1; }

cat > "$R/usr/local/sbin/wifi-again" <<'E'
#!/bin/sh
stuck() { case "$(nmcli -g GENERAL.STATE device show wlan0)" in 30*|60*|120*) true;; *) false;; esac; }   # disconnected, waiting for a password, failed
[ "$(cat /sys/class/net/wlan0/operstate 2>/dev/null)" = up ] && exit 0
[ "$(nmcli radio wifi)" = enabled ] || exit 0       # switched off on purpose
stuck || exit 0
sleep 3; stuck || exit 0                            # a normal connection passes through these states in an instant
echo "Wi-Fi is down, trying again"
nmcli -w 25 device connect wlan0 > /dev/null 2>&1 && { echo "connected"; exit 0; }
nmcli -t -f NAME,TYPE connection show | sed -n 's/\( any band\):802-11-wireless$/\1/p' | while IFS= read -r n; do
    nmcli -w 25 connection up id "$n" > /dev/null 2>&1 && { echo "connected without the band lock"; break; }
done
exit 0
E
chmod 755 "$R/usr/local/sbin/wifi-again"

cat > "$R/etc/systemd/system/wifi-again.service" <<'E'
[Unit]
Description=Ask for the Wi-Fi again when NetworkManager gave up
After=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/wifi-again
TimeoutStartSec=90
E
cat > "$R/etc/systemd/system/wifi-again.timer" <<'E'
[Unit]
Description=Look after the Wi-Fi

[Timer]
OnBootSec=35s
OnUnitInactiveSec=30s
AccuracySec=5s

[Install]
WantedBy=timers.target
E
chmod 644 "$R/etc/systemd/system/wifi-again.service" "$R/etc/systemd/system/wifi-again.timer"

mkdir -p "$R/etc/systemd/system/timers.target.wants"
ln -sf /etc/systemd/system/wifi-again.timer "$R/etc/systemd/system/timers.target.wants/wifi-again.timer"
[ -n "$R" ] || { systemctl daemon-reload; systemctl restart wifi-again.timer; systemctl is-active wifi-again.timer; }
echo "installed in ${R:-/}"
