#!/usr/bin/python3 -IB
"""pi5-companion pair          make a code for a new phone
pi5-companion clients       the phones that may talk to this Pi
pi5-companion revoke ID     forget one of them
pi5-companion status        the charge, and whether the three programs are at work"""

import json
import os
import socket
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from common import CONTROL, HISTORY, HOST, LIVE, dumps, slurp


def ask(op, **more):
    try:
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(10)
            s.connect(CONTROL)
            s.sendall(dumps({"op": op, **more}).encode() + b"\n")
            answer = json.loads(s.makefile("rb").readline())
    except PermissionError:
        sys.exit("Only root may do this. Put sudo in front.")
    except (OSError, ValueError) as e:
        sys.exit(f"The helper does not answer ({e}). Look at journalctl -u pi5-companion-helper")
    if "error" in answer:
        sys.exit(answer["error"]["message"])
    return answer["body"]


def when(t):
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(t))


def attempt(reader):
    try:
        return reader()
    except (OSError, ValueError) as e:
        return f"no answer ({e})"


def battery():
    power = json.loads(slurp(LIVE))["power"]
    said = [f"{power['socPct']:.1f} %" if power["socPct"] is not None else "charge unknown", f"{power['packV']:.3f} V" if power["packV"] is not None else "voltage unknown",
            {"external": "on the adapter", "battery": "on the cells"}.get(power["input"], "source unknown"), f"protection {power['protection'] or 'unknown'}"]
    if power["trend"]:
        said.append(f"{power['trend']['pctPerHour']:+.1f} % an hour")
    return ", ".join(said)


def main():
    match sys.argv[1:]:
        case ["pair"]:
            new = ask("code")
            print(f"Code      {new['code']}\nWorks     once, until {time.strftime('%H:%M:%S', time.localtime(new['expiresAt']))}")
            print(f"Link      pi5companion://pair?host={HOST}&code={new['code']}")
        case ["clients"]:
            for c in ask("clients") or [{"id": "No phone is paired", "name": "", "model": "", "pairedAt": None}]:
                print(f"{c['id']:20} {c['name']}  {c['model']}  {when(c['pairedAt']) if c['pairedAt'] else ''}".rstrip())
        case ["revoke", client]:
            print("Forgot", ask("revoke", client=client)["clientId"])
        case ["status"]:
            print("Battery  ", attempt(battery))
            print("Sampler  ", attempt(lambda: f"last sample {time.time() - json.loads(slurp(LIVE))['capturedAt']:.0f} s ago"))
            print("Web      ", attempt(lambda: "version " + json.load(urllib.request.urlopen("http://127.0.0.1:8095/v1/health", timeout=3))["version"]))
            print("History  ", attempt(lambda: f"{os.path.getsize(HISTORY) / 1e6:.1f} MB"))
            helper = ask("status")
            print("Helper   ", f"{helper['phones']} phones, {helper['commands']} commands{', a charge run is being recorded' if helper['recording'] else ''}")
            for manager, needed in (("system", "restart, reboot and shutdown"), ("user", "identify, meter and glance"))[:2 if helper["desktop"] else 1]:
                print("Manager  ", f"{manager} {'answers' if helper['reach'].get(manager) else 'DOES NOT ANSWER'}, needed for {needed}")
        case _:
            sys.exit(__doc__)


if __name__ == "__main__":
    main()
