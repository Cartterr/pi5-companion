#!/usr/bin/python3
"""Takes what the recorder of the timed charge read before this history began into the history.

Run it as root on the Pi while the sampler runs. Without --yes it only counts. Running it again adds nothing,
because only rows older than the first stored one are taken, and every row keeps its own time and values.
"""
import csv, datetime, os, sqlite3, sys

sys.path.insert(0, os.path.dirname(os.path.realpath("/usr/local/sbin/pi5-companion")))
from helper import EARLIER, RECORDER

db = sqlite3.connect("file:/var/lib/pi5-companion/history.db?mode=rw", uri=True, timeout=10)
first = db.execute("SELECT min(ms) FROM samples WHERE guess IS NULL").fetchone()[0]
rows = []
for path in (EARLIER, RECORDER + "/samples.csv"):
    with open(path) as file:
        for r in csv.DictReader(file):
            ms = round(datetime.datetime.fromisoformat(r["time"]).timestamp() * 1000)
            if ms < first and not r.get("error"):
                number = lambda text: float(text) if text else None
                rows.append((ms, number(r["pack_v"]), number(r["soc_pct"]), {"external": 1, "battery": 0}.get(r["source"])))
print(len(rows), "readings are older than this history")
if "--yes" in sys.argv[1:] and rows:
    with db:
        db.executemany("INSERT OR IGNORE INTO samples(ms, packV, socPct, external) VALUES(?, ?, ?, ?)", rows)
    print(db.execute("SELECT count(*) FROM samples WHERE ms<?", (first,)).fetchone()[0], "of them are in it now")
