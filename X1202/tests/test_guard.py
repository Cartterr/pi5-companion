"""Simulated power events. Stub every OS action, including shutdown."""

import contextlib
import io
import unittest
from unittest.mock import patch
import power


class TestGuard(unittest.TestCase):
    def test_resets(self):
        self.assertEqual(power.next_low_count(4, "battery", 3.29), 5)
        for supply, v in (
            ("external", 3.1),
            ("unknown", 3.1),
            ("battery", 3.3),
            ("battery", 0),
            ("battery", None),
            ("battery", 3.98),
        ):
            self.assertEqual(power.next_low_count(5, supply, v), 0)

    def simulate(self, armed, levels):
        with (
            patch.object(power, "execute", return_value="6: ip pu | lo"),
            patch.object(power, "battery", side_effect=levels),
            patch.object(power.time, "sleep"),
            patch.object(power.subprocess, "run") as run,
            contextlib.redirect_stdout(io.StringIO()),
        ):
            try:
                power.guard(armed)
            except StopIteration:
                pass
            return run

    def test_armed(self):
        low = {"battery_v": 3.2}
        self.simulate(True, [low] * 5).assert_not_called()
        self.simulate(True, [low] * 6).assert_called_once_with(
            ["/usr/bin/systemctl", "poweroff"], check=True, timeout=15
        )

    def test_bad_data(self):
        low = {"battery_v": 3.2}
        self.simulate(
            True, [low] * 5 + [OSError("I2C")] + [low] * 5
        ).assert_not_called()

    def test_dry_run(self):
        self.simulate(False, [{"battery_v": 3.15}] * 12).assert_not_called()
