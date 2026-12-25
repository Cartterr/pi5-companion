"""Runs as root. Owns pairing, checks every signature itself and carries out a short fixed list of actions."""

import base64
import csv
import datetime
import glob
import hashlib
import hmac
import io
import itertools
import json
import math
import os
import re
import secrets
import signal
import socket
import socketserver
import struct
import subprocess
import sys
import threading
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from common import (ANSWERS, AUTH, CHARGE, CONTROL, OWNER, ROOT, RUN, SCHEMA, SERVICES, SPOOL, USER, UUID, VERSION, Refusal, account, boottime,
                    dumps, node, order_text, publish, read_safely, run, slurp, started)

CLIENTS, EARLIER = ROOT + "/etc/pi5-companion/clients.json", ROOT + "/etc/pi5-companion/charge-earlier.csv"
RECEIPTS = ROOT + "/var/lib/pi5-companion-helper/receipts.json"
RECORDER = ROOT + "/var/lib/x1202-charge-20261224"
LED = ROOT + "/sys/class/leds/ACT/"
SESSION = f"{ROOT}/run/user/{OWNER}"
ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
PARTS = re.compile("\u200d.|[\ufe0e\ufe0f\u0300-\u036f\U0001f3fb-\U0001f3ff]")  # what people do not count as a character of its own


def clean(value, most, what):
    """Text a person typed on the phone, on one line and not too long."""
    if not isinstance(value, str) or any(unicodedata.category(c) in ("Cc", "Cs", "Zl", "Zp") for c in value) or len(PARTS.sub("", value)) > most or len(value) > 8 * most:
        raise Refusal(400, "invalid", f"{what} must be one line of at most {most} characters")
    return value.strip()


def public_key(text):
    """A P-256 point as the Secure Enclave exports it, 65 bytes. A point beside the curve is refused."""
    try:
        point = base64.b64decode(text, validate=True)
        if len(point) != 65:
            raise ValueError("Not an uncompressed point")
        return ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), point)
    except (ValueError, TypeError) as e:
        raise Refusal(400, "invalid", "The phone sent a key the Pi cannot use") from e


def systemctl(user, *words, timeout=20):
    """Speaks to the system's service manager or to the owner's own."""
    return run("/usr/bin/systemctl", *(("--user", f"--machine={USER}@.host") if user else ()), *words, timeout=timeout)


def write(name, text):
    with open(LED + name, "w") as f:
        f.write(text)


def trigger():
    """What drives the green light now. The kernel lists every choice and puts the current one in brackets."""
    text = slurp(LED + "trigger")
    return (re.search(r"\[(.+?)\]", text) or [None, text.strip()])[1]


def seconds(text):
    return datetime.datetime.fromisoformat(text).timestamp()


def charge_run(status, samples, earlier=""):
    """The timed run as the phone wants it. Observations made before the recorder began come first, every row is a real one."""
    def rows(text, most=None):
        number = lambda t: float(t) if t and math.isfinite(float(t)) else None
        return [(seconds(r["time"]), number(r["pack_v"]), number(r["soc_pct"])) for r in itertools.islice(csv.DictReader(io.StringIO(text)), most)]

    start, full = seconds(status["start"]), None
    recorded = rows(samples, status["samples"])  # the recorder writes a row first and counts it afterwards
    if not recorded:
        return None
    early = [r for r in rows(earlier) if start <= r[0] < recorded[0][0]]
    silent = sum(b - a > 45 for a, b in itertools.pairwise([start, *(r[0] for r in early), recorded[0][0]]))  # three times the pace of the recorder
    found, milestones, goal = early + recorded, [], None
    for at, _, soc in found:
        if soc is not None:
            goal = goal or 5 * math.floor(soc / 5) + 5
            while goal <= 95 and soc >= goal:
                milestones.append({"pct": goal, "at": at, "elapsedS": round(at - start, 3)})
                goal += 5
    if status["complete"]:  # only the recorder's three readings in a row make it full
        full = {"at": seconds(status["first_full"]["time"]), "elapsedS": status["first_full"]["elapsed_s"]}
        milestones.append({"pct": 100, **full})
    if len(found) > 900:
        found = [found[round(i * (len(found) - 1) / 899)] for i in range(900)]
    t, volts, soc = zip(*found)
    return {
        "startedAt": start, "elapsedS": float(status["last"]["elapsed_s"]), "complete": bool(status["complete"]), "firstFull": full,
        **{k: int(status[k]) for k in ("samples", "errors", "disconnects")}, "gaps": int(status["gaps"]) + silent,
        "t": t, "packV": volts, "socPct": soc, "milestones": milestones,
    }


class Helper:
    def __init__(self):
        self.lock, self.stop, self.workers = threading.RLock(), threading.Event(), []
        self.node, self.code, self.charge_stamp, self.recording_until = node(), None, None, 0
        self.complaint = None
        self.clients = self.load_clients()
        self.receipts = self.load_receipts()
        for file in glob.glob(AUTH + "/*.jpg"):
            os.unlink(file)
        for item in self.receipts.values():
            self.settle(item)
        self.save_receipts()
        self.publish_clients()

    # Pairing.

    @staticmethod
    def load_clients():
        if not os.path.exists(CLIENTS):
            return []
        try:
            return [{k: c[k] for k in ("id", "name", "model", "token", "controlKey", "criticalKey", "nodeName", "pairedAt")} for c in json.loads(slurp(CLIENTS))]
        except (ValueError, KeyError, TypeError) as e:
            # An empty list instead would make every phone forget the Pi.
            sys.exit(f"{CLIENTS} is damaged and was left alone. Repair it, or remove it and pair again. {e!r}")

    def new_code(self, ask):
        self.code = {"text": "".join(secrets.choice(ALPHABET) for _ in range(8)), "until": time.monotonic() + 300, "wrong": 0}
        return {"code": self.code["text"], "expiresAt": round(time.time() + 300)}

    def pair(self, ask):
        name, model = clean(ask.get("name"), 60, "The name of the phone"), clean(ask.get("model"), 40, "The model of the phone")
        keys = {k: ask.get(k) for k in ("controlKey", "criticalKey")}
        if len({public_key(k).public_numbers() for k in keys.values()}) != 2:
            raise Refusal(400, "invalid", "The phone must send two different keys")
        with self.lock:
            code = self.code
            if not code or time.monotonic() > code["until"]:
                raise Refusal(403, "code_expired", "That code is used up or older than five minutes. Make a new one on the Pi")
            if code["wrong"] >= 5:
                raise Refusal(429, "too_many_tries", "Five wrong codes were tried. Make a new one on the Pi")
            if not hmac.compare_digest(str(ask.get("code")).upper().encode(), code["text"].encode()):
                code["wrong"] += 1
                raise Refusal(403, "bad_code", "That is not the code the Pi shows")
            token = secrets.token_urlsafe(32)
            client = {"id": "c_" + secrets.token_hex(8), "name": name or "iPhone", "model": model, "token": hashlib.sha256(token.encode()).hexdigest(),
                      **keys, "nodeName": self.node["name"], "pairedAt": round(time.time())}
            self.save_clients([*self.clients, client])
            self.code = None
        print("Paired", client["id"], client["name"], flush=True)
        return {"clientId": client["id"], "token": token, "node": {k: self.node[k] for k in ("id", "name", "model", "host")}}

    def save_clients(self, clients):
        publish(CLIENTS, clients, 0o600, durable=True)
        self.clients = clients
        self.publish_clients()

    def publish_clients(self):
        publish(AUTH + "/clients.json", [{k: c[k] for k in ("id", "token", "nodeName")} for c in self.clients])

    def owner_of(self, ask):
        """The phone that knows this token. The web process alone cannot name one."""
        digest = hashlib.sha256(str(ask.get("token")).encode()).hexdigest()
        for client in self.clients:
            if hmac.compare_digest(client["token"], digest):
                return client
        raise Refusal(401, "unauthorized", "This phone is not paired with the Pi")

    def forget(self, ask):
        with self.lock:
            return self.drop(self.owner_of(ask))

    def revoke(self, ask):
        with self.lock:
            client = next((c for c in self.clients if c["id"] == ask.get("client")), None)
            if not client:
                raise Refusal(404, "not_found", "No phone has that id")
            return self.drop(client)

    def drop(self, client):
        self.save_clients([c for c in self.clients if c is not client])
        print("Forgot", client["id"], flush=True)
        return {"clientId": client["id"]}

    def rename(self, ask):
        name = clean(ask.get("nodeName"), 40, "The name")
        if not name:
            raise Refusal(400, "invalid", "The name must not be empty")
        with self.lock:
            client = self.owner_of(ask)
            self.save_clients([{**c, "nodeName": name} if c is client else c for c in self.clients])
        return {"clientId": client["id"], "nodeName": name}

    def list_clients(self, ask):
        return [{k: c[k] for k in ("id", "name", "model", "pairedAt")} for c in self.clients]

    # Receipts.

    def load_receipts(self):
        if not os.path.exists(RECEIPTS):
            return {}
        try:
            return {item["receipt"]["id"]: item for item in json.loads(slurp(RECEIPTS))}
        except (ValueError, KeyError, TypeError) as e:  # an old command still cannot run again, it is older than 30 seconds
            print("The receipts are damaged, a new list begins", repr(e), flush=True)
            os.replace(RECEIPTS, RECEIPTS + ".damaged")
            return {}

    def save_receipts(self):
        # ponytail: the whole list is written each time, which is fine at the pace of a thumb
        with self.lock:
            while len(self.receipts) > 500:
                del self.receipts[next(iter(self.receipts))]
            items = list(self.receipts.values())
            publish(RECEIPTS, items, 0o600, durable=True)
            publish(AUTH + "/receipts.json", [{"client": i["client"], "receipt": i["receipt"]} for i in items[-20:]])

    def settle(self, item):
        """What became of a command that was running when this program last stopped."""
        receipt = item["receipt"]
        if receipt["state"] != "running":
            return
        if "led" in item:
            try:
                self.light_back(item)
            except OSError as e:
                print("The light could not be put back", repr(e), flush=True)
        if receipt["action"] in ("reboot", "shutdown") and item["boot"] != self.node["bootId"]:
            receipt.update(state="done", finishedAt=round(time.time(), 3), message="The Pi has started again", proof={"boot": "new"})
        else:
            receipt.update(state="unknown", message="The companion stopped before it could say")

    def receipt(self, ask):
        item = self.receipts.get(ask.get("id"))
        if not item or item["client"] != ask.get("client"):
            raise Refusal(404, "not_found", "The Pi has no record of that command")
        return item["receipt"]

    # Commands.

    def targets(self, action):
        return {"meter": ["on", "off"], "restart": [s for s, (_, _, why) in SERVICES.items() if why is None],
                "reboot": [self.node["id"]], "shutdown": [self.node["id"]]}.get(action, [])

    def obstacle(self, action):
        if action in ("meter", "glance"):
            if not self.node["desktop"]:
                return "This system of the Pi has no desktop"
            if not os.path.exists(SESSION + "/wayland-0"):
                return "The Pi's desktop is not running"

    def capabilities(self, ask):
        out, spoils = [], {"reboot": "get a gap", "shutdown": "stop"} if time.time() < self.recording_until else {}
        for action, (label, level, risk, effect, _, _, _) in ACTIONS.items():
            why = self.obstacle(action)
            if action == "identify" and not self.node["desktop"]:
                effect = "Blinks the Pi's light for 6 seconds"
            out.append({
                "id": action, "label": label, "level": level, "risk": risk, "targets": self.targets(action),
                "params": {"note": "Up to 80 characters"} if action == "mark" else {}, "enabled": why is None, "why": why, "effect": effect,
                "caution": f"The timed charge run is still recording and would {spoils[action]}" if action in spoils else None,
            })
        return {"version": VERSION, "schema": SCHEMA, "staleAfterS": 12, "actions": out}

    def act(self, ask):
        order = ask.get("order")
        if not isinstance(order, dict):
            order = {}
        order = {k: order.get(k) for k in ("id", "action", "target", "params", "bootId", "issuedAt", "signature")}
        order["id"], order["target"] = str(order["id"]).lower(), order["target"] or None
        action, target, issued = order["action"], order["target"], order["issuedAt"]
        if not (UUID.fullmatch(order["id"]) and all(isinstance(order[k], str) for k in ("action", "bootId", "signature")) and isinstance(target, str | None)
                and isinstance(order["params"], dict) and type(issued) in (int, float) and 0 < issued < 1e11):
            raise Refusal(400, "invalid", "The phone sent a command the Pi cannot read")
        client = next((c for c in self.clients if c["id"] == ask.get("client")), None)
        if not client:
            raise Refusal(401, "unauthorized", "This phone is not paired with the Pi")
        if action not in ACTIONS:
            raise Refusal(404, "unknown_action", "The Pi does not know that command")
        try:
            key = public_key(client[ACTIONS[action][1] + "Key"])
            key.verify(base64.b64decode(order["signature"], validate=True), order_text(client["id"], order), ec.ECDSA(hashes.SHA256()))
        except (InvalidSignature, ValueError) as e:
            raise Refusal(403, "bad_signature", "The signature does not fit this command, nothing was done") from e

        with self.lock:
            if order["id"] in self.receipts:
                return self.receipt({"id": order["id"], "client": client["id"]})
            if order["bootId"] != self.node["bootId"]:
                raise Refusal(409, "stale_request", "The Pi has started again since then, nothing was done")
            if abs(time.time() - issued) > 30:
                raise Refusal(409, "stale_request", "The command is too old or the clocks differ, nothing was done")
            if target not in (self.targets(action) or [None]):
                raise Refusal(403, "not_allowed", "That is not something the phone may change")
            params = order["params"]
            if params.keys() - ({"note"} if action == "mark" else set()):
                raise Refusal(400, "invalid", "The phone sent details the Pi does not expect")
            note = clean(params.get("note", ""), 80, "The note")
            why = self.obstacle(action)
            if why:
                raise Refusal(403, "not_allowed", why)
            for other in (i["receipt"] for i in self.receipts.values() if i["receipt"]["state"] == "running"):
                if other["action"] in ("reboot", "shutdown"):
                    raise Refusal(409, "busy", "The Pi is about to stop")
                if other["action"] == action and (action != "restart" or other["target"] == target):
                    raise Refusal(409, "busy", "The Pi is still doing that")
            item = {"client": client["id"], "boot": self.node["bootId"], "note": note, "receipt": {
                "id": order["id"], "action": action, "target": target, "state": "running", "acceptedAt": round(time.time(), 3), "finishedAt": None,
                "message": ACTIONS[action][4], "proof": {}}}
            self.receipts[order["id"]] = item
            answer = dict(item["receipt"])
            worker = threading.Thread(target=self.carry_out, args=(item, client["name"]), daemon=True)
            try:
                self.save_receipts()  # on the drive before anything happens, so it can never happen twice
                worker.start()
            except (OSError, RuntimeError):  # no room for the receipt or for a thread, so nothing happens and nothing waits for it
                del self.receipts[order["id"]]
                self.save_receipts()
                raise
            self.workers = [w for w in self.workers if w.is_alive()] + [worker]
            return answer

    def carry_out(self, item, phone):
        receipt = item["receipt"]
        _, _, _, _, _, failure, function = ACTIONS[receipt["action"]]
        print(receipt["action"], receipt["target"] or "", "for", item["client"], flush=True)
        try:
            outcome = function(self, item, phone)
        except Exception as e:  # whatever went wrong, the phone gets an honest receipt
            print(receipt["action"], "failed", repr(e), str(getattr(e, "stderr", ""))[-400:], flush=True)
            outcome = False, failure, {}
        if outcome:
            good, message, proof = outcome
            with self.lock:
                receipt.update(state="done" if good else "failed", finishedAt=round(time.time(), 3), message=message, proof=proof)
                self.save_receipts()

    def ask_sampler(self, item, ask, patience):
        name, limit = item["receipt"]["id"], time.monotonic() + patience
        publish(f"{SPOOL}/{name}.json", ask)
        while time.monotonic() < limit and not self.stop.wait(0.1):
            try:
                answers = json.loads(read_safely(ANSWERS, account("pi5c-read"), 1 << 16)[0])
            except (OSError, ValueError):
                continue
            if name in answers:
                return answers[name]
        if os.path.lexists(f"{SPOOL}/{name}.json"):
            os.unlink(f"{SPOOL}/{name}.json")  # it must not happen after the phone was told that it failed
        raise TimeoutError("The sampler did not answer")

    def note(self, item, title, detail):
        """An entry in the history that nobody waits for."""
        publish(f"{SPOOL}/{item['receipt']['id']}.json", {"op": "event", "kind": "action", "title": title, "detail": detail, "at": time.time()})

    def identify(self, item, phone):
        if not self.node["desktop"]:
            light = self.blink(item)
            return light, "The light blinked" if light else "The light did not answer", {"light": "put back" if light else "did not answer"}
        quoted = re.sub(r'(["\\$`])', r"\\\1", phone)
        publish(RUN + "/phone", f'PHONE="{quoted}"\n'.encode(), 0o644)
        with ThreadPoolExecutor(1) as pool:
            overlay = pool.submit(systemctl, True, "start", "pi5-companion-identify.service")
            light = self.blink(item)
            trouble = overlay.exception()
        if trouble:
            print("The overlay did not run", repr(trouble), str(getattr(trouble, "stderr", ""))[-400:], flush=True)
        proof = {"light": "put back" if light else "did not answer", "screen": "did not answer" if trouble else "shown"}
        if light and not trouble:
            return True, "The screen rippled and the light blinked", proof
        if light or not trouble:
            return True, "The light blinked, the screen did not answer" if light else "The screen rippled, the light did not answer", proof
        return False, "Neither the screen nor the light answered", proof

    def blink(self, item):
        try:
            item["led"] = {"trigger": trigger(), "brightness": slurp(LED + "brightness").strip()}
            self.save_receipts()  # a restart in the middle can still put the light back
            try:
                write("trigger", "none")
                for i in range(24):
                    write("brightness", str((i + 1) % 2))
                    if self.stop.wait(0.25):
                        break
            finally:
                self.light_back(item)
            return True
        except OSError as e:
            print("The light did not answer", repr(e), flush=True)
            return False

    @staticmethod
    def light_back(item):
        before = item.pop("led")
        write("brightness", before["brightness"])
        write("trigger", before["trigger"])  # last, because writing brightness 0 takes the trigger away
        if trigger() != before["trigger"]:
            raise OSError("The light kept another trigger")

    def refresh(self, item, phone):
        answer = self.ask_sampler(item, {"op": "refresh"}, 12)
        names = {"gauge": "battery gauge", "firmware": "power chip", "inventory": "list of devices"}
        bad = [name for key, name in names.items() if answer.get(key) is not True]
        proof = {key: "not read" if name in bad else "read" for key, name in names.items()}
        return not bad, f"The {' and the '.join(bad)} could not be read" if bad else "Everything was read again", proof

    def mark(self, item, phone):
        event = {"op": "event", "kind": "mark", "title": item["note"] or "Mark", "detail": f"Left from {phone}", "at": item["receipt"]["acceptedAt"]}
        return True, "It is on the timeline", {"event": int(self.ask_sampler(item, event, 12)["event"])}

    def meter(self, item, phone):
        want = item["receipt"]["target"]
        systemctl(True, "start" if want == "on" else "stop", "x1202-meter.service")
        time.sleep(1)  # a program that gives up at once must not count as shown
        now = "off" if started("x1202-meter") is None else "on"
        return now == want, "The meter is on the desktop" if now == "on" else "The meter is off the desktop", {"meter": now}

    def glance(self, item, phone):
        begun, name = time.time(), item["receipt"]["id"]
        systemctl(True, "start", "pi5-companion-glance.service")
        picture, info = read_safely(SESSION + "/pi5-companion/glance.jpg", OWNER, 3 << 20)
        if info.st_mtime < begun - 0.1 or not picture.startswith(b"\xff\xd8\xff"):
            raise ValueError("The file is old or not a JPEG")
        publish(f"{AUTH}/{name}.jpg", picture)
        timer = threading.Timer(60, lambda: os.unlink(f"{AUTH}/{name}.jpg"))
        timer.daemon = True
        timer.start()
        return True, "One picture, kept for a minute", {"size": f"{len(picture) // 1024} KB"}

    def restart(self, item, phone):
        service, asked = item["receipt"]["target"], boottime()
        label, user, _ = SERVICES[service]
        systemctl(user, "restart", service + ".service", timeout=100)
        time.sleep(2)  # long enough to see a service that starts and falls over
        began = started(service)
        if began is None or began < asked - 0.1:
            return False, f"{label} did not come back", {"state": "not running" if began is None else "not restarted"}
        self.note(item, f"{label} was restarted", f"From {phone}")
        clock = time.strftime("%H:%M:%S", time.localtime(time.time() - boottime() + began))
        return True, f"{label} is running again", {"state": "active", "started": clock}

    def power(self, item, phone):
        off = item["receipt"]["action"] == "shutdown"
        self.note(item, "Shut down from the phone" if off else "Restarted from the phone", f"From {phone}")
        if self.stop.wait(3):
            raise InterruptedError("The companion was stopped first")
        run("/usr/bin/systemctl", "--no-wall", "poweroff" if off else "reboot")
        # The proof is a new boot. Whoever is still here two minutes later has not stopped.
        return None if self.stop.wait(120) else (False, "The Pi accepted but is still running", {})

    # What else the phone may read.

    def services(self, ask):
        boot = time.time() - boottime()
        # Without a desktop the owner is not logged in and has no services running.
        begun = {service: started(service) for service, (_, user, _) in SERVICES.items() if self.node["desktop"] or not user}
        states = {}
        for user in (False, True):  # the kernel shows what runs, only the service manager knows why something does not
            away = [s + ".service" for s, at in begun.items() if at is None and SERVICES[s][1] == user]
            if away:
                try:
                    for block in systemctl(user, "show", "--property=Id,LoadState,ActiveState", *away, timeout=3).strip().split("\n\n"):
                        known = dict(line.split("=", 1) for line in block.splitlines())
                        states[known["Id"]] = known["ActiveState"] if known.get("LoadState") != "not-found" else None
                except (OSError, subprocess.SubprocessError, ValueError, KeyError) as e:
                    print("The state of a service is not known", repr(e), flush=True)
        return {"services": [
            {"id": s, "label": label, "state": "active" if begun[s] is not None else states.get(s + ".service", "unknown"),
             "since": None if begun[s] is None else round(boot + begun[s], 3), "restartable": why is None, "why": why}
            for s, (label, _, why) in SERVICES.items()
            if s in begun and states.get(s + ".service", "") is not None]}  # each system only tells about what it has

    def charge(self):
        """A clean copy of the timed run, because its folder is closed to everybody but the owner and root."""
        try:
            stamp = os.lstat(RECORDER + "/status.json").st_mtime_ns
        except FileNotFoundError:
            stamp = 0
        if (stamp, time.time() < self.recording_until) == self.charge_stamp:
            return
        copy, until = {"run": None, "external": None}, 0
        if stamp:
            status = json.loads(read_safely(RECORDER + "/status.json", OWNER, 1 << 16)[0])
            samples = read_safely(RECORDER + "/samples.csv", OWNER, 8 << 20)[0].decode()
            copy["run"] = run = charge_run(status, samples, slurp(EARLIER) if os.path.exists(EARLIER) else "")
            if run:
                last, at = status["last"], seconds(status["last"]["time"])
                until = 0 if run["complete"] else at + 60
                run["recording"] = time.time() < until  # a recorder that stopped does not say so
                if last["source"] == "external" and not any(status[k] for k in ("errors", "disconnects", "gaps")):
                    copy["external"] = at  # it saw the adapter in every sample until then
        publish(CHARGE, copy, 0o644)
        self.recording_until, self.charge_stamp, self.complaint = until, (stamp, bool(copy["run"] and copy["run"]["recording"])), None

    def status(self, ask):
        reach = {}
        for user in (False, True) if self.node["desktop"] else (False,):
            try:
                reach["user" if user else "system"] = bool(systemctl(user, "show", "--property=Version", timeout=4))
            except (OSError, subprocess.SubprocessError) as e:
                print("A service manager did not answer", repr(e), str(getattr(e, "stderr", ""))[-400:], flush=True)
        return {"desktop": self.node["desktop"], "phones": len(self.clients), "commands": len(self.receipts), "recording": time.time() < self.recording_until, "reach": reach}

    def answer(self, uid, ask):
        op = ask.get("op")
        if op in FOR_ROOT and uid == os.getuid():
            return FOR_ROOT[op](self, ask)
        if op in FOR_THE_WEB:
            return FOR_THE_WEB[op](self, ask)
        raise Refusal(403, "not_allowed", "Only root may ask for that")


# id: label, level, risk, what it does, what the phone reads meanwhile, what it reads after a failure, who does it
ACTIONS = {
    "identify": ("Identify", "control", "harmless", "Ripples on the Pi's screen and blinks its light for 6 seconds", "Blinking", "The Pi could not show itself", Helper.identify),
    "refresh": ("Read again", "control", "harmless", "Reads every sensor now", "Reading", "The part that reads the sensors did not answer", Helper.refresh),
    "mark": ("Mark this moment", "control", "harmless", "Leaves a note on the timeline", "Writing it down", "The timeline did not take the note", Helper.mark),
    "meter": ("Desktop meter", "control", "harmless", "Shows or hides the battery meter on the Pi's desktop", "Working", "The desktop meter did not react", Helper.meter),
    "glance": ("Glance", "control", "harmless", "Brings back one picture of the Pi's screen", "Looking", "No picture came back from the desktop", Helper.glance),
    "restart": ("Restart a service", "control", "disruptive", "Stops and starts one service", "Restarting", "The service could not be restarted", Helper.restart),
    "reboot": ("Restart the Pi", "critical", "critical", "Everything on the Pi stops and starts again", "Restarting in 3 seconds", "The Pi refused to restart", Helper.power),
    "shutdown": ("Shut down the Pi", "critical", "critical", "Everything stops until somebody presses the button on the X1202 or plugs its adapter in again",
                 "Shutting down in 3 seconds", "The Pi refused to shut down", Helper.power),
}
FOR_THE_WEB = {"pair": Helper.pair, "forget": Helper.forget, "rename": Helper.rename, "act": Helper.act, "receipt": Helper.receipt,
               "capabilities": Helper.capabilities, "services": Helper.services}
FOR_ROOT = {"code": Helper.new_code, "clients": Helper.list_clients, "revoke": Helper.revoke, "status": Helper.status}


class Visit(socketserver.StreamRequestHandler):
    """One question and one answer, each a line of JSON."""
    timeout = 10

    def handle(self):
        uid = struct.unpack("3i", self.request.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[1]
        if uid not in (os.getuid(), account("pi5c-web")):
            return
        try:
            answer = {"status": 200, "body": self.server.helper.answer(uid, json.loads(self.rfile.readline(1 << 16)))}
        except Refusal as r:
            answer = {"status": r.status, "error": {"code": r.code, "message": r.message}}
        except Exception as e:
            print("A question failed", repr(e), flush=True)
            answer = {"status": 503, "error": {"code": "unavailable", "message": "The Pi could not do that just now"}}
        self.wfile.write(dumps(answer).encode() + b"\n")


class Door(socketserver.ThreadingUnixStreamServer):
    daemon_threads, request_queue_size = True, 64  # twice the connections of the web process

    def handle_error(self, request, address):
        print("A visitor left early", repr(sys.exc_info()[1]), flush=True)


def main():
    over = []
    signal.signal(signal.SIGTERM, lambda *_: over.append(True))
    os.umask(0o117)  # the socket is born closed to everybody but root and the web process
    helper = Helper()
    if os.path.lexists(CONTROL):
        os.unlink(CONTROL)
    door = Door(CONTROL, Visit)
    door.helper = helper
    threading.Thread(target=door.serve_forever, daemon=True).start()
    looked = 0
    while not over:
        if time.monotonic() - looked > 5:
            looked = time.monotonic()
            try:
                helper.charge()
            except Exception as e:  # the recorder's files are not ours, whatever is in them must not stop the rest
                if helper.complaint != repr(e):
                    helper.complaint = repr(e)
                    print("The charge run cannot be read", repr(e), flush=True)
        time.sleep(0.25)
    helper.stop.set()
    for worker in helper.workers:
        worker.join(3)


if __name__ == "__main__":
    main()
