#!/bin/bash
# The three programs on the Pi as an ordinary user. The sensors are real, the charge run is a fresh copy every 10 seconds,
# the light is a pair of files, and a stand in for systemctl only writes down what it was asked to do. Ends with Ctrl C.
#   tests/dev.sh FOLDER PORT     (FOLDER is created and removed again)
set -euo pipefail
lib=$(dirname "$(readlink -f "$0")")/../lib root=$(realpath -m "$1") port=$2
charge=var/lib/x1202-charge-20261224
mkdir -m 700 "$root"
trap 'kill $(jobs -p); wait; rm -rf "$root"' EXIT
cd "$root"
mkdir -p sys/class/leds/ACT usr/{bin,share/misc,local/lib/x1202} etc/pi5-companion var/lib/{pi5-companion,pi5-companion-helper} $charge copy \
    run/pi5-companion/{live,level,watch,spool,auth,live-charge} run/user/1000/pi5-companion run/systemd/timesync
ln -s /proc /dev .
for entry in /sys/* /sys/class/*; do [ -e ".$entry" ] || ln -s "$entry" ".$entry"; done
for file in /usr/bin/{pinctrl,vcgencmd} /usr/bin/labwc /usr/share/misc/usb.ids /usr/local/lib/x1202/power.py /etc/{machine-id,os-release} \
    /run/user/1000/wayland-0 /run/systemd/timesync/synchronized; do [ ! -e "$file" ] || ln -s "$file" ".$file"; done
echo '[mmc0] none' > sys/class/leds/ACT/trigger
echo 0 > sys/class/leds/ACT/brightness
cp "$lib/../charge-earlier.csv" etc/pi5-companion/
python3 -c 'from PIL import Image; Image.new("RGB", (1280, 720), "#10151c").save("run/user/1000/pi5-companion/glance.jpg")'
cat > usr/bin/systemctl <<'END'
#!/bin/sh
case "$*" in *" show "* | "show "*) exec /usr/bin/systemctl "$@" ;; esac
cd "${0%/*}/../.."
echo "$*" >> asked
case "$*" in *glance*) touch run/user/1000/pi5-companion/glance.jpg ;; esac
END
chmod +x usr/bin/systemctl
copy() { if [ -d /$charge ]; then cp -p /$charge/{status.json,samples.csv} copy/ && mv copy/samples.csv copy/status.json $charge/; fi; }
copy
while sleep 10; do copy; done &
export PI5C_ROOT=$root
python="/usr/bin/python3 -I -B -u"
$python "$lib/helper.py" &
$python "$lib/sampler.py" &
$python "$lib/web.py" "$port" &
wait
