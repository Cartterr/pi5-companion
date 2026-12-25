#!/usr/bin/env python3
"""Moves real fingers over the app, in the simulator or on the phone, and takes pictures on the way. Runs on the Mac.

    tools/drive.py [--phone] [--film name] step step ...

Steps: launch=args  tap=x,y  label=text  drag=x1,y1,x2,y2[,seconds]  hold=x,y,seconds  pinch=x,y,scale  double=x,y
       shot=name  wait=seconds  type=text  home=  lock= (locks and wakes, so the Lock Screen shows)  see=  (see prints every label on screen)
       peek=name,seconds  takes the picture that many seconds into the next gesture, while the finger is still down
Points are those of a 440 by 956 screen. The simulator needs its own WebDriverAgent, which this starts on port 8200.
"""
import base64, json, os, subprocess, sys, threading, time, urllib.request

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUNDLE, WDA = "com.josecarter.pi5companion", "com.facebook.WebDriverAgentRunner.xctrunner"
args = sys.argv[1:]
phone = "--phone" in args
args = [a for a in args if a != "--phone"]
film = None
if args and args[0] == "--film": film = args[1]; args = args[2:]
SIM = open(f"{HERE}/.simulator-udid").read().strip()
# The phone's private address stays out of the repository: `tailscale ip -4 <name of the phone> > .phone-host` on the Mac.
BASE = f"http://{open(f'{HERE}/.phone-host').read().strip()}:8100" if phone else "http://127.0.0.1:8200"
OUT = f"{HERE}/artifacts/{'phone' if phone else 'sim'}"
os.makedirs(OUT, exist_ok=True)


def call(path, body=None, method=None, wait=40):
    r = urllib.request.Request(BASE + path, method=method or ("POST" if body is not None else "GET"),
                               data=None if body is None else json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=wait) as a:
        return json.load(a)


def ready():
    try: return call("/status", wait=3)["value"]["ready"]
    except OSError: return False


def sim(*a, **k): return subprocess.run(["xcrun", "simctl", *a], capture_output=True, text=True, **k)


if not phone and not ready():
    apps = [f"{os.path.expanduser('~')}/dev/{d}/Build/Products/Debug-iphonesimulator/WebDriverAgentRunner-Runner.app" for d in ("dd-wda-sim-iphone", "dd-wda-sim")]
    app = next(a for a in apps if os.path.isdir(a))
    bundle = subprocess.run(["/usr/libexec/PlistBuddy", "-c", "Print CFBundleIdentifier", app + "/Info.plist"], capture_output=True, text=True).stdout.strip()
    sim("bootstatus", SIM, "-b"); sim("install", SIM, app)
    sim("launch", SIM, bundle, env={**os.environ, "SIMCTL_CHILD_USE_PORT": "8200", "SIMCTL_CHILD_USE_IP": "127.0.0.1"})
    for _ in range(40):
        if ready(): break
        time.sleep(0.5)
    else: sys.exit("the driver did not start")

session = call("/session", {"capabilities": {"alwaysMatch": {"shouldWaitForQuiescence": False, "waitForIdleTimeout": 0}}})
S = f"/session/{session.get('sessionId') or session['value']['sessionId']}"
call(S + "/appium/settings", {"settings": {"waitForIdleTimeout": 0, "animationCoolOffTimeout": 0, "snapshotMaxDepth": 60}})


def fingers(*tracks):
    call(S + "/actions", {"actions": [{"type": "pointer", "id": f"f{i}", "parameters": {"pointerType": "touch"}, "actions": t} for i, t in enumerate(tracks)]})


def at(x, y, ms=0): return {"type": "pointerMove", "duration": int(ms), "x": float(x), "y": float(y), "origin": "viewport"}


DOWN, UP = {"type": "pointerDown", "button": 0}, {"type": "pointerUp", "button": 0}
def rest(ms): return {"type": "pause", "duration": int(ms)}


def ours():
    """It is somebody's phone. Nothing is touched or photographed there unless this app is in front."""
    if phone and call("/wda/activeAppInfo")["value"]["bundleId"] != BUNDLE: sys.exit("another app is on the screen, stopped")


def picture(name):
    ours()
    if phone: open(f"{OUT}/{name}.png", "wb").write(base64.b64decode(call("/screenshot")["value"]))
    else: sim("io", SIM, "screenshot", f"{OUT}/{name}.png")


camera, peeks = None, []
if film:
    camera = subprocess.Popen(["xcrun", "simctl", "io", SIM, "recordVideo", "--codec=h264", "--force", f"{OUT}/{film}.mp4"], stderr=subprocess.PIPE)
    time.sleep(1.2)
started = time.time()
for step in args:
    verb, _, rest_of = step.partition("=")
    n = [float(v) for v in rest_of.split(",")] if verb in ("tap", "drag", "hold", "pinch", "double", "wait") else []
    if verb in ("tap", "double", "hold", "drag", "pinch", "label", "type", "see", "lock"): ours()
    if verb == "launch" and phone: call(S + "/wda/apps/terminate", {"bundleId": BUNDLE}); call(S + "/wda/apps/launch", {"bundleId": BUNDLE, "arguments": rest_of.split()})
    elif verb == "link": # one line from the standard input, so a code never stands in a command or in the output
        call(S + "/url", {"url": sys.stdin.readline().strip(), "bundleId": BUNDLE})
    elif verb == "launch":
        sim("terminate", SIM, BUNDLE); r = sim("launch", SIM, BUNDLE, *rest_of.split())
        if r.returncode: sys.exit(r.stderr)
    elif verb == "tap": fingers([at(*n), DOWN, rest(50), UP])
    elif verb == "double": fingers([at(*n), DOWN, rest(40), UP, rest(80), DOWN, rest(40), UP])
    elif verb == "hold": fingers([at(n[0], n[1]), DOWN, rest(n[2] * 1000), UP])
    elif verb == "drag": fingers([at(n[0], n[1]), DOWN, at(n[2], n[3], (n[4] if len(n) > 4 else 0.35) * 1000), UP])
    elif verb == "pinch":
        a, b = 60, 60 * n[2]
        fingers([at(n[0] - a, n[1]), DOWN, at(n[0] - b, n[1], 500), UP], [at(n[0] + a, n[1]), DOWN, at(n[0] + b, n[1], 500), UP])
    elif verb == "label":
        for how in ("==", "BEGINSWITH"):
            try: e = call(S + "/element", {"using": "predicate string", "value": f'label {how} "{rest_of}"'})["value"]; break
            except urllib.error.HTTPError: e = None
        if not e: sys.exit(f"nothing on screen is called {rest_of}")
        call(f"{S}/element/{e['ELEMENT']}/click", {})
    elif verb == "type": call(S + "/wda/keys", {"value": list(rest_of)})
    elif verb == "home": call(S + "/wda/homescreen", {}) if phone else call("/wda/homescreen", {})
    elif verb == "lock": call("/wda/lock" if not phone else S + "/wda/lock", {}); time.sleep(0.8); call(S + "/wda/pressButton", {"name": "home"})
    elif verb == "unlock": call("/wda/unlock" if not phone else S + "/wda/unlock", {})
    elif verb == "wait": time.sleep(n[0])
    elif verb == "shot": picture(rest_of)
    elif verb == "peek":
        name, delay = rest_of.split(",")
        t = threading.Timer(float(delay), picture, [name]); t.start(); peeks.append(t)
    elif verb == "see":
        def walk(e, depth=0):
            if e.get("label") or e.get("value"): print("  " * min(depth, 6) + f"{e['type']}: {e.get('label') or ''}" + (f" = {e['value']}" if e.get("value") not in (None, e.get("label")) else ""), {k: round(v) for k, v in (e.get("rect") or {}).items()})
            for c in e.get("children") or []: walk(c, depth + 1)
        walk(call("/source?format=json")["value"])
    else: sys.exit(f"unknown step {verb}")
    print(f"{time.time() - started:5.1f}  {step}")
for t in peeks: t.join()
if camera:
    time.sleep(0.4); camera.send_signal(2); camera.wait(timeout=20)
