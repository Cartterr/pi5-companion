"""Puts pictures side by side so states can be compared at a glance: strip.py out.png a.png b.png ... [scale]"""
import sys
from PIL import Image
args = sys.argv[1:]
scale = float(args.pop()) if args[-1].replace('.', '').isdigit() else 1
ims = [Image.open(a).convert('RGB') for a in args[1:]]
ims = [i.resize((int(i.width * scale), int(i.height * scale)), Image.LANCZOS) for i in ims]
out = Image.new('RGB', (sum(i.width for i in ims) + 8 * (len(ims) - 1), max(i.height for i in ims)), (60, 60, 60))
x = 0
for i in ims:
    out.paste(i, (x, 0)); x += i.width + 8
out.save(args[0])
