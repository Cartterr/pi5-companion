#!/bin/sh
# Runs as root on the Pi, on the USB system.   pcie-rest.sh
#
# pi5-power-tuning keeps the PCIe link to the RP1 awake for the lowest delay. Measured on 26 December 2026 on battery
# that costs 0.39 W of the 2.57 W the chips take at rest. This lets the link rest while the cells carry the Pi and wakes
# it for good when the adapter is back. The processor keeps its own mode, 1.5 to 2.4 GHz.
#
# Undo   systemctl disable --now pcie-rest.timer; systemctl restart pi5-power-tuning
#        rm /usr/local/sbin/pcie-rest /etc/systemd/system/pcie-rest.service /etc/systemd/system/pcie-rest.timer
set -eu
[ "$(id -u)" = 0 ] || { echo "Run it as root"; exit 1; }
[ -w /sys/module/pcie_aspm/parameters/policy ] || { echo "This kernel does not let the link rest"; exit 1; }

cat > /usr/local/sbin/pcie-rest <<'E'
#!/bin/sh
P=/sys/module/pcie_aspm/parameters/policy L=/run/pi5-companion/live/live.json
want=performance                                    # also when nobody knows, or the reading is old
if [ -n "$(find "$L" -mmin -1 2>/dev/null)" ]; then
    case "$(grep -oE '"input": ?"[a-z]+"' "$L")" in *battery*) want=default;; esac
fi
grep -qF "[$want]" $P && exit 0
echo $want > $P && echo "PCIe link policy is $want"
E
chmod 755 /usr/local/sbin/pcie-rest

cat > /etc/systemd/system/pcie-rest.service <<'E'
[Unit]
Description=Let the PCIe link rest while the Pi runs on battery
After=pi5-power-tuning.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/pcie-rest
E
cat > /etc/systemd/system/pcie-rest.timer <<'E'
[Unit]
Description=Look where the power comes from

[Timer]
OnBootSec=40s
OnUnitInactiveSec=30s
AccuracySec=5s

[Install]
WantedBy=timers.target
E
systemctl daemon-reload
systemctl enable --now pcie-rest.timer
systemctl start pcie-rest.service
cat /sys/module/pcie_aspm/parameters/policy
