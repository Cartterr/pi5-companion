# Pi companion contract, version 1

One Raspberry Pi 5 answers one kind of client, the iPhone app. Everything travels as JSON over HTTPS inside the tailnet
(`https://pi5.your-tailnet.ts.net:8446`). Times are Unix seconds with decimals, measured by the Pi. A value the Pi could not
read is `null` and its source carries the reason. Nothing is ever invented, held over silently or replaced by zero.

The same Pi has two systems, one on the USB drive and one on the microSD card. Both answer at the same address, never at the same time. Each has its
own node id, history, pairings and tokens, so the app asks `/v1/health` first and then uses the pass it holds for that id.

How the service has to be built so none of this can be walked around is in [notes/service-hardening.md](notes/service-hardening.md). The three parts
that matter most are plain HTTP/1.0 behind Serve, a deadline for every request body, and a helper that checks the signature itself.

## Who may do what

| Level | How it is proven | Gives |
|---|---|---|
| open | nothing | `GET /v1/health`, `POST /v1/pair` |
| read | `Authorization: Bearer <token>` | every other `GET`, `DELETE /v1/clients/me`, `PATCH /v1/clients/me` |
| control | a signature by the phone's control key | harmless and disruptive actions |
| critical | a signature by the phone's critical key, which the Secure Enclave only uses after Face ID or the passcode | restart and shutdown |

Both keys are P-256 and live in the phone's Secure Enclave. The Pi keeps only public keys and the SHA-256 of the token.
Losing the token never gives control. The root helper checks the signatures itself, the web process only carries them.

## Errors

Any failure is `{"error":{"code":"<machine word>","message":"<one plain sentence>"}}` with a fitting status.
Codes used by the app: `unauthorized` 401, `bad_code` 403, `code_expired` 403, `too_many_tries` 429, `bad_signature` 403,
`stale_request` 409 (issuedAt or bootId do not match), `not_allowed` 403, `unknown_action` 404, `busy` 409, `invalid` 400,
`too_large` 413, `unavailable` 503, `not_found` 404.

## GET /v1/health (open)

```json
{"service":"pi5-companion","version":"1.1.0","schema":1,"now":1766629999.123,"node":{"id":"a1b2c3d4","drive":"sd"}}
```
`node` is null until the sampler has written its first reading. `drive` is `sd`, `usb`, `nvme` or null when the root drive is something else.
Version 1.0 did not send `node`.

## POST /v1/pair (open, needs a code made on the Pi)

`sudo pi5-companion pair` prints a code of 8 characters from `ABCDEFGHJKMNPQRSTUVWXYZ23456789`, valid for 5 minutes, used once,
dead after 5 wrong tries. Only one code is alive at a time.

```json
{"code":"K7MQ2XRD","name":"José's iPhone","model":"iPhone17,2","controlKey":"<base64 of the 65 byte X9.63 point>","criticalKey":"<same>"}
```
answers
```json
{"clientId":"c_9f2a…","token":"<43 url safe characters>","node":{"id":"…","name":"Pi 5","model":"Raspberry Pi 5 Model B Rev 1.1","host":"pi5"}}
```

`DELETE /v1/clients/me` forgets this phone. `PATCH /v1/clients/me` with `{"nodeName":"…"}` renames the Pi in the app (1 to 40 characters).

## Snapshot

`GET /v1/snapshot`, and the `snapshot` event of the stream.

```json
{
  "schema": 1,
  "seq": 1412,
  "capturedAt": 1766629999.123,
  "node": {"id": "a1b2c3d4", "name": "Pi 5", "model": "Raspberry Pi 5 Model B Rev 1.1", "host": "pi5", "bootId": "…", "bootedAt": 1766624648.0, "os": "Debian 13", "kernel": "6.18.60",
           "drive": "usb", "desktop": true},   // where this system started from, and if it has a desktop at all
  "power": {
    "input": "external",                  // "external", "battery" or null
    "inputSince": 1766617536.0,           // start of the current state if the Pi saw it begin, else null
    "packV": 3.8, "socPct": 31.4,         // the share of the usable energy, worked out in Server/lib/cells.py. 0 is where the Pi shuts down
    "gaugePct": 15.94921875,              // what the gauge of the X1202 says itself. It is made for other cells and reads far too low
    "gaugeAt": 1766629995.0,              // when those were read
    "piInputV": 5.163,                    // EXT5V at the Pi
    "watts": 4.61,                        // sum of the rails the power chip measures, USB and fan are not in it
    "rails": [{"name": "VDD_CORE", "v": 0.8712, "a": 1.93}],
    "declaredSupplyMA": 5000,
    "protection": "armed",                // "armed", "off" or null
    "protectionV": 3.3,
    "trend": {"pctPerHour": 16.9, "spanS": 1800, "samples": 120}   // null until 10 minutes of the same state exist
  },
  "cpu": {
    "temperatureC": 57.9, "frequencyMHz": 2400, "minMHz": 1500, "maxMHz": 2400, "governor": "ondemand",
    "load": [0.12, 0.05, 0.31, 0.08],     // share of each core in use since the previous sample, 0 to 1
    "average": [0.24, 0.24, 0.26],
    "fanRPM": 3597,
    "firmwareFlags": 0                    // raw get_throttled
  },
  "memory": {"total": 17001807872, "used": 1081344000, "available": 15920463872, "cached": 2494562304, "swapTotal": 2147467264, "swapUsed": 0},
  "disk": {"name": "sda", "label": "USB boot drive", "total": 126701535232, "free": 86973087744, "readBps": 0, "writeBps": 41230},
  "network": {"interface": "wlan0", "rxBps": 1200, "txBps": 5300, "signalDbm": -56, "tailscale": true},
  "processes": [{"name": "python3", "cpu": 0.031, "memory": 48234496}],   // top 6 by CPU, cpu is a share of all four cores
  "charge": {"startedAt": 1766617536.0, "elapsedS": 5633, "complete": false, "firstFullAt": null},   // null when no timed run exists
  "sources": {                            // one entry per thing that can fail on its own
    "adapter": {"ok": true, "at": 1766629999.1, "error": null},
    "gauge": {"ok": true, "at": 1766629995.0, "error": null},
    "firmware": {"ok": true, "at": 1766629995.0, "error": null},
    "system": {"ok": true, "at": 1766629999.1, "error": null}
  }
}
```

The firmware is read every 10 seconds while nobody watches. `processes` is empty then and during the first 3 seconds of a stream, and may hold fewer
than six. `charge` may also carry `recording`, true while the other service is still writing.

A sample is stale for the app when `capturedAt` is older than 12 seconds while streaming.

## GET /v1/stream (server sent events)

```
event: snapshot
data: {…}

event: event
data: {…}

event: receipt
data: {…}
```
A snapshot follows every sample. While somebody is listening the Pi samples every second, otherwise every 10 seconds. A comment line
keeps the connection alive every 10 seconds. Each phone has one stream, a newer one replaces it, and a fifth phone gets 409. There is no replay, a client that reconnects asks for what it missed.

## GET /v1/history?from=&to=&points=&fields=

`fields` is a comma list from `packV, socPct, piInputV, watts, temperatureC, frequencyMHz, load, fanRPM, memory, external`.
`points` 2 to 1500, default 600. Every row is one real stored sample, chosen and never averaged. `external` is 1, 0 or null.

```json
{"from":1766617536,"to":1766629999,"every":30,
 "t":[1766617536.0, …],
 "fields":{"packV":[3.21875, …, null], "socPct":[…]},
 "gaps":[[1766617560.0,1766618665.0]],
 "boots":[1766624648.0],
 "extremes":{"temperatureC":{"min":[1766620000.0,41.2],"max":[1766621000.0,66.1]}}}
```
`every` is never below 10. `gaps` includes missing time at both ends. `external` has no extremes. A gap is any stretch with no sample for more than three times the usual distance. The app never draws a line across one.

## GET /v1/charge

The timed run from empty to full that another service records. The companion only reads it.

```json
{"startedAt":1766617536.0,"elapsedS":5633,"complete":false,"firstFull":null,"samples":301,"errors":0,"disconnects":0,"gaps":0,
 "t":[…],"packV":[…],"socPct":[…],
 "milestones":[{"pct":5,"at":1766621100.0,"elapsedS":3564}]}
```
`firstFull` is `{"at":…,"elapsedS":…}`. `t` and its columns hold at most 900 real samples and always the first and last. Null when there is no run.
`samples` is the recorder's own count, `t` also holds 64 earlier observations. Milestones come every 5 percent here and every 10 as events.
`recording` may be present and says if the recorder still runs. The microSD system has no recorder, so there the answer is null.

## GET /v1/devices

```json
{"at":1766629990.0,
 "header":[{"pin":1,"name":"3V3","kind":"power","bcm":null,"mode":null,"pull":null,"level":null,"consumer":null,"claim":null,"note":null}, … 40 entries],
 "usb":[{"path":"1-2.1","parent":"1-2","port":"USB 2","vendor":"Logitech, Inc.","product":"USB Receiver","vid":"046d","pid":"c52b","mbps":12,"classes":["HID"],"drivers":["usbhid"],"role":null}],
 "hat":null,
 "adapters":[…]}
```
`kind` is `power`, `ground`, `gpio` or `id`. `claim` names the adapter that owns the pin. `role` is `boot` for the drive the system runs from.
`port` is the physical connector (`USB 2` or `USB 3`).

An adapter describes one thing the companion understands
```json
{"id":"geekworm.x1202","kind":"power","version":1,"label":"Geekworm X1202","presence":"configured",
 "health":"ok","detail":"Four 18650 cells in parallel","metrics":["packV","socPct","input"],"actions":[],
 "claims":["pin:3","pin:5","pin:31","pin:36","i2c:1:0x36"],"permissions":["read"]}
```
`presence` is `detected`, `configured` or `absent`. `health` is `ok`, `degraded` or `unknown`.

## GET /v1/services

```json
{"services":[{"id":"x1202-power","label":"Low battery protection","state":"active","since":1766624660.0,"restartable":false,"why":"It protects the cells, so it is read only here"}]}
```
Only services that exist on the running system are listed. On the microSD card these include `power-guard`, `mediamtx` and `patrulla`, read only.
`service.down` is sent after 20 seconds, and never for the desktop meter or the charge recorder.

## GET /v1/events?after=<id>&limit=100

```json
{"events":[{"id":42,"at":1766617536.0,"kind":"power.external","severity":"info","title":"Adapter connected","detail":"The pack read 3.219 V","data":{}}],"last":42}
```
Newest first. Kinds used: `power.external, power.battery, power.low, thermal.limit, firmware.undervoltage, firmware.throttled, firmware.capped,
usb.added, usb.removed, boot, service.down, service.up, action, mark, charge.milestone, charge.full`.

## GET /v1/capabilities

```json
{"version":"1.0.0","schema":1,"staleAfterS":12,
 "actions":[{"id":"identify","label":"Identify","level":"control","risk":"harmless","targets":[],"params":{},"enabled":true,"why":null,"caution":null,"effect":"Ripples on the Pi's screen and blinks its light for 6 seconds"}]}
```
`enabled` false always comes with a `why`. `caution` is a sentence about something this action would spoil right now, for example a timed charge run
that is still being recorded. It does not block the action, the app shows it before asking for confirmation.

A system without a desktop does not offer `glance` or `meter`, and `identify` only blinks the light there.

| Action | Level | Target | Params | What the receipt proves |
|---|---|---|---|---|
| `identify` | control | none | | the light was driven and put back, or the overlay ran |
| `refresh` | control | none | | gauge, firmware and inventory were read again |
| `mark` | control | none | `note` up to 80 characters | the event id |
| `meter` | control | `on` or `off` | | the desktop meter's state afterwards |
| `glance` | control | none | | a picture of the desktop, fetched from `GET /v1/glance/<receipt id>` for 60 seconds |
| `restart` | control | a service id where `restartable` is true | | the service's state and new start time |
| `reboot` | critical | the node id | | accepted, then a different `bootId` is the proof |
| `shutdown` | critical | the node id | | accepted, silence is all the app can observe |

## POST /v1/actions

```json
{"id":"<uuid made by the phone>","action":"identify","target":null,"params":{},"bootId":"<from the snapshot on screen>","issuedAt":1766629999.1,"signature":"<base64 DER ECDSA>"}
```
The signature is ECDSA over SHA-256 of this exact text, UTF-8, lines joined with `\n` and no final newline
```
pi5-companion/1
<clientId>
<id, lower case>
<action>
<target or empty>
<params as canonical JSON, sorted keys, no spaces, non ASCII kept as is, or {} >
<bootId>
<issuedAt with exactly 3 decimals>
```
The Pi refuses a wrong `bootId`, an `issuedAt` more than 30 seconds away from its clock, and any `target` outside its own list. Sending the same `id`
again returns the first receipt and never runs anything twice, also after a restart of the service. `reboot` and `shutdown` wait 3 seconds before acting.

Answer 202 (also `GET /v1/actions/<id>` and the `receipt` event)
```json
{"id":"…","action":"identify","target":null,"state":"running","acceptedAt":1766629999.2,"finishedAt":null,"message":"Blinking","proof":{}}
```
`state` goes `running` then `done` or `failed`, or `unknown` when the Pi stopped before it could say. The first answer can already be `unknown`.
`reboot` and `shutdown` stay `running` until a new `bootId` appears and fail after 2 minutes.

## Behaviour worth knowing

* `POST /v1/actions` needs the token as well as the signature.
* HTTP/1.0, one request per connection. Oversized headers get 413, more than 32 connections get 503, and so does a request before the phone list is ready.
* Events stored before the clock was set are moved to the right time once it is.
* A damaged phone list stops the helper. It is never replaced by an empty one.
