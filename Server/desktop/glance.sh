#!/bin/sh
# One picture of the desktop for the phone, 1280 pixels on its long side. It appears whole or not at all.
# The grim on this Pi is built without JPEG, so Pillow scales and compresses. All of it stays in memory, never on the flash drive.
set -eu
umask 077
folder=$XDG_RUNTIME_DIR/pi5-companion
mkdir -p "$folder"
chmod 700 "$folder"
exec 9<"$folder"
flock 9                         # requests take turns, so one unfinished file is enough and the next run replaces it
timeout 5 grim -t ppm "$folder/.glance"
python3 -c '
import sys
from PIL import Image
picture = Image.open(sys.argv[1])
picture.thumbnail((1280, 1280))
picture.save(sys.argv[1], "JPEG", quality=70)' "$folder/.glance"
mv "$folder/.glance" "$folder/glance.jpg"
