#!/usr/bin/env bash
# .pi-ssh holds user@address of the Pi and is not in git. Installs or updates the service on whichever of its two systems the Pi runs right now. The other one gets it when it has started.
set -uo pipefail
cd "$(dirname "$0")/.."
send() {
  tar czf - --exclude build --exclude __pycache__ Server | ssh -T -o HostKeyAlias=pi5 -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5 "$(cat .pi-ssh)" '
    set -eu
    root=$(findmnt -nro SOURCE /)
    case "$(hostname -s) $root" in "pi5-cpp /dev/mmcblk0p2"|"pi5 /dev/sd"??) ;; *) echo "This is neither of the two systems of the Pi 5, nothing was changed."; exit 9;; esac
    new=$HOME/pi5-companion-setup.new
    rm -rf "$new"; mkdir "$new"; tar xzf - -C "$new"
    rm -rf ~/pi5-companion-setup; mv "$new" ~/pi5-companion-setup
    echo "$(hostname -s) from $root"
    # systemd carries the installation to its end even when this connection breaks
    sudo systemd-run --quiet --collect --pipe --wait bash ~/pi5-companion-setup/Server/install.sh
    sleep 3; sudo pi5-companion status'
}
# The Wi-Fi of the card system drops now and then. Doing all of it again changes nothing that is already right.
for _ in 1 2 3 4 5 6; do
  send; code=$?
  [ $code = 255 ] || exit $code
  echo "The connection broke, trying again"; sleep 4
done
exit 255
