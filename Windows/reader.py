"""Runs on the Pi for as long as the widget is open. Repeats what the sampler already published, so nothing is measured twice."""
import json, sqlite3, time

now = time.time()
try:
    with sqlite3.connect("file:/var/lib/pi5-companion/history.db?mode=ro", uri=True) as c:
        rows = c.execute("select ms, socPct, external from samples where ms > ? and socPct is not null order by ms", ((now - 86400) * 1000,)).fetchall()
except sqlite3.Error:
    rows = []
step = max(1, len(rows) // 300)
print(json.dumps({"history": [[r[0] / 1000, r[1], r[2]] for r in rows[::step]]}), flush=True)
while True:
    try:
        with open("/run/pi5-companion/live/live.json", encoding="utf-8") as f:
            live = json.load(f)
    except (OSError, ValueError):
        live = None
    print(json.dumps({"now": time.time(), "live": live}), flush=True)  # fails once the widget is gone, and that ends it
    time.sleep(10)
