import csv
import os
import unittest

import pi  # noqa: F401, it puts ../lib on the path
from cells import Cells, at

FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "cells.csv")


def run(name, cells):
    """What the real pack did: seconds, volts, watts of the power chip, and the percentage after each reading."""
    with open(FILE, encoding="utf-8") as f:
        rows = [(float(r["s"]), float(r["volts"]), float(r["watts"]) if r["watts"] else None) for r in csv.DictReader(f) if r["run"] == name]
    supply = "battery" if name == "discharge" else "external"
    return [(s, v, cells.follow(s, v, supply, w)) for s, v, w in rows]


class Pack(unittest.TestCase):
    def test_curve(self):
        self.assertEqual((at(3.0), at(3.279), at(4.089), at(4.3)), (0, 0, 100, 100))
        steps = [at(3.2 + i / 1000) for i in range(1000)]
        self.assertEqual(steps, sorted(steps))

    def test_the_night_on_the_cells(self):
        """9.3 hours at a steady load. The gauge promised between 10 and 41 hours, this has to agree with itself from the third hour on."""
        for start, late in ((100, 1.4), (85, 5)):  # 85: the count begins 15 points wrong
            cells = Cells(start)
            cells.last, cells.supply = -120, "battery"  # so that the first voltage is not taken for the whole truth
            o = run("discharge", cells)
            ends = []
            for hour in range(3, 10):
                part = [(s, p) for s, _, p in o if (hour - 1) * 3600 <= s <= hour * 3600]
                (a, p), (b, q) = part[0], part[-1]
                self.assertLess(q, p)
                ends.append((b + q * (b - a) / (p - q)) / 3600)
            self.assertLess(max(ends) - min(ends), late, ends)
            self.assertAlmostEqual(o[-1][2], 32.5, delta=1.5)

    def test_the_first_charge(self):
        o = run("charge", Cells())
        percent = [p for *_, p in o]
        self.assertEqual((percent[0], percent[-1]), (0, 100))
        self.assertTrue(all(b >= a - 0.1 for a, b in zip(percent, percent[1:])))  # it never falls while it charges
        steady = [(s, p) for s, v, p in o if 3600 < s and v < 4.14]
        self.assertAlmostEqual((steady[-1][1] - steady[0][1]) / (steady[-1][0] - steady[0][0]) * 3600, 26, delta=2)  # the charger gives the same current all the way
        self.assertLess(next(p for s, v, p in o if v >= 4.16), 80)  # high voltage is not full

    def test_a_start_in_the_dark(self):
        self.assertAlmostEqual(Cells(90).follow(0, 3.6425, "battery", 2), 32, delta=2)  # the other system emptied it meanwhile
        self.assertLess(Cells(90).follow(0, 3.80, "external", 2), 55)
        self.assertEqual(Cells(97).follow(0, 4.14, "external", 2), 97)
        self.assertEqual(Cells(40).follow(0, 3.7, None, 2), 40)
        self.assertIsNone(Cells().follow(0, 3.7, None, 2))
        self.assertEqual(Cells(40).follow(0, 3.29, "battery", None) < 1, True)

    def test_full_and_resting_stays_full(self):
        cells = Cells(80)
        o = [cells.follow(t, 4.143 - t * 1e-7, "external", 2.8) for t in range(0, 36000, 10)]
        self.assertEqual((o[0], o[100], o[-1]), (80, 100, 100))


if __name__ == "__main__":
    unittest.main()
