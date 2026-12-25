# Service hardening, measured

Research done on 24 December 2026 in a throwaway Debian 13 machine, before the service was deployed. Read it before changing `Server/`.

Evidence labels:
- **[M]** measured in my tests.
- **[S]** read in source or docs.
- **[E]** estimated.
- **[U]** untested.

**Test rig:** a throwaway Debian 13 arm64 VM on an Apple M4, now deleted. It ran kernel 6.12.122, systemd 257.13, Python 3.13.5-2+deb13u5 and python3-cryptography 43.0.0-3+deb13u1. Requests went through the real Serve code of tailscale v1.106.7 (TLS, h2, reverse proxy) over loopback TCP with simulated tailnet source IPs.

**Not tested:** a real tailnet, the Pi, real i2c/vcio/hwmon, an iPhone.

## (a) One extra listener on 8446

```bash
F='.TCP=((.TCP//{})|del(.["8446"])) | .Web=((.Web//{})|with_entries(select(.key|endswith(":8446")|not)))'
tailscale serve status --json > /tmp/serve-before.json          # read only, no root
jq -e '.TCP["8446"]' /tmp/serve-before.json && echo "8446 IN USE, STOP"
sudo tailscale serve --bg --https=8446 unix:/run/pi5-web.sock   # or http://127.0.0.1:PORT
tailscale serve status --json | jq '{TCP:.TCP["8446"], Web:((.Web//{})|with_entries(select(.key|endswith(":8446"))))}'
diff <(jq -S "$F" /tmp/serve-before.json) <(tailscale serve status --json | jq -S "$F") && echo others untouched
sudo tailscale serve --yes --https=8446 off                     # removes only 8446
```

I ran the real v2 CLI code against a fake LocalAPI holding 443 and 8443, and tested the jq filters on that JSON.

- **Added JSON [M]:** `"TCP":{"8446":{"HTTPS":true}}` and `"Web":{"<fqdn>:8446":{"Handlers":{"/":{"Proxy":"unix:/run/pi5-web.sock"}}}}`. After `off`, the config was byte identical to the start.
- **Silent overwrite [M]:** `--https=8443` on a used port replaced its `/` handler with no warning, so check first.
- **`off` details [M]:** it removes every mount on that port. If the port is absent it fails with `handler does not exist`.
- **Relative paths [M]:** the CLI accepts `unix:run/x.sock`. Always use an absolute path.
- **Never use:** `tailscale serve reset` or `serve set-raw`; both replace the whole config. `clear`, `drain`, `advertise`, `get-config` and `set-config` are for Tailscale Services only [S].
- **Concurrent edits [S]:** the CLI writes with an ETag, so a race fails instead of clobbering. Unchanged ports keep their listeners and connections.
- **Reboot [S]:** `--bg` persists. It is stored per login profile in `/var/lib/tailscale/tailscaled.state`. Without `--bg` it lives only as long as the command.
- **Funnel [S]:** only 443, 8443 and 10000 can be funnelled, and `serve` never enables Funnel. Tailnet grants must allow port 8446.
- **Certificate [S/M]:** it is per DNS name, so the existing one is reused. Clients must use the FQDN; connecting by IP failed the TLS handshake [M].

**Proxy timeouts [S]**
- The front `http.Server` sets no read, header, write or idle timeout. A never-finished header block was still open after 104 s and never reached the backend [M].
- Backend transport: IdleConnTimeout 90 s, 2 idle connections per host, no response header timeout.
- A hung backend therefore hangs the phone, so set client timeouts.

**SSE through Serve**
- Go flushes immediately for `Content-Type: text/event-stream` or unknown length (`reverseproxy.go` `flushInterval`, go1.27.4) [S].
- Added delay was 0.7 to 0.8 ms on h2 and 0.3 to 1.2 ms on HTTP/1.1 [M].
- Streams silent for 900 s survived on both h2 and HTTP/1.1 [M].

**Maximum idle time**
- Serve has none. Netstack keepalive starts after 2 h, then 9 probes at 75 s [S].
- To shorten it, set `TS_NETSTACK_KEEPALIVE_IDLE=60s` and `TS_NETSTACK_KEEPALIVE_INTERVAL=15s` in `/etc/default/tailscaled` (v1.98.0+). This needs a tailscaled restart [S].
- The real limit is iOS: `timeoutIntervalForRequest` defaults to 60 s without new data, and `timeoutIntervalForResource` to 7 days [S]. Send a heartbeat every 15 s.
- A vanished phone with data in flight is dropped after about 15 min [E: 15 retries, RTO 200 ms to 120 s]. Cap streams per device, newest wins.

## (b) Identity headers

Serve deletes incoming `Tailscale-User-Login`, `-User-Name`, `-User-Profile-Pic`, `Tailscale-Funnel-Request`, `Tailscale-Headers-Info` and `Tailscale-App-Capabilities`, then sets its own. Underscore variants are stripped only since v1.106.0 [S].

| Source [M] | Login header |
|---|---|
| User-owned peer, sending forged headers | real owner login; forged values gone |
| Tagged peer | none |
| Non-tailnet IP | none |
| **The Pi's own Tailscale IP** | **the Pi owner's login** |
| The Pi's own IP, Pi tagged | none |

- `X-Forwarded-For` is overwritten with the source Tailscale IP; `X-Forwarded-Proto` is `https`. With a unix target, `Host` is `localhost` [M].
- Funnel requests get `Tailscale-Funnel-Request: ?1` and no identity [S].
- **Loopback TCP target:** any local uid can connect directly and forge every header.
- **Unix socket 0600 root:** another uid was refused [M]. A local process can still go through `https://<pi fqdn>:8446` and arrive as the owner. Reject the Pi's own IPs in `X-Forwarded-For` (or tag the Pi), and require the phone's signature for actions.
- **Unix target support [S]:**
  - Introduced for `--https`/`--http` in v1.94.0 (commit f4d34f38, issue #9771), and for `--tcp` in v1.102.0.
  - Setting it needs uid 0; an `--operator` user is refused. While a `unix:` handler exists, the operator cannot change any Serve config.
  - The socket need not exist yet. A missing socket gives 502 [M].
- **Minimum version:** 1.104.4, which fixes TS-2026-005, -008, -016 and -017. Stable was 1.106.6 when checked [S].
- tailscaled runs as root with no sandbox, so root:root 0600 works [S]. Also check `SO_PEERCRED` uid 0.

## (c) systemd units

All passed `systemd-analyze verify`, and all came up after a cold boot [M]. Exposure scores: web 0.4, sampler 0.6, helper 0.9.

**Shared block, paste into all three `[Service]` sections**
```ini
CapabilityBoundingSet=
AmbientCapabilities=
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateNetwork=yes
PrivateIPC=yes
ProtectProc=invisible
ProtectClock=yes
ProtectControlGroups=yes
ProtectHostname=yes
ProtectKernelLogs=yes
ProtectKernelModules=yes
ProtectKernelTunables=yes
RestrictAddressFamilies=AF_UNIX
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallFilter=~@privileged @resources
SystemCallErrorNumber=EPERM
```

**/etc/sysusers.d/pi5-companion.conf**
```
u! pi5-web     - "Pi 5 companion web"
u! pi5-sampler - "Pi 5 companion sampler"
```

**pi5-web.socket**
```ini
[Socket]
ListenStream=/run/pi5-web.sock
SocketUser=root
SocketGroup=root
SocketMode=0600
Backlog=64
RemoveOnStop=yes
[Install]
WantedBy=sockets.target
```

**pi5-web.service**
```ini
[Unit]
Requires=pi5-web.socket
After=pi5-web.socket
[Service]
ExecStart=/usr/bin/python3 -I -B /usr/local/lib/pi5-companion/web.py
EnvironmentFile=/etc/pi5-companion/web.env
User=pi5-web
StateDirectory=pi5-web
StateDirectoryMode=0700
UMask=0077
Restart=on-failure
RestartSec=2
TimeoutStopSec=5
TasksMax=64
LimitNOFILE=256
PrivateDevices=yes
PrivateUsers=yes
ProcSubset=pid
RemoveIPC=yes
# + shared block
[Install]
WantedBy=multi-user.target
```

**pi5-sampler.service**
```ini
[Unit]
Wants=modprobe@i2c_dev.service
After=modprobe@i2c_dev.service
[Service]
Type=notify
WatchdogSec=60
ExecStart=/usr/bin/python3 -I -B /usr/local/lib/pi5-companion/sampler.py
User=pi5-sampler
SupplementaryGroups=i2c gpio video
RuntimeDirectory=pi5-sampler
RuntimeDirectoryMode=0755
UMask=0022
Restart=on-failure
RestartSec=5
TasksMax=16
LimitNOFILE=64
DevicePolicy=closed
DeviceAllow=char-i2c rw
DeviceAllow=char-gpiochip rw
DeviceAllow=/dev/vcio_gencmd rw
PrivateUsers=yes
RemoveIPC=yes
# + shared block. No PrivateDevices, no ProcSubset=pid (it needs /proc/stat, /proc/meminfo)
[Install]
WantedBy=multi-user.target
```

**pi5-helper.socket**
```ini
[Socket]
ListenStream=/run/pi5-helper.sock
SocketUser=root
SocketGroup=pi5-web
SocketMode=0660
Accept=yes
MaxConnections=1
RemoveOnStop=yes
[Install]
WantedBy=sockets.target
```

**pi5-helper@.service** (root, one short process per connection)
```ini
[Unit]
CollectMode=inactive-or-failed
[Service]
ExecStart=/usr/bin/python3 -I -B /usr/local/lib/pi5-companion/helper.py
StandardInput=socket
StandardOutput=socket
StandardError=journal
RuntimeDirectory=pi5-helper
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes
UMask=0077
RuntimeMaxSec=15
TasksMax=8
LimitNOFILE=64
ReadWritePaths=-/sys/class/leds/ACT/trigger
PrivateDevices=yes
ProcSubset=pid
# + shared block
```

**Helper results [M]**
- With zero capabilities, `systemctl --no-wall reboot` and `poweroff` really rebooted and powered off the VM. The reply arrived first (94 ms and 69 ms).
- The LED trigger write worked through a real LED class device. Bad signature, wrong action, replay and garbage were all refused.
- The tested helper issues a single-use 60 s nonce and verifies a signature over `pi5-companion/1\n<action>\n<nonce>`. Only one nonce is outstanding, so a second phone's challenge invalidates the first.

**No-root alternative:** a polkit rule for `org.freedesktop.login1.reboot|power-off` (and `-multiple-sessions`). `CanReboot` went from `challenge` to `yes` for a sandboxed unprivileged user [M]. It lets a compromised web process reboot without a signature unless given its own user.

**Pitfalls [M]**
- **PrivateDevices=yes + DeviceAllow:** the node is missing (ENOENT). Adding `BindPaths=/dev/i2c-1` fixes it. BindPaths without DeviceAllow gives EPERM.
- **DeviceAllow with a path missing at start:** the unit starts, then the node is EPERM forever. `char-i2c` covers nodes created later if the module is loaded. An unknown class name is silently ignored.
- **Missing group in SupplementaryGroups:** the unit fails with `216/GROUP`.
- **ProtectHome=yes:** `/home`, `/root` and `/run/user` give EACCES, so no venv in a home folder and no sockets in `/run/user`.
- **PrivateNetwork=yes:** `/sys/class/net` and `/proc/net/dev` show only `lo`; hwmon stays visible. `BindReadOnlyPaths=/sys` restores `/sys/class/net`.
- **ProtectKernelTunables=yes:** the LED write fails with EROFS unless listed in ReadWritePaths. The `/sys/class/leds/...` symlink path works.
- **RuntimeDirectory** is wiped on stop, so the web process must tolerate a missing snapshot. Without `RuntimeDirectoryPreserve=yes` the helper loses its nonce between connections.
- **Crash loop with RestartSec=2:** it never hits the start limit (25 restarts seen). Requests hang instead of returning 502, and recover once the code is fixed.
- **MemoryDenyWriteExecute** did not break ctypes callbacks, sqlite3 or cryptography.

**Raspberry Pi OS trixie specifics [S]**
- `/dev/vcio` accepts every firmware tag, including OTP writes, and is root only since raspberrypi-sys-mods 1:20260612.
- Kernel rpi-6.18.y adds `/dev/vcio_gencmd` (group `video`), enough for `vcgencmd`. rpi-6.12.y has only `/dev/vcio`.
- vcio nodes are misc devices, so do not use `char-misc`.
- Prefer `/dev/gpiochip0`. `gpiomem0` exposes raw registers for all pins; its class would be `char-gpiomem0` [U].
- Default bootargs contain `cgroup_disable=memory`, so `MemoryMax=` does nothing. TasksMax works.
- ACT LED default trigger is `mmc0`; `timer` and `heartbeat` are built in.

**Check on the Pi first:** `uname -r; tailscale version; ls -l /dev/vcio* /dev/i2c-1 /dev/gpiochip0 /dev/gpiomem*; ls /sys/class/leds; dpkg -l polkitd raspberrypi-sys-mods; cat /proc/cmdline`

## (d) http.server pitfalls

- **Keep `protocol_version = "HTTP/1.0"` (the default).** With HTTP/1.1, a tagged peer with no identity sent a body containing a second request with a forged login. The server replied 413 without reading the body, then executed the forged `/reboot` as the owner [M]. With HTTP/1.0 this did not happen.
- **HTTP/1.0 cost is small:** 500 GETs on one h2 connection had a median of 0.23 ms and p99 of 1.41 ms (M4, not Pi) [M].
- **Unix sockets:**
  - `HTTPServer.server_bind` runs `getfqdn` on the path; bind took 3.5 s. Use the systemd socket and skip bind.
  - The client address is `''`, so logging raises IndexError and the reply is lost. Override `get_request` [M].
- **Limits built in:** 65536 byte lines, 100 headers, no body limit, `timeout = None`, backlog 5 [M].
- **Body rules:** require exactly one all-digit Content-Length, cap it, and refuse Transfer-Encoding (411). `-1` would read until EOF.
- **Slow bodies:** `timeout` is per `recv()`, so use a total deadline. With 60 slow connections, threads peaked at 33 (cap 32 plus main) and were all released by 6 s. While the cap was full an honest GET got 502 [M]. Authorize before reading the body so only the owner can hold a slot.
- **SSE:** one thread and one fd per stream, about 24 kB RSS each. Use a semaphore (the fifth stream got 503). `poll(POLLRDHUP)` noticed a closed client in 13 ms [M].
- **Shutdown:** calling `shutdown()` in a signal handler on the serving thread deadlocks [M]. From another thread, stop took 0.53 s with 3 streams open and clients saw a clean end.
- **`hmac.compare_digest`** raises TypeError on non-ASCII `str`; compare bytes. Headers decode as latin-1. Use `get_all` to catch duplicates [M].
- **Leave TLS to Serve.** Debian's 3.13.5 still lists CVE-2026-19445 (ssl `sni_callback`) as unfixed, no DSA [S].

```python
class Server(ThreadingHTTPServer):                 # daemon_threads is already True
    address_family = socket.AF_UNIX
    def get_request(self):
        conn, _ = self.socket.accept(); return conn, ("unix", 0)
    def verify_request(self, conn, _):
        return struct.unpack("3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[1] == 0

srv = Server("unused", Handler, bind_and_activate=False)
srv.socket.close(); srv.socket = socket.socket(fileno=3)       # from the .socket unit
def stop(*_): stopping.set(); threading.Thread(target=srv.shutdown).start()
signal.signal(signal.SIGTERM, stop); srv.serve_forever()

# total body deadline, inside the handler
try:
    while len(got) < want:
        self.connection.settimeout(max(end - time.monotonic(), 0.001))
        chunk = self.rfile.read1(want - len(got))
        if not chunk: raise Reject(400)
        got += chunk
except TimeoutError: raise Reject(408) from None
finally: self.connection.settimeout(self.timeout)
```

## (e) CryptoKit P-256 to Python

Tested on this PC (Python 3.12.10, cryptography 43.0.0) and in Debian 13 (3.13.5, 43.0.0-3+deb13u1). Input was 40 signatures from a real Secure Enclave (Mac M4, not an iPhone) plus 600 software-key signatures. All verified in both encodings [M].

```python
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
from cryptography.hazmat.primitives.hashes import SHA256

def load_x963(point: bytes) -> ec.EllipticCurvePublicKey:      # publicKey.x963Representation
    if len(point) != 65 or point[0] != 4:
        raise ValueError("expected a 65 byte uncompressed P-256 point")
    return ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), point)

def verify_raw(key: ec.EllipticCurvePublicKey, sig: bytes, message: bytes) -> bool:  # signature.rawRepresentation
    if len(sig) != 64:
        return False
    der = encode_dss_signature(int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big"))
    try:
        key.verify(der, message, ec.ECDSA(SHA256()))
        return True
    except InvalidSignature:
        return False
```

- `rawRepresentation` is 64 bytes, r then s, big endian. `derRepresentation` was 70 to 72 bytes and goes straight into `key.verify`. Re-encoding raw gave identical DER [M].
- Raw bytes passed straight to `verify()` fail as `InvalidSignature`, not as a format error [M].
- `signature(for: Data)` hashes with SHA-256. Pass the message, not a digest, or use `Prehashed(SHA256())` [M].
- `publicKey.derRepresentation` loads with `load_der_public_key`; the compressed form also loads [M].
- Off-curve and zero points raise ValueError [M].
- Signatures are malleable: (r, n−s) also verifies. 24 of 40 Enclave signatures had high s, so do not enforce low s. Use a server nonce for replay protection, never the signature bytes [M].
- Verify cost: 68 µs on the PC, 36 µs on the M4 VM [M].

## Sources

- https://tailscale.com/docs/reference/tailscale-cli/serve
- https://tailscale.com/docs/features/tailscale-serve
- https://tailscale.com/docs/features/tailscale-funnel
- https://tailscale.com/changelog
- https://tailscale.com/security-bulletins
- https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/ipnlocal/serve.go (L674 server, L993 proxy, L1094 to 1112 transport, L1169 identity)
- https://github.com/tailscale/tailscale/blob/v1.106.7/cmd/tailscale/cli/serve_v2.go
- https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/localapi/serve.go
- https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/ipnserver/actor.go
- https://github.com/tailscale/tailscale/blob/v1.106.7/wgengine/netstack/netstack.go
- https://www.freedesktop.org/software/systemd/man/257/systemd.exec.html
- https://www.freedesktop.org/software/systemd/man/257/systemd.resource-control.html
- https://github.com/RPi-Distro/raspberrypi-sys-mods/tree/pios/trixie/usr/lib/udev/rules.d
- https://github.com/raspberrypi/linux/blob/rpi-6.18.y/drivers/char/broadcom/vcio.c
- https://github.com/raspberrypi/linux/blob/rpi-6.18.y/drivers/char/raspberrypi-gpiomem.c
- https://github.com/raspberrypi/linux/blob/rpi-6.18.y/arch/arm64/boot/dts/broadcom/bcm2712-rpi.dtsi
- https://developer.apple.com/documentation/cryptokit/p256/signing/ecdsasignature
- https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforrequest
- https://security-tracker.debian.org/tracker/CVE-2026-19445
