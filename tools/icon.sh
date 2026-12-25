#!/usr/bin/env bash
# Draws the icon, renders its six looks with Apple's own tool on the Mac and lays them out in artifacts/icon.png.
set -euo pipefail
cd "$(dirname "$0")/.."
python tools/icon.py
bash tools/sync.sh
ssh -T -o BatchMode=yes mac-mini 'bash -s' <<'S'
set -e
cd ~/dev/pi5-companion; mkdir -p artifacts/icon
T="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
for r in Default Dark TintedLight TintedDark ClearLight ClearDark; do "$T" App/AppIcon.icon --export-image --output-file artifacts/icon/$r.png --platform iOS --rendition $r --width 1024 --height 1024 --scale 1 > /dev/null & done; wait
S
mkdir -p artifacts/icon
scp -q -o BatchMode=yes "mac-mini:dev/pi5-companion/artifacts/icon/*.png" artifacts/icon/
python - <<'P'
from PIL import Image
names = ["Default", "Dark", "TintedLight", "TintedDark", "ClearLight", "ClearDark"]
sheet = Image.new("RGB", (6 * 400 + 40, 640), (120, 128, 140))
for i, n in enumerate(names):
    im = Image.open(f"artifacts/icon/{n}.png").convert("RGBA")
    a = im.resize((380, 380), Image.LANCZOS); sheet.paste(a, (20 + i * 400, 20), a)
    x = 20 + i * 400
    for s in (180, 120, 60): b = im.resize((s, s), Image.LANCZOS); sheet.paste(b, (x, 430), b); x += s + 10
sheet.save("artifacts/icon.png")
P
