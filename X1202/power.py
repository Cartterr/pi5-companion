"""Pi 5 / Geekworm X1202. All electrical interfaces are read-only."""

import contextlib
import datetime as dt
import json
import re
import subprocess
import sys
import time
from pathlib import Path

FLAGS = {1: "undervoltage", 2: "clock capped", 4: "throttled", 8: "temperature limit"}
FREQ = Path("/sys/devices/system/cpu/cpufreq/policy0")


def execute(*command):
    return subprocess.check_output(
        command, text=True, stderr=subprocess.STDOUT, timeout=3
    ).strip()


def decode_flags(mask):
    return [
        f"{name} {when}"
        for shift, when in ((0, "now"), (16, "since boot"))
        for bit, name in FLAGS.items()
        if mask & (bit << shift)
    ]


def read_rail(text):
    match = re.search(r"\bEXT5V_V\s+volt\(\d+\)\s*=\s*(\d+(?:\.\d+)?)V\b", text)
    if not match:
        raise ValueError(f"No EXT5V_V reading in {text!r}")
    return float(match[1])


def source(text):
    match = re.search(r"^\s*6:\s+ip\b[^|]*\|\s*(hi|lo)\b", text, re.M)
    if not match:
        raise ValueError(f"GPIO6 isn't a readable input: {text!r}")
    return "external" if match[1] == "hi" else "battery"


def read_source():
    # After a cold boot the RP1 may leave the input buffer disabled ("no").
    # Request only a free GPIO6 on the Pi 5 header as input, without a bias override.
    text = execute("pinctrl", "get", "6")
    if re.search(r"^\s*6:\s+no\b", text, re.M):
        import gpiod

        if not hasattr(gpiod, "request_lines"):
            raise ValueError("GPIO6 needs an input request using libgpiod v2")
        chip_path = "/dev/gpiochip0"
        with gpiod.Chip(chip_path) as chip:
            line = chip.get_line_info(6)
            if (
                chip.get_info().label != "pinctrl-rp1"
                or line.name != "GPIO6"
                or line.used
            ):
                raise ValueError("Expected free GPIO6 on RP1")
        settings = gpiod.LineSettings(direction=gpiod.line.Direction.INPUT)
        with gpiod.request_lines(
            chip_path, consumer="x1202-read", config={6: settings}
        ) as req:
            time.sleep(0.05)
            level = req.get_value(6)
            return "external" if level == gpiod.line.Value.ACTIVE else "battery"
    return source(text)


def read_gauge(bus):
    def value(reg):
        data = bus.read_i2c_block_data(0x36, reg, 2)
        if len(data) != 2:
            raise ValueError("Incomplete I2C response")
        return int.from_bytes(bytes(data), "big")

    volts, pct = value(2) * 0.00125 / 16, value(4) / 256
    if not 2.0 <= volts <= 4.35 or not 0 <= pct <= 110:
        raise ValueError(f"Check gauge. Implausible reading {volts:.3f} V, {pct:.1f}%")
    return {"battery_v": round(volts, 5), "gauge_pct": round(pct, 2)}


def battery():
    import smbus2

    with smbus2.SMBus(1) as bus:
        return read_gauge(bus)


def sample():
    data = {"time": dt.datetime.now().astimezone().isoformat(timespec="milliseconds")}
    errors = []

    def collect(name, read):
        try:
            result = read()
            if name == "gauge":
                data.update(result)
            else:
                data[name] = result
        except (ImportError, OSError, ValueError, subprocess.SubprocessError) as exc:
            errors.append(f"{name}: {exc}")

    collect("pi_v", lambda: read_rail(execute("vcgencmd", "pmic_read_adc", "EXT5V_V")))
    collect(
        "flags",
        lambda: int(
            execute("vcgencmd", "get_throttled").removeprefix("throttled="), 16
        ),
    )
    if "flags" in data:
        data["events"] = decode_flags(data["flags"])
        data["flags_hex"] = hex(data["flags"])
    collect(
        "cpu_c",
        lambda: int(Path("/sys/class/thermal/thermal_zone0/temp").read_text()) / 1000,
    )
    collect("cpu_mhz", lambda: int((FREQ / "scaling_cur_freq").read_text()) / 1000)
    collect("limit_mhz", lambda: int((FREQ / "scaling_max_freq").read_text()) / 1000)
    collect("source", read_source)
    collect("gauge", battery)
    for fan in sorted(Path("/sys/class/hwmon").glob("hwmon*/fan1_input")):
        collect("fan_rpm", lambda f=fan: int(f.read_text()))
        break
    if errors:
        data["errors"] = errors
    return data


def stop_reason(data, initial_source=None):
    if data.get("errors") or any(
        k not in data
        for k in ("pi_v", "flags", "cpu_c", "source", "battery_v", "gauge_pct")
    ):
        return "Sensor data incomplete"
    if data["flags"]:
        return "Firmware flags require review before testing"
    if not 4.85 <= data["pi_v"] <= 5.25:
        return "5 V rail outside the conservative test window"
    if not 0 < data["cpu_c"] < 75:
        return "Temperature outside the test window"
    if data["cpu_c"] >= 65 and not data.get("fan_rpm", 0):
        return "Fan rotation unconfirmed at 65 C"
    if data["source"] not in ("external", "battery") or (
        initial_source and initial_source != data["source"]
    ):
        return "Power source unclear or changed"
    if not 3.30 <= data["battery_v"] <= 4.25:
        return "Battery voltage outside test limits"
    if data["source"] == "battery" and (
        data["battery_v"] < 3.50 or data["gauge_pct"] < 20
    ):
        return "Recharge before applying load on battery"
    return None


@contextlib.contextmanager
def workers(count, duration):
    # CPU arithmetic only. Every child has an independent timeout if SSH drops.
    code = (
        "import time\nend=time.monotonic()+"
        + str(duration + 1)
        + "\nx=1\nwhile time.monotonic()<end:\n x=(x*31+7)%100003"
    )
    children = []
    try:
        for _ in range(count):
            children.append(
                subprocess.Popen(
                    ["nice", "-n", "10", sys.executable, "-I", "-c", code],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                )
            )
        yield children
    finally:
        for child in children:
            if child.poll() is None:
                child.terminate()
            child.wait(timeout=3)


def check(load):
    samples = []
    initial = None
    for n, seconds in [(0, 3), (1, 5), (2, 6), (4, 10), (0, 3)] if load else [(0, 3)]:
        with workers(n, seconds) as children:
            end = time.monotonic() + seconds
            while True:
                start = time.monotonic()
                data = sample()
                data["workers"] = n
                print(json.dumps(data), flush=True)
                samples.append(data)
                reason = stop_reason(data, initial)
                if (
                    not reason
                    and initial == "external"
                    and data["battery_v"] < samples[0]["battery_v"] - 0.05
                ):
                    reason = "Battery voltage falling during external power test"
                if load and (reason or any(c.poll() is not None for c in children)):
                    print("Test stopped.", reason or "Worker ended early.")
                    return 2
                initial = initial or data.get("source")
                time.sleep(max(0, min(end, start + 1) - time.monotonic()))
                if time.monotonic() >= end:
                    break
    if any(d.get("errors") for d in samples):
        print("Incomplete readings. See errors above.")
        return 2
    print(
        f"Observed {len(samples)} samples. Pi input {min(d['pi_v'] for d in samples):.3f}"
        f" to {max(d['pi_v'] for d in samples):.3f} V. CPU peak {max(d['cpu_c'] for d in samples):.1f} C."
        f" Maximum reported clock {max(d['cpu_mhz'] for d in samples)} MHz."
    )
    for d in samples:
        issue = stop_reason(d, initial)
        if issue:
            print(issue)
            return 2
    return 0


def next_low_count(count, supply, volts):
    # A single dip, unknown state, or missing reading must never cut power.
    if supply == "battery" and volts is not None and 2.0 <= volts < 3.30:
        return count + 1
    return 0


def guard(armed):
    """Supervise a verified X1202. A clean OS halt never toggles charging."""
    count = 0
    previous = None
    while True:
        try:
            supply = read_source()
            reading = battery()
            count = next_low_count(count, supply, reading["battery_v"])
            state = supply if not count else "low"
            if previous != state:
                print(state, reading, "armed" if armed else "dry run", flush=True)
            previous = state
            if count >= 6:  # readings at approximately 0, 2, 4, 6, 8, 10 seconds
                if armed:
                    print(
                        "Sustained low voltage on battery. Requesting clean shutdown.",
                        flush=True,
                    )
                    subprocess.run(
                        ["/usr/bin/systemctl", "poweroff"], check=True, timeout=15
                    )
                    return 0
                print("Dry run. Shutdown criteria reached.", flush=True)
                count = 0
        except (ImportError, OSError, ValueError, subprocess.SubprocessError) as exc:
            count = 0
            if previous != "error":
                print("Monitoring unavailable.", exc, flush=True)
            previous = "error"
        time.sleep(2)


if __name__ == "__main__":
    if sys.argv[1:] in (["guard"], ["guard", "--arm"]):
        sys.exit(guard("--arm" in sys.argv))
    if sys.argv[1:] not in (["status"], ["load"]):
        sys.exit("Choose status or load")
    sys.exit(check(sys.argv[1] == "load"))
