import base64
import contextlib
import csv
import io
import json
import os
import socket
import threading
import time
import unittest
import uuid
from unittest import mock

import pi
from pi import ROOT, get, put, wait

import common
import helper
from common import Refusal

LED = "/sys/class/leds/ACT/"


class Base(unittest.TestCase):
    def setUp(self):
        pi.build()
        self.enterContext(pi.quiet())
        self.helper = helper.Helper()
        self.phone = self.pair()
        self.addCleanup(self.finish)

    def finish(self):
        self.helper.stop.set()
        for worker in self.helper.workers:
            worker.join(5)

    def pair(self, phone=None):
        phone = phone or pi.Phone()
        answer = self.helper.pair(phone.card(self.helper.new_code({})["code"]))
        phone.id, phone.token = answer["clientId"], answer["token"]
        return phone

    @contextlib.contextmanager
    def refused(self, status, code):
        with self.assertRaises(Refusal) as caught:
            yield
        self.assertEqual((caught.exception.status, caught.exception.code), (status, code), str(caught.exception))

    def act(self, order, phone=None):
        return self.helper.act({"client": (phone or self.phone).id, "order": order})

    def outcome(self, receipt, patience=5):
        """The receipt once the command has ended."""
        item = self.helper.receipts[receipt["id"]]
        wait(lambda: item["receipt"]["state"] != "running", patience)
        return item["receipt"]

    def sampler(self, answer):
        """Stands in for the sampler: takes every request out of the spool and answers it."""
        seen = []

        def loop():
            answers = {}
            while not self.helper.stop.wait(0.02):
                for name in os.listdir(ROOT + "/run/pi5-companion/spool"):
                    if not name.startswith("."):
                        ask = json.loads(get("/run/pi5-companion/spool/" + name))
                        seen.append(ask)
                        answers[name.removesuffix(".json")] = answer(ask)
                        os.unlink(f"{ROOT}/run/pi5-companion/spool/{name}")
                        common.publish(common.ANSWERS, answers)
        thread = threading.Thread(target=loop)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(self.helper.stop.set)
        return seen


class Pairing(Base):
    def test_a_code_works_once(self):
        self.assertRegex(self.phone.token, r"^[A-Za-z0-9_-]{43}$")
        self.assertRegex(self.phone.id, r"^c_[0-9a-f]{16}$")
        with self.refused(403, "code_expired"):
            self.helper.pair(pi.Phone().card("ABCDEFGH"))
        stored = json.loads(get("/etc/pi5-companion/clients.json"))[0]
        self.assertNotIn(self.phone.token, get("/etc/pi5-companion/clients.json"))
        self.assertEqual((stored["name"], stored["controlKey"], len(stored["token"])), ("José’s iPhone", self.phone.public("control"), 64))
        self.assertEqual(os.stat(ROOT + "/etc/pi5-companion/clients.json").st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(get("/run/pi5-companion/auth/clients.json")), [{"id": self.phone.id, "token": stored["token"], "nodeName": "Pi 5"}])

    def test_a_code_dies_after_five_minutes(self):
        code = self.helper.new_code({})
        self.assertRegex(code["code"], r"^[A-HJKMNP-Z2-9]{8}$")
        self.assertAlmostEqual(code["expiresAt"], time.time() + 300, delta=2)
        later = time.monotonic() + 301
        with mock.patch.object(helper.time, "monotonic", lambda: later), self.refused(403, "code_expired"):
            self.helper.pair(pi.Phone().card(code["code"]))

    def test_five_wrong_tries_kill_the_code(self):
        code = self.helper.new_code({})["code"]
        for wrong in ("AAAAAAAA", "", None, "ñandú", 12345678):
            with self.refused(403, "bad_code"):
                self.helper.pair(pi.Phone().card(wrong))
        with self.refused(429, "too_many_tries"):
            self.helper.pair(pi.Phone().card(code))
        self.assertEqual(len(self.helper.clients), 1)
        self.pair()  # a new code works again

    def test_only_one_code_lives(self):
        old = self.helper.new_code({})["code"]
        new = self.helper.new_code({})["code"]
        with self.refused(403, "bad_code"):
            self.helper.pair(pi.Phone().card(old))
        self.helper.pair(pi.Phone().card(new.lower()))

    def test_a_broken_card_does_not_use_up_the_code(self):
        code = self.helper.new_code({})["code"]
        good = pi.Phone().card(code)
        off_curve = base64.b64encode(b"\x04" + bytes(63) + b"\x01").decode()
        for bad in ({"controlKey": "x"}, {"controlKey": off_curve}, {"controlKey": None}, {"criticalKey": good["controlKey"]}, {"name": "a\nb"}, {"name": 5}, {"name": "x" * 61}, {"model": None}):
            with self.refused(400, "invalid"):
                self.helper.pair(good | bad)
        self.helper.pair(good)

    def test_forget_and_rename(self):
        other = self.pair()
        self.assertEqual(self.helper.rename({"token": other.token, "nodeName": "Taller 👩🏽‍🔧"}), {"clientId": other.id, "nodeName": "Taller 👩🏽‍🔧"})
        self.assertEqual([c["nodeName"] for c in json.loads(get("/run/pi5-companion/auth/clients.json"))], ["Pi 5", "Taller 👩🏽‍🔧"])
        for name in ("", " ", "x" * 41, "a\0", None):
            with self.refused(400, "invalid"):
                self.helper.rename({"token": other.token, "nodeName": name})
        with self.refused(401, "unauthorized"):
            self.helper.forget({"token": "guess"})
        self.helper.forget({"token": other.token})
        self.assertEqual([c["id"] for c in json.loads(get("/etc/pi5-companion/clients.json"))], [self.phone.id])
        with self.refused(401, "unauthorized"):
            self.act(other.order("refresh"), other)

    def test_a_damaged_list_of_phones_is_never_replaced(self):
        for damage in ("[{", '[{"id":"c_1"}]', '{"a":1}'):
            put("/etc/pi5-companion/clients.json", damage)
            with self.assertRaises(SystemExit):
                helper.Helper()
            self.assertEqual(get("/etc/pi5-companion/clients.json"), damage)


class Commands(Base):
    def test_the_text_that_is_signed(self):
        order = {"id": "3f2a6c1e-0000-4000-8000-00000000abcd", "action": "mark", "target": None, "params": {"note": "Olla a 60 °C \"ok\"", "a": 1}, "bootId": pi.BOOT, "issuedAt": 1766629999.1}
        self.assertEqual(common.order_text("c_1", order).decode(),
                         "pi5-companion/1\nc_1\n3f2a6c1e-0000-4000-8000-00000000abcd\nmark\n\n{\"a\":1,\"note\":\"Olla a 60 °C \\\"ok\\\"\"}\n" + pi.BOOT + "\n1766629999.100")

    def test_a_signed_command_runs(self):
        seen = self.sampler(lambda ask: {"event": 42})
        order = self.phone.order("mark", params={"note": "Kettle on"})
        receipt = self.act(order | {"id": order["id"].upper()})  # Swift writes UUIDs in capitals and signs small letters
        self.assertEqual({k: receipt[k] for k in ("id", "action", "target", "state", "finishedAt", "message", "proof")},
                         {"id": order["id"], "action": "mark", "target": None, "state": "running", "finishedAt": None, "message": "Writing it down", "proof": {}})
        self.assertEqual({k: self.outcome(receipt)[k] for k in ("state", "message", "proof")}, {"state": "done", "message": "It is on the timeline", "proof": {"event": 42}})
        self.assertEqual({k: seen[0][k] for k in ("op", "kind", "title", "detail")}, {"op": "event", "kind": "mark", "title": "Kettle on", "detail": "Left from José’s iPhone"})
        wait(lambda: json.loads(get("/run/pi5-companion/auth/receipts.json"))[-1]["receipt"]["state"] == "done")

    def test_wrong_signatures(self):
        phone, other = self.phone, self.pair()
        good = phone.order("identify")
        for name, order, status, code in (
            ("a changed target", phone.order("restart", "jellyfin") | {"target": "ollama"}, 403, "bad_signature"),
            ("a changed note", phone.order("mark", params={"note": "a"}) | {"params": {"note": "b"}}, 403, "bad_signature"),
            ("a changed time", good | {"issuedAt": good["issuedAt"] + 1}, 403, "bad_signature"),
            ("another key", good | {"signature": other.order("identify")["signature"]}, 403, "bad_signature"),
            ("no base64", good | {"signature": "*"}, 403, "bad_signature"),
            ("an empty signature", good | {"signature": ""}, 403, "bad_signature"),
            ("the control key for a critical action", phone.order("reboot", self.helper.node["id"]), 403, "bad_signature"),
            ("the critical key for a control action", phone.order("identify", level="critical"), 403, "bad_signature"),
            ("an action nobody knows", phone.order("format"), 404, "unknown_action"),
        ):
            with self.subTest(name), self.refused(status, code):
                self.act(order)
        with self.refused(403, "bad_signature"):  # signed by one phone, sent as another
            self.act(good, other)
        with self.refused(401, "unauthorized"):
            self.helper.act({"client": "c_nobody", "order": good})
        self.assertEqual((self.helper.receipts, get("/systemctl.log")), ({}, ""))

    def test_signed_but_not_allowed(self):
        phone, node = self.phone, self.helper.node["id"]
        for name, order, status, code in (
            ("another boot", phone.order("refresh", bootId=str(uuid.uuid4())), 409, "stale_request"),
            ("too old", phone.order("refresh", issuedAt=time.time() - 31), 409, "stale_request"),
            ("from the future", phone.order("refresh", issuedAt=time.time() + 31), 409, "stale_request"),
            ("a protected service", phone.order("restart", "x1202-power"), 403, "not_allowed"),
            ("a service nobody listed", phone.order("restart", "cups"), 403, "not_allowed"),
            ("a trick in the target", phone.order("restart", "jellyfin.service ssh"), 403, "not_allowed"),
            ("no target", phone.order("restart"), 403, "not_allowed"),
            ("a target too many", phone.order("identify", "x"), 403, "not_allowed"),
            ("another Pi", phone.order("reboot", "ffffffff", level="critical"), 403, "not_allowed"),
            ("details nobody asked for", phone.order("identify", params={"note": "x"}), 400, "invalid"),
            ("a long note", phone.order("mark", params={"note": "x" * 81}), 400, "invalid"),
            ("two lines", phone.order("mark", params={"note": "a\nb"}), 400, "invalid"),
            ("two lines in another way", phone.order("mark", params={"note": "a\u2028b"}), 400, "invalid"),
            ("a pile of accents", phone.order("mark", params={"note": "a" + "\u0301" * 640}), 400, "invalid"),
            ("a note that is no text", phone.order("mark", params={"note": 5}), 400, "invalid"),
        ):
            with self.subTest(name), self.refused(status, code):
                self.act(order)
        self.assertEqual((node in self.helper.targets("reboot"), self.helper.receipts, get("/systemctl.log")), (True, {}, ""))

    def test_not_even_a_command(self):
        good = self.phone.order("identify")
        for bad in (None, [], "x", {}, {"id": "../../etc/passwd"}, {"id": good["id"] + "\n"}, {"params": []}, {"issuedAt": "now"}, {"issuedAt": True}, {"issuedAt": float("inf")}, {"target": 3}, {"signature": None}):
            with self.subTest(bad), self.refused(400, "invalid"):
                self.act(good | bad if isinstance(bad, dict) and bad else bad)

    def test_the_same_id_never_runs_twice(self):
        seen = self.sampler(lambda ask: {"event": 7})
        order = self.phone.order("mark")
        first = self.act(order)
        self.outcome(first)
        self.assertEqual(self.act(order)["proof"], {"event": 7})
        other = self.pair()
        with self.refused(404, "not_found"):  # another phone cannot use the id to look into it
            self.act(other.order("mark", id=order["id"]), other)
        with self.refused(404, "not_found"):
            self.helper.receipt({"id": order["id"], "client": other.id})
        self.finish()
        self.helper = helper.Helper()  # the service starts again
        self.assertEqual(self.act(order | {"issuedAt": order["issuedAt"]})["state"], "done")
        self.assertEqual(self.helper.receipt({"id": order["id"], "client": self.phone.id})["message"], "It is on the timeline")
        self.assertEqual(len(seen), 1)

    def test_a_stop_in_the_middle(self):
        """The receipt was on the drive before the command began. Afterwards it says that nobody knows, and the light is put back."""
        put(LED + "trigger", "[none] mmc0\n")
        put(LED + "brightness", "1\n")
        item = {"client": self.phone.id, "boot": pi.BOOT, "note": "", "led": {"trigger": "none", "brightness": "0"},
                "receipt": {"id": str(uuid.uuid4()), "action": "identify", "target": None, "state": "running", "acceptedAt": 1.0, "finishedAt": None, "message": "", "proof": {}}}
        boot = json.loads(json.dumps(item))
        boot["receipt"] |= {"id": str(uuid.uuid4()), "action": "reboot"}
        del boot["led"]
        boot["boot"] = "another"
        common.publish(helper.RECEIPTS, [item, boot])
        states = {i["receipt"]["action"]: (i["receipt"]["state"], i["receipt"]["proof"]) for i in helper.Helper().receipts.values()}
        self.assertEqual(states, {"identify": ("unknown", {}), "reboot": ("done", {"boot": "new"})})
        self.assertEqual((get(LED + "brightness"), get(LED + "trigger")), ("0", "none"))

    def test_receipts_are_bounded_and_survive_damage(self):
        item = {"client": "c", "boot": "b", "note": "", "receipt": {"id": "", "action": "mark", "state": "done"}}
        self.helper.receipts = {str(n): item | {"receipt": item["receipt"] | {"id": str(n)}} for n in range(510)}
        self.helper.save_receipts()
        self.assertEqual([i["receipt"]["id"] for i in json.loads(get("/var/lib/pi5-companion-helper/receipts.json"))][::499], ["10", "509"])
        put("/var/lib/pi5-companion-helper/receipts.json", "[{")
        self.assertEqual(helper.Helper().receipts, {})
        self.assertEqual(get("/var/lib/pi5-companion-helper/receipts.json.damaged"), "[{")

    def test_nothing_runs_when_the_receipt_cannot_be_kept(self):
        with mock.patch.object(helper, "publish", side_effect=OSError(28, "No space left on device")), self.assertRaises(OSError):
            self.act(self.phone.order("identify"))
        self.assertEqual((self.helper.receipts, self.helper.workers, get("/systemctl.log")), ({}, [], ""))

    def test_a_command_that_cannot_begin_leaves_nothing_behind(self):
        with mock.patch.object(threading.Thread, "start", side_effect=RuntimeError("can't start new thread")), self.assertRaises(RuntimeError):
            self.act(self.phone.order("shutdown", self.helper.node["id"], level="critical"))
        self.assertEqual((self.helper.receipts, json.loads(get("/var/lib/pi5-companion-helper/receipts.json"))), ({}, []))
        self.sampler(lambda ask: {"event": 7})
        self.assertEqual(self.outcome(self.act(self.phone.order("mark")))["state"], "done")  # the next one is not told that the Pi is about to stop

    def test_one_at_a_time(self):
        pi.tool("systemctl", "sleep 0.5\n")
        pi.service("jellyfin")
        with mock.patch.object(helper.time, "sleep", lambda s: None):
            first = self.act(self.phone.order("restart", "jellyfin"))
            with self.refused(409, "busy"):
                self.act(self.phone.order("restart", "jellyfin"))
            self.act(self.phone.order("restart", "ollama"))
            self.assertEqual(self.outcome(first)["state"], "failed")  # still the process from before


class Doing(Base):
    def test_identify(self):
        """The light blinks while the overlay runs, and both trigger and brightness are as before."""
        history = []
        real = helper.write
        with mock.patch.object(helper, "write", lambda name, text: history.append((name, text)) or real(name, "[none]" if text == "none" else f"none [{text}]" if name == "trigger" else text)), \
                mock.patch.object(self.helper.stop, "wait", lambda s: False):
            done = self.outcome(self.act(self.phone.order("identify")))
        self.assertEqual((done["state"], done["proof"]), ("done", {"light": "put back", "screen": "shown"}))
        self.assertEqual((history[0], history[1:4], len(history), history[-2:]), (("trigger", "none"), [("brightness", "1"), ("brightness", "0"), ("brightness", "1")], 27, [("brightness", "0"), ("trigger", "mmc0")]))
        self.assertEqual(get("/systemctl.log"), f"--user --machine={common.USER}@.host start pi5-companion-identify.service\n")
        self.assertEqual(get("/run/pi5-companion/phone"), 'PHONE="José’s iPhone"\n')

    def test_the_light_is_put_back_after_a_failure(self):
        put(LED + "trigger", "none kbd-scrolllock mmc0 [heartbeat]\n")
        written, real = [], helper.write

        def broken(name, text):
            written.append((name, text))
            if len(written) == 5:
                raise OSError(5, "Input/output error")
            real(name, "[heartbeat]" if text == "heartbeat" else text)
        pi.tool("systemctl", "echo no >&2; exit 1\n")
        with mock.patch.object(helper, "write", broken), mock.patch.object(self.helper.stop, "wait", lambda s: False):
            done = self.outcome(self.act(self.phone.order("identify")))
        self.assertEqual((done["state"], done["message"], done["proof"]), ("failed", "Neither the screen nor the light answered", {"light": "did not answer", "screen": "did not answer"}))
        self.assertEqual((written[-2:], get(LED + "trigger")), ([("brightness", "0"), ("trigger", "heartbeat")], "[heartbeat]"))

    def test_a_stop_ends_the_blinking_and_puts_the_light_back(self):
        put(LED + "trigger", "[none] mmc0\n")
        receipt = self.act(self.phone.order("identify"))
        wait(lambda: get(LED + "brightness") == "1")
        begun = time.monotonic()
        self.finish()
        self.assertLess(time.monotonic() - begun, 1)
        self.assertEqual((get(LED + "brightness"), get(LED + "trigger")), ("0", "none"))
        self.assertNotIn("led", self.helper.receipts[receipt["id"]])

    def test_the_name_of_a_phone_cannot_become_a_setting(self):
        phone = pi.Phone('a"\\$(reboot)`x`')
        self.pair(phone)
        with mock.patch.object(self.helper.stop, "wait", lambda s: False):
            self.outcome(self.act(phone.order("identify"), phone))
        self.assertEqual(get("/run/pi5-companion/phone"), 'PHONE="a\\"\\\\\\$(reboot)\\`x\\`"\n')

    def test_refresh(self):
        self.sampler(lambda ask: {"gauge": True, "firmware": False, "inventory": False})
        done = self.outcome(self.act(self.phone.order("refresh")))
        self.assertEqual((done["state"], done["message"], done["proof"]), ("failed", "The power chip and the list of devices could not be read", {"gauge": "read", "firmware": "not read", "inventory": "not read"}))

    def test_a_silent_sampler(self):
        real = self.helper.ask_sampler
        with mock.patch.object(self.helper, "ask_sampler", lambda item, ask, patience: real(item, ask, 0.3)):
            done = self.outcome(self.act(self.phone.order("mark")))
        self.assertEqual((done["state"], done["message"], os.listdir(ROOT + "/run/pi5-companion/spool")), ("failed", "The timeline did not take the note", []))

    def test_meter(self):
        for want, running, state in (("on", True, "done"), ("off", True, "failed"), ("off", False, "done"), ("on", False, "failed")):
            pi.service("x1202-meter", 77 if running else None, user=True)
            with self.subTest(want=want, running=running), mock.patch.object(helper.time, "sleep", lambda s: None):
                done = self.outcome(self.act(self.phone.order("meter", want)))
            self.assertEqual((done["state"], done["proof"]), (state, {"meter": "on" if running else "off"}))
        self.assertEqual(get("/systemctl.log").splitlines()[:2], [f"--user --machine={common.USER}@.host start x1202-meter.service", f"--user --machine={common.USER}@.host stop x1202-meter.service"])

    def test_no_desktop(self):
        os.unlink(ROOT + "/run/user/1000/wayland-0")
        for action, target in (("meter", "on"), ("glance", None)):
            with self.refused(403, "not_allowed"):
                self.act(self.phone.order(action, target))
        shown = {a["id"]: (a["enabled"], a["why"]) for a in self.helper.capabilities({})["actions"]}
        self.assertEqual((shown["glance"], shown["identify"]), ((False, "The Pi's desktop is not running"), (True, None)))

    def test_the_system_on_the_card(self):
        """It has no desktop, none of the owner's own services and no recorder, and says so before anybody asks for them."""
        before = self.helper.node["id"]
        pi.card()
        self.helper.node = common.node()
        self.assertNotEqual(self.helper.node["id"], before)
        self.assertEqual((self.helper.node["drive"], self.helper.node["desktop"]), ("sd", False))
        shown = {a["id"]: a for a in self.helper.capabilities({})["actions"]}
        self.assertEqual([a for a in shown if not shown[a]["enabled"]], ["meter", "glance"])
        self.assertEqual((shown["glance"]["why"], shown["identify"]["effect"]), ("This system of the Pi has no desktop", "Blinks the Pi's light for 6 seconds"))
        for action, target in (("meter", "on"), ("glance", None)):
            with self.refused(403, "not_allowed"):
                self.act(self.phone.order(action, target))
        real = helper.write
        with mock.patch.object(helper, "write", lambda name, text: real(name, "[none]" if text == "none" else f"none [{text}]" if name == "trigger" else text)), \
                mock.patch.object(self.helper.stop, "wait", lambda s: False):
            done = self.outcome(self.act(self.phone.order("identify")))
        self.assertEqual((done["state"], done["message"], done["proof"]), ("done", "The light blinked", {"light": "put back"}))
        self.assertEqual(get("/systemctl.log"), "")
        pi.service("mediamtx")
        away = "\n\n".join(f"Id={s}.service\nLoadState=not-found\nActiveState=inactive" for s in ("jellyfin", "ollama", "novnc", "x1202-charge-20261224"))
        pi.service("jellyfin", None)
        pi.tool("systemctl", 'echo "$@" >> "$(dirname "$0")/../../systemctl.log"\n' + pi.says(away + "\n\nId=patrulla.service\nLoadState=loaded\nActiveState=failed"))
        states = {s["id"]: s["state"] for s in self.helper.services({})["services"]}
        self.assertEqual(states, {"x1202-power": "active", "tailscaled": "active", "ssh": "unknown", "power-guard": "unknown", "mediamtx": "active", "patrulla": "failed"})
        self.assertNotIn("--user", get("/systemctl.log"))
        self.assertEqual(self.helper.status({})["reach"], {"system": True})
        self.helper.charge()
        self.assertIsNone(json.loads(get("/run/pi5-companion/live-charge/charge.json"))["run"])

    def glance(self, script):
        pi.tool("systemctl", script)
        receipt = self.act(self.phone.order("glance"))
        return self.outcome(receipt), f"{ROOT}/run/pi5-companion/auth/{receipt['id']}.jpg"

    def test_glance(self):
        picture = f"{ROOT}/run/user/1000/pi5-companion/glance.jpg"
        with mock.patch.object(helper, "OWNER", os.getuid()):
            done, copy = self.glance(f"printf '\\377\\330\\377 picture' > {picture}\n")
            with open(copy, "rb") as f:
                self.assertEqual((done["state"], f.read()), ("done", b"\xff\xd8\xff picture"))
            helper.Helper()  # nothing of it is left after a restart
            self.assertFalse(os.path.exists(copy))
            put("/secret", b"\xff\xd8\xff secret")
            for name, script in (
                ("an old picture", f"touch -d '1 minute ago' {picture}\n"),
                ("not a picture", f"echo hello > {picture}\n"),
                ("a link", f"rm {picture}; ln -s {ROOT}/secret {picture}\n"),
                ("a pipe", f"rm {picture}; mkfifo {picture}\n"),
                ("far too large", f"rm {picture}; printf '\\377\\330\\377' > {picture}; truncate -s 4M {picture}\n"),
                ("nothing", f"rm {picture}\n"),
                ("a unit that failed", "exit 1\n"),
            ):
                with self.subTest(name):
                    done, copy = self.glance(script)
                    self.assertEqual((done["state"], done["message"], os.path.exists(copy)), ("failed", "No picture came back from the desktop", False))
            os.rename(ROOT + "/run/user/1000/pi5-companion", ROOT + "/elsewhere")
            os.symlink(ROOT + "/elsewhere", ROOT + "/run/user/1000/pi5-companion")
            self.assertEqual(self.glance(f"printf '\\377\\330\\377' > {picture}\n")[0]["state"], "failed")
        os.unlink(ROOT + "/run/user/1000/pi5-companion")
        os.rename(ROOT + "/elsewhere", ROOT + "/run/user/1000/pi5-companion")
        with mock.patch.object(helper, "OWNER", 12345):  # somebody else's file
            self.assertEqual(self.glance(f"printf '\\377\\330\\377' > {picture}\n")[0]["state"], "failed")

    def test_restart(self):
        pi.service("jellyfin")
        began = round(common.boottime() * common.TICKS)
        put("/new", f"900 (jellyfin) S 1 1 1 0 -1 4194560 1 0 0 0 250 50 0 0 20 0 1 0 {began + 100} 1000 300 0 0 0\n")
        pi.tool("systemctl", 'echo "$@" >> "$(dirname "$0")/../../systemctl.log"\n' + f"mkdir -p {ROOT}/proc/900; cp {ROOT}/new {ROOT}/proc/900/stat; echo 900 > {ROOT}/sys/fs/cgroup/system.slice/jellyfin.service/cgroup.procs\n")
        with mock.patch.object(helper.time, "sleep", lambda s: None):
            done = self.outcome(self.act(self.phone.order("restart", "jellyfin")))
        self.assertEqual((done["state"], done["message"], done["proof"]["state"]), ("done", "Jellyfin is running again", "active"))
        self.assertRegex(done["proof"]["started"], r"^\d\d:\d\d:\d\d$")
        self.assertEqual(get("/systemctl.log"), "restart jellyfin.service\n")
        event = json.loads(get(f"/run/pi5-companion/spool/{done['id']}.json"))
        self.assertEqual((event["kind"], event["title"], event["detail"]), ("action", "Jellyfin was restarted", "From José’s iPhone"))

    def test_reboot_waits_and_stays_open(self):
        waited = []
        with mock.patch.object(self.helper.stop, "wait", lambda s: waited.append(s) or s == 120):
            receipt = self.act(self.phone.order("reboot", self.helper.node["id"], level="critical"))
            self.helper.workers[-1].join(5)
        self.assertEqual((waited, get("/systemctl.log"), self.helper.receipts[receipt["id"]]["receipt"]["state"]), ([3, 120], "--no-wall reboot\n", "running"))
        with self.refused(409, "busy"):
            self.act(self.phone.order("identify"))

    def test_a_refused_shutdown(self):
        pi.tool("systemctl", "exit 1\n")
        with mock.patch.object(self.helper.stop, "wait", lambda s: False):
            done = self.outcome(self.act(self.phone.order("shutdown", self.helper.node["id"], level="critical")))
        self.assertEqual((done["state"], done["message"]), ("failed", "The Pi refused to shut down"))

    def test_capabilities(self):
        actions = {a["id"]: a for a in self.helper.capabilities({})["actions"]}
        self.assertEqual(list(actions), ["identify", "refresh", "mark", "meter", "glance", "restart", "reboot", "shutdown"])
        self.assertEqual(actions["identify"], {"id": "identify", "label": "Identify", "level": "control", "risk": "harmless", "targets": [], "params": {}, "enabled": True, "why": None,
                                               "effect": "Ripples on the Pi's screen and blinks its light for 6 seconds", "caution": None})
        self.assertEqual(actions["restart"]["targets"], ["jellyfin", "ollama", "novnc", "talkbox", "opencode-remote", "codex-remote", "stream-bench-receiver", "flipper-mcp"])
        self.assertEqual({a["level"] for a in actions.values() if a["id"] in ("reboot", "shutdown")}, {"critical"})
        self.helper.recording_until = time.time() + 5
        self.assertEqual([a["id"] for a in self.helper.capabilities({})["actions"] if a["caution"]], ["reboot", "shutdown"])

    def test_services(self):
        pi.tool("systemctl", 'echo "$@" >> "$(dirname "$0")/../../systemctl.log"\n[ "$1" = --user ] && exit 1\n' + pi.says("Id=ollama.service\nActiveState=failed\n\nId=novnc.service\nActiveState=inactive"))
        services = {s["id"]: s for s in self.helper.services({})["services"]}
        self.assertEqual(services["x1202-power"] | {"since": 0}, {"id": "x1202-power", "label": "Low battery protection", "state": "active", "since": 0, "restartable": False, "why": "It protects the cells, so it is read only here"})
        self.assertAlmostEqual(services["x1202-power"]["since"], time.time() - common.boottime() + 123.45, 1)
        self.assertEqual([(services[s]["state"], services[s]["since"]) for s in ("ollama", "novnc", "talkbox")], [("failed", None), ("inactive", None), ("unknown", None)])
        self.assertEqual([s for s, d in services.items() if not d["restartable"]], ["x1202-power", "x1202-charge-20261224", "x1202-meter", "tailscaled", "ssh", "power-guard", "mediamtx", "patrulla"])

    def test_a_slow_service_manager(self):
        """The phone waits 8 seconds. When the owner's own manager needs longer, its services are unknown and the rest is told."""
        pi.tool("systemctl", '[ "$1" = --user ] && exec sleep 9\n' + pi.says("Id=ollama.service\nActiveState=failed"))
        real, begun = helper.run, time.monotonic()
        with mock.patch.object(helper, "run", lambda *command, timeout: real(*command, timeout=timeout / 10)):
            services = {s["id"]: s["state"] for s in self.helper.services({})["services"]}
        self.assertLess(time.monotonic() - begun, 0.7)
        self.assertEqual([services[s] for s in ("x1202-power", "ollama", "talkbox")], ["active", "failed", "unknown"])

    def test_no_sentence_breaks_the_house_rules(self):
        """What people read has no colon, no semicolon and no dash."""
        texts = [w for a in helper.ACTIONS.values() for w in (a[0], *a[3:6])] + [w for label, _, why in common.SERVICES.values() for w in (label, why or "")]
        self.assertEqual([t for t in texts if set(t) & set(":;-–—")], [])


class Charge(Base):
    STATUS = {"start": "2026-12-24T20:05:36-03:00", "start_soc_pct": 0, "samples": 4, "errors": 1, "disconnects": 0, "gaps": 0, "streak": 0, "complete": False, "last_source": "external",
              "last": {"time": "2026-12-24T20:12:36-03:00", "elapsed_s": 420, "source": "external", "pack_v": 3.6, "soc_pct": 11, "error": ""}}
    HEAD = "time,elapsed_s,source,pack_v,soc_pct,error\n"
    ROWS = HEAD + ("2026-12-24T20:09:36-03:00,240,external,3.5,4.9,\n2026-12-24T20:10:36-03:00,300,external,,,read failed\n"
                   "2026-12-24T20:11:36-03:00,360,external,3.55,5.1,\n2026-12-24T20:12:36-03:00,420,external,3.6,11,\n")
    EARLIER = "time,elapsed_s,source,pack_v,soc_pct\n2026-12-24T20:05:36-03:00,0,external,3.21875,0\n2026-12-24T20:07:36-03:00,120,external,3.4,\n2026-12-24T20:10:00-03:00,264,external,9,9\n"

    def test_the_run(self):
        run = helper.charge_run(self.STATUS, self.ROWS + "2026-12-24T20:13:36-03:00,480,external,3.7,12,\n", self.EARLIER)
        start = helper.seconds(self.STATUS["start"])
        self.assertEqual([at - start for at in run["t"]], [0, 120, 240, 300, 360, 420])  # the row the recorder has not counted yet and the late observation stay out
        self.assertEqual((run["packV"], run["socPct"]), ((3.21875, 3.4, 3.5, None, 3.55, 3.6), (0, None, 4.9, None, 5.1, 11)))
        self.assertEqual([(m["pct"], m["elapsedS"]) for m in run["milestones"]], [(5, 360), (10, 420)])
        self.assertEqual((run["samples"], run["errors"], run["firstFull"], run["complete"], run["startedAt"], run["elapsedS"]), (4, 1, None, False, start, 420))
        self.assertEqual(run["gaps"], 2)  # two silences of two minutes before the recorder began, it counts only its own
        self.assertEqual(helper.charge_run(self.STATUS | {"gaps": 3}, self.ROWS)["gaps"], 4)  # without the early observations it is one long silence

    def test_a_finished_run(self):
        status = self.STATUS | {"complete": True, "first_full": {"time": "2026-12-24T20:12:36-03:00", "elapsed_s": 420}}
        run = helper.charge_run(status, self.ROWS)
        self.assertEqual((run["firstFull"], run["milestones"][-1]["pct"]), ({"at": helper.seconds("2026-12-24T20:12:36-03:00"), "elapsedS": 420}, 100))

    def test_at_most_900_real_samples(self):
        out = io.StringIO()
        writer = csv.writer(out)
        for n in range(2000):
            writer.writerow((time.strftime("%Y-%m-%dT%H:%M:%S+00:00", time.gmtime(1798153536 + n * 15)), n * 15, "external", 3 + n / 2000, n / 20, ""))
        run = helper.charge_run(self.STATUS | {"samples": 2000}, self.HEAD + out.getvalue())
        self.assertEqual((len(run["t"]), run["t"][0], run["t"][-1], len(set(run["t"]))), (900, 1798153536, 1798153536 + 1999 * 15, 900))
        self.assertTrue(set(run["packV"]) <= {3 + n / 2000 for n in range(2000)})

    def test_publishing(self):
        at = helper.seconds("2026-12-24T20:12:36-03:00")

        def published(later=1):
            with mock.patch.object(helper.time, "time", lambda: at + later):
                self.helper.charge()
            return json.loads(get("/run/pi5-companion/live-charge/charge.json"))

        def record(**changes):
            put("/var/lib/x1202-charge-20261224/samples.csv", self.ROWS)
            put("/var/lib/x1202-charge-20261224/status.json", json.dumps(self.STATUS | changes))
            self.helper.charge_stamp = None
            return published()
        with mock.patch.object(helper, "OWNER", os.getuid()):
            self.assertEqual(published(), {"run": None, "external": None})
            copy = record(errors=0)
            self.assertEqual((len(copy["run"]["t"]), copy["run"]["recording"], copy["external"]), (4, True, at))
            for broken in ({"errors": 1}, {"gaps": 1}, {"disconnects": 1}, {"last": self.STATUS["last"] | {"source": "unknown"}}):
                self.assertIsNone(record(**{"errors": 0} | broken)["external"], broken)  # nobody can say that the adapter stayed connected
            self.assertFalse(record(complete=True, first_full=self.STATUS["last"])["run"]["recording"])
            copy = record()
            self.assertEqual([published(later)["run"]["recording"] for later in (30, 59, 61, 3600)], [True, True, False, False])  # it stopped, and its files say nothing about that
            copy = published(61)
            put("/var/lib/x1202-charge-20261224/status.json", '{"start":')
            with self.assertRaises(ValueError):  # the last good copy stays
                published()
            self.assertEqual(json.loads(get("/run/pi5-companion/live-charge/charge.json")), copy)


class Socket(Base):
    def setUp(self):
        super().setUp()
        door = helper.Door(helper.CONTROL, helper.Visit)
        door.helper = self.helper
        thread = threading.Thread(target=door.serve_forever, args=(0.05,))
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(door.server_close)
        self.addCleanup(door.shutdown)

    def say(self, data):
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(3)
            s.connect(helper.CONTROL)
            s.sendall(data)
            return s.makefile("rb").read()

    def test_questions_and_answers(self):
        pi.tool("systemctl", 'test "$1" = show && echo Version=257\n')  # the owner's own manager does not answer
        self.assertEqual(json.loads(self.say(b'{"op":"status"}\n')), {"status": 200, "body": {"desktop": True, "phones": 1, "commands": 0, "recording": False, "reach": {"system": True}}})
        self.assertEqual(json.loads(self.say(b'{"op":"receipt","id":"x"}\n')), {"status": 404, "error": {"code": "not_found", "message": "The Pi has no record of that command"}})
        for garbage in (b"\n", b"[]\n", b"{}\n", b'{"op":"__init__"}\n', b"\xff\xfe\n", b"9" * 60000 + b"\n", b'{"op":"pair"}\n'):
            self.assertIn("error", json.loads(self.say(garbage)), garbage[:20])

    def test_a_burst_of_questions(self):
        """All 32 connections of the web process may ask in the same moment, before the helper has turned to the first."""
        door = helper.Door(ROOT + "/burst.sock", helper.Visit)
        self.addCleanup(door.server_close)
        for _ in range(32):
            s = socket.socket(socket.AF_UNIX)
            self.addCleanup(s.close)
            s.settimeout(1)
            s.connect(ROOT + "/burst.sock")

    def test_only_root_and_the_web_process(self):
        web = os.getuid()
        with mock.patch.object(helper.os, "getuid", lambda: 0), mock.patch.object(helper, "account", lambda name: web):
            self.assertEqual(json.loads(self.say(b'{"op":"capabilities"}\n'))["status"], 200)
            for op in ("code", "clients", "revoke", "status"):
                self.assertEqual(json.loads(self.say(f'{{"op":"{op}"}}\n'.encode()))["error"]["code"], "not_allowed")
        with mock.patch.object(helper.os, "getuid", lambda: 0), mock.patch.object(helper, "account", lambda name: 1):
            self.assertEqual(self.say(b""), b"")


if __name__ == "__main__":
    unittest.main()
