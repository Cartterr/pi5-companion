"""Synthetic Pi data only. These tests never power down or exercise a real Pi."""

import contextlib
import io
import unittest
from unittest.mock import MagicMock, Mock, patch
import power

GOOD = dict(
    pi_v=5.06,
    flags=0,
    cpu_c=43,
    cpu_mhz=1500,
    source="external",
    battery_v=3.89,
    gauge_pct=67,
)


class TestReadings(unittest.TestCase):
    def test_adc(self):
        self.assertAlmostEqual(
            power.read_rail("   EXT5V_V volt(24)=5.06788000V"), 5.06788
        )
        with self.assertRaises(ValueError):
            power.read_rail("   CORE_V volt(1)=0.8V")

    def test_supply_direction(self):
        self.assertEqual(power.source(" 6: ip pu | hi // GPIO6 = input"), "external")
        self.assertEqual(power.source(" 6: ip pn | lo // GPIO6 = input"), "battery")
        for line in ("6: op pn | hi", "16: ip pn | hi", "6: a0 pn | hi", ""):
            with self.assertRaises(ValueError):
                power.source(line)

    def test_gauge(self):
        bus = Mock()
        bus.read_i2c_block_data.side_effect = [[0xC8, 0], [0x42, 0x80]]
        self.assertEqual(power.read_gauge(bus), dict(battery_v=4.0, gauge_pct=66.5))
        self.assertEqual(
            [c.args for c in bus.read_i2c_block_data.call_args_list],
            [(0x36, 2, 2), (0x36, 4, 2)],
        )

    def test_broken_gauge(self):
        for bad in ([], [0], [0, 0], [255, 255]):
            bus = Mock()
            bus.read_i2c_block_data.side_effect = [bad, [0, 0]]
            with self.assertRaises(ValueError):
                power.read_gauge(bus)

    def test_history(self):
        self.assertEqual(
            power.decode_flags(0x50001),
            ["undervoltage now", "undervoltage since boot", "throttled since boot"],
        )
        self.assertEqual(power.decode_flags(0), [])

    def test_stop(self):
        self.assertIsNone(power.stop_reason(GOOD))
        self.assertIsNone(power.stop_reason(dict(GOOD, source="battery")))
        self.assertIsNone(power.stop_reason(dict(GOOD, cpu_c=69, fan_rpm=2100)))
        for change in (
            dict(pi_v=4.8),
            dict(pi_v=5.3),
            dict(cpu_c=75, fan_rpm=2000),
            dict(cpu_c=67),
            dict(flags=1),
            dict(flags=0x10000),
            dict(source="unknown"),
            dict(source="battery", gauge_pct=10),
            dict(source="battery", battery_v=3.31),
            dict(source="external", battery_v=3.29),
            dict(errors=["bad read"]),
        ):
            self.assertIsNotNone(power.stop_reason(dict(GOOD, **change)), change)
        self.assertIsNotNone(power.stop_reason(GOOD, "battery"))

    def test_source_change_and_charge(self):
        charging = dict(GOOD, battery_v=3.40, gauge_pct=3)
        self.assertIsNone(power.stop_reason(charging, "external"))
        self.assertIsNotNone(
            power.stop_reason(dict(charging, source="battery"), "external")
        )
        self.assertIsNotNone(
            power.stop_reason(dict(charging, source="battery"), "battery")
        )

    def test_unused_pin_becomes_input_only(self):
        gpio = MagicMock()
        chip = gpio.Chip.return_value.__enter__.return_value
        chip.get_info.return_value.label = "pinctrl-rp1"
        line = chip.get_line_info.return_value
        line.name = "GPIO6"
        line.used = False
        gpio.request_lines.return_value.__enter__.return_value.get_value.return_value = gpio.line.Value.ACTIVE
        with (
            patch.dict("sys.modules", {"gpiod": gpio}),
            patch.object(
                power, "execute", return_value=" 6: no pu | -- // GPIO6 = none"
            ),
            patch.object(power.time, "sleep"),
        ):
            self.assertEqual(power.read_source(), "external")
            gpio.LineSettings.assert_called_once_with(
                direction=gpio.line.Direction.INPUT
            )
            self.assertEqual(list(gpio.request_lines.call_args.kwargs["config"]), [6])
            line.used = True
            with self.assertRaises(ValueError):
                power.read_source()

    def test_load_blocked_before_start(self):
        with (
            patch.object(power, "sample", return_value=dict(GOOD, flags=1)),
            patch.object(power.subprocess, "Popen") as popen,
            contextlib.redirect_stdout(io.StringIO()),
        ):
            self.assertEqual(power.check(True), 2)
            popen.assert_not_called()

    def test_workers_reaped_on_error(self):
        with patch.object(power.subprocess, "Popen") as popen:
            popen.return_value.poll.return_value = None
            with self.assertRaises(OSError):
                with power.workers(2, 10):
                    raise OSError("link down")
            self.assertEqual(popen.return_value.terminate.call_count, 2)
            self.assertEqual(popen.return_value.wait.call_count, 2)


if __name__ == "__main__":
    unittest.main()
