"""What the processes of the companion share. Every path hangs below PI5C_ROOT, which is empty on the real system."""

import errno
import hashlib
import json
import os
import pwd
import re
import stat
import subprocess
import tempfile
import time

VERSION, SCHEMA = "1.1.0", 1
try:
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "host"), encoding="ascii") as f:
        HOST = f.read().strip()  # install.sh wrote it
except FileNotFoundError:
    HOST = "pi5.your-tailnet.ts.net:8446"
ROOT = os.environ.get("PI5C_ROOT", "")
RUN = ROOT + "/run/pi5-companion"
LIVE, DEVICES, ANSWERS = RUN + "/live/live.json", RUN + "/live/devices.json", RUN + "/live/answers.json"
LEVEL = RUN + "/level/percent"
WATCHING, SPOOL, AUTH = RUN + "/watch/watching", RUN + "/spool", RUN + "/auth"
CHARGE, CONTROL = RUN + "/live-charge/charge.json", RUN + "/control.sock"
HISTORY = ROOT + "/var/lib/pi5-companion/history.db"
FIELDS = ("packV", "socPct", "piInputV", "watts", "temperatureC", "frequencyMHz", "load", "fanRPM", "memory", "external")
DRIVES = {"usb": "USB boot drive", "sd": "microSD card", "nvme": "NVMe drive", None: "Boot drive"}
UUID = re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")
OWNER = 1000  # the person whose desktop, user services and charge recorder this is about
USER = pwd.getpwuid(OWNER).pw_name
TICKS, PAGE = os.sysconf("SC_CLK_TCK"), os.sysconf("SC_PAGE_SIZE")

# name of the unit: what people call it, runs in the owner's own service manager, why nobody restarts it from the phone
SERVICES = {
    "x1202-power": ("Low battery protection", False, "It protects the cells, so it is read only here"),
    "x1202-charge-20261224": ("Charge recorder", False, "It times a charge run and must not be interrupted"),
    "x1202-meter": ("Desktop meter", True, "Use its own switch above"),
    "tailscaled": ("Tailscale", False, "This phone reaches the Pi through it"),
    "ssh": ("SSH", False, "It is the way in when everything else fails"),
    "power-guard": ("Rover power guard", False, "It lightens the rover's video when the supply dips, so it is read only here"),
    "mediamtx": ("Rover video", False, "It belongs to the rover, so it is read only here"),
    "patrulla": ("Rover console", False, "It belongs to the rover, so it is read only here"),
    "jellyfin": ("Jellyfin", False, None),
    "ollama": ("Ollama", False, None),
    "novnc": ("Screen sharing in the browser", False, None),
    "talkbox": ("Talkbox", True, None),
    "opencode-remote": ("OpenCode", True, None),
    "codex-remote": ("Codex", True, None),
    "stream-bench-receiver": ("Stream bench receiver", True, None),
    "flipper-mcp": ("Flipper bridge", True, None),
}


class Refusal(Exception):
    """An answer the phone understands: HTTP status, machine word and one plain sentence."""

    def __init__(self, status, code, message):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


def account(name):
    return os.getuid() if ROOT else pwd.getpwnam(name).pw_uid


def boottime():
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def slurp(file):
    with open(file, encoding="utf-8", errors="replace") as f:
        return f.read()


def read(path):
    return slurp(ROOT + path)


def dumps(value, **options):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False, **options)


def run(*command, timeout=5):
    """The output of one fixed command, without a shell."""
    return subprocess.run(
        [ROOT + command[0], *command[1:]], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        encoding="utf-8", errors="replace", timeout=timeout, check=True, env={"PATH": "/usr/bin", "LC_ALL": "C.UTF-8"},
    ).stdout


def publish(file, content, mode=0o640, durable=False):
    """Replace a file in one step. A reader finds the old one or the new one, never half of it."""
    folder = os.path.dirname(file)
    handle, temporary = tempfile.mkstemp(dir=folder, prefix=".")
    try:
        with open(handle, "wb") as f:
            os.fchmod(handle, mode)
            f.write(content if isinstance(content, bytes) else dumps(content).encode())
            if durable:
                f.flush()
                os.fsync(handle)
        os.replace(temporary, file)
    except BaseException:
        os.unlink(temporary)
        raise
    if durable:
        handle = os.open(folder, os.O_RDONLY)
        os.fsync(handle)
        os.close(handle)


def read_safely(file, owner, limit):
    """A small plain file from a folder another account can write to. No link on the way is followed."""
    *folders, name = file.strip("/").split("/")
    here = os.open("/", os.O_PATH | os.O_DIRECTORY)
    try:
        for folder in folders:
            deeper = os.open(folder, os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=here)
            os.close(here)
            here = deeper
        handle = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=here)
    finally:
        os.close(here)
    with open(handle, "rb") as f:
        info = os.fstat(handle)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != owner or info.st_size > limit:
            raise OSError(f"{file} is not a small plain file of account {owner}")
        return f.read(limit), info


def boot_id():
    return read("/proc/sys/kernel/random/boot_id").strip()


def root_drive():
    """Where the drive the Pi started from hangs in sysfs."""
    number = re.findall(r"^\d+ \d+ (\d+:\d+) / / ", read("/proc/self/mountinfo"), re.M)[-1]
    return os.path.realpath(f"{ROOT}/sys/dev/block/{number}")


def node():
    """Which system of this Pi is running. It has one on a USB drive and one on the microSD card, and each has an id of its own.
    The id cannot be turned back into the machine id."""
    drive = root_drive()
    system = dict(re.findall(r'^(\w+)="?([^"\n]*)', read("/etc/os-release"), re.M))
    kernel = os.uname()
    return {
        "id": hashlib.sha256(b"pi5-companion " + read("/etc/machine-id").strip().encode()).hexdigest()[:8],
        "name": "Pi 5",
        "model": read("/proc/device-tree/model").strip("\0\n"),
        "host": kernel.nodename,
        "bootId": boot_id(),
        "drive": next((kind for part, kind in (("/mmc", "sd"), ("/usb", "usb"), ("/nvme", "nvme")) if part in drive), None),
        "desktop": os.path.exists(ROOT + "/usr/bin/labwc"),
        "os": f"{system['NAME'].split()[0]} {system['VERSION_ID']}",
        "kernel": re.match(r"[\d.]*\d", kernel.release)[0],
    }


def process(pid):
    """Name, processor seconds used, start in seconds since boot and memory in bytes."""
    head, _, tail = read(f"/proc/{pid}/stat").rpartition(")")
    f = tail.split()
    return head.partition("(")[2], (int(f[11]) + int(f[12])) / TICKS, int(f[19]) / TICKS, int(f[21]) * PAGE


def members(service):
    """The processes of a service, straight from the kernel. Empty when it is not running."""
    slices = f"user.slice/user-{OWNER}.slice/user@{OWNER}.service/app.slice" if SERVICES[service][1] else "system.slice"
    try:
        return read(f"/sys/fs/cgroup/{slices}/{service}.service/cgroup.procs").split()
    except OSError as e:
        if e.errno in (errno.ENOENT, errno.ENODEV):  # it never began, or it ended while we were reading
            return []
        raise


def started(service):
    """Seconds since boot at which the oldest process of a service began, None when it is not running."""
    starts = []
    for pid in members(service):
        try:
            starts.append(process(pid)[2])
        except (FileNotFoundError, ProcessLookupError):
            pass  # it ended a moment ago
    return min(starts, default=None)


def order_text(client, order):
    """The exact words the phone signs."""
    params = dumps(order["params"], sort_keys=True)
    parts = ("pi5-companion/1", client, order["id"], order["action"], order["target"] or "", params, order["bootId"], f"{order['issuedAt']:.3f}")
    return "\n".join(parts).encode()
