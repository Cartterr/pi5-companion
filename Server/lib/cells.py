"""How full the four EVE 35V cells are, worked out from their voltage. The gauge on the X1202 uses a table for other cells and said 11% with a third left.

The curve is the 0.2C discharge line of EVE's data sheet for the INR18650/35V. A discharge of 9.3 hours on 26 December 2026 followed it within 11 mV.
100 is what the X1202 charges to and 0 is where x1202-power shuts the Pi down, so the number is the share of the energy that can be used, about 44 Wh.
"""

import bisect
import collections

CURVE = ((3.279, 0), (3.369, 3.7), (3.412, 7.5), (3.445, 11.3), (3.49, 15.2), (3.529, 19.1), (3.556, 23), (3.582, 27), (3.608, 31), (3.641, 35), (3.673, 39.1), (3.712, 43.2),
         (3.752, 47.4), (3.784, 51.6), (3.817, 55.8), (3.844, 60.1), (3.876, 64.4), (3.908, 68.7), (3.955, 73.1), (3.999, 77.5), (4.026, 82), (4.037, 86.5), (4.046, 91), (4.059, 95.5), (4.089, 100))
# Measured on this pack. Other cells or another charger need their own.
OHMS, CURVE_AMPS = 0.011, 2.8     # of the four in parallel, and the current the curve was drawn at
BESIDES = 1.1                     # watts the power chip does not see: USB drive, fan and losses
USABLE = 44                       # watt hours from 100 to 0
LIFT = 0.20                       # volts the charger holds the cells above the curve
PER_HOUR = 26                     # percent an hour at the steady 3 A of the charger
TOPPING, TAIL = 4.155, 2880       # above this the current fades, with this time constant in seconds
RESTED, WINDOW = 4.10, 600        # a pack this high that has stopped rising for this long is charged
HOLE = 180                        # seconds without a reading after which only the voltage counts


def at(volts):
    """Percent on the curve."""
    i = min(max(bisect.bisect(CURVE, (volts,)), 1), len(CURVE) - 1)
    (v, p), (w, q) = CURVE[i - 1], CURVE[i]
    return min(100.0, max(0.0, p + (q - p) * (volts - v) / (w - v)))


class Cells:
    """Follows the pack. What goes in and out is counted, and the voltage keeps the count honest."""

    def __init__(self, percent=None):
        self.percent, self.last, self.supply = percent, None, None
        self.seen = collections.deque()  # the voltages of the last ten minutes on the adapter

    def follow(self, now, volts, supply, watts):
        """The percentage after this reading. `supply` is "battery", "external" or None, `watts` is what the power chip adds up or None."""
        gap = None if self.last is None else now - self.last
        fresh = gap is None or not 0 <= gap <= HOLE
        if supply is None:  # nobody knows which way it goes, so it stays where it was
            return self.percent
        if fresh or supply != self.supply:
            self.seen.clear()
        self.last, self.supply = now, supply
        if supply == "battery":
            leaves = (2 if watts is None else watts) + BESIDES
            there = at(volts + OHMS * (leaves / volts - CURVE_AMPS))
            # The curve is almost flat near 4.05 V, where 10 mV are 7 percent, so the voltage gets three hours to be right.
            self.percent = there if fresh or self.percent is None else self.percent - leaves / USABLE * gap / 36 + (there - self.percent) * gap / 10800
            self.percent = min(100.0, max(0.0, self.percent))
            return self.percent
        there = at(volts - LIFT)
        if fresh or self.percent is None:  # it charged unseen: at least what the charger can explain, at most what resting cells would show
            self.percent, gap = min(max(self.percent or 0, there), at(volts)), 0
        # ponytail: a charger much weaker than 3 A reads too low, measure its current when there is ever another one.
        while self.seen and now - self.seen[0][0] > WINDOW:
            self.seen.popleft()
        full_minutes = bool(self.seen) and now - self.seen[0][0] > WINDOW - 60
        rising = not self.seen or volts - self.seen[0][1] > 0.005
        self.seen.append((now, volts))
        if volts >= TOPPING:
            self.percent += (100 - self.percent) * gap / TAIL
        elif volts >= RESTED and not rising and full_minutes:
            self.percent = 100.0
        elif volts < RESTED or rising and full_minutes:
            self.percent += PER_HOUR * gap / 3600 + (there - self.percent) * gap / 1200
        self.percent = min(100.0, max(0.0, self.percent))
        return self.percent
