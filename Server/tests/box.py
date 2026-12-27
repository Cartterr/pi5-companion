"""The phone's side of box.sh: everything once, between programs that run under different accounts."""

import http.client
import json
import os
import pwd
import re
import subprocess
import time

import pi

OWNER = pwd.getpwuid(1000).pw_name


def ask(method, path, body=None):
    connection = http.client.HTTPConnection("127.0.0.1", 8095, timeout=10)
    connection.request(method, path, body and json.dumps(body), {"Authorization": f"Bearer {phone.token}"})
    answer = connection.getresponse()
    data = answer.read()
    return answer.status, json.loads(data) if answer.getheader("Content-Type") == "application/json" else data


def act(action, target=None, **more):
    order = phone.order(action, target, bootId=boot, **more)
    status, receipt = ask("POST", "/v1/actions", order)
    assert status == 202, receipt
    while receipt["state"] == "running":
        time.sleep(0.2)
        receipt = ask("GET", "/v1/actions/" + order["id"])[1]
    print(action, receipt["state"], receipt["message"], receipt["proof"])
    return order, receipt


def pair():
    code = re.search(r"code=(\w{8})", subprocess.run(["/usr/local/sbin/pi5-companion", "pair"], capture_output=True, text=True, check=True).stdout)[1]
    answer = ask("POST", "/v1/pair", phone.card(code))[1]
    phone.id, phone.token = answer["clientId"], answer["token"]


def tries(account, command):
    """What an account gets when it reaches for something that is not its own."""
    done = subprocess.run(["/usr/bin/setpriv", f"--reuid={account}", f"--regid={account}", "--clear-groups", "/bin/sh", "-c", command], capture_output=True, text=True)
    return "allowed" if done.returncode == 0 else "refused"


del os.environ["PI5C_ROOT"]  # from here on the installed paths count
phone = pi.Phone()
pair()
node = ask("GET", "/v1/snapshot")[1]["node"]
boot = node["bootId"]
for path in ("health", "snapshot", "devices", "services", "capabilities", "charge", "events", f"history?from={time.time() - 600}&to={time.time()}"):
    status, answer = ask("GET", "/v1/" + path)
    print(status, path.partition("?")[0], json.dumps(answer)[:110])
    assert status == 200
sources = ask("GET", "/v1/snapshot")[1]["sources"]
print({name: s["ok"] for name, s in sources.items()})
for action in (("mark",), ("refresh",), ("identify",)):
    assert act(*action)[1]["state"] == "done", action
if node["desktop"]:
    picture = "/run/user/1000/pi5-companion/glance.jpg"  # on the real Pi the owner's own service manager has it taken
    os.mkdir(os.path.dirname(picture))
    with open(picture, "wb") as f:
        f.write(b"\xff\xd8\xff picture")
    for path in (picture, os.path.dirname(picture)):
        os.chown(path, 1000, 1000)
    os.utime(picture, (time.time() + 5,) * 2)
    order, receipt = act("glance")
    assert ask("GET", "/v1/glance/" + order["id"]) == (200, b"\xff\xd8\xff picture")
else:
    order, receipt = act("mark")
print("light", open("/sys/class/leds/ACT/trigger").read(), open("/sys/class/leds/ACT/brightness").read())
subprocess.run(["/usr/bin/systemctl", "restart", "pi5-companion-helper.service"], check=True)
pi.wait(lambda: ask("POST", "/v1/actions", order)[0] == 202)
assert ask("POST", "/v1/actions", order)[1] == receipt
run, etc, var = "/run/pi5-companion", "/etc/pi5-companion", "/var/lib"
for account, command, expected in (
    ("pi5c-web", f"cat {run}/live/live.json {run}/live-charge/charge.json {run}/auth/clients.json {var}/pi5-companion/history.db", "allowed"),
    ("pi5c-web", f"touch {run}/live/x", "refused"), ("pi5c-web", f"touch {run}/auth/x", "refused"), ("pi5c-web", f"ls {run}/spool", "refused"), ("pi5c-web", f"echo >> {var}/pi5-companion/history.db", "refused"),
    ("pi5c-web", f"ls {etc}", "refused"), ("pi5c-web", f"ls {var}/pi5-companion-helper", "refused"), ("pi5c-web", f"ls {var}/x1202-charge-20261224", "refused"), ("pi5c-web", f"mv {run}/control.sock {run}/x", "refused"),
    ("pi5c-read", f"cat {run}/auth/clients.json", "refused"), ("pi5c-read", f"ls {etc}", "refused"), ("pi5c-read", f"test -w {run}/control.sock", "refused"), ("pi5c-read", f"touch {run}/watch/x", "refused"),
    (OWNER, f"cat {var}/pi5-companion/history.db", "refused"), (OWNER, f"cat {run}/live/live.json", "refused"), (OWNER, f"cat {run}/level/percent", "allowed"), (OWNER, f"touch {run}/level/x", "refused"), (OWNER, f"cat {run}/auth/clients.json", "refused"), (OWNER, f"test -w {run}/control.sock", "refused"),
    (OWNER, f"touch {run}/watch/x", "refused"), (OWNER, "/usr/local/sbin/pi5-companion clients", "refused"),
):
    assert tries(account, command) == expected, (account, command)
print("every account reaches its own things only")
print(subprocess.run(["/usr/local/sbin/pi5-companion", "clients"], capture_output=True, text=True, check=True).stdout.strip())
print(subprocess.run(["/usr/local/sbin/pi5-companion", "revoke", phone.id], capture_output=True, text=True, check=True).stdout.strip(), ask("GET", "/v1/snapshot")[0])
print(subprocess.run(["/usr/local/sbin/pi5-companion", "status"], capture_output=True, text=True, check=True).stdout.strip())
print("open files kept by the web process", len(os.listdir(f"/proc/{open('/run/pi5-companion-web.service.pid').read().strip()}/fd")) if os.geteuid() == 0 else "")
pair()  # this one stays, for what box.sh does next
with open("/tmp/token", "w") as f:
    f.write(phone.token)
