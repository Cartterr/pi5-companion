#!/usr/bin/env python3
"""Draws the app icon: the Pi floating over its four charged cells, in the same projection as the app.

    python tools/icon.py          writes App/AppIcon.icon
    bash tools/icon.sh            writes it, renders all six looks on the Mac and brings back artifacts/icon.png
"""
import json, math, os

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "App", "AppIcon.icon")
C30, S30, K = math.cos(math.pi / 6), 0.5, 0.5523
S, CX, CY = 5.75, 512, 472          # points per mm and the middle of the drawing


def iso(x, y, z): return CX + (x - z) * C30 * S, CY + (x + z) * S30 * S - y * S
def f(p): return f"{p[0]:.1f} {p[1]:.1f}"


def plate(cx, y, cz, w, d, r):
    """A rounded rectangle lying flat, as path data."""
    x0, x1, z0, z1, k = cx - w / 2, cx + w / 2, cz - d / 2, cz + d / 2, r * (1 - K)
    P = lambda x, z: f(iso(x, y, z))
    return (f"M{P(x0 + r, z0)}L{P(x1 - r, z0)}C{P(x1 - k, z0)} {P(x1, z0 + k)} {P(x1, z0 + r)}L{P(x1, z1 - r)}C{P(x1, z1 - k)} {P(x1 - k, z1)} {P(x1 - r, z1)}"
            f"L{P(x0 + r, z1)}C{P(x0 + k, z1)} {P(x0, z1 - k)} {P(x0, z1 - r)}L{P(x0, z0 + r)}C{P(x0, z0 + k)} {P(x0 + k, z0)} {P(x0 + r, z0)}Z")


def slab(cx, y, cz, w, d, r, h):
    """The outline of the same rectangle with a thickness: everything between its top and its underside."""
    pts = []
    for sx, sz, a0 in ((1, 1, 0), (-1, 1, 90), (-1, -1, 180), (1, -1, 270)):
        for i in range(17):
            a = math.radians(a0 + i * 90 / 16)
            px, pz = cx + sx * (w / 2 - r) + r * math.cos(a), cz + sz * (d / 2 - r) + r * math.sin(a)
            pts += [iso(px, y, pz), iso(px, y - h, pz)]
    pts = sorted(set((round(a, 2), round(b, 2)) for a, b in pts))
    def half(ps):
        o = []
        for p in ps:
            while len(o) > 1 and (o[-1][0] - o[-2][0]) * (p[1] - o[-2][1]) - (o[-1][1] - o[-2][1]) * (p[0] - o[-2][0]) <= 0: o.pop()
            o.append(p)
        return o[:-1]
    return "M" + "L".join(f(p) for p in half(pts) + half(pts[::-1])) + "Z"


def box(x, y, z, w, d, h, r, top, right, left):
    """A block with three visible faces, `y` is its top."""
    x1, z1 = x + w / 2, z + d / 2
    wall = lambda a, b: "M" + "L".join(f(iso(*q)) for q in (a, b, (b[0], b[1] - h, b[2]), (a[0], a[1] - h, a[2]))) + "Z"
    return (f'<path fill="{left}" d="{slab(x, y, z, w, d, r, h)}"/>'
            f'<path fill="{right}" d="{wall((x1, y, z - d / 2 + r), (x1, y, z1 - r * .3))}"/>'
            f'<path fill="{top}" d="{plate(x, y, z, w, d, r)}"/>')


def cell(z, y, length, r):
    """A cylinder along x. Returns its body and its near end."""
    a, b = iso(-length / 2, y, z), iso(length / 2, y, z)
    R, q = r * 1.2247 * S, r * 0.7071 * S
    n = (S30 * R, -C30 * R)            # across the axis, up and to the right on the screen
    top = lambda p: (p[0] + n[0], p[1] + n[1])
    low = lambda p: (p[0] - n[0], p[1] - n[1])
    arc = f"A{q:.1f} {R:.1f} 30 0"
    return (f"M{f(top(a))}L{f(top(b))}{arc} 1 {f(low(b))}L{f(low(a))}{arc} 1 {f(top(a))}Z",
            f"M{f(top(b))}{arc} 1 {f(low(b))}{arc} 1 {f(top(b))}Z")


def svg(body): return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{body}</svg>\n'


ROWS, CELL_Y, BOARD_Y = (-31.5, -10.5, 10.5, 31.5), -27, 17
W, D = 88, 66                          # the board, a little deeper than the real one so it reads as a plate
art = {}
bodies, ends = zip(*(cell(z, CELL_Y, 80, 9.2) for z in ROWS))
grad = '<defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="{:.0f}" y1="{:.0f}" x2="{:.0f}" y2="{:.0f}"><stop offset="0" stop-color="color(display-p3 .22 1 .80)"/><stop offset=".55" stop-color="color(display-p3 0 .93 .66)"/><stop offset="1" stop-color="color(display-p3 0 .36 .28)"/></linearGradient></defs>'
for i, (b, z) in enumerate(zip(bodies, ROWS)):
    art[f"cell{i}"] = svg(grad.format(*iso(-40, CELL_Y, z), *iso(40, CELL_Y, z)) + f'<path fill="url(#g)" d="{b}"/>')
def scaled(z, r): return cell(z, CELL_Y, 80, r)[1]
art["ends"] = svg("".join(f'<path fill="color(display-p3 .03 .27 .22)" d="{e}"/>' for e in ends))
art["rims"] = svg('<g fill="color(display-p3 .72 1 .92)" fill-rule="evenodd">' + "".join(f'<path d="{scaled(z, 9.2)}{scaled(z, 8.2)}"/><path d="{scaled(z, 3.6)}{scaled(z, 2.9)}"/>' for z in ROWS) + "</g>")
art["board"] = svg(f'<path fill="#39424F" d="{slab(0, BOARD_Y, 0, W, D, 7, 4.2)}"/>')
pins = "".join(f'<circle cx="{iso(x, BOARD_Y, -D / 2 + 6.2)[0]:.1f}" cy="{iso(x, BOARD_Y, -D / 2 + 6.2)[1]:.1f}" r="6.5"/>' for x in [-34 + i * 6.1 for i in range(10)])
# A ring, not a stroke. A stroke would be filled in when the system tints the icon.
art["ink"] = svg(f'<g fill="#E8EEF6"><path fill-rule="evenodd" d="{plate(0, BOARD_Y, 0, W, D, 7)}{plate(0, BOARD_Y, 0, W - 2.6, D - 2.6, 5.9)}"/>{pins}</g>')
art["chip"] = svg(f'<path fill="#FFF6EA" d="{plate(-9, BOARD_Y + 5, 3, 27, 27, 3.4)}"/>')
art["edge"] = svg(box(-9, BOARD_Y + 5, 3, 27, 27, 5, 3.4, "#C46A2C", "#8E4517", "#C46A2C"))
art["ports"] = svg("".join(box(x, BOARD_Y + h, z, w, d, h, 1.4, "#B9C4D2", "#5E6A79", "#838FA0") for x, z, w, d, h in ((34.5, -18.5, 17, 14.5, 12), (34.5, -.5, 17, 14.5, 12), (34.5, 18.5, 17, 16, 9.5))))


def c3(r, g, b, a=1): return f"display-p3:{r:.5f},{g:.5f},{b:.5f},{a:.5f}"
def look(base, dark=None, tinted=None):
    o = [{"value": base}]
    if dark is not None: o.append({"appearance": "dark", "value": dark})
    if tinted is not None: o.append({"appearance": "tinted", "value": tinted})
    return o
def gray(v, a=1): return {"solid": f"extended-gray:{v:.5f},{a:.5f}"}


icon = {
    "fill-specializations": look({"linear-gradient": [c3(.115, .140, .185), c3(.020, .026, .038)]}, {"linear-gradient": [c3(.060, .072, .095), c3(.008, .010, .016)]}),
    "groups": [
        {"name": "Processor", "specular": True, "lighting": "individual", "shadow": {"kind": "neutral", "opacity": .55}, "translucency": {"enabled": False, "value": 0},
         "layers": [{"name": "chip", "image-name": "chip.svg", "glass": True, "fill-specializations": look({"linear-gradient": [c3(1, .99, .96), c3(1, .83, .62)]}, None, gray(1))},
                    {"name": "edge", "image-name": "edge.svg", "glass": True, "fill-specializations": look("none", None, gray(.6))}]},
        {"name": "Board", "specular": True, "lighting": "individual", "shadow": {"kind": "neutral", "opacity": .6}, "translucency": {"enabled": True, "value": .42}, "blur-material": .35,
         "layers": [
             {"name": "ports", "image-name": "ports.svg", "glass": True, "fill": "none"},
             {"name": "ink", "image-name": "ink.svg", "glass": False, "fill-specializations": look("none", None, gray(1))},
             {"name": "board", "image-name": "board.svg", "glass": True, "fill-specializations": look({"linear-gradient": [c3(.30, .345, .42), c3(.12, .145, .19)]}, None, gray(.30))}]},
        {"name": "Cells", "specular": True, "lighting": "individual", "shadow": {"kind": "layer-color", "opacity": .9}, "translucency": {"enabled": False, "value": 0},
         "layers": [{"name": "rims", "image-name": "rims.svg", "glass": False, "fill-specializations": look("none", None, gray(1))},
                    {"name": "ends", "image-name": "ends.svg", "glass": True, "fill-specializations": look("none", None, gray(.35))}]
         + [{"name": f"cell {i + 1}", "image-name": f"cell{i}.svg", "glass": True, "fill-specializations": look("none", None, gray(.62))} for i in reversed(range(4))]},
    ],
    "supported-platforms": {"squares": ["iOS"]},
}

os.makedirs(os.path.join(OUT, "Assets"), exist_ok=True)
for old in os.listdir(os.path.join(OUT, "Assets")):
    if old[:-4] not in art: os.remove(os.path.join(OUT, "Assets", old))
for name, text in art.items(): open(os.path.join(OUT, "Assets", name + ".svg"), "w", newline="\n").write(text)
json.dump(icon, open(os.path.join(OUT, "icon.json"), "w", newline="\n"), indent=1)
print("wrote", len(art), "layers")
