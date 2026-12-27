"""Reads the sensors, publishes what they say and keeps the history. Nothing here writes to hardware or uses the network."""

import collections
import glob
import heapq
import json
import os
import re
import runpy
import signal
import sqlite3
import statistics
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import cells
import devices
from common import (ANSWERS, CHARGE, DEVICES, DRIVES, FIELDS, HISTORY, LEVEL, LIVE, ROOT, SCHEMA, SERVICES, SPOOL, UUID, WATCHING, boottime, dumps,
                    members, node, process, publish, read, read_safely, root_drive, run, slurp)

HOLE = 180  # seconds without a reading after which nobody can say that nothing changed
KEEP = 60 * 86400
NEVER = -1e9
TABLES = f"""
PRAGMA journal_mode=WAL;
PRAGMA synchronous=FULL;
-- guess is the start of the Pi as its clock had it, for what was stored before the network told the time
CREATE TABLE IF NOT EXISTS samples(ms INTEGER PRIMARY KEY, {", ".join(f + " NUMERIC" for f in FIELDS)}, guess REAL);
CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY AUTOINCREMENT, at REAL NOT NULL, kind TEXT NOT NULL, severity TEXT NOT NULL,
                                  title TEXT NOT NULL, detail TEXT, data TEXT NOT NULL, ref TEXT UNIQUE, guess REAL);
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS guessed ON samples(guess) WHERE guess IS NOT NULL;
"""

try:
    POWER = runpy.run_path(ROOT + "/usr/local/lib/x1202/power.py")
except Exception as e:  # without it the adapter, the gauge and the power chip say so, everything else still works
    POWER = {}
    print("power.py cannot be used", repr(e), flush=True)


class Raw:
    """Gives power.read_gauge its bus and keeps the words, because it rounds and 99.996 is not 100."""

    def __init__(self, bus):
        self.bus, self.words = bus, {}

    def read_i2c_block_data(self, address, register, length):
        data = self.bus.read_i2c_block_data(address, register, length)
        self.words[register] = int.from_bytes(bytes(data), "big")
        return data


def rails(text):
    """Volts and amps of every rail in `vcgencmd pmic_read_adc`. Half an answer for a rail fails the whole reading."""
    found = collections.defaultdict(dict)
    for name, unit, number in re.findall(r"^\s*(\w+)_([AV]) (?:current|volt)\(\d+\)=(-?[\d.]+)[AV]\s*$", text, re.M):
        found[name][unit] = float(number)
    out = [{"name": name, "v": r["V"], "a": r["A"]} for name, r in found.items() if "A" in r]
    if not out:
        raise ValueError("No rails in the answer of the power chip")
    return out


def busy(before, after):
    """Share of each core in use between two readings of /proc/stat, 0 to 1."""
    out = []
    for a, b in zip(before, after, strict=True):
        spent = [y - x for x, y in zip(a, b)]
        out.append(round(min(1, max(0, 1 - (spent[3] + spent[4]) / sum(spent))), 4))
    return out


def slope(points):
    """Percent per hour over the last stretch of one input state, None before ten minutes of it."""
    if len(points) < 3 or points[-1][0] - points[0][0] < 600:
        return None
    line = statistics.linear_regression(*zip(*points))
    return {"pctPerHour": round(line.slope * 3600, 2), "spanS": round(points[-1][0] - points[0][0]), "samples": len(points)}


def on_time():
    """Whether the network has set the clock since the Pi started. Without a battery of its own the clock wakes up in the past."""
    return os.path.exists(ROOT + "/run/systemd/timesync/synchronized")


def span(seconds):
    hours, minutes = divmod(round(seconds / 60), 60)
    return f"{hours} h {minutes} min" if hours else f"{minutes} min"


class Sampler:
    def __init__(self):
        self.readers = {
            "adapter": [("The adapter line", self.read_adapter, ("input",))],
            "gauge": [("The battery gauge", self.read_gauge, ("packV", "socPct", "gaugePct", "gaugeAt"))],
            "firmware": [("The power chip", self.read_firmware, ("firmwareFlags", "piInputV", "watts", "rails"))],
            "system": [
                ("The clock speed", lambda now: {"frequencyMHz": self.megahertz("scaling_cur_freq")}, ("frequencyMHz",)),
                ("The clock policy", lambda now: {"governor": read("/sys/devices/system/cpu/cpufreq/policy0/scaling_governor").strip()}, ("governor",)),
                ("The load of the cores", self.read_load, ("load", "average")),
                ("The temperature", lambda now: {"temperatureC": int(read("/sys/class/thermal/thermal_zone0/temp")) / 1000}, ("temperatureC",)),
                ("The fan speed", self.read_fan, ("fanRPM",)),
                ("The memory", self.read_memory, ("memory",)),
                ("The drive", self.read_disk, ("disk",)),
                ("The network", self.read_network, ("network",)),
            ],
        }
        self.value, self.sources, self.last, self.complaints = {}, {}, {}, {}
        self.counts, self.ticks, self.used, self.drive = {}, None, {}, ""
        self.busiest, self.recent, self.trend = [], collections.deque(), None
        self.inventory, self.plugged = {"usb": []}, None
        self.charge, self.charge_stamp = {"run": None}, None
        self.running, self.stopped = set(), {}
        self.told, self.hot, self.fulls = {}, False, []
        self.rows, self.events, self.answers, self.refreshing = [], [], {}, []
        self.offset = None
        self.set_clock()
        self.node = node()
        self.limits = {key: self.attempt("The clock limits", lambda: self.megahertz(name))
                       for key, name in (("minMHz", "cpuinfo_min_freq"), ("maxMHz", "cpuinfo_max_freq"))}
        self.supply = self.attempt("The declared supply", self.declared_supply)
        self.seq = os.path.exists(LIVE) and self.attempt("The previous sample", lambda: json.loads(slurp(LIVE))["seq"]) or 0
        self.db = self.open()
        self.restore()
        self.take("system", boottime())  # the first real sample needs something to compare with

    # Time. Everything inside counts seconds since boot, so a clock that is set right after a cold start moves nothing.

    def set_clock(self):
        offset = time.time() - boottime()
        if self.offset is None or abs(offset - self.offset) > 0.05:
            self.offset = offset

    def wall(self, t):
        return None if t is None else round(t + self.offset, 3)

    def due(self, what, seconds, now):
        if now - self.last.get(what, NEVER) < seconds:
            return False
        self.last[what] = now
        return True

    def complain(self, what, error):
        """The raw reason goes to the journal, once."""
        if self.complaints.get(what) != repr(error):
            self.complaints[what] = repr(error)
            print(what, repr(error), flush=True)

    def attempt(self, what, reader):
        try:
            return reader()
        except Exception as e:
            self.complain(what, e)

    # Readers. Each one fails alone.

    def take(self, source, now):
        failed = []
        for what, reader, names in self.readers[source]:
            try:
                values = reader(now)
                self.complaints.pop(what, None)
            except Exception as e:  # one broken sensor never stops the others
                values = {}
                self.complain(what, e)
                failed.append(f"{what} could not be read")
            self.value.update({name: values.get(name) for name in names})
        self.sources[source] = {"ok": not failed, "at": now, "error": ". ".join(failed) or None}

    def read_adapter(self, now):
        return {"input": POWER["source"](run("/usr/bin/pinctrl", "get", "6"))}

    def read_gauge(self, now):
        import smbus2
        with smbus2.SMBus(ROOT + "/dev/i2c-1") as bus:
            raw = Raw(bus)
            POWER["read_gauge"](raw)
        volts = raw.words[2] / 12800
        return {"packV": volts, "socPct": self.cells.follow(now, volts, self.value["input"], self.value.get("watts")), "gaugePct": raw.words[4] / 256, "gaugeAt": now}

    def read_firmware(self, now):
        flags = re.fullmatch(r"throttled=0x([0-9a-fA-F]+)", run("/usr/bin/vcgencmd", "get_throttled").strip())[1]
        text = run("/usr/bin/vcgencmd", "pmic_read_adc")
        parts = rails(text)
        return {"firmwareFlags": int(flags, 16), "piInputV": POWER["read_rail"](text), "rails": parts, "watts": round(sum(r["v"] * r["a"] for r in parts), 3)}

    def read_load(self, now):
        before = self.ticks
        self.ticks = [[int(n) for n in line.split()[1:9]] for line in read("/proc/stat").splitlines() if re.match(r"cpu\d", line)]
        return {"load": busy(before, self.ticks) if before else None, "average": [float(n) for n in read("/proc/loadavg").split()[:3]]}

    def read_fan(self, now):
        return {"fanRPM": int(slurp(sorted(glob.glob(ROOT + "/sys/class/hwmon/hwmon*/fan1_input"))[0]))}

    def read_memory(self, now):
        kb = {name: int(n) * 1024 for name, n in re.findall(r"^(\w+):\s+(\d+) kB$", read("/proc/meminfo"), re.M)}
        return {"memory": {
            "total": kb["MemTotal"], "used": kb["MemTotal"] - kb["MemAvailable"], "available": kb["MemAvailable"],
            "cached": kb["Buffers"] + kb["Cached"] + kb["SReclaimable"] - kb["Shmem"], "swapTotal": kb["SwapTotal"], "swapUsed": kb["SwapTotal"] - kb["SwapFree"],
        }}

    def read_disk(self, now):
        self.drive = root_drive()
        disk = os.path.dirname(self.drive) if os.path.exists(self.drive + "/partition") else self.drive
        counts, space = [int(n) for n in slurp(disk + "/stat").split()], os.statvfs("/")
        return {"disk": {
            "name": os.path.basename(disk), "label": DRIVES[self.node["drive"]],
            "total": space.f_blocks * space.f_frsize, "free": space.f_bavail * space.f_frsize,
            "readBps": self.rate("read", counts[2] * 512, now), "writeBps": self.rate("write", counts[6] * 512, now),
        }}

    def read_network(self, now):
        routes = [line.split() for line in read("/proc/net/route").splitlines()[1:]]
        name = min((r for r in routes if r[1] == "00000000"), key=lambda r: int(r[6]), default=[None])[0]
        moved = re.search(rf"^\s*{re.escape(name)}:(.*)$", read("/proc/net/dev"), re.M)[1].split() if name else None
        signal = re.search(rf"^\s*{re.escape(name)}:\s+\S+\s+\S+\s+(-?\d+)", read("/proc/net/wireless"), re.M) if name else None
        return {"network": {
            "interface": name, "rxBps": moved and self.rate(name + " in", int(moved[0]), now), "txBps": moved and self.rate(name + " out", int(moved[8]), now),
            "signalDbm": int(signal[1]) if signal else None,
            "tailscale": bool(re.search(r"^fd7a115ca1e0\w+ .*\btailscale0$", read("/proc/net/if_inet6"), re.M)),
        }}

    def read_processes(self, now):
        """The busiest programs since the previous look, at most six. Nothing when that was too long ago."""
        used, then = {}, self.last.get("looked", NEVER)
        for pid in filter(str.isdigit, os.listdir(ROOT + "/proc")):
            try:
                name, seconds, start, memory = process(pid)
            except (FileNotFoundError, ProcessLookupError):
                continue
            used[pid, start] = seconds, name, memory
        before, self.used, self.last["looked"] = self.used, used, now
        if now - then > 10:
            return []
        share = (now - then) * os.cpu_count()
        rows = ((spent, name, memory) for key, (seconds, name, memory) in used.items() if (spent := seconds - before.get(key, (0,))[0]) > 0)
        return [{"name": name, "cpu": round(spent / share, 4), "memory": memory} for spent, name, memory in heapq.nlargest(6, rows)]

    def rate(self, what, count, now):
        """Change per second, None on the first reading and when the counter began again."""
        before, self.counts[what] = self.counts.get(what), (count, now)
        return round((count - before[0]) / (now - before[1])) if before and count >= before[0] and now > before[1] else None

    @staticmethod
    def megahertz(name):
        return int(read("/sys/devices/system/cpu/cpufreq/policy0/" + name)) // 1000

    @staticmethod
    def declared_supply():
        with open(ROOT + "/proc/device-tree/chosen/power/max_current", "rb") as f:
            return struct.unpack(">I", f.read())[0]

    @staticmethod
    def protection():
        """Whether the service that shuts the Pi down on a low pack is running, and may really do it."""
        for pid in members("x1202-power"):
            if "--arm" in read(f"/proc/{pid}/cmdline").split("\0"):
                return "armed"
        return "off"

    def read_charge(self):
        try:
            stamp = os.stat(CHARGE).st_mtime_ns
            if stamp != self.charge_stamp:
                self.charge, self.charge_stamp = json.loads(slurp(CHARGE)), stamp
        except FileNotFoundError:
            self.charge = {"run": None}

    # What the readings mean.

    def restore(self):
        """Continue after a restart of this program, but never across a start of the Pi."""
        self.state = {"boot": self.node["bootId"], "input": None, "since": None, "seen": 0, "changed": False, "soc": None, "step": None, "full": None, "low": 100, "flags": 0}
        row = self.db.execute("SELECT value FROM meta WHERE key='state'").fetchone()
        old = json.loads(row[0]) if row else {}
        self.cells = cells.Cells(old.get("soc"))
        if old.get("boot") != self.state["boot"]:
            self.emit(0, "boot", "info", "The Pi started", f"From the {DRIVES[self.node['drive']]}, kernel {self.node['kernel']}", ref="boot " + self.state["boot"])
            with self.db:  # when an earlier start never learned the time, its rows stay where they are
                for table in ("samples", "events"):
                    self.db.execute(f"UPDATE {table} SET guess=NULL WHERE guess IS NOT NULL")
            return
        self.state |= old
        for ms, soc, external in self.db.execute("SELECT ms, socPct, external FROM samples WHERE ms>? ORDER BY ms", ((time.time() - 1800) * 1000,)):
            self.remember(ms / 1000 - self.offset, soc, {1: "external", 0: "battery"}.get(external))

    def remember(self, now, soc, supply):
        """Collect the last half hour of one unbroken input state for the trend."""
        if supply != self.state["input"] or (self.recent and now - self.recent[-1][0] > HOLE):
            self.recent.clear()
        if soc is not None and supply == self.state["input"]:
            self.recent.append((now, soc))
        while self.recent and now - self.recent[0][0] > 1800:
            self.recent.popleft()

    def emit(self, at, kind, severity, title, detail=None, data=None, ref=None):
        self.events.append((at, kind, severity, title, detail, dumps(data or {}), ref))

    def follow_input(self, now):
        s, reading, volts = self.state, self.value["input"], self.value["packV"]
        if reading is None:
            return False
        changed = s["input"] not in (None, reading)
        steady = s["input"] is not None and now - s["seen"] <= HOLE
        if changed:
            detail = f"The pack read {volts:.3f} V{' just before' if self.value['gaugeAt'] < now else ''}" if volts else None
            self.emit(now, "power." + reading, *(("info", "Adapter connected") if reading == "external" else ("notice", "Adapter disconnected")),
                      detail if steady else f"Some time in the last {span(now - s['seen'])}, while nobody was watching")
        if changed or not steady:
            s.update(input=reading, since=now if changed and steady else None, changed=s["changed"] or changed, step=None, full=None, low=100, soc=s["soc"] if steady else None)
            self.recent.clear()
        s["seen"] = now
        # The recorder may have watched the adapter for longer. It has to have looked in this start of the Pi, because it counts a gap only afterwards.
        looked = self.charge.get("external")
        if s["since"] is None and reading == "external" and not s["changed"] and looked and on_time() and max(0, now - 60) < looked - self.offset < now + 60:
            s["since"] = self.charge["run"]["startedAt"] - self.offset
        return changed

    def follow_charge(self, now):
        s, soc, volts = self.state, self.value["socPct"], self.value["packV"]
        if soc is None:
            self.fulls = []
            return
        before, s["soc"] = s["soc"], soc
        if s["input"] == "battery":
            passed = [limit for limit in (20, 10, 5) if soc < limit < s["low"] and before is not None and before >= limit]
            if passed:
                s["low"] = passed[-1]
                self.emit(now, "power.low", "warning", f"Charge below {s['low']}%", f"Running from the cells at {volts:.3f} V", {"pct": s["low"]})
        elif s["input"] == "external":
            step, after = min(int(soc // 10) * 10, 90), None
            if s["since"] is not None:
                after = f"{span(now - s['since'])} after the adapter was connected"
            if s["step"] is None:
                s["step"], s["full"] = step, soc >= 100
            elif step > s["step"]:
                s["step"] = step
                self.emit(now, "charge.milestone", "info", f"Charge passed {step}%", after, {"pct": step})
            self.fulls = [*self.fulls, now] if soc >= 100 else []
            if len(self.fulls) == 3 and not s["full"]:
                s["full"] = True
                self.emit(self.fulls[0], "charge.full", "info", "The cells are full", after, {"pct": 100})

    def follow_flags(self, now):
        s, flags, volts = self.state, self.value["firmwareFlags"], self.value["piInputV"]
        if flags is None:
            return
        fresh, s["flags"] = flags & ~s["flags"], flags
        for bit, kind, title, detail in (
            (0, "undervoltage", "The input voltage dropped too low", f"The 5 V rail reads {volts:.3f} V now"),
            (2, "throttled", "The processor was slowed down", "The firmware protects it from heat or low voltage"),
            (1, "capped", "The clock was held back", "The firmware allows less speed than was asked for"),
        ):
            # Bit 0 is now, bit 16 is since the Pi started. A rail that flickers is worth one line every ten minutes.
            if fresh >> bit & 0x10001 and now - self.told.get(kind, NEVER) > 600:
                self.told[kind] = now
                self.emit(now, "firmware." + kind, "warning", title, detail, {"flags": flags})

    def follow_heat(self, now):
        celsius = self.value["temperatureC"]
        if celsius is not None and celsius > 80 and not self.hot:
            self.hot = True
            self.emit(now, "thermal.limit", "warning", "The processor passed 80 degrees", f"It reads {celsius:.1f} °C", {"temperatureC": celsius})
        elif celsius is not None and celsius < 75:
            self.hot = False

    def follow_usb(self, now):
        plugged, before = devices.plugged(), self.plugged
        if plugged == before:
            return
        known = {d["path"]: d for d in self.inventory["usb"]}
        self.look_around(now)
        self.last["inventory"] = now - 28  # drivers settle a moment later, so look again soon
        known |= {d["path"]: d for d in self.inventory["usb"]}
        self.plugged = plugged
        for path in sorted(plugged ^ (plugged if before is None else before)):
            d, added = known.get(path, {}), path in plugged
            self.emit(now, "usb.added" if added else "usb.removed", "info", f"{d.get('product') or 'A USB device'} {'connected' if added else 'disconnected'}",
                      ", ".join(filter(None, (d.get("port"), d.get("vendor")))) or None, {"path": path})

    def follow_services(self, now):
        """Says when something that was running stays away for 20 seconds, so an ordinary restart is not news."""
        for service, (label, _, _) in SERVICES.items():
            if service in ("x1202-meter", "x1202-charge-20261224"):
                continue  # these two are meant to come and go
            if members(service):
                if self.stopped.pop(service, 0) is None:
                    self.emit(now, "service.up", "info", f"{label} is running again", None, {"service": service})
                self.running.add(service)
            elif service in self.running:
                gone = self.stopped.setdefault(service, now)
                if gone is not None and now - gone >= 20:
                    self.stopped[service] = None
                    self.emit(gone, "service.down", "warning", f"{label} stopped", None, {"service": service})

    def look_around(self, now):
        # USB is worth showing without the pins, and the pins without the names of who holds them.
        said = self.attempt("The pins", lambda: run("/usr/bin/pinctrl", "-p")) or ""
        users = self.attempt("The users of the pins", devices.line_users) or {}
        try:
            self.inventory = {"at": self.wall(now), **devices.inventory(self.value, self.sources, self.drive, said, users)}
            publish(DEVICES, self.inventory)
        except Exception as e:
            self.complain("The inventory", e)
            return False
        return all(p["mode"] for p in self.inventory["header"] if p["bcm"] is not None)

    # One sample.

    def snapshot(self, now):
        v, run = self.value, self.charge["run"]
        return {
            "schema": SCHEMA, "seq": self.seq, "capturedAt": self.wall(now), "node": {**self.node, "bootedAt": self.wall(0)},
            "power": {
                "input": v["input"], "inputSince": v["input"] and self.wall(self.state["since"]), "packV": v["packV"], "socPct": v["socPct"], "gaugePct": v["gaugePct"],
                "gaugeAt": self.wall(v["gaugeAt"]), "piInputV": v["piInputV"], "watts": v["watts"], "rails": v["rails"], "declaredSupplyMA": self.supply,
                "protection": self.guard, "protectionV": 3.3, "trend": v["input"] and self.trend,
            },
            "cpu": {**{k: v[k] for k in ("temperatureC", "frequencyMHz", "governor", "load", "average", "fanRPM", "firmwareFlags")}, **self.limits},
            "memory": v["memory"], "disk": v["disk"], "network": v["network"], "processes": self.busiest,
            "charge": run and {**{k: run[k] for k in ("startedAt", "elapsedS", "complete", "recording")}, "firstFullAt": run["firstFull"] and run["firstFull"]["at"]},
            "sources": {name: {**s, "at": self.wall(s["at"])} for name, s in self.sources.items()},
        }

    def tick(self, now, watched, everything=False):
        self.take("system", now)  # first, because everything after it makes the processor run faster
        self.take("adapter", now)
        for source in ("gauge", "firmware"):
            if self.due(source, 0 if everything else 5, now):
                self.take(source, now)
        self.attempt("The charge run", self.read_charge)
        self.guard = self.attempt("The protection", self.protection)
        if not watched:
            self.busiest = []
        elif self.due("processes", 3, now):
            self.busiest = self.attempt("The programs", lambda: self.read_processes(now)) or []

        changed = self.follow_input(now)
        if self.last["gauge"] == now:
            self.follow_charge(now)
        if self.last["firmware"] == now:
            self.follow_flags(now)
        self.follow_heat(now)
        self.attempt("The USB devices", lambda: self.follow_usb(now))
        self.attempt("The services", lambda: self.follow_services(now))
        looked = (everything or self.due("inventory", 30, now)) and self.look_around(now)

        regular = self.due("row", 9.5, now)
        if changed or regular:
            v = self.value
            load, memory = v["load"] and round(statistics.fmean(v["load"]), 4), v["memory"] and v["memory"]["used"]
            self.rows.append((now, *(v[f] for f in FIELDS[:6]), load, v["fanRPM"], memory, {"external": 1, "battery": 0}.get(v["input"])))
            self.remember(now, v["socPct"], v["input"])
            self.trend = slope(self.recent)
        self.seq += 1
        publish(LIVE, self.snapshot(now))
        percent = self.value["socPct"]
        self.attempt("The percentage for the desktop", lambda: publish(LEVEL, b"" if percent is None else b"%.2f\n" % percent, 0o644))
        self.last["tick"] = now
        if self.events or now - self.last.get("commit", NEVER) >= 60:
            self.commit(now)
        for ref in self.refreshing if everything else ():
            self.answer(ref, {"gauge": self.sources["gauge"]["ok"], "firmware": self.sources["firmware"]["ok"], "inventory": bool(looked)})

    # The history.

    def open(self):
        try:
            db = sqlite3.connect(HISTORY, timeout=5)
            db.executescript(TABLES)
            db.execute("SELECT ms FROM samples ORDER BY ms DESC LIMIT 1").fetchone()
            return db
        except sqlite3.DatabaseError as e:
            if type(e) is not sqlite3.DatabaseError:
                raise  # a full or missing disk is not a damaged file
            db.close()
            self.set_aside(e)
            return self.open()

    def set_aside(self, error):
        """A damaged history is kept for later and a new one begins."""
        print("The history is damaged, a new one begins", repr(error), flush=True)
        os.replace(HISTORY, HISTORY + time.strftime(".damaged-%Y%m%d-%H%M%S"))
        for rest in ("-wal", "-shm"):
            if os.path.exists(HISTORY + rest):
                os.unlink(HISTORY + rest)

    def commit(self, now):
        """Store what waits in memory. When that fails it goes on waiting, up to a day of it."""
        known = on_time()
        if not known and now < 180:
            return
        self.set_clock()  # after the question, because the clock is set a moment before that shows
        self.last["commit"] = now
        guess = None if known else self.offset
        # The helper takes back what nobody waits for any more, and the phone was told that it failed.
        self.events = [e for e in self.events if not UUID.fullmatch(e[-1] or "") or os.path.exists(f"{SPOOL}/{e[-1]}.json")]
        try:
            with self.db:
                if known:  # what was stored before moves by as much as the clock was wrong
                    self.db.execute("UPDATE events SET at=round(at+?-guess,3), guess=NULL WHERE guess IS NOT NULL", (self.offset,))
                    while self.db.execute("UPDATE OR IGNORE samples SET ms=ms+round((?-guess)*1000), guess=NULL WHERE guess IS NOT NULL", (self.offset,)).rowcount:
                        pass  # a row whose new place was still taken goes in the next round
                self.db.executemany(f"INSERT OR IGNORE INTO samples VALUES({','.join('?' * 12)})",
                                    [(round(self.wall(at) * 1000), *row, guess) for at, *row in self.rows])
                self.db.executemany("INSERT OR IGNORE INTO events(at,kind,severity,title,detail,data,ref,guess) VALUES(?,?,?,?,?,?,?,?)",
                                    [(self.wall(at), *rest, guess) for at, *rest in self.events])
                self.db.execute("INSERT OR REPLACE INTO meta VALUES('state',?)", (dumps(self.state),))
                if known and self.due("prune", 86400, now):  # to a clock in the future everything would be old
                    self.db.execute("DELETE FROM samples WHERE ms<?", ((time.time() - KEEP) * 1000,))
                    self.db.execute("DELETE FROM events WHERE at<?", (time.time() - KEEP,))
        except sqlite3.Error as e:
            self.complain("The history", e)
            del self.rows[:-8640], self.events[:-1000]
            if type(e) is sqlite3.DatabaseError:
                self.db.close()
                self.set_aside(e)
                self.db = self.open()
            return
        self.complaints.pop("The history", None)
        stored, self.rows, self.events = [e[-1] for e in self.events if e[-1]], [], []
        for ref in filter(UUID.fullmatch, stored):
            self.answer(ref, {"event": self.db.execute("SELECT id FROM events WHERE ref=?", (ref,)).fetchone()[0]})

    # What the root helper asks for.

    def requests(self, now):
        """Only plain files that the helper's own account wrote count. Anything else is removed unread."""
        waiting = {e[-1] for e in self.events} | set(self.refreshing)
        for name in os.listdir(SPOOL):
            ref = name.removesuffix(".json")
            if name.startswith(".") or ref in waiting:
                continue
            try:
                if not UUID.fullmatch(ref):
                    raise ValueError("The name is not a receipt")
                ask = json.loads(read_safely(f"{SPOOL}/{name}", os.getuid() if ROOT else 0, 4096)[0])
                if ask["op"] == "refresh":
                    self.refreshing.append(ref)
                    continue
                if ask["op"] != "event" or ask["kind"] not in ("mark", "action") or not all(isinstance(ask[k], str) for k in ("title", "detail")):
                    raise ValueError("Not a request this program knows")
                self.emit(float(ask["at"]) - self.offset, ask["kind"], "info", ask["title"], ask["detail"], ref=ref)
            except (OSError, ValueError, KeyError, TypeError) as e:
                self.complain("A request was thrown away", e)
                self.discard(name)

    def answer(self, ref, content):
        self.answers[ref] = content
        self.answers = dict(list(self.answers.items())[-50:])
        publish(ANSWERS, self.answers)
        self.refreshing = [r for r in self.refreshing if r != ref]
        self.discard(ref + ".json")

    def discard(self, name):
        try:
            os.unlink(f"{SPOOL}/{name}")
        except FileNotFoundError:
            pass
        except OSError as e:
            self.complain("A request could not be removed", e)

    def turn(self):
        self.set_clock()
        now = boottime()
        self.requests(now)
        try:
            watched = time.time() - os.stat(WATCHING).st_mtime < 5
        except FileNotFoundError:
            watched = False
        refresh = bool(self.refreshing) and now - self.last.get("gauge", NEVER) >= 5  # the gauge is never asked more often
        if refresh or now - self.last.get("tick", NEVER) >= (0.9 if watched else 9.9):
            self.tick(now, watched, refresh)
        elif self.events and now - self.last.get("commit", NEVER) >= 1:
            self.commit(now)


def main():
    if boottime() < 120:
        # The sandbox lists its devices once, when the unit starts. One that appeared later stays closed, so begin again.
        for device in ("i2c-1", "gpiochip0", "gpiomem0", "vcio_gencmd"):
            os.close(os.open(f"{ROOT}/dev/{device}", os.O_RDWR))
    over = []
    signal.signal(signal.SIGTERM, lambda *_: over.append(True))
    sampler = Sampler()
    while not over:
        time.sleep(0.25)
        sampler.turn()
    sampler.commit(boottime())


if __name__ == "__main__":
    main()
