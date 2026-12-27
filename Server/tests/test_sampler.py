import contextlib
import json
import os
import sqlite3
import time
import unittest
import uuid
from unittest import mock

import pi
from pi import CAPTURED, ROOT, get, put

import common
import devices
import sampler


class Readings(unittest.TestCase):
    """The words of the real tools, and what must never be made of them."""

    def test_rails(self):
        rails = sampler.rails(CAPTURED["vcgencmd pmic_read_adc"])
        self.assertEqual(len(rails), 12)
        self.assertEqual(rails[7], {"name": "VDD_CORE", "v": 0.8354082, "a": 3.42912})
        self.assertNotIn("EXT5V", [r["name"] for r in rails])
        self.assertAlmostEqual(sum(r["v"] * r["a"] for r in rails), 5.2503, 3)
        for broken in ("", "error=1", CAPTURED["vcgencmd pmic_read_adc"].replace("VDD_CORE_V volt(15)=0.83540820V", "")):
            with self.assertRaises((ValueError, KeyError)):
                sampler.rails(broken)

    def test_header(self):
        pins = devices.header(CAPTURED["pinctrl -p"], {2: "kernel", 3: "kernel"})
        self.assertEqual([p["pin"] for p in pins], list(range(1, 41)))
        self.assertEqual(pins[0], {"pin": 1, "name": "3V3", "kind": "power", "bcm": None, "mode": None, "pull": None, "level": None, "consumer": None, "claim": None, "note": None})
        self.assertEqual(pins[2], {"pin": 3, "name": "GPIO2", "kind": "gpio", "bcm": 2, "mode": "SDA1", "pull": "up", "level": 1, "consumer": "kernel",
                                   "claim": "geekworm.x1202", "note": "Talks to the fuel gauge"})
        self.assertEqual((pins[26]["name"], pins[27]["name"], pins[26]["kind"]), ("ID_SD", "ID_SC", "id"))
        self.assertEqual((pins[35]["bcm"], pins[35]["mode"], pins[35]["pull"], pins[35]["level"]), (16, "unused", "down", None))
        self.assertEqual([p["kind"] for p in pins].count("ground"), 8)
        driven = CAPTURED["pinctrl -p"].replace("11: no    pd | -- // GPIO17 = none", "11: op dl pn | lo // GPIO17 = output")
        self.assertEqual([devices.header(driven, {})[10][k] for k in ("mode", "pull", "level")], ["output", "none", 0])
        silent = devices.header("", {})  # what a pin is does not depend on whether pinctrl answers, only what it does
        fixed = ("pin", "name", "kind", "bcm", "claim", "note")
        self.assertEqual([[p[k] for k in fixed] for p in silent], [[p[k] for k in fixed] for p in pins])
        self.assertEqual({(p["mode"], p["pull"], p["level"]) for p in silent}, {(None, None, None)})
        self.assertEqual([p["pin"] for p in pins if p["mode"] is None], [p["pin"] for p in pins if p["bcm"] is None])

    def test_usb(self):
        pi.build()
        found = {d["path"]: d for d in devices.usb(CAPTURED["disk"]["real"])}
        self.assertEqual(list(found), ["1-2", "1-2.1", "4-1"])
        self.assertEqual(found["1-2"], {"path": "1-2", "parent": None, "port": "USB 2", "vendor": "Huasheng Electronics", "product": "USB2.0 HUB", "vid": "214b", "pid": "7250",
                                        "mbps": 480, "classes": ["Hub"], "drivers": ["hub"], "role": None})
        self.assertEqual((found["1-2.1"]["parent"], found["1-2.1"]["classes"], found["1-2.1"]["drivers"]), ("1-2", ["HID"], ["usbhid"]))
        self.assertEqual((found["4-1"]["port"], found["4-1"]["role"], found["4-1"]["classes"], found["4-1"]["mbps"]), ("USB 3", "boot", ["Mass Storage"], 5000))

    def test_a_fan_that_stands_still(self):
        pi.build()
        for rpm, celsius, health in ((0, 64.9, "ok"), (0, 65.0, "degraded"), (900, 80.0, "ok"), (0, None, "ok"), (None, 80.0, "unknown")):
            found = {a["id"]: a["health"] for a in devices.adapters({"fanRPM": rpm, "temperatureC": celsius}, {}, [])}
            self.assertEqual(found["fan"], health, (rpm, celsius))

    def test_load(self):
        self.assertEqual(sampler.busy([[0] * 8], [[25, 0, 25, 40, 10, 0, 0, 0]]), [0.5])
        self.assertEqual(sampler.busy([[0] * 8], [[0, 0, 0, 90, 10, 0, 0, 0]]), [0])

    def test_trend(self):
        line = [(t, 10 + 16.9 * t / 3600) for t in range(0, 1801, 10)]
        self.assertEqual(sampler.slope(line), {"pctPerHour": 16.9, "spanS": 1800, "samples": 181})
        self.assertEqual(sampler.slope([(t, 50 - 12 * t / 3600) for t in range(0, 601, 10)])["pctPerHour"], -12)
        self.assertIsNone(sampler.slope(line[:60]))  # 590 seconds
        self.assertIsNone(sampler.slope([]))

    def test_span(self):
        self.assertEqual((sampler.span(4385), sampler.span(130)), ("1 h 13 min", "2 min"))


class Sampling(unittest.TestCase):
    def setUp(self):
        pi.build()
        pi.gauge()
        self.clock = 50_000.0  # seconds since boot
        self.cores = [[int(n) for n in line.split()[1:]] for line in CAPTURED["proc"]["stat"].splitlines()[1:]]
        self.shift = time.time() - self.clock
        for patch in (mock.patch("smbus2.SMBus", pi.Bus), mock.patch.object(sampler, "boottime", lambda: self.clock), mock.patch.object(sampler.time, "time", lambda: self.clock + self.shift)):
            patch.start()
            self.addCleanup(patch.stop)
        self.enterContext(pi.quiet())
        self.sampler = sampler.Sampler()
        self.addCleanup(lambda: self.sampler.db.close())

    def later(self, seconds=10, watched=False, busy=0):
        """The Pi goes on for a while with its cores this busy, then one sample is taken."""
        self.clock += seconds
        self.sampler.set_clock()
        for core in self.cores:
            core[0], core[3] = core[0] + round(100 * seconds * busy), core[3] + round(100 * seconds * (1 - busy))
        put("/proc/stat", "".join(f"cpu{i} {' '.join(map(str, core))}\n" for i, core in enumerate(self.cores)))
        self.sampler.tick(self.clock, watched)
        return json.loads(get("/run/pi5-companion/live/live.json"))

    def stored(self, what="kind, title, detail"):
        return pi.history(f"SELECT {what} FROM events ORDER BY id")

    def kinds(self):
        return [kind for kind, in self.stored("kind")]

    def test_snapshot(self):
        now = self.later()
        self.assertEqual(now["power"] | {"rails": 0, "inputSince": 0}, {
            "input": "external", "inputSince": 0, "packV": 3.82, "socPct": now["power"]["socPct"], "gaugePct": 18.27734375, "gaugeAt": now["capturedAt"], "piInputV": 5.14292, "watts": 5.25, "rails": 0,
            "declaredSupplyMA": 5000, "protection": "armed", "protectionV": 3.3, "trend": None})
        self.assertIsNone(now["power"]["inputSince"])  # nobody saw the adapter being connected
        self.assertAlmostEqual(now["power"]["socPct"], 32.5, 0)
        self.assertAlmostEqual(float(get("/run/pi5-companion/level/percent")), now["power"]["socPct"], 2)
        cpu = now["cpu"]
        self.assertEqual((cpu["temperatureC"], cpu["frequencyMHz"], cpu["minMHz"], cpu["maxMHz"], cpu["fanRPM"], cpu["firmwareFlags"], cpu["average"]), (57.3, 1500, 1500, 2400, 3597, 0, [0.36, 0.35, 0.29]))
        self.assertEqual(now["memory"]["used"] + now["memory"]["available"], now["memory"]["total"])
        self.assertEqual(now["memory"]["cached"], (154416 + 2246368 + 58512 - 110384) * 1024)  # Shmem is in Cached and in used
        self.assertEqual((now["disk"]["name"], now["disk"]["label"], now["disk"]["writeBps"]), ("sda", "USB boot drive", 0))
        self.assertEqual(now["network"], {"interface": "wlan0", "rxBps": 0, "txBps": 0, "signalDbm": -57, "tailscale": True})
        self.assertEqual((now["node"]["os"], now["node"]["model"], now["node"]["bootId"], now["charge"], now["processes"]), ("Debian 13", "Raspberry Pi 5 Model B Rev 1.1", pi.BOOT, None, []))
        self.assertAlmostEqual(now["node"]["bootedAt"], self.shift, 2)
        self.assertEqual({name: s["ok"] for name, s in now["sources"].items()} | {"system": 0}, {"adapter": True, "gauge": True, "firmware": True, "system": 0})
        self.assertEqual(self.later()["seq"], now["seq"] + 1)

    def test_the_system_on_the_card(self):
        usb = self.later()
        pi.card()
        self.sampler = sampler.Sampler()
        now = self.later()
        self.assertEqual((usb["node"]["drive"], usb["node"]["desktop"], usb["cpu"]["governor"]), ("usb", True, "ondemand"))
        self.assertEqual((now["node"]["drive"], now["node"]["desktop"], now["cpu"]["governor"], now["cpu"]["maxMHz"]), ("sd", False, "powersave", 1500))
        self.assertNotEqual(now["node"]["id"], usb["node"]["id"])
        self.assertEqual((now["disk"]["name"], now["disk"]["label"]), ("mmcblk0", "microSD card"))
        self.assertEqual((now["power"]["gaugePct"], now["power"]["protection"], now["sources"]["system"]["ok"]), (18.27734375, "armed", True))

    def test_rates_and_load(self):
        self.later()
        put("/proc/net/dev", CAPTURED["proc"]["net/dev"].replace("19567302", "19577302"))
        now = self.later(busy=0.25)
        self.assertEqual((now["cpu"]["load"], now["network"]["rxBps"], now["network"]["txBps"]), ([0.25] * 4, 1000, 0))

    def test_missing_sensors_are_null_and_say_so(self):
        """Whatever a broken sensor answers, it never turns into a number, least of all 0."""
        for words in ({2: OSError(121, "Remote I/O error"), 4: 0}, {2: 0, 4: 0}, {2: 65535, 4: 65535}, {2: 48896, 4: [1]}):
            pi.Bus.words = words
            now = self.later()
            self.assertEqual((now["power"]["packV"], now["power"]["socPct"], now["power"]["gaugeAt"]), (None, None, None), words)
            self.assertEqual((now["sources"]["gauge"]["ok"], now["sources"]["gauge"]["error"]), (False, "The battery gauge could not be read"))
            self.assertEqual(now["power"]["input"], "external")  # the others go on
            self.assertEqual(get("/run/pi5-companion/level/percent"), "")
        pi.tool("pinctrl", pi.says(" 6: no    pu | -- // GPIO6 = none"))
        pi.tool("vcgencmd", "echo error=1 error_msg='Command not registered'\n")
        os.unlink(ROOT + "/sys/class/hwmon/hwmon2/fan1_input")
        put("/sys/class/thermal/thermal_zone0/temp", "")
        now = self.later()
        self.assertEqual([now["power"][k] for k in ("input", "inputSince", "piInputV", "watts", "rails", "trend")], [None] * 6)
        self.assertEqual([now["cpu"][k] for k in ("fanRPM", "temperatureC", "firmwareFlags")], [None] * 3)
        self.assertEqual(now["sources"]["system"]["error"], "The temperature could not be read. The fan speed could not be read")
        self.assertEqual(now["cpu"]["frequencyMHz"], 1500)
        self.sampler.commit(self.clock)
        row = pi.history("SELECT packV, socPct, piInputV, watts, temperatureC, fanRPM, external, frequencyMHz FROM samples ORDER BY ms DESC")[0]
        self.assertEqual(row, (None,) * 7 + (1500,))

    def test_a_hanging_tool_is_cut_off(self):
        pi.tool("vcgencmd", "exec sleep 30\n")
        with mock.patch.object(sampler, "run", lambda *command: common.run(*command, timeout=0.2)):
            self.assertFalse(self.later()["sources"]["firmware"]["ok"])

    def test_adapter_events(self):
        self.later()
        pi.adapter(False)
        pi.gauge(3.57, 63)
        now = self.later()
        self.assertEqual((now["power"]["input"], now["power"]["inputSince"]), ("battery", now["capturedAt"]))
        pi.adapter(True)
        self.later()
        self.assertEqual(self.stored()[1:], [("power.battery", "Adapter disconnected", "The pack read 3.570 V"), ("power.external", "Adapter connected", "The pack read 3.570 V")])
        self.assertEqual(pi.history("SELECT external FROM samples ORDER BY ms"), [(1,), (0,), (1,)])  # both transitions are on the drive already

    def test_what_was_not_seen_is_not_told_as_if(self):
        self.later()
        pi.adapter(False)
        self.assertIsNone(self.later(3720)["power"]["inputSince"])  # the sampler was away for an hour
        pi.adapter(True)
        self.later(1, watched=True)  # and the gauge was asked a second ago
        self.assertEqual(self.stored("kind, detail")[1:], [("power.battery", "Some time in the last 1 h 2 min, while nobody was watching"), ("power.external", "The pack read 3.820 V just before")])

    def test_unknown_for_a_while_forgets_since_when(self):
        self.later()
        pi.adapter(False)
        since = self.later()["power"]["inputSince"]
        text = pi.CAPTURED["pinctrl get 6"].replace("hi", "lo")
        pi.tool("pinctrl", "exit 1\n")
        self.assertIsNone(self.later()["power"]["input"])
        pi.tool("pinctrl", pi.says(text))
        self.assertEqual(self.later()["power"]["inputSince"], since)  # ten seconds are not a hole
        self.assertIsNone(self.later(300)["power"]["inputSince"])

    def test_restart_continues_but_a_new_boot_does_not(self):
        self.later()
        pi.adapter(False)
        since = self.later()["power"]["inputSince"]
        for _ in range(70):
            now = self.later()
        self.assertEqual(now["power"]["trend"]["samples"], 71)
        self.sampler.commit(self.clock)
        self.sampler.db.close()
        self.sampler = sampler.Sampler()
        now = self.later()
        self.assertEqual((now["power"]["inputSince"], now["power"]["trend"]["samples"], now["seq"]), (since, 72, 73))
        self.assertEqual(self.kinds().count("boot"), 1)
        put("/proc/sys/kernel/random/boot_id", "11111111-2222-3333-4444-555555555555\n")
        self.sampler.db.close()
        self.sampler = sampler.Sampler()
        now = self.later()
        self.assertEqual((now["power"]["inputSince"], now["power"]["trend"], self.kinds().count("boot")), (None, None, 2))

    def test_since_from_the_charge_run(self):
        """The recorder may have watched the adapter for longer than this program, but only its word for every single sample counts."""
        run = {"startedAt": self.clock + self.shift - 4000, "elapsedS": 4000, "complete": False, "recording": True, "firstFull": None}

        def since(ago, seconds=10):
            put("/run/pi5-companion/live-charge/charge.json", json.dumps({"run": run, "external": None if ago is None else self.clock + self.shift + seconds - ago}))
            self.sampler.charge_stamp = None
            self.now = self.later(seconds)
            return self.now["power"]["inputSince"]
        self.assertIsNone(since(None))  # it is recording and sees the adapter, but it did not all the time
        self.assertIsNone(since(61))  # it stopped
        os.rename(ROOT + "/run/systemd/timesync/synchronized", ROOT + "/away")
        self.assertIsNone(since(1))  # nobody can compare times before the clock is set
        os.rename(ROOT + "/away", ROOT + "/run/systemd/timesync/synchronized")
        self.assertEqual(since(1), round(run["startedAt"], 3))
        self.assertEqual(self.now["charge"], {"startedAt": run["startedAt"], "elapsedS": 4000, "complete": False, "recording": True, "firstFullAt": None})
        for connected in (False, True):  # too short for the recorder
            pi.adapter(connected)
            self.later(4)
        self.assertIsNone(since(1, 300))  # this program was away then, and it remembers what it saw before
        self.cold()
        self.network(0)
        self.assertIsNone(since(25))  # its last look was five seconds before the Pi started again
        self.assertEqual(since(1), round(run["startedAt"], 3))

    def says(self, percent):
        with mock.patch.object(self.sampler.cells, "follow", lambda *_: percent):
            return self.later()

    def test_charge_events(self):
        self.says(19.99609375)
        for percent in (20, 19.99, 20.2, 31, 99.9, 99.996, 100, 99.99, 100, 100, 100.5, 100):
            self.says(percent)
        self.assertEqual([title for title, in self.stored("title")][1:], ["Charge passed 20%", "Charge passed 30%", "Charge passed 90%", "The cells are full"])

    def test_low_events(self):
        self.says(21)
        pi.adapter(False)
        for percent in (21, 20, 19.9, 20.1, 19.8, 9.9, 4.9, 4.8):
            self.says(percent)
        self.assertEqual([title for title, in self.stored("title")][2:], ["Charge below 20%", "Charge below 10%", "Charge below 5%"])

    def test_firmware_and_heat_events(self):
        self.later()
        flags = pi.CAPTURED["vcgencmd get_throttled"]
        pi.tool("vcgencmd", 'if [ "$1" = get_throttled ]; then\n' + pi.says("throttled=0x50005") + "else\n" + pi.says(CAPTURED["vcgencmd pmic_read_adc"].replace("5.14292", "4.61000")) + "fi\n")
        for heat in (79900, 80500, 79000, 81000, 74000, 80100):
            put("/sys/class/thermal/thermal_zone0/temp", f"{heat}\n")
            self.later()
        self.assertEqual(self.stored()[1:], [
            ("firmware.undervoltage", "The input voltage dropped too low", "The 5 V rail reads 4.610 V now"),
            ("firmware.throttled", "The processor was slowed down", "The firmware protects it from heat or low voltage"),
            ("thermal.limit", "The processor passed 80 degrees", "It reads 80.5 °C"), ("thermal.limit", "The processor passed 80 degrees", "It reads 80.1 °C")])
        self.assertIn("0x0", flags)

    def test_usb_events(self):
        self.later()
        link = ROOT + "/sys/bus/usb/devices/1-2.1"
        target = os.readlink(link)
        os.unlink(link)
        self.later()
        self.assertEqual([d["path"] for d in json.loads(get("/run/pi5-companion/live/devices.json"))["usb"]], ["1-2", "4-1"])
        os.symlink(target, link)
        self.later()
        self.assertEqual(self.stored()[1:], [("usb.removed", "USB Receiver disconnected", "USB 2, Logitech"), ("usb.added", "USB Receiver connected", "USB 2, Logitech")])

    def test_devices_without_pinctrl(self):
        """USB and the adapters are read without it, so they are still told, but the reading is not called complete."""
        pi.tool("pinctrl", "exit 1\n")
        self.later()
        found = json.loads(get("/run/pi5-companion/live/devices.json"))
        self.assertEqual(([d["path"] for d in found["usb"]], len(found["adapters"]), len(found["header"]), found["header"][10]["name"], found["header"][10]["mode"]), (["1-2", "1-2.1", "4-1"], 4, 40, "GPIO17", None))
        self.assertFalse(self.sampler.look_around(self.clock))
        pi.tool("pinctrl", pi.says("\n".join(CAPTURED["pinctrl -p"].splitlines()[:30])))
        self.assertFalse(self.sampler.look_around(self.clock))  # half an answer
        pi.adapter(True)
        self.assertTrue(self.sampler.look_around(self.clock))

    def test_the_clock_speed_is_read_before_the_work(self):
        """Running a tool makes the processor faster, and that is not what the phone wants to know."""
        speed = "/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq"
        pi.tool("pinctrl", f"echo 2400000 > {ROOT}{speed}\n" + pi.says(CAPTURED["pinctrl get 6"]))
        self.assertEqual(self.later()["cpu"]["frequencyMHz"], 1500)
        self.assertEqual(get(speed), "2400000\n")

    def test_service_events(self):
        self.later()
        pi.service("jellyfin", None)
        self.later(1, watched=True)
        pi.service("jellyfin")
        self.later(1, watched=True)  # an ordinary restart
        pi.service("x1202-power", None)
        self.assertEqual(self.later()["power"]["protection"], "off")
        self.later(20)
        pi.service("x1202-power", command="python3 guard")
        self.assertEqual(self.later()["power"]["protection"], "off")  # running, but not armed
        self.assertEqual([title for title, in self.stored("title")][1:], ["Low battery protection stopped", "Low battery protection is running again"])

    def test_pace(self):
        """Watched it looks every second but asks the gauge every five, and only every tenth sample is stored."""
        asked = []
        with mock.patch.object(pi.Bus, "__enter__", lambda bus: asked.append(self.clock) or bus):
            for _ in range(41):
                self.clock += 0.25
                os.utime(ROOT + "/run/pi5-companion/watch", None)
                put("/run/pi5-companion/watch/watching", "")
                os.utime(ROOT + "/run/pi5-companion/watch/watching", (self.clock + self.shift,) * 2)
                self.sampler.turn()
        self.assertEqual(len(json.loads(get("/run/pi5-companion/live/live.json"))["sources"]), 4)
        self.assertEqual(self.sampler.seq, 11)
        self.assertEqual([b - a for a, b in zip(asked, asked[1:])], [5, 5])
        self.assertEqual(len(self.sampler.rows) + 1, 2)  # one went out with the event of the boot

    def test_programs(self):
        pi.service("ollama", 4343)  # this one does nothing at all
        self.later(1, watched=True)
        put("/proc/4242/stat", get("/proc/4242/stat").replace(" 250 50 ", " 350 150 "))
        self.assertEqual(self.later(1, watched=True)["processes"], [])
        self.later(1, watched=True)
        self.assertEqual([p["name"] for p in self.later(1, watched=True)["processes"]], ["a (strange) name"])
        self.assertEqual(self.later()["processes"], [])

    def test_mark_and_refresh(self):
        self.later()
        mark, refresh = str(uuid.uuid4()), str(uuid.uuid4())
        put(f"/run/pi5-companion/spool/{mark}.json", json.dumps({"op": "event", "kind": "mark", "title": "Kettle on", "detail": "Left from José’s iPhone", "at": self.clock + self.shift - 3}))
        put(f"/run/pi5-companion/spool/{refresh}.json", json.dumps({"op": "refresh"}))
        self.clock += 1
        self.sampler.turn()
        id, at, title = self.stored("id, at, title")[-1]
        self.assertEqual((title, at), ("Kettle on", round(self.clock + self.shift - 4, 3)))
        self.assertEqual(json.loads(get("/run/pi5-companion/live/answers.json")), {mark: {"event": id}})
        self.clock += 3
        self.sampler.turn()
        self.assertEqual(os.listdir(ROOT + "/run/pi5-companion/spool"), [refresh + ".json"])  # the gauge was asked 4 seconds ago
        self.clock += 1
        self.sampler.turn()
        self.assertEqual(json.loads(get("/run/pi5-companion/live/answers.json"))[refresh], {"gauge": True, "firmware": True, "inventory": True})
        self.assertEqual(os.listdir(ROOT + "/run/pi5-companion/spool"), [])

    def test_the_same_mark_twice_is_one_event(self):
        self.later()
        ask = json.dumps({"op": "event", "kind": "mark", "title": "Once", "detail": "", "at": self.clock + self.shift})
        name = f"/run/pi5-companion/spool/{uuid.uuid4()}.json"
        for _ in range(2):  # the sampler stored it and died before it could clear the spool
            put(name, ask)
            self.clock += 1
            self.sampler.turn()
        self.assertEqual(self.kinds().count("mark"), 1)

    def test_a_mark_the_phone_was_told_has_failed(self):
        """The helper takes its request back when the answer does not come. Then it must not appear an hour later."""
        self.later()
        real, name = self.sampler.db, f"/run/pi5-companion/spool/{uuid.uuid4()}.json"
        self.sampler.db = mock.MagicMock()
        self.sampler.db.__enter__.side_effect = sqlite3.OperationalError("database or disk is full")
        put(name, json.dumps({"op": "event", "kind": "mark", "title": "Too late", "detail": "", "at": self.clock + self.shift}))
        for _ in range(2):
            self.clock += 1
            self.sampler.turn()
        self.assertEqual(self.sampler.events[-1][3], "Too late")
        os.unlink(ROOT + name)
        self.sampler.db = real
        self.clock += 1
        self.sampler.turn()
        self.assertEqual((self.sampler.events, self.kinds()), ([], ["boot"]))

    def test_garbage_in_the_spool(self):
        """Links, folders, pipes and nonsense are thrown away unread and nothing outside the spool is touched."""
        self.later()
        spool, good = "/run/pi5-companion/spool/", json.dumps({"op": "event", "kind": "mark", "title": "Stolen", "detail": "", "at": 1})
        put("/secret.json", good)
        os.symlink(ROOT + "/secret.json", f"{ROOT}{spool}{uuid.uuid4()}.json")
        os.symlink("/dev/zero", f"{ROOT}{spool}{uuid.uuid4()}.json")
        os.mkfifo(f"{ROOT}{spool}{uuid.uuid4()}.json")
        for name, text in (("evil.json", good), (f"{uuid.uuid4()}.json", "{"), (f"{uuid.uuid4()}.json", "[]"), (f"{uuid.uuid4()}.json", '{"op":"event","kind":"power.battery","title":"x","detail":"","at":1}'),
                           (f"{uuid.uuid4()}.json", '{"op":"event","kind":"mark","title":{"a":1},"detail":"","at":1}'), (f"{uuid.uuid4()}.json", '{"op":"format"}'), (f"{uuid.uuid4()}.json", " " * 5000)):
            put(spool + name, text)
        self.clock += 1
        self.sampler.turn()
        self.assertEqual((os.listdir(ROOT + spool), self.kinds()), ([], ["boot"]))
        self.assertEqual(get("/secret.json"), good)
        with mock.patch.object(sampler.os, "getuid", lambda: 12345):  # a file of another account
            put(f"{spool}{uuid.uuid4()}.json", good)
            self.sampler.requests(self.clock)
        self.assertEqual((os.listdir(ROOT + spool), self.sampler.events), ([], []))

    def test_damaged_history_is_set_aside(self):
        self.later()
        self.sampler.db.close()
        for name in ("history.db-wal", "history.db-shm"):
            if os.path.exists(f"{ROOT}/var/lib/pi5-companion/{name}"):
                os.unlink(f"{ROOT}/var/lib/pi5-companion/{name}")
        put("/var/lib/pi5-companion/history.db", "This is not a database at all, " * 200)
        self.sampler = sampler.Sampler()
        self.later()
        self.assertEqual(self.kinds(), ["boot"])
        self.assertEqual(len([n for n in os.listdir(ROOT + "/var/lib/pi5-companion") if ".damaged-" in n]), 1)

    def test_rows_wait_while_the_drive_is_full(self):
        self.later()
        real = self.sampler.db
        self.sampler.db = mock.MagicMock()
        self.sampler.db.__enter__.side_effect = sqlite3.OperationalError("database or disk is full")
        for _ in range(7):
            self.later()
        self.assertEqual(len(self.sampler.rows), 7)
        self.sampler.db = real
        self.later(60)
        self.assertEqual(self.sampler.rows, [])
        self.assertEqual(pi.history("SELECT count(*) FROM samples"), [(9,)])

    def test_nothing_is_stored_before_the_clock_is_right(self):
        os.unlink(ROOT + "/run/systemd/timesync/synchronized")
        self.sampler.db.close()
        os.unlink(common.HISTORY)
        self.shift -= 90_000  # a cold start without a clock battery, two seconds after the kernel
        self.clock = 2.0
        self.sampler = sampler.Sampler()
        self.later()
        self.assertEqual(self.kinds(), [])
        self.shift += 90_000
        put("/run/systemd/timesync/synchronized", "")
        self.later()
        self.assertAlmostEqual(self.stored("at")[0][0], self.shift, 2)
        self.assertEqual([round(ms / 1000 - self.shift) for ms, in pi.history("SELECT ms FROM samples")], [12, 22])

    def cold(self):
        """The Pi was off. Its clock has no battery and goes on from the moment the power went."""
        with contextlib.suppress(FileNotFoundError):
            os.unlink(ROOT + "/run/systemd/timesync/synchronized")
        put("/proc/sys/kernel/random/boot_id", f"{uuid.uuid4()}\n")
        self.sampler.db.close()
        self.shift, self.clock = self.shift + self.clock - 10, 10.0
        self.sampler = sampler.Sampler()

    def network(self, wrong=172_800):
        """Now it hears that this was two days ago."""
        self.shift += wrong
        put("/run/systemd/timesync/synchronized", "")

    def since_boot(self):
        """The stored rows and events of this start, in seconds since it."""
        rows = [round(ms / 1000 - self.shift, 1) for ms, in pi.history("SELECT ms FROM samples ORDER BY ms")]
        return [t for t in rows if t > 0], [(kind, round(at - self.shift, 1)) for kind, at in self.stored("kind, at") if at > self.shift - 1]

    def test_the_clock_is_set_between_two_samples(self):
        self.cold()
        self.later()
        self.network()
        put(f"/run/pi5-companion/spool/{uuid.uuid4()}.json", json.dumps({"op": "event", "kind": "mark", "title": "Back", "detail": "", "at": self.clock + self.shift}))
        self.clock += 1
        self.sampler.turn()
        self.assertEqual(self.since_boot(), ([20], [("boot", 0), ("mark", 20)]))

    def test_the_clock_is_set_in_the_middle_of_a_sample(self):
        self.cold()
        with mock.patch.object(self.sampler, "follow_heat", lambda now: self.network()):
            self.later()
        self.assertEqual(self.since_boot(), ([20], [("boot", 0)]))

    def test_the_clock_is_set_much_later(self):
        """What was stored until then moves to its real time, also when the sampler started again meanwhile."""
        self.later()
        self.sampler.commit(self.clock)
        earlier = pi.history("SELECT ms FROM samples")
        self.cold()
        for connected in (True, True, False, *[None] * 18):
            if connected is not None:
                pi.adapter(connected)
            self.later()
        self.sampler.commit(self.clock)
        self.assertEqual(pi.history("SELECT count(*) FROM samples"), [(22,)])  # nobody waits longer than three minutes for a network
        self.sampler.db.close()
        self.network()
        self.sampler = sampler.Sampler()
        self.assertAlmostEqual(self.later(60)["power"]["inputSince"], self.shift + 40, 2)
        self.assertEqual(self.since_boot(), ([*range(20, 221, 10), 280], [("boot", 0), ("power.battery", 40)]))
        self.assertEqual(pi.history("SELECT ms FROM samples ORDER BY ms LIMIT 1"), earlier)  # the start before knew its time
        self.assertEqual(pi.history("SELECT count(*) FROM samples"), [(23,)])

    def test_the_clock_was_wrong_by_exactly_three_samples(self):
        """Every row moves to the place of another one."""
        self.cold()
        for _ in range(20):
            self.later()
        self.sampler.commit(self.clock)
        self.network(30)
        self.later(60)
        self.assertEqual(self.since_boot()[0], [*range(20, 211, 10), 270])

    def test_a_start_that_never_learned_the_time(self):
        """Nobody can say any more when that was, least of all the next start."""
        self.cold()
        for _ in range(18):
            self.later()
        stored = pi.history("SELECT ms FROM samples ORDER BY ms")
        self.assertGreater(len(stored), 10)
        self.cold()
        self.network()
        self.later()
        self.assertEqual(pi.history("SELECT ms FROM samples ORDER BY ms")[:-1], stored)

    def test_a_clock_in_the_future_deletes_nothing(self):
        self.later()
        self.sampler.commit(self.clock)
        self.cold()
        self.shift += 90 * 86400
        self.later(200)
        self.assertEqual(pi.history("SELECT count(*) FROM samples"), [(2,)])

    def test_old_rows_go(self):
        self.later()
        pi.history("INSERT INTO samples(ms) VALUES(1000)")
        self.sampler.last.pop("prune")
        self.later(60)
        self.assertEqual(pi.history("SELECT count(*) FROM samples WHERE ms=1000"), [(0,)])


class Files(unittest.TestCase):
    def setUp(self):
        pi.build()

    def test_read_safely_follows_no_link(self):
        put("/a/b/file", "text")
        self.assertEqual(common.read_safely(ROOT + "/a/b/file", os.getuid(), 10)[0], b"text")
        os.symlink(ROOT + "/a/b", ROOT + "/a/link")
        os.symlink(ROOT + "/a/b/file", ROOT + "/a/b/other")
        for path, owner, limit in (("/a/link/file", os.getuid(), 10), ("/a/b/other", os.getuid(), 10), ("/a/b/file", 12345, 10), ("/a/b/file", os.getuid(), 3), ("/a/b", os.getuid(), 10)):
            with self.assertRaises(OSError, msg=path):
                common.read_safely(ROOT + path, owner, limit)

    def test_publish_leaves_no_halves(self):
        common.publish(ROOT + "/a.json", {"a": "é"}, 0o600, durable=True)
        with self.assertRaises(ValueError):
            common.publish(ROOT + "/a.json", {"a": float("nan")})
        self.assertEqual((get("/a.json"), os.stat(ROOT + "/a.json").st_mode & 0o777), ('{"a":"é"}', 0o600))
        self.assertEqual([n for n in os.listdir(ROOT) if n.startswith(".")], [])
        os.unlink(ROOT + "/a.json")


if __name__ == "__main__":
    unittest.main()
