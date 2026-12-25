import contextlib
import http.client
import json
import os
import socket
import threading
import time
import unittest
import uuid
from unittest import mock

import pi
from pi import ROOT, get, put, wait

import common
import helper
import sampler
import web

DB = ROOT + "/var/lib/pi5-companion"


class Base(unittest.TestCase):
    """The real web process and the real helper on one side, a phone on the other."""

    def setUp(self):
        pi.build()
        pi.gauge()
        self.enterContext(pi.quiet())
        self.enterContext(mock.patch("smbus2.SMBus", pi.Bus))
        self.sampler = sampler.Sampler()
        self.addCleanup(self.sampler.db.close)
        self.helper = helper.Helper()
        self.addCleanup(self.helper.stop.set)
        door = helper.Door(helper.CONTROL, helper.Visit)
        door.helper = self.helper
        with socket.create_server(("127.0.0.1", 0)) as s:
            self.port = s.getsockname()[1]
        self.server = web.Server(self.port)
        for server in (door, self.server):
            thread = threading.Thread(target=server.serve_forever, args=(0.05,))
            thread.start()
            self.addCleanup(thread.join)
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
        self.addCleanup(lambda: [over.set() for over in self.server.streams.values()])
        self.phone = self.pair()

    def pair(self):
        phone = pi.Phone()
        status, answer = self.ask("POST", "/v1/pair", phone.card(self.helper.new_code({})["code"]), phone=None)
        self.assertEqual(status, 200, answer)
        phone.id, phone.token = answer["clientId"], answer["token"]
        return phone

    def ask(self, method, path, body=None, phone=True, host="pi5.your-tailnet.ts.net:8446", raw=False):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        phone = self.phone if phone is True else phone
        headers = {"Host": host} | ({"Authorization": "Bearer " + phone.token} if phone else {})
        with contextlib.closing(connection):
            connection.request(method, path, None if body is None else body if isinstance(body, bytes) else json.dumps(body), headers)
            answer = connection.getresponse()
            data = answer.read()
        self.assertEqual((answer.version, answer.getheader("Cache-Control"), answer.getheader("Server")), (10, "no-store", "pi5-companion/1.1.0"))
        return (answer.status, data, answer) if raw else (answer.status, json.loads(data))

    def refused(self, answer, status, code):
        self.assertEqual((answer[0], answer[1]["error"]["code"]), (status, code), answer)
        self.assertFalse(set(answer[1]["error"]["message"]) & set(":;-"), answer)

    def dial(self, text=b""):
        s = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        self.addCleanup(s.close)
        s.sendall(text)
        return s

    def heard(self, text):
        """Everything the server says to these exact bytes."""
        with self.dial(text).makefile("rb") as f:
            return f.read()

    def head(self, method, path, *more):
        return "\r\n".join((f"{method} {path} HTTP/1.1", "Host: pi5.your-tailnet.ts.net:8446", "Authorization: Bearer " + self.phone.token, *more, "", "")).encode()


class Doors(Base):
    def test_health_is_open(self):
        status, answer = self.ask("GET", "/v1/health", phone=None)
        self.assertEqual((status, answer | {"now": 0}), (200, {"service": "pi5-companion", "version": "1.1.0", "schema": 1, "now": 0, "node": None}))
        self.assertAlmostEqual(answer["now"], time.time(), delta=2)

    def test_everything_else_needs_a_paired_phone(self):
        stranger = pi.Phone()
        paths = [("GET", "/v1/" + p) for p in ("snapshot", "stream", "history?from=1&to=2", "events", "charge", "devices", "services", "capabilities", f"actions/{uuid.uuid4()}", f"glance/{uuid.uuid4()}", "nothing")]
        for method, path in (*paths, ("POST", "/v1/actions"), ("PATCH", "/v1/clients/me"), ("DELETE", "/v1/clients/me")):
            for token in (None, "", "guess", "ñ" * 43, self.phone.token[:-1], self.phone.token + "x"):
                stranger.token = token
                with self.subTest(path=path, token=token):
                    self.refused(self.ask(method, path, phone=stranger if token is not None else None), 401, "unauthorized")

    def test_a_missing_list_of_phones_is_not_a_refusal(self):
        """The app forgets the Pi on 401, so a helper that is only starting must not cause one."""
        os.unlink(common.AUTH + "/clients.json")
        self.refused(self.ask("GET", "/v1/snapshot"), 503, "unavailable")

    def test_only_its_own_names(self):
        for host in ("pi5.your-tailnet.ts.net:8446", "PI5.your-tailnet.ts.net:8446", f"127.0.0.1:{self.port}", f"localhost:{self.port}"):
            self.assertEqual(self.ask("GET", "/v1/health", host=host)[0], 200)
        for host in ("evil.example", "pi5.your-tailnet.ts.net", "pi5.your-tailnet.ts.net:443", "127.0.0.1", ""):
            self.refused(self.ask("GET", "/v1/health", host=host), 403, "not_allowed")
        self.assertIn(b"not_allowed", self.heard(b"GET /v1/health HTTP/1.0\r\n\r\n"))

    def test_the_life_of_a_phone(self):
        self.assertEqual(self.ask("PATCH", "/v1/clients/me", {"nodeName": "Cocina"}), (200, {"clientId": self.phone.id, "nodeName": "Cocina"}))
        self.sampler.tick(common.boottime(), False)
        self.assertEqual(self.ask("GET", "/v1/snapshot")[1]["node"]["name"], "Cocina")
        self.assertEqual(self.ask("GET", "/v1/snapshot", phone=self.pair())[1]["node"]["name"], "Pi 5")
        self.refused(self.ask("PATCH", "/v1/clients/me", {"nodeName": ""}), 400, "invalid")
        self.assertEqual(self.ask("DELETE", "/v1/clients/me"), (200, {"clientId": self.phone.id}))
        self.refused(self.ask("GET", "/v1/snapshot"), 401, "unauthorized")

    def test_wrong_codes(self):
        self.helper.new_code({})
        for _ in range(5):
            self.refused(self.ask("POST", "/v1/pair", pi.Phone().card("AAAAAAAA"), phone=None), 403, "bad_code")
        self.refused(self.ask("POST", "/v1/pair", pi.Phone().card("AAAAAAAA"), phone=None), 429, "too_many_tries")


class Requests(Base):
    def test_what_is_not_there(self):
        for path in ("/", "/v1", "/v1/snapshot/", "/v2/snapshot", "/v1/actions/x", "/v1/glance/../../etc/passwd", "/v1/%2e%2e", "//v1/x"):
            self.refused(self.ask("GET", path), 404, "not_found")
        self.refused(self.ask("POST", "/v1/snapshot", {}), 404, "not_found")
        self.refused(self.ask("PUT", "/v1/snapshot"), 400, "invalid")
        self.refused(self.ask("GET", "/v1/events?" + "&".join(f"a{n}=1" for n in range(11))), 400, "invalid")

    def test_bodies(self):
        order = self.phone.order("mark")
        for name, body, status, code in (("too large", b" " * 8193, 413, "too_large"), ("largest", b" " * 8192, 400, "invalid"), ("none", None, 400, "invalid"), ("no JSON", b"{", 400, "invalid"),
                                         ("no object", b"[1]", 400, "invalid"), ("not a number", b'{"a":NaN}', 400, "invalid"), ("half a character", b'{"a":"\\ud800"}', 400, "invalid"),
                                         ("too deep", b"[" * 8000, 400, "invalid"), ("no text", b"\xff\xfe\x00", 400, "invalid"), ("a stranger's signature", order | {"signature": "AAAA"}, 403, "bad_signature")):
            with self.subTest(name):
                self.refused(self.ask("POST", "/v1/actions", body), status, code)

    def test_a_body_of_unclear_size(self):
        for lines in (("Content-Length: 2", "Content-Length: 3"), ("Content-Length: -1",), ("Content-Length: +2",), ("Content-Length: 2, 2",), ("Content-Length: ٣",), ("Content-Length:",), ("Content-Length: 2", "Transfer-Encoding: chunked"), ("Transfer-Encoding: chunked",)):
            with self.subTest(lines):
                answer = self.heard("".join(self.head("POST", "/v1/actions", *lines).decode()).encode("utf-8") + b"{}")
                self.assertIn(b"400 ", answer.split(b"\r\n")[0])
                self.assertIn(b'"invalid"', answer)

    def test_no_second_request_hides_in_the_first(self):
        second = self.head("DELETE", "/v1/clients/me")
        for first in (self.head("GET", "/v1/health", "Connection: keep-alive"), self.head("POST", "/v1/nothing", f"Content-Length: {len(second)}"),
                      self.head("POST", "/v1/actions", "Content-Length: 9999"), self.head("POST", "/v1/actions", "Content-Length: 0", "Transfer-Encoding: chunked")):
            with contextlib.suppress(ConnectionResetError):
                self.assertEqual(self.heard(first + second).count(b"HTTP/1."), 1)
        self.assertEqual(len(self.helper.clients), 1)

    def test_a_head_that_is_too_large(self):
        for lines in (["X: " + "a" * 20000], ["X: " + "a" * 200] * 90, ["X: a"] * 101):
            answer = self.heard(self.head("GET", "/v1/health", *lines))
            self.assertIn(b" 413 ", answer.split(b"\r\n")[0])
            self.assertIn(b'"too_large"', answer)
        self.assertIn(b"413", self.heard(b"GET /" + b"a" * 70000).split(b"\r\n")[0])

    def test_garbage(self):
        for text in (b"\x16\x03\x01\x02\x00\x01\x00\x01\xfc\x03\x03", b"GET\r\n\r\n", b"GET / HTTP/9.9\r\n\r\n", b"GET /v1/health FTP/1.0\r\n\r\n", b"\r\n\r\n", b"\0" * 100 + b"\r\n\r\n"):
            with self.subTest(text), self.dial(text) as s:
                s.shutdown(socket.SHUT_WR)
                with s.makefile("rb") as f:
                    answer = f.read()
                self.assertTrue(not answer or b'"invalid"' in answer, answer)
        self.assertEqual(self.ask("GET", "/v1/health")[0], 200)

    def test_slow_clients_lose_their_place(self):
        """One byte now and then does not help, neither in the head nor in the body."""
        head = self.head("POST", "/v1/actions", "Content-Length: 5000")
        with mock.patch.object(web, "PATIENCE", 0.6):
            for name, text, drip in (("silent", b"", b""), ("slow head", b"GET /v1/health HTTP/1.1\r\nX: ", b"a"), ("slow body", head, b" ")):
                with self.subTest(name):
                    begun, s = time.monotonic(), self.dial(text)
                    s.settimeout(0.1)
                    with self.assertRaises(EOFError):
                        while time.monotonic() - begun < 5:
                            try:
                                if not s.recv(100):
                                    raise EOFError
                            except TimeoutError:
                                s.sendall(drip)
                            except ConnectionError as e:
                                raise EOFError from e
                    self.assertLess(time.monotonic() - begun, 2)

    def test_at_most_32_connections(self):
        with mock.patch.object(web, "PATIENCE", 1.5):
            crowd = [self.dial() for _ in range(32)]
            wait(lambda: self.server.places._value == 0)
            answer = self.heard(b"")
            self.assertTrue(answer.startswith(b"HTTP/1.0 503 "), answer)
            self.assertEqual(json.loads(answer.partition(b"\r\n\r\n")[2])["error"]["code"], "unavailable")
            wait(lambda: self.server.places._value == 32)  # all of them were too slow
        self.assertEqual((self.ask("GET", "/v1/health")[0], len(crowd)), (200, 32))


class Answers(Base):
    def test_from_the_other_programs(self):
        self.refused(self.ask("GET", "/v1/snapshot"), 503, "unavailable")
        self.sampler.tick(common.boottime(), False)
        self.helper.charge()
        self.assertEqual(self.ask("GET", "/v1/snapshot"), (200, json.loads(get("/run/pi5-companion/live/live.json"))))
        self.assertEqual(self.ask("GET", "/v1/devices"), (200, json.loads(get("/run/pi5-companion/live/devices.json"))))
        self.assertEqual(self.ask("GET", "/v1/charge"), (200, None))
        self.assertEqual(len(self.ask("GET", "/v1/services")[1]["services"]), 16)
        self.assertEqual(self.ask("GET", "/v1/health", phone=None)[1]["node"], {"id": "27f8e826", "drive": "usb"})
        self.assertEqual(self.ask("GET", "/v1/capabilities")[1]["staleAfterS"], 12)

    def test_an_action_from_end_to_end(self):
        self.sampler.tick(common.boottime(), False)
        over = threading.Event()

        def sample():
            while not over.wait(0.05):
                self.sampler.requests(common.boottime())
                self.sampler.commit(common.boottime())
        db = self.sampler.db
        self.sampler.db = sampler.sqlite3.connect(common.HISTORY, check_same_thread=False)
        db.close()
        thread = threading.Thread(target=sample)
        thread.start()
        self.addCleanup(lambda: self.sampler.db.close())
        self.addCleanup(thread.join)
        self.addCleanup(over.set)
        order = self.phone.order("mark", params={"note": "Té listo"})
        status, receipt = self.ask("POST", "/v1/actions", order)
        self.assertEqual((status, receipt["state"], receipt["id"]), (202, "running", order["id"]))
        done = wait(lambda: (r := self.ask("GET", "/v1/actions/" + order["id"].upper())[1])["state"] != "running" and r)
        self.assertEqual((done["state"], self.ask("GET", "/v1/events")[1]["events"][0] | {"at": 0}), ("done", {
            "id": done["proof"]["event"], "at": 0, "kind": "mark", "severity": "info", "title": "Té listo", "detail": "Left from José’s iPhone", "data": {}}))
        self.refused(self.ask("GET", "/v1/actions/" + order["id"], phone=self.pair()), 404, "not_found")

    def test_glance(self):
        id = str(uuid.uuid4())
        self.helper.receipts[id] = {"client": self.phone.id, "receipt": {"id": id, "state": "done"}}
        self.refused(self.ask("GET", "/v1/glance/" + id), 404, "not_found")
        put(f"/run/pi5-companion/auth/{id}.jpg", b"\xff\xd8\xff picture")
        status, data, answer = self.ask("GET", "/v1/glance/" + id, raw=True)
        self.assertEqual((status, data, answer.getheader("Content-Type")), (200, b"\xff\xd8\xff picture", "image/jpeg"))
        self.refused(self.ask("GET", "/v1/glance/" + id, phone=self.pair()), 404, "not_found")
        os.utime(f"{ROOT}/run/pi5-companion/auth/{id}.jpg", (time.time() - 61,) * 2)
        self.refused(self.ask("GET", "/v1/glance/" + id), 404, "not_found")

    def test_a_helper_that_is_gone(self):
        os.unlink(helper.CONTROL)
        for method, path in (("GET", "/v1/services"), ("GET", "/v1/capabilities"), ("DELETE", "/v1/clients/me")):
            self.refused(self.ask(method, path), 503, "unavailable")


    def test_a_helper_that_takes_its_time(self):
        """It has the command and will carry it out, so the phone must not hear that nothing was done."""
        order = self.phone.order("mark")
        with mock.patch.object(web, "HELPER", 0.3), self.helper.lock:
            status, receipt = self.ask("POST", "/v1/actions", order)
            self.assertEqual((status, receipt | {"acceptedAt": 0}), (202, {"id": order["id"], "action": "mark", "target": None, "state": "unknown", "acceptedAt": 0, "finishedAt": None,
                                                                           "message": "The Pi has the command but did not answer in time", "proof": {}}))
            self.assertAlmostEqual(receipt["acceptedAt"], time.time(), delta=2)
            busy = self.ask("PATCH", "/v1/clients/me", {"nodeName": "Slow"})
            self.refused(busy, 503, "unavailable")
            self.assertNotIn("not running", busy[1]["error"]["message"])
        self.assertEqual(wait(lambda: (r := self.ask("GET", "/v1/actions/" + order["id"]))[0] == 200 and r[1]["state"]), "running")


class History(Base):
    """Forty minutes with a hole of ten in the middle, nulls, and a start of the Pi."""

    def setUp(self):
        super().setUp()
        self.zero = int(time.time()) - 86400
        rows = [(n * 10, 3.5 + n / 1000, None if n in (3, 4) else n / 10, 40 + n % 7 if n != 100 else 71.5, 1) for n in range(241) if not 100 < n < 160]
        for at, volts, soc, heat, external in rows:
            pi.history(f"INSERT INTO samples(ms, packV, socPct, temperatureC, external) VALUES({(self.zero + at) * 1000 + 123}, {volts}, {'NULL' if soc is None else soc}, {heat}, {external})")
        self.stored = {ms / 1000: (volts, soc) for ms, volts, soc in pi.history("SELECT ms, packV, socPct FROM samples")}
        pi.history(f"INSERT INTO events(at, kind, severity, title, data) VALUES({self.zero + 1500.5}, 'boot', 'info', 'The Pi started', '{{}}')")

    def past(self, start, end, more=""):
        status, answer = self.ask("GET", f"/v1/history?from={self.zero + start}&to={self.zero + end}{more}")
        self.assertEqual(status, 200, answer)
        return answer

    def test_every_row_when_they_fit(self):
        past = self.past(0, 2401)
        self.assertEqual((len(past["t"]), past["every"], past["from"], past["to"]), (182, 10, self.zero, self.zero + 2401))
        self.assertEqual(list(past["fields"]), list(common.FIELDS))
        self.assertEqual(past["fields"]["socPct"][2:6], [0.2, None, None, 0.5])  # a value nobody read stays null
        self.assertEqual((past["fields"]["fanRPM"], repr(past["fields"]["external"][0])), ([None] * 182, "1"))
        self.assertEqual(past["gaps"], [[self.zero + 1000.123, self.zero + 1600.123]])
        self.assertEqual(past["boots"], [self.zero + 1500.5])
        self.assertEqual(past["extremes"]["temperatureC"], {"min": [self.zero + 0.123, 40], "max": [self.zero + 1000.123, 71.5]})
        self.assertNotIn("fanRPM", past["extremes"])

    def test_thinned_rows_are_real(self):
        for points in (2, 7, 50, 181):
            past = self.past(0, 2401, f"&points={points}&fields=packV,socPct")
            self.assertLessEqual(len(past["t"]), points)
            self.assertGreaterEqual(len(past["t"]), min(points, points * 1800 // 2401))
            self.assertEqual(past["t"], sorted(set(past["t"])))
            for t, volts, soc in zip(past["t"], past["fields"]["packV"], past["fields"]["socPct"]):
                self.assertEqual(self.stored[t], (volts, soc))
            self.assertEqual((past["gaps"], list(past["fields"])), ([[self.zero + 1000.123, self.zero + 1600.123]], ["packV", "socPct"]))
            self.assertEqual(past["extremes"]["packV"]["max"], [self.zero + 2400.123, 3.74])  # also when its row was not chosen

    def test_before_and_after(self):
        past = self.past(-1000, 5000)
        self.assertEqual(past["gaps"], [[self.zero - 1000, self.zero + 0.123], [self.zero + 1000.123, self.zero + 1600.123], [self.zero + 2400.123, self.zero + 5000]])
        nothing = self.past(-5000, -4000)
        self.assertEqual((nothing["t"], nothing["gaps"], nothing["extremes"], nothing["fields"]["packV"]), ([], [[self.zero - 5000, self.zero - 4000]], {}, []))

    def test_the_last_minute_is_not_a_gap(self):
        now = time.time()
        pi.history(f"INSERT INTO samples(ms, packV) VALUES({round((now - 80) * 1000)}, 3.9)")  # the next ones still wait in the sampler
        self.assertEqual(self.ask("GET", f"/v1/history?from={now - 100}&to={now}")[1]["gaps"], [])
        self.assertEqual(len(self.ask("GET", f"/v1/history?from={now - 100}&to={now + 3600}")[1]["gaps"]), 0)

    def test_questions_that_make_no_sense(self):
        for query in ("", "from=1", "from=2&to=1", "from=1&to=1", "from=a&to=2", "from=nan&to=2", "from=1&to=inf", "from=-1&to=2", "from=1&to=2&points=1", "from=1&to=2&points=1501",
                      "from=1&to=2&fields=packV;drop", "from=1&to=2&fields=ms", "from=1&to=2&fields=packV,"):
            with self.subTest(query):
                self.refused(self.ask("GET", "/v1/history?" + query), 400, "invalid")

    def test_events(self):
        for n in range(5):
            pi.history(f"INSERT INTO events(at, kind, severity, title, data) VALUES({n}, 'mark', 'info', 'Mark {n}', '{{\"n\":{n}}}')")
        ids = [id for id, in pi.history("SELECT id FROM events ORDER BY id DESC")]
        everything = self.ask("GET", "/v1/events")[1]
        self.assertEqual(([e["id"] for e in everything["events"]], everything["last"], everything["events"][0]["data"]), (ids, ids[0], {"n": 4}))
        self.assertEqual([e["id"] for e in self.ask("GET", f"/v1/events?limit=2&after={ids[3]}")[1]["events"]], ids[:2])
        self.assertEqual(self.ask("GET", f"/v1/events?after={ids[0]}")[1], {"events": [], "last": ids[0]})
        for query in ("after=x", "after=-1", "limit=0", "limit=501"):
            self.refused(self.ask("GET", "/v1/events?" + query), 400, "invalid")

    def test_another_account_can_read_but_not_write(self):
        """The web process owns nothing here. Closing the files and the folder to writing shows what it can do."""
        self.sampler.commit(common.boottime())
        names = os.listdir(DB)
        self.assertIn("history.db-wal", names)

        def close(files, folder):
            for name in os.listdir(DB):
                os.chmod(f"{DB}/{name}", files)
            os.chmod(DB, folder)
        try:
            close(0o440, 0o550)
            self.assertEqual(len(self.past(0, 2401)["t"]), 182)
            with self.assertRaises(common.Refusal), web.history() as db:
                db.execute("DELETE FROM samples")
            os.chmod(DB, 0o750)
            for name in names:
                os.chmod(f"{DB}/{name}", 0o640)
            self.sampler.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            self.sampler.events.append((common.boottime(), "mark", "info", "After the checkpoint", None, "{}", None))
            close(0o440, 0o550)
            self.assertEqual(self.ask("GET", "/v1/events")[0], 200)
            os.chmod(DB, 0o750)
            for name in names:
                os.chmod(f"{DB}/{name}", 0o640)
            self.sampler.commit(common.boottime())
            close(0o440, 0o550)
            self.assertEqual(self.ask("GET", "/v1/events")[1]["events"][0]["title"], "After the checkpoint")
            os.chmod(DB, 0o750)
            for name in names:
                os.chmod(f"{DB}/{name}", 0o640)
            self.sampler.db.close()  # a clean stop leaves one complete file
            self.assertEqual(os.listdir(DB), ["history.db"])
            close(0o440, 0o550)
            self.assertEqual(len(self.past(0, 2401)["t"]), 182)
        finally:
            close(0o640, 0o750)
            os.chmod(DB, 0o750)

    def test_no_history_yet(self):
        self.sampler.db.close()
        os.unlink(common.HISTORY)
        self.refused(self.ask("GET", "/v1/events"), 503, "unavailable")
        put("/var/lib/pi5-companion/history.db", "not a database " * 500)
        self.refused(self.ask("GET", "/v1/events"), 503, "unavailable")


class Streams(Base):
    def setUp(self):
        super().setUp()
        self.sampler.tick(common.boottime(), False)

    def listen(self, phone=None):
        phone = phone or self.phone
        s = self.dial(f"GET /v1/stream HTTP/1.1\r\nHost: localhost:{self.port}\r\nAuthorization: Bearer {phone.token}\r\n\r\n".encode())
        f = s.makefile("rb")
        self.addCleanup(f.close)
        head = b"".join(iter(f.readline, b"\r\n")).decode()
        return s, f, head

    def hear(self, f):
        """The next message, comments included."""
        lines = [line.decode().rstrip("\n") for line in iter(f.readline, b"\n") if line]
        return (lines[0], None) if len(lines) == 1 else (lines[0].removeprefix("event: "), json.loads(lines[1].removeprefix("data: ")))

    def test_what_a_listener_hears(self):
        s, f, head = self.listen()
        self.assertIn("HTTP/1.0 200 OK", head)
        self.assertIn("Content-Type: text/event-stream", head)
        self.assertNotIn("Content-Length", head)
        kind, first = self.hear(f)
        self.assertEqual((kind, first["seq"]), ("snapshot", self.sampler.seq))
        wait(lambda: os.path.exists(common.WATCHING))
        self.assertLess(time.time() - os.stat(common.WATCHING).st_mtime, 2)
        self.sampler.emit(common.boottime(), "mark", "info", "Hello")
        self.sampler.tick(common.boottime(), True)
        heard = dict(self.hear(f) for _ in range(2))
        self.assertEqual((heard["snapshot"]["seq"], heard["event"]["title"]), (self.sampler.seq, "Hello"))
        id = str(uuid.uuid4())
        for client, state in (("c_other", "done"), (self.phone.id, "running"), (self.phone.id, "running"), (self.phone.id, "done")):
            self.helper.receipts[id] = {"client": client, "receipt": {"id": id, "state": state}}
            self.helper.save_receipts()
            time.sleep(0.25)
        self.assertEqual([self.hear(f), self.hear(f)], [("receipt", {"id": id, "state": "running"}), ("receipt", {"id": id, "state": "done"})])

    def test_a_sign_of_life(self):
        real = time.monotonic
        s, f, _ = self.listen()
        self.hear(f)
        with mock.patch.object(web.time, "monotonic", lambda: real() + 11):
            self.assertEqual(self.hear(f), (":", None))

    def test_the_newest_of_a_phone_counts(self):
        """A phone that changes networks leaves dead streams behind, and those must not keep another one out."""
        mine = [self.listen() for _ in range(5)]
        self.assertEqual(self.hear(mine[-1][1])[0], "snapshot")
        for _, f, _ in mine[:-1]:
            f.read()  # they end
        self.assertEqual(len(self.server.streams), 1)

    def test_four_phones_at_most(self):
        phones = [self.phone, *(self.pair() for _ in range(3))]
        mine = [self.listen(phone) for phone in phones]
        self.assertEqual([self.hear(f)[0] for _, f, _ in mine], ["snapshot"] * 4)
        other = self.pair()
        self.refused(self.ask("GET", "/v1/stream", phone=other), 409, "busy")
        again = self.listen()
        self.assertEqual(self.hear(again[1])[0], "snapshot")
        self.assertEqual((mine[0][1].read(), len(self.server.streams)), (b"", 4))
        for s, f, _ in (*mine, again):
            f.close()
            s.close()
        self.sampler.tick(common.boottime(), True)
        time.sleep(0.2)
        self.sampler.tick(common.boottime(), True)
        wait(lambda: not self.server.streams)  # the ones that left are noticed with the next words
        self.assertEqual(self.hear(self.listen(other)[1])[0], "snapshot")

    def test_a_removed_phone_hears_nothing_more(self):
        s, f, _ = self.listen()
        self.hear(f)
        self.helper.revoke({"client": self.phone.id})
        self.assertEqual(f.read(), b"")

    def test_a_listener_that_does_not_read(self):
        with mock.patch.object(web, "PATIENCE", 0.3):
            s = self.dial(f"GET /v1/stream HTTP/1.1\r\nHost: localhost:{self.port}\r\nAuthorization: Bearer {self.phone.token}\r\n\r\n".encode())
            wait(lambda: self.server.streams)
            with mock.patch.object(web.Handler, "snapshot", staticmethod(lambda client: {"x": "x" * 20_000_000})):
                self.sampler.tick(common.boottime(), True)
                wait(lambda: not self.server.streams)
        self.assertIsNotNone(s)


if __name__ == "__main__":
    unittest.main()
