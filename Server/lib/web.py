"""Carries requests between the phone and the two programs that do the work. It holds no secret but the hashes of tokens."""

import contextlib
import hashlib
import hmac
import io
import json
import math
import os
import re
import socket
import sqlite3
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from common import AUTH, CHARGE, CONTROL, DEVICES, FIELDS, HISTORY, HOST, LIVE, SCHEMA, UUID, VERSION, WATCHING, Refusal, dumps, slurp

HEAD, BODY = 16384, 8192  # bytes
PATIENCE = 10  # seconds for the head of a request to arrive, again for its body, and for an answer to leave
HELPER = 7  # seconds the helper gets for an answer, the phone waits 8
USUAL = 10  # seconds between two rows of the history
EVENT = "SELECT id, at, kind, severity, title, detail, data FROM events "


def published(file):
    """What one of the other two programs keeps up to date. Without it that program is not running, and that is what the phone hears."""
    try:
        return json.loads(slurp(file))
    except (OSError, ValueError) as e:
        raise Refusal(503, "unavailable", "The part of the companion that knows this is not running") from e


def ask_helper(op, late=None, **ask):
    """`late` is what the phone hears when the helper has the question but needs too long for the answer."""
    try:
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(HELPER)
            s.connect(CONTROL)
            s.sendall(dumps({"op": op, **ask}).encode() + b"\n")
            with s.makefile("rb") as f:
                answer = json.loads(f.readline())
    except TimeoutError as e:
        if late:
            return late
        raise Refusal(503, "unavailable", "The Pi is too busy to answer just now") from e
    except (OSError, ValueError) as e:
        raise Refusal(503, "unavailable", "The part of the companion that carries out commands is not running") from e
    if "error" in answer:
        raise Refusal(answer["status"], answer["error"]["code"], answer["error"]["message"])
    return answer["body"]


@contextlib.contextmanager
def history():
    """The sampler's database, read only. After a clean stop of the sampler the file is complete on its own and can be read as it is."""
    alone = os.path.exists(HISTORY) and not os.path.exists(HISTORY + "-wal")
    try:
        with contextlib.closing(sqlite3.connect(f"file:{HISTORY}?mode=ro{'&immutable=1' if alone else ''}", uri=True, timeout=3)) as db:
            yield db
    except sqlite3.Error as e:
        raise Refusal(503, "unavailable", "The history cannot be read right now") from e


def events(db, where, *values):
    keys = ("id", "at", "kind", "severity", "title", "detail", "data")
    return [dict(zip(keys, (*row[:6], json.loads(row[6])))) for row in db.execute(EVENT + where, values)]


def newest(db):
    return db.execute("SELECT max(id) FROM events").fetchone()[0] or 0


def rows(db, start, end, points, fields):
    """Stored samples between two moments, thinned to one real row per step and never averaged."""
    a, b, edge = round(start * 1000), round(end * 1000), time.time() - 60  # the last minute may still wait in the sampler
    step, picked, at = (b - a) // points + 1, [], a
    columns = ", ".join(fields)
    while row := db.execute(f"SELECT ms, {columns} FROM samples WHERE ms BETWEEN ? AND ? ORDER BY ms LIMIT 1", (at, b)).fetchone():
        picked.append(row)
        at = a + ((row[0] - a) // step + 1) * step
    holes = [[x / 1000, y / 1000] for x, y in db.execute(
        "SELECT ms, next FROM (SELECT ms, lead(ms) OVER (ORDER BY ms) AS next FROM samples WHERE ms BETWEEN ? AND ?) WHERE next - ms > ?", (a, b, 3000 * USUAL))]
    last = db.execute("SELECT max(ms) FROM samples WHERE ms BETWEEN ? AND ?", (a, b)).fetchone()[0]
    first = picked[0][0] / 1000 if picked else min(end, edge)
    if first - start > 3 * USUAL:
        holes.insert(0, [start, first])
    if last and min(end, edge) - last / 1000 > 3 * USUAL:
        holes.append([last / 1000, min(end, edge)])
    # ponytail: two scans of the stretch for every field, 2 seconds for all of them over 60 days. An index per field if that grows.
    extremes = {}
    for field in fields:
        if field != "external":
            found = {word: db.execute(f"SELECT ms, {word}({field}) FROM samples WHERE ms BETWEEN ? AND ?", (a, b)).fetchone() for word in ("min", "max")}
            if found["min"][1] is not None:
                extremes[field] = {word: [ms / 1000, value] for word, (ms, value) in found.items()}
    return {
        "from": start, "to": end, "every": max(USUAL, step / 1000), "t": [row[0] / 1000 for row in picked],
        "fields": {field: [row[i] for row in picked] for i, field in enumerate(fields, 1)}, "gaps": holes,
        "boots": [at for at, in db.execute("SELECT at FROM events WHERE kind='boot' AND at BETWEEN ? AND ? ORDER BY at", (start, end))], "extremes": extremes,
    }


class Wire(io.RawIOBase):
    """Reads a connection with a deadline and a budget, so dripping bytes cannot hold a place."""

    def __init__(self, connection):
        self.connection = connection
        self.allow(HEAD)

    def readable(self):
        return True

    def allow(self, room):
        self.deadline, self.room = time.monotonic() + PATIENCE, room

    def readinto(self, buffer):
        if not self.room:
            raise Refusal(413, "too_large", "The request is too large")
        self.connection.settimeout(max(0.001, self.deadline - time.monotonic()))
        got = self.connection.recv_into(memoryview(buffer)[:self.room])
        self.room -= got
        return got


class Handler(BaseHTTPRequestHandler):
    """Speaks HTTP/1.0 on purpose. One connection carries one request, so none can hide in the body of another."""
    requestline, request_version = "", "HTTP/1.0"  # for the answer to a request that never got as far as saying so

    def setup(self):
        super().setup()
        self.wire = Wire(self.connection)
        self.rfile = io.BufferedReader(self.wire)

    def log_message(self, *_):
        pass  # requests carry tokens and are nobody's business

    def version_string(self):
        return "pi5-companion/" + VERSION  # and not the version of Python

    def handle_one_request(self):
        with contextlib.suppress(OSError):  # it was too slow or it left
            try:
                super().handle_one_request()
            except Refusal as r:
                self.refuse(r)

    def refuse(self, r):
        self.reply(r.status, {"error": {"code": r.code, "message": r.message}})

    def send_error(self, code, message=None, explain=None):
        """What http.server itself refuses, in the words of the contract."""
        large = code in (413, 414, 431)
        self.refuse(Refusal(413, "too_large", "The request is too large") if large else Refusal(400, "invalid", "That is not a request the Pi understands"))

    def reply(self, status, content, kind="application/json"):
        data = content if isinstance(content, bytes) else dumps(content).encode()
        self.connection.settimeout(PATIENCE)
        self.send_response(status)
        for name, value in (("Content-Type", kind), ("Content-Length", len(data)), ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff")):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def answer(self):
        try:
            if self.headers.get("Host", "").lower() not in self.server.hosts:
                raise Refusal(403, "not_allowed", "The companion does not answer to that name")
            try:
                url = urllib.parse.urlsplit(self.path)
                query = {k: v[-1] for k, v in urllib.parse.parse_qs(url.query, max_num_fields=10).items()}
            except ValueError as e:
                raise Refusal(400, "invalid", "That address is not one the companion can read") from e
            answer = self.route(self.command, url.path, query)
            if answer:
                self.reply(*answer)
        except (Refusal, OSError):
            raise
        except Exception as e:
            print("A request failed", self.command, repr(e), flush=True)
            raise Refusal(503, "unavailable", "The companion could not answer that") from e

    do_GET = do_POST = do_PATCH = do_DELETE = answer

    def sent(self):
        """The JSON object in the body. Read late, so nobody without a token can keep a place busy with a slow one."""
        lengths = self.headers.get_all("Content-Length", ["0"])
        if self.headers.get("Transfer-Encoding") or len(lengths) != 1 or not re.fullmatch(r"\d{1,9}", lengths[0], re.A):
            raise Refusal(400, "invalid", "The size of the request is not clear")
        size = int(lengths[0])
        if size > BODY:
            raise Refusal(413, "too_large", "The request is too large")
        self.wire.allow(BODY)
        data = self.rfile.read(size)
        if len(data) < size:
            raise ConnectionResetError("The phone left in the middle of a request")

        def no_number(word):
            raise ValueError(word)
        try:
            content = json.loads(data, parse_constant=no_number)
            dumps(content).encode()  # half a surrogate pair is not text
        except (ValueError, RecursionError) as e:
            raise Refusal(400, "invalid", "The phone sent something that is not JSON") from e
        if not isinstance(content, dict):
            raise Refusal(400, "invalid", "The phone sent something the Pi did not expect")
        return content

    def client(self):
        """The paired phone behind the token. A missing list is not a refusal, because a refusal makes the app forget the Pi."""
        self.token = self.headers.get("Authorization", "").removeprefix("Bearer ")
        digest, found = hashlib.sha256(self.token.encode()).hexdigest(), None
        for client in published(AUTH + "/clients.json"):
            if hmac.compare_digest(client["token"], digest):
                found = client
        if not found:
            raise Refusal(401, "unauthorized", "This phone is not paired with the Pi")
        return found

    def route(self, method, path, query):
        match method, path.split("/")[1:]:
            case "GET", ["v1", "health"]:
                system = None
                with contextlib.suppress(Refusal):  # the phone has other keys for each system of the Pi, so it has to know which one answers
                    system = {k: published(LIVE)["node"].get(k) for k in ("id", "drive")}
                return 200, {"service": "pi5-companion", "version": VERSION, "schema": SCHEMA, "now": round(time.time(), 3), "node": system}
            case "POST", ["v1", "pair"]:
                phone = self.sent()
                return 200, ask_helper("pair", **{k: phone.get(k) for k in ("code", "name", "model", "controlKey", "criticalKey")})
        client = self.client()
        match method, path.split("/")[1:]:
            case "GET", ["v1", "snapshot"]:
                return 200, self.snapshot(client)
            case "GET", ["v1", "stream"]:
                return self.stream(client)
            case "GET", ["v1", "history"]:
                return 200, self.past(query)
            case "GET", ["v1", "events"]:
                after, limit = self.number(query, "after", 0, 0, 2**53), self.number(query, "limit", 100, 1, 500)
                with history() as db:
                    return 200, {"events": events(db, "WHERE id>? ORDER BY id DESC LIMIT ?", int(after), int(limit)), "last": newest(db)}
            case "GET", ["v1", "charge"]:
                return 200, published(CHARGE)["run"]
            case "GET", ["v1", "devices"]:
                return 200, published(DEVICES)
            case "GET", ["v1", "services"]:
                return 200, ask_helper("services")
            case "GET", ["v1", "capabilities"]:
                return 200, ask_helper("capabilities")
            case "POST", ["v1", "actions"]:
                order = self.sent()
                # The helper carries it out as soon as it can, so a late answer is not a refusal.
                late = {"id": str(order.get("id")).lower(), "action": order.get("action"), "target": order.get("target"), "state": "unknown", "acceptedAt": round(time.time(), 3),
                        "finishedAt": None, "message": "The Pi has the command but did not answer in time", "proof": {}}
                return 202, ask_helper("act", late, client=client["id"], order=order)
            case "GET", ["v1", "actions", id] if UUID.fullmatch(id.lower()):
                return 200, ask_helper("receipt", client=client["id"], id=id.lower())
            case "GET", ["v1", "glance", id] if UUID.fullmatch(id.lower()):
                return self.glance(client, id.lower())
            case "PATCH", ["v1", "clients", "me"]:
                return 200, ask_helper("rename", token=self.token, nodeName=self.sent().get("nodeName"))
            case "DELETE", ["v1", "clients", "me"]:
                return 200, ask_helper("forget", token=self.token)
        raise Refusal(404, "not_found", "The companion has nothing there")

    @staticmethod
    def number(query, name, usual, least, most):
        try:
            value = float(query[name]) if name in query else usual
            if value is not None and least <= value <= most:
                return value
        except ValueError:
            pass
        raise Refusal(400, "invalid", f"The value for {name} is missing or not usable")

    @staticmethod
    def snapshot(client):
        now = published(LIVE)
        now["node"]["name"] = client["nodeName"]
        return now

    def past(self, query):
        start, end = (self.number(query, name, None, 0, 1e11) for name in ("from", "to"))
        points, fields = self.number(query, "points", 600, 2, 1500), query.get("fields", ",".join(FIELDS)).split(",")
        if start >= end or not set(fields) <= set(FIELDS):
            raise Refusal(400, "invalid", "That stretch or one of the fields does not exist")
        with history() as db:
            return rows(db, start, end, math.floor(points), list(dict.fromkeys(fields)))

    @staticmethod
    def glance(client, id):
        ask_helper("receipt", client=client["id"], id=id)  # only the phone that asked for it may see the desktop
        try:
            with open(f"{AUTH}/{id}.jpg", "rb") as f:
                if time.time() - os.fstat(f.fileno()).st_mtime < 60:
                    return 200, f.read(), "image/jpeg"
        except FileNotFoundError:
            pass
        raise Refusal(404, "not_found", "That picture is gone, it is only kept for a minute")

    def stream(self, client):
        over = self.server.take_place(client["id"])
        try:
            self.connection.settimeout(PATIENCE)
            self.send_response(200)
            for name, value in (("Content-Type", "text/event-stream"), ("Cache-Control", "no-store")):
                self.send_header(name, value)
            self.end_headers()
            self.follow(over)
        except Refusal:
            pass  # the phone was removed, or a part of the companion is gone, so it has to come back and ask
        finally:
            self.server.leave(client["id"], over)

    def follow(self, over):
        def send(kind, content):
            self.wfile.write(f"event: {kind}\ndata: {dumps(content)}\n\n".encode())

        def receipts():
            try:
                return [r["receipt"] for r in published(AUTH + "/receipts.json") if r["client"] == client["id"]]
            except Refusal:
                return []

        client, last, sample, checked, spoken = self.client(), None, None, 0, time.monotonic()
        told = {r["id"]: r["state"] for r in receipts()}
        while not over.is_set():
            now = time.monotonic()
            if now - checked >= 1:
                checked, client = now, self.client()
                with open(WATCHING, "a"):
                    os.utime(WATCHING)
                with contextlib.suppress(Refusal):  # without a history the samples still go on
                    with history() as db:
                        last = newest(db) if last is None else last
                        fresh = events(db, "WHERE id>? ORDER BY id", last)
                    for event in fresh:
                        send("event", event)
                        last = event["id"]
            with contextlib.suppress(FileNotFoundError):
                info = os.stat(LIVE)
                if sample != (info.st_ino, info.st_mtime_ns):
                    sample = info.st_ino, info.st_mtime_ns
                    send("snapshot", self.snapshot(client))
            for receipt in receipts():
                if told.get(receipt["id"]) != receipt["state"]:
                    told[receipt["id"]] = receipt["state"]
                    send("receipt", receipt)
            if now - spoken >= 10:
                spoken = now
                self.wfile.write(b":\n\n")
            over.wait(0.1)


class Server(ThreadingHTTPServer):
    daemon_threads, request_queue_size = True, 32

    def __init__(self, port):
        self.places, self.streams, self.lock = threading.BoundedSemaphore(32), {}, threading.Lock()
        self.hosts = {HOST, f"127.0.0.1:{port}", f"localhost:{port}"}
        super().__init__(("127.0.0.1", port), Handler)

    def process_request(self, request, address):
        if not self.places.acquire(blocking=False):
            body = dumps({"error": {"code": "unavailable", "message": "Too many connections at once"}})
            with contextlib.suppress(OSError):
                request.settimeout(1)
                request.sendall(f"HTTP/1.0 503 Service Unavailable\r\nContent-Type: application/json\r\nContent-Length: {len(body)}\r\n\r\n{body}".encode())
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except BaseException:
            self.places.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.places.release()

    def handle_error(self, request, address):
        print("A connection ended badly", repr(sys.exc_info()[1]), flush=True)

    def take_place(self, client):
        """One stream for each of at most four phones. One that changes networks leaves a dead stream behind, so its newest counts."""
        over = threading.Event()
        with self.lock:
            if client in self.streams:
                self.streams[client].set()
            elif len(self.streams) >= 4:
                raise Refusal(409, "busy", "Four phones are already watching the Pi")
            self.streams[client] = over
        return over

    def leave(self, client, over):
        with self.lock:
            if self.streams.get(client) is over:
                del self.streams[client]


if __name__ == "__main__":
    Server(int(sys.argv[1]) if len(sys.argv) > 1 else 8095).serve_forever()
