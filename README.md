<div align="center">

<img src="docs/media/icon.png" width="112" alt="App icon, a glass circuit board floating over four glowing cells">

# Pi 5 Companion

**A native iPhone app that turns a Raspberry Pi 5 on battery power into a living drawing you can hold, turn and command.**

Liquid Glass on top, a hand written Metal renderer underneath, and a small hardened service on the Pi that only acts on a signature from the Secure Enclave.

![iOS 26](https://img.shields.io/badge/iOS-26-0a84ff?logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-f05138?logo=swift&logoColor=white)
![Metal](https://img.shields.io/badge/Metal-custom_renderer-8e8e93?logo=apple&logoColor=white)
![Raspberry Pi 5](https://img.shields.io/badge/Raspberry_Pi-5-c51a4a?logo=raspberrypi&logoColor=white)
![Python 3.13](https://img.shields.io/badge/Python-3.13-3776ab?logo=python&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-only-242424?logo=tailscale&logoColor=white)
![MIT licence](https://img.shields.io/badge/licence-MIT-5e5ce6)
![No app dependencies](https://img.shields.io/badge/app_dependencies-none-34c759)

<img src="docs/media/tour.gif" width="820" alt="Three iPhones side by side. The exploded drawing of the Pi turns under a finger, a finger on the chart takes the whole drawing back in time, and the last minute of the four processor cores stands as a moving landscape on the chip">

[See it](#see-it) · [Architecture](#architecture) · [Security](#security-model) · [Renderer](#the-renderer) · [Build it](#build-it-yourself) · [API](docs/contract.md) · [Limits](#known-limits)

</div>

## What it is

One screen shows a Raspberry Pi 5, the Geekworm X1202 UPS below it and the four 18650 cells that feed it. It is not a picture. Every glowing line, every level and every hill of the drawing is a reading that left the Pi about a second ago.

* **Battery and power.** Charge, pack voltage, adapter state, watts per rail and an honest estimate of the time left.
* **System.** Load of each core, temperature, clock, fan, memory, disk, network, throttling flags and the busiest programs.
* **Hardware.** All 40 GPIO pins with name, mode, pull and level, the USB tree, and which accessory owns which pin.
* **Control.** Make the Pi identify itself, restart chosen services, look at its desktop, restart it or shut it down behind a three second hold and Face ID.
* **Everywhere else.** Home Screen and Lock Screen widgets, a Live Activity in the Dynamic Island, Control Center, Siri and Shortcuts.

If the Pi stops answering, the drawing falls apart into dust and says how old the last reading is. A value the Pi could not read is shown as unknown. Nothing is ever invented.

## See it

### Under the finger

<img src="docs/media/touch.gif" width="820" alt="Tapping the fan and the cells flies the camera to them, dragging along the header lights up one GPIO pin after another, and Identify sends a comet of light from the button to the board">

Tap a part and the camera flies to it. Drag along the 40 pins and each one rises and shows the wire to whoever uses it. Press Identify and a comet leaves the button, and the board only rings once the Pi has confirmed that it blinked.

### When something happens

<img src="docs/media/moments.gif" width="820" alt="The adapter is unplugged and light sweeps round the screen, the connection is lost and the drawing turns to dust and comes back, and a sheet compares the two ways the Pi can run">

The adapter goes and comes back. The connection drops, the colour drains, the drawing turns to dust and builds itself again when the Pi answers. One tap on the mode compares the two systems this Pi can start from.

### The five screens

<img src="docs/media/screens.webp" alt="Overview, Power, System, Hardware and Control">

### The same drawing in other states

<img src="docs/media/states.webp" alt="Efficiency mode on the microSD card, a full charge, a processor slowed down by heat, and a lost connection">

The clips and pictures above come from the simulator with example data, which is why they say Demo data at the top.

### Live on an iPhone 16 Pro Max

<img src="docs/media/iphone.webp" alt="Five screenshots from a real iPhone with live readings of the real Pi, including the curve of a long charge">

These five are real readings of the real Pi while it ran on its cells. The clock went from 1.5 to 2.4 GHz only while there was work, and the chart holds the charge of the night before.

## Architecture

The phone and the Pi only meet inside a private Tailscale network. The service does not listen on the local network or on the internet.

```mermaid
flowchart TB
  subgraph phone["iPhone, iOS 26"]
    Keys["Secure Enclave<br/>two P256 keys"] --> Model["Pi model<br/>state, history, receipts"]
    Model --> UI["SwiftUI and Liquid Glass<br/>five screens"]
    Model --> Stage["Metal stage<br/>on its own thread"]
    Extra["Widgets, Live Activity<br/>Control Center, Siri"]
  end
  Model <-->|"JSON and server sent events"| Serve
  Extra <--> Serve
  Serve["Tailscale Serve, HTTPS 8446<br/>inside WireGuard"]
  Serve <-->|"127.0.0.1 port 8095"| Web
  subgraph pi["Raspberry Pi 5"]
    Web["web.py<br/>no privileges, no way out"]
    Web <-->|"unix socket"| Helper["helper.py<br/>root, no network<br/>checks every signature"]
    Sampler["sampler.py<br/>reads, never writes to hardware"] -->|"live snapshot"| Web
    Sampler --> DB[("SQLite, 60 days")] --> Web
    HW["X1202 gauge, GPIO6<br/>PMIC, thermal, fan"] --> Sampler
    Helper --> Sys["systemd, LED<br/>desktop ripple"]
  end
```

### How a reading travels

While somebody is watching, the Pi samples once a second. When nobody is, it samples every ten seconds and lets the processor rest.

```mermaid
sequenceDiagram
  autonumber
  participant S as Sensors
  participant P as sampler.py
  participant W as web.py
  participant A as App
  participant G as Metal stage
  A->>W: GET /v1/stream with the read token
  W-->>P: somebody is watching
  loop every second
    P->>S: gauge, adapter, rails, cores, pins
    S-->>P: values, or a reason why not
    P->>W: one snapshot, written in one step
    W-->>A: event snapshot
    A->>G: new state
    G->>G: springs carry it there at up to 120 pictures a second
  end
  Note over A,G: No answer for 12 seconds makes the reading stale, and it is drawn that way
```

### Two systems, one address

The same Pi has a light system on its microSD card and a full desktop on a USB drive. The app notices which one answers and shows it beside the name.

```mermaid
stateDiagram-v2
  direction LR
  [*] --> Off
  Off --> Efficiency: button, card alone
  Off --> Desktop: button, USB drive plugged in
  Efficiency --> Off: shut down in Control
  Desktop --> Off: shut down in Control
  Efficiency: Efficiency on microSD
  Efficiency: held at 1.5 GHz, no screen, longest time on the cells
  Desktop: Desktop on USB 3
  Desktop: rests at 1.5 GHz, up to 2.4 GHz with work
```

| | Efficiency | Desktop |
|---|---|---|
| Runs from | microSD card | 128 GB USB 3 drive |
| Made for | a rover, longest time on the cells, no screen | the full desktop with everything installed |
| Processor | held at 1.5 GHz, governor `powersave` | 1.5 GHz at rest, 2.4 GHz with work, governor `schedutil` |
| In the app | no Glance, no meter switch | everything |

Each system has its own service, history and list of phones, so each one is paired once.

## Security model

A token can read. Only a signature can act. Only Face ID or the passcode can switch the Pi off from the phone.

| Level | Proof | Gives |
|---|---|---|
| Open | nothing | health and pairing |
| Read | bearer token, stored on the Pi only as a SHA 256 hash | every reading |
| Control | ECDSA signature by a P256 key in the Secure Enclave | harmless actions and restarts of chosen services |
| Critical | a second Secure Enclave key that needs Face ID or the passcode | restart and shutdown |

```mermaid
sequenceDiagram
  autonumber
  actor You
  participant App
  participant SE as Secure Enclave
  participant Web as web.py
  participant Root as helper.py
  You->>App: hold for three seconds
  App->>SE: sign id, action, target, bootId and time
  SE->>You: Face ID
  SE-->>App: ECDSA signature
  App->>Web: POST /v1/actions
  Web->>Root: passes it on, cannot change it
  Root->>Root: known phone, right boot, under 30 s old, id never seen
  Root-->>App: receipt, running
  Root->>Root: waits 3 s, then acts
  App-->>You: done only when a new bootId answers
```

* The root helper checks the signature itself. The web process carries it and has no say.
* A command belongs to one boot and is valid for 30 seconds. The same id never runs twice, also after a restart of the service.
* There is no shell, no free text command, no file path and no pin toggle behind the API. The list of actions is short and fixed.
* Pairing uses a code of eight characters that is made on the Pi, lives five minutes, works once and dies after five wrong tries.
* The three programs run under separate accounts with `ProtectSystem=strict`, system call filters, empty or minimal capabilities and closed device lists. The helper has no network at all. The web process cannot open a connection to anywhere.

The reasoning and the measurements are in [docs/notes/service-hardening.md](docs/notes/service-hardening.md). No independent security review was finished, so please do not treat this service as reviewed.

## The renderer

Behind every screen lies one drawing that never goes away. Changing the tab moves a camera, it does not load a page.

```mermaid
flowchart LR
  A["Twin<br/>geometry built in code"] --> S
  B["Pi state"] --> S["StageScene<br/>springs, camera, picking"]
  T["Finger"] --> S
  S --> R["StageRenderer<br/>three frames in flight"]
  subgraph pass["One 4x MSAA pass, memoryless on the phone"]
    direction TB
    P1["paper and floor"] --> P2["solids with dithered fading"] --> P3["landscape of the four cores"] --> P4["ink, outlines"] --> P5["energy, leaders, comets"]
  end
  R --> pass --> B1["bloom<br/>five sizes down and up"] --> F["finish"] --> L["CAMetalLayer<br/>24 to 120 Hz"]
```

* **No 3D engine and no model file.** Every board, chip, pin and cell is built from measurements in [Stage/Twin.swift](Stage/Twin.swift). Lines are instanced quads that stay one hairline wide at any zoom.
* **Its own thread.** The stage draws on its own run loop, so laying out text never makes it stutter.
* **Data is the animation.** The liquid in the cells is the charge, the pulses in the wires are the direction of the current, the fan turns with its rpm and the landscape is the last minute of real load.
* **It rests.** 120 Hz while something moves, 60 and then 40 when only light travels, 30 when the phone is hot or saving power.
* **Measured.** On an iPhone 16 Pro Max a picture takes about 6 ms of the graphics chip while the drawing moves. With the test driver running, 4 to 8 pictures in 100 came one refresh late.
* **For everybody.** Reduce Motion calms the stage, VoiceOver reads the parts, and Core Haptics gives each kind of moment its own feel.

## What is in the repository

| Folder | What | Language |
|---|---|---|
| [App](App) | Screens, model, Secure Enclave keys, streaming client, Live Activity, App Intents, icon | Swift 6, SwiftUI |
| [Stage](Stage) | The drawing, its geometry, camera, physics and shaders | Swift, Metal |
| [Widgets](Widgets) | Home Screen, Lock Screen, Live Activity and Control Center | WidgetKit |
| [Server](Server) | Sampler, web process, root helper, command line tool, systemd units, installer that rolls back by itself | Python, Bash |
| [Server/desktop](Server/desktop) | The ripple that Identify draws over the Pi's desktop | C, Wayland layer shell |
| [X1202](X1202) | Reads the Geekworm X1202 and shuts the Pi down cleanly when the cells run low | Python |
| [Windows](Windows) | The Overview as a widget on the desktop of a PC. It reads over SSH, `install.ps1 user@address` builds it and starts it at every sign in | C#, WPF |
| [docs](docs) | The [API contract](docs/contract.md), the hardening notes and [where every idea and shape came from](docs/sources.md) | |
| [tools](tools) | Builds on a remote Mac, films the simulator, drives a real phone, checks the words | Bash, Python, Swift |

The app has no third party packages. The service uses the Python standard library, `python3-cryptography`, `python3-smbus2` and `python3-libgpiod`, all from Debian.

## Build it yourself

You need a Raspberry Pi 5 with Raspberry Pi OS based on Debian 13, a Geekworm X1202, Tailscale on the Pi and on the iPhone with HTTPS certificates enabled, and a Mac with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

### Try the app without a Pi

```bash
git clone https://github.com/Cartterr/pi5-companion.git
cd pi5-companion
xcodegen generate
open PiCompanion.xcodeproj
```

Add `-demo charging` to the launch arguments of the scheme and run it in the simulator. Other states are `battery`, `low`, `full`, `hot`, `card`, `lost`, `blind` and `unpaired`. Example data only exists in debug builds and always says so on screen.

### 1. The X1202

```bash
bash X1202/setup.sh
sudo install -D -m 644 X1202/power.py /usr/local/lib/x1202/power.py
sudo install -m 644 X1202/x1202-power.service /etc/systemd/system/
python3 /usr/local/lib/x1202/power.py status
sudo systemctl enable --now x1202-power
```

The guard starts as a dry run and only writes to the journal what it would do. Watch it first. To let it shut the Pi down after six low readings in a row below 3.30 V on battery, copy [X1202/arm.conf](X1202/arm.conf) to `/etc/systemd/system/x1202-power.service.d/`, then run `sudo systemctl daemon-reload` and `sudo systemctl restart x1202-power`.

### 2. The service

```bash
sudo bash Server/install.sh
tailscale serve status
sudo tailscale serve --bg --https=8446 http://127.0.0.1:8095
```

Look at the second line before you run the third. If port 8446 is already in use, `serve` replaces what is there without asking. The installer keeps the version before it and puts it back if the new one does not answer.

### 3. The app

Create `Local.xcconfig` next to `Settings.xcconfig`. Git ignores it.

```
DEVELOPMENT_TEAM = YOURTEAMID
PI_HOST = pi5.your-tailnet.ts.net:8446
```

Replace `com.josecarter` with your own prefix in `project.yml`, `App/Shared.entitlements`, `App/Model/Keys.swift` and `App/Model/Follow.swift`, run `xcodegen generate` and install it from Xcode.

### 4. Pair

```bash
sudo pi5-companion pair
```

Type the eight characters in the app. `sudo pi5-companion clients` lists the phones and `sudo pi5-companion revoke ID` forgets one.

### Take it off again

```bash
sudo /usr/local/lib/pi5-companion/uninstall.sh
sudo tailscale serve --yes --https=8446 off
```

`--purge` on the first line also removes the history and the two accounts.

## Tests

The service has 122 unit tests that build a whole pretend Pi in a folder, with its own `/sys`, `/proc` and tools. They run as an ordinary user on Linux. The X1202 part has 14 more that never touch hardware.

```bash
cd Server/tests && python3 -B -m unittest test_cells test_helper test_sampler test_web
cd X1202/tests && PYTHONPATH=.. python3 -B -m unittest test_power test_guard
```

`Server/tests/box.sh FOLDER` goes further. On the Pi it installs everything into a throwaway root inside namespaces, pairs a pretend phone, signs commands, breaks an update on purpose to watch it roll back, and removes it all again without touching the real system.

## API in one minute

```http
GET  /v1/health          open
POST /v1/pair            open, needs a code from the Pi
GET  /v1/snapshot        everything the Pi knows right now
GET  /v1/stream          the same as server sent events, once a second
GET  /v1/history         chosen real samples, gaps and extremes
GET  /v1/charge          a timed charge from empty to full
GET  /v1/devices         40 pins, USB tree, accessories
GET  /v1/services        chosen systemd services
GET  /v1/events          what happened and when
GET  /v1/capabilities    which actions this system offers, and why not
POST /v1/actions         signed commands, answered with a receipt
```

The full description is in [docs/contract.md](docs/contract.md).

## Known limits

* It was made for one Pi, one X1202 and one iPhone. The size of the cells and the list of services are written in the code, in `App/Model/Say.swift` and `Server/lib/common.py`. Services that do not exist on your Pi are left out.
* The time on the cells is worked out from readings and capped by the size of the cells. Nobody has measured a full run yet.
* The gauge of the X1202 is made for other cells and said 11% with a third left. `Server/lib/cells.py` counts what goes in and out and checks it against the voltage curve of the EVE 35V. Other cells need their own curve there.
* One gauge reads the four cells together. It cannot tell them apart, so the app does not pretend to.
* Widgets show the time of their reading, because iOS decides when they may read again.
* Unpaired devices of the same tailnet share the 32 places for connections.
* A program on the Pi that takes port 8095 while the service is down would receive the read token. Commands would still need the signature of the phone.
* The scripts in `tools` expect the author's setup, a Mac reachable as `mac-mini` over SSH.

## Credits and licence

The board follows the official Raspberry Pi 5 STEP model, which is under the MIT licence. The X1202 is drawn by hand from published measurements. Many ideas about motion came from work shown on Inspora at https://www.inspora.design, and each one is credited in [docs/sources.md](docs/sources.md).

This project is under the [MIT licence](LICENSE). Use it, change it and share it, and keep the copyright notice. The parts that come from others keep their own notices, listed in [docs/sources.md](docs/sources.md).

Raspberry Pi is a trademark of Raspberry Pi Ltd. This is a personal project that is not made or approved by Raspberry Pi Ltd, Geekworm, Tailscale or Apple.

<details>
<summary>Keywords</summary>

Raspberry Pi 5 monitor, Raspberry Pi iOS app, Raspberry Pi battery monitor, Raspberry Pi UPS, Geekworm X1202, X1202 UPS HAT, 18650 battery pack, MAX17040 fuel gauge, I2C, GPIO viewer, pinout, PMIC, vcgencmd, low battery shutdown, remote shutdown, Raspberry Pi dashboard, homelab, self hosted, telemetry, server sent events, SQLite, systemd hardening, Tailscale Serve, WireGuard, SwiftUI, Swift 6, iOS 26, Liquid Glass, Metal shaders, custom renderer, real time 3D, digital twin, exploded view, wireframe, bloom, MSAA, ProMotion 120 Hz, Core Haptics, WidgetKit, ActivityKit, Live Activity, Dynamic Island, App Intents, Siri, Control Center, Secure Enclave, Face ID, ECDSA, P256, CryptoKit, XcodeGen, Wayland, layer shell, data visualization, interaction design

</details>
