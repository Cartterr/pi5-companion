"""What is plugged into the Pi: the 40 pins, USB, a HAT and the few things the companion understands."""

import functools
import json
import os
import re

from common import ROOT, read, slurp

USB = ROOT + "/sys/bus/usb/devices"
CLASSES = {"01": "Audio", "02": "Communications", "03": "HID", "06": "Camera", "07": "Printer", "08": "Mass Storage", "09": "Hub",
           "0a": "Serial data", "0b": "Smart card", "0e": "Video", "e0": "Wireless", "ff": "Vendor specific"}
X1202 = {3: "Talks to the fuel gauge", 5: "Talks to the fuel gauge", 31: "High means the adapter is connected",
         36: "Charging control, never touched by this app"}
PINS = "3V3 5V 2 5V 3 GND 4 14 GND 15 17 18 27 GND 22 23 3V3 24 10 GND 9 25 11 8 GND 7 0 1 5 GND 6 12 13 GND 19 16 26 20 GND 21".split()
PIN = re.compile(r"^\s*\d+: (\w\w)\s+(?:d[hl]\s+)?p([nud])\s*\|\s*(hi|lo|--)\s*// GPIO(\d+) = (\S+)", re.M)


def header(text, users):
    """The 40 pins, with what `pinctrl -p` says each one does now. `users` says which program or driver holds a line."""
    now = {int(bcm): {"mode": "unused" if state == "no" else function, "pull": {"u": "up", "d": "down", "n": "none"}[pull], "level": {"hi": 1, "lo": 0}.get(level)}
           for state, pull, level, bcm, function in PIN.findall(text)}
    out = []
    for n, name in enumerate(PINS, 1):
        bcm = int(name) if name.isdigit() else None
        out.append({
            "pin": n, "name": name if bcm is None else {0: "ID_SD", 1: "ID_SC"}.get(bcm, f"GPIO{bcm}"),
            "kind": "ground" if name == "GND" else "power" if bcm is None else "id" if bcm < 2 else "gpio", "bcm": bcm,
            "mode": None, "pull": None, "level": None, **now.get(bcm, {}), "consumer": users.get(bcm),
            "claim": "geekworm.x1202" if n in X1202 else None, "note": X1202.get(n),
        })
    return out


def line_users():
    """Who holds each GPIO line. This only looks, no line is requested."""
    import gpiod
    with gpiod.Chip(ROOT + "/dev/gpiochip0") as chip:
        if chip.get_info().label != "pinctrl-rp1":
            raise ValueError("gpiochip0 is not the header")
        lines = (chip.get_line_info(n) for n in range(28))
        return {line.offset: line.consumer or "kernel" for line in lines if line.used}


def plugged():
    """The sysfs names of everything on USB, without the Pi's own root hubs."""
    return {name for name in os.listdir(USB) if re.fullmatch(r"\d+-[\d.]+", name)}


def text(folder, name):
    try:
        return slurp(f"{folder}/{name}").strip() or None
    except OSError:
        return None


@functools.cache
def vendors():
    """Names for the makers whose devices do not say who made them."""
    try:
        return dict(re.findall(r"^([0-9a-f]{4})  (.+)$", read("/usr/share/misc/usb.ids"), re.M))
    except OSError:
        return {}


def usb(boot_drive):
    names, out = plugged(), []
    for name in sorted(names, key=lambda n: [int(x) for x in re.findall(r"\d+", n)]):
        folder = f"{USB}/{name}"
        bus, port = re.match(r"(\d+)-(\d+)", name).groups()
        parts = sorted(e for e in os.listdir(USB) if e.startswith(name + ":"))
        kinds = [text(folder, "bDeviceClass"), *(text(f"{USB}/{p}", "bInterfaceClass") for p in parts)]
        drivers = [os.path.basename(os.path.realpath(f"{USB}/{p}/driver")) for p in parts if os.path.exists(f"{USB}/{p}/driver")]
        speed = text(folder, "speed") or "unknown"
        out.append({
            "path": name, "parent": name.rpartition(".")[0] or None,
            # both halves of a blue connector know each other, a black one has no fast half
            "port": "USB 3" if os.path.exists(f"{USB}/usb{bus}/{bus}-0:1.0/usb{bus}-port{port}/peer") else "USB 2",
            "vendor": text(folder, "manufacturer") or vendors().get(text(folder, "idVendor")), "product": text(folder, "product"),
            "vid": text(folder, "idVendor"), "pid": text(folder, "idProduct"), "mbps": json.loads(speed) if speed[0].isdigit() else None,
            "classes": list(dict.fromkeys(CLASSES.get(k, "Other") for k in kinds if k and k != "00")),
            "drivers": list(dict.fromkeys(drivers)), "role": "boot" if f"/{name}/" in boot_drive else None,
        })
    return out


def hat():
    folder = ROOT + "/proc/device-tree/hat"
    if not os.path.isdir(folder):
        return None
    return {k: (text(folder, k) or "").strip("\0") or None for k in ("vendor", "product")}


def adapters(value, sources, attached):
    """`value` and `sources` are the sampler's latest readings."""
    flags, ups = value.get("firmwareFlags"), [sources.get(s) for s in ("adapter", "gauge")]
    flipper = any((d["vid"], d["pid"]) == ("0483", "5740") and "Flipper" in f"{d['vendor']} {d['product']}" for d in attached)
    fan, still = value.get("fanRPM"), value.get("fanRPM") == 0 and (value.get("temperatureC") or 0) >= 65  # the rule of power.py

    def adapter(id, kind, label, presence, health, detail, metrics=(), actions=(), claims=(), permissions=("read",)):
        return {"id": id, "kind": kind, "version": 1, "label": label, "presence": presence, "health": health, "detail": detail,
                "metrics": metrics, "actions": actions, "claims": claims, "permissions": permissions}

    board = read("/proc/device-tree/model").strip("\0\n").removeprefix("Raspberry Pi 5 ")
    size = value.get("memory") and f"{board}, {round(value['memory']['total'] / 2**30)} GB"
    return [
        adapter("raspberrypi.pi5", "board", "Raspberry Pi 5", "detected", "unknown" if flags is None else "degraded" if flags & 15 else "ok",
                size or board, ("temperatureC", "load", "watts"), ("identify",), permissions=("read", "control")),
        adapter("geekworm.x1202", "power", "Geekworm X1202", "configured",
                "unknown" if None in ups else "ok" if all(s["ok"] for s in ups) else "degraded", "Four 18650 cells in parallel",
                ("packV", "socPct", "input"), claims=(*(f"pin:{n}" for n in X1202), "i2c:1:0x36")),
        adapter("fan", "cooling", "Case fan", "absent" if fan is None else "detected", "unknown" if fan is None else "degraded" if still else "ok",
                "Runs by itself, faster when the processor gets warm", ("fanRPM",)),
        adapter("flipper", "radio", "Flipper Zero", "detected" if flipper else "absent", "ok" if flipper else "unknown",
                "Connected by USB" if flipper else "Not plugged in", permissions=()),
    ]


def inventory(value, sources, boot_drive, pins, users):
    attached = usb(boot_drive)
    return {"header": header(pins, users), "usb": attached, "hat": hat(), "adapters": adapters(value, sources, attached)}
