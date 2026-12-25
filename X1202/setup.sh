# Packages and the I2C bus for power.py. Runs on the Pi as a user with sudo, and stops when the supply or the temperature is not right.
set -euo pipefail
. /etc/os-release
case "$ID:$VERSION_CODENAME" in
    debian:bookworm|debian:trixie|raspbian:bookworm|raspbian:trixie) ;;
    *) echo "Review packages on $PRETTY_NAME first"; exit 2 ;;
esac
test -f /etc/rpi-issue && command -v raspi-config >/dev/null || {
    echo "Expected Raspberry Pi OS with raspi-config"; exit 2;
}
sudo -n true
v=$(vcgencmd pmic_read_adc EXT5V_V | sed -nE 's/.*=([0-9.]+)V.*/\1/p')
flags=$(vcgencmd get_throttled)
[[ $flags =~ ^throttled=0x[0-9a-fA-F]+$ ]] && (( ( ${flags#*=} & 0xf ) == 0 )) &&
    awk -v v="$v" 'BEGIN {exit !(v>=4.85 && v<=5.25)}' || {
    echo "Check supply and temperature first ($v V $flags)"; exit 3;
}
pkgs=(python3 python3-smbus2 python3-libgpiod gpiod i2c-tools unzip)
missing=()
for p in "${pkgs[@]}"; do
    if [[ $(dpkg-query -W -f='${Status}' "$p" 2>/dev/null || true) != "install ok installed" ]]; then
        missing+=("$p")
    fi
done
if (( ${#missing[@]} )); then
    sudo -n apt-get -o Acquire::Retries=2 update </dev/null
    sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install --no-remove --no-install-recommends -y "${missing[@]}" </dev/null
fi
/usr/bin/python3 -I -c 'import smbus2,gpiod; print("GPIO API", "v2" if hasattr(gpiod,"request_lines") else "v1" if hasattr(gpiod.Chip,"get_line") else "unknown")'
gpiodetect
if [[ $(sudo -n raspi-config nonint get_i2c) != 0 ]]; then
    cfg=/boot/firmware/config.txt
    test -s "$cfg"
    backup="/var/backups/config.txt.before-x1202-$(date +%Y%m%dT%H%M%S)"
    sudo -n cp -p "$cfg" "$backup"
    echo "Boot configuration backup at $backup"
    sudo -n raspi-config nonint do_i2c 0 </dev/null
fi
test "$(sudo -n raspi-config nonint get_i2c)" = 0
if ! test -c /dev/i2c-1; then
    echo "I2C enabled in boot config. A reboot may be needed for /dev/i2c-1."
    exit 4
fi
ls -l /dev/i2c-1
echo "Packages and bus checked. Run status to verify the gauge."
