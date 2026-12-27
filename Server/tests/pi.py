"""A Pi made of files. It answers what the real one answered (captured.json) until a test changes a file.
Import this first: it points PI5C_ROOT at a throwaway folder before anything of the companion is loaded."""

import atexit
import base64
import contextlib
import json
import os
import shutil
import sqlite3
import struct
import sys
import tempfile
import time
import uuid

HERE = os.path.dirname(os.path.realpath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "lib"))
ROOT = os.environ["PI5C_ROOT"] = tempfile.mkdtemp(prefix="pi5c-test-")
atexit.register(shutil.rmtree, ROOT, ignore_errors=True)
with open(HERE + "/captured.json", encoding="utf-8") as f:
    CAPTURED = json.load(f)
BOOT = "5c0a7e11-2b3d-4f60-8a91-c2d3e4f50617"


def put(path, content, mode=0o644):
    os.makedirs(os.path.dirname(ROOT + path), exist_ok=True)
    with open(ROOT + path, "wb" if isinstance(content, bytes) else "w") as f:
        f.write(content)
    os.chmod(ROOT + path, mode)


def get(path):
    with open(ROOT + path) as f:
        return f.read()


def tool(name, body):
    put("/usr/bin/" + name, "#!/bin/sh\n" + body, 0o755)


def says(text):
    return "cat <<'END'\n" + text + "\nEND\n"


def service(name, pid=4242, start=12345, command="python3 --arm", user=False):
    """A running service in the kernel's own files, or a stopped one with pid None."""
    folder = "/user.slice/user-1000.slice/user@1000.service/app.slice/" if user else "/system.slice/"
    put(f"/sys/fs/cgroup{folder}{name}.service/cgroup.procs", f"{pid}\n" if pid else "")
    if pid:
        put(f"/proc/{pid}/stat", f"{pid} (a (strange) name) S 1 1 1 0 -1 4194560 1 0 0 0 250 50 0 0 20 0 1 0 {start} 1000 300 0 0 0\n")
        put(f"/proc/{pid}/cmdline", command.replace(" ", "\0") + "\0")


def build():
    """A fresh Pi, in the state it had when captured.json was made."""
    for entry in os.scandir(ROOT):
        shutil.rmtree(entry) if entry.is_dir() else os.unlink(entry)
    c = CAPTURED
    for name, text in c["proc"].items():
        put("/proc/" + name, text)
    put("/proc/self/mountinfo", "26 1 8:2 / / rw,noatime shared:1 - ext4 /dev/sda2 rw\n24 26 0:22 / /run rw - tmpfs tmpfs rw\n")
    put("/proc/sys/kernel/random/boot_id", BOOT + "\n")
    put("/proc/device-tree/model", "Raspberry Pi 5 Model B Rev 1.1\0")
    put("/proc/device-tree/chosen/power/max_current", struct.pack(">I", 5000))
    put("/etc/machine-id", "0123456789abcdef0123456789abcdef\n")
    put("/etc/os-release", 'PRETTY_NAME="Debian GNU/Linux 13 (trixie)"\nNAME="Debian GNU/Linux"\nVERSION_ID="13"\nID=debian\n')
    for name, text in (("min_freq", "1500000"), ("max_freq", "2400000")):
        put("/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_" + name, text + "\n")
    put("/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq", "1500000\n")
    put("/sys/devices/system/cpu/cpufreq/policy0/scaling_governor", "ondemand\n")
    put("/sys/class/thermal/thermal_zone0/temp", "57300\n")
    put("/sys/class/hwmon/hwmon2/fan1_input", "3597\n")
    put("/sys/class/leds/ACT/trigger", "none kbd-scrolllock [mmc0] timer heartbeat\n")
    put("/sys/class/leds/ACT/brightness", "0\n")
    put("/usr/share/misc/usb.ids", "\n".join(c["usb.ids"]) + "\n\t7250  USB Hub\n")
    for name, device in c["usb"].items():
        for key, value in device.items():
            if key not in ("real", "driver", "ports"):
                put(f"{device['real']}/{key}", value)
        os.makedirs(ROOT + device["real"], exist_ok=True)
        for port, peer in device.get("ports", {}).items():
            put(f"{device['real']}/{port}/{'peer' if peer else 'state'}", "")
        if "driver" in device:
            os.makedirs(f"{ROOT}/sys/drivers/{device['driver']}", exist_ok=True)
            os.symlink(f"{ROOT}/sys/drivers/{device['driver']}", f"{ROOT}{device['real']}/driver")
        os.makedirs(ROOT + "/sys/bus/usb/devices", exist_ok=True)
        os.symlink(ROOT + device["real"], f"{ROOT}/sys/bus/usb/devices/{name}")
    put(c["disk"]["real"] + "/partition", "2\n")
    put(os.path.dirname(c["disk"]["real"]) + "/stat", c["disk"]["stat"])
    os.makedirs(ROOT + "/sys/dev/block", exist_ok=True)
    os.symlink(ROOT + c["disk"]["real"], ROOT + "/sys/dev/block/8:2")
    os.makedirs(ROOT + "/usr/local/lib/x1202")
    os.symlink("/usr/local/lib/x1202/power.py", ROOT + "/usr/local/lib/x1202/power.py")
    tool("pinctrl", 'if [ "$1" = get ]; then\n' + says(c["pinctrl get 6"]) + "else\n" + says(c["pinctrl -p"]) + "fi\n")
    tool("vcgencmd", 'if [ "$1" = get_throttled ]; then\n' + says(c["vcgencmd get_throttled"]) + "else\n" + says(c["vcgencmd pmic_read_adc"]) + "fi\n")
    tool("labwc", "")
    tool("systemctl", 'echo "$@" >> "$(dirname "$0")/../../systemctl.log"\n')
    put("/systemctl.log", "")
    for folder in ("live", "level", "watch", "spool", "auth", "live-charge"):
        os.makedirs(f"{ROOT}/run/pi5-companion/{folder}")
    for folder in ("/etc/pi5-companion", "/var/lib/pi5-companion", "/var/lib/pi5-companion-helper", "/var/lib/x1202-charge-20261224", "/run/user/1000/pi5-companion"):
        os.makedirs(ROOT + folder)
    put("/run/user/1000/wayland-0", "")
    put("/run/systemd/timesync/synchronized", "")
    for name in ("x1202-power", "tailscaled", "jellyfin"):
        service(name)


def card():
    """The same Pi after it started from the microSD card, whose system has no desktop."""
    put("/etc/machine-id", "fedcba9876543210fedcba9876543210\n")
    put("/proc/self/mountinfo", "2 1 179:2 / / rw,noatime shared:1 - ext4 /dev/mmcblk0p2 rw\n")
    drive = "/sys/devices/platform/axi/1000fff000.mmc/mmc_host/mmc0/mmc0:aaaa/block/mmcblk0"
    put(drive + "/stat", CAPTURED["disk"]["stat"])
    put(drive + "/mmcblk0p2/partition", "2\n")
    os.symlink(f"{ROOT}{drive}/mmcblk0p2", ROOT + "/sys/dev/block/179:2")
    put("/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq", "1500000\n")
    put("/sys/devices/system/cpu/cpufreq/policy0/scaling_governor", "powersave\n")
    for file in ("/usr/bin/labwc", "/run/user/1000/wayland-0", "/usr/share/misc/usb.ids"):
        os.unlink(ROOT + file)
    shutil.rmtree(ROOT + "/var/lib/x1202-charge-20261224")


def adapter(connected):
    text = CAPTURED["pinctrl get 6"]
    tool("pinctrl", 'if [ "$1" = get ]; then\n' + says(text if connected else text.replace("hi", "lo")) + "else\n" + says(CAPTURED["pinctrl -p"]) + "fi\n")


class Bus:
    """Stands in for smbus2.SMBus. `words` are the raw register values, an exception instead of a word is raised."""
    words = {2: 48896, 4: 4679}  # 3.82 V and 18.27734375 %, as the real gauge said at 21:45

    def __init__(self, bus):
        self.bus = bus

    def __enter__(self):
        return self

    def __exit__(self, *_):
        pass

    def read_i2c_block_data(self, address, register, length):
        assert (address, length) == (0x36, 2)
        word = self.words[register]
        if isinstance(word, Exception):
            raise word
        return list(word.to_bytes(2, "big")) if isinstance(word, int) else word


def gauge(volts=3.82, percent=18.27734375):
    Bus.words = {2: round(volts * 12800), 4: round(percent * 256)}


class Phone:
    """The other end: two keys, a token, and the text it signs built from the contract alone."""

    def __init__(self, name="José’s iPhone"):
        from cryptography.hazmat.primitives.asymmetric import ec
        self.keys = {level: ec.generate_private_key(ec.SECP256R1()) for level in ("control", "critical")}
        self.name, self.id, self.token = name, None, None

    def public(self, level):
        from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
        return base64.b64encode(self.keys[level].public_key().public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)).decode()

    def card(self, code):
        return {"code": code, "name": self.name, "model": "iPhone17,2", "controlKey": self.public("control"), "criticalKey": self.public("critical")}

    def order(self, action, target=None, params=None, level="control", **changes):
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import ec
        o = {"id": str(uuid.uuid4()), "action": action, "target": target, "params": params or {}, "bootId": BOOT, "issuedAt": round(time.time(), 3)} | changes
        params = json.dumps(o["params"], ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        text = f"pi5-companion/1\n{self.id}\n{o['id'].lower()}\n{o['action']}\n{o['target'] or ''}\n{params}\n{o['bootId']}\n{o['issuedAt']:.3f}"
        return o | {"signature": base64.b64encode(self.keys[level].sign(text.encode(), ec.ECDSA(hashes.SHA256()))).decode()}


def wait(condition, patience=5):
    limit = time.monotonic() + patience
    while time.monotonic() < limit:
        found = condition()
        if found:
            return found
        time.sleep(0.02)
    raise AssertionError("It did not happen in time")


@contextlib.contextmanager
def quiet():
    """Swallows what the programs would tell the journal and hands it over for a look."""
    import io
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        yield out


def history(query):
    """Asks the stored history the way a stranger would."""
    with contextlib.closing(sqlite3.connect(ROOT + "/var/lib/pi5-companion/history.db")) as db, db:
        return db.execute(query).fetchall()


build()  # sampler.py loads power.py from the tree when it is imported
