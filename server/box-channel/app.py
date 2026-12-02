"""SlashWOD public whiteboard channels. Run with Python 3.10 or later."""

import argparse
import html
import json
import re
import secrets
import sqlite3
import string
from contextlib import contextmanager
from datetime import date, datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit
from uuid import UUID, uuid4

MAX_BODY = 256 * 1024
DEFAULT_TRACKS = ["常规团课 WOD", "举重专项", "Open Gym"]
CODE_ALPHABET = string.ascii_uppercase + string.digits
PARTS = ("strengthAndSkill", "wod", "conditioning")


class APIError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def fail(message):
    raise APIError(400, message)


def fields(obj, required, optional=()):
    if not isinstance(obj, dict) or not set(required) <= obj.keys() or obj.keys() - set(required) - set(optional):
        fail("Missing or unsupported fields")


def text(value, maximum, label, *, allow_empty=False, trim=True):
    if not isinstance(value, str) or len(value) > maximum:
        fail(f"Invalid {label}")
    if (not allow_empty and not value.strip()) or any(
        ord(c) == 0 or 0xD800 <= ord(c) <= 0xDFFF for c in value
    ):
        fail(f"Invalid {label}")
    return value.strip() if trim else value


def number(value, label):
    if type(value) is not int or not 1 <= value <= 2_147_483_647:
        fail(f"Invalid {label}")
    return value


def workout_date(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        fail("Expected date YYYY-MM-DD")
    try:
        return date.fromisoformat(value).isoformat()
    except ValueError:
        fail("Invalid workout date")


def uuid_string(value):
    try:
        return str(UUID(value))
    except (ValueError, TypeError, AttributeError):
        fail("Invalid request ID")


def validate_workout(content, stages):
    fields(content, PARTS)
    for section in content.values():
        fields(section, ("text", "unitStatus"), ("defaultWeightUnit",))
        text(section["text"], 24_000, "section text", allow_empty=True, trim=False)
        if section["unitStatus"] not in ("notApplicable", "explicitInText", "unspecified"):
            fail("Invalid unit status")
        if section.get("defaultWeightUnit") not in (None, "kg", "lb"):
            fail("Invalid weight unit")
    if not isinstance(stages, list) or not stages:
        fail("Expected at least one workout stage")
    ids = set()
    has_workout = False
    timers = {
        "free": ((), ()),
        "amrap": (("minutes",), ()),
        "forTime": ((), ("capMinutes",)),
        "emom": (("everySeconds", "rounds"), ()),
        "tabata": (("workSeconds", "restSeconds", "rounds"), ()),
        "restCountdown": (("seconds",), ()),
    }
    for stage in stages:
        fields(stage, ("id", "title", "text", "isWarmup"), ("partRole", "timer", "stageKind", "hasManualTimer"))
        stage_id = text(stage["id"], 100, "stage ID", trim=False)
        if stage_id in ids:
            fail("Duplicate stage ID")
        ids.add(stage_id)
        text(stage["title"], 120, "stage title", trim=False)
        text(stage["text"], 24_000, "stage text", trim=False)
        if stage.get("partRole") not in (None, *PARTS) or type(stage["isWarmup"]) is not bool:
            fail("Invalid workout stage")
        if stage.get("stageKind") not in (None, "warmup", "strengthAndSkill", "wod", "cooldown", "custom"):
            fail("Invalid stage kind")
        if "hasManualTimer" in stage and type(stage["hasManualTimer"]) is not bool:
            fail("Invalid manual timer flag")
        has_workout |= not stage["isWarmup"]
        timer = stage.get("timer")
        if timer is not None:
            if not isinstance(timer, dict) or len(timer) != 1:
                fail("Invalid stage timer")
            kind, options = next(iter(timer.items()))
            if kind not in timers:
                fail("Invalid stage timer kind")
            fields(options, *timers[kind])
            for key, value in options.items():
                if key != "capMinutes" or value is not None:
                    number(value, key)
    if not has_workout:
        fail("A training stage is required")


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class BoxChannel:
    def __init__(self, path):
        self.path = path
        with self.connection() as db:
            db.execute("PRAGMA journal_mode = WAL")
            db.executescript("""
                CREATE TABLE IF NOT EXISTS boxes (
                    id TEXT PRIMARY KEY, name TEXT NOT NULL, city TEXT NOT NULL,
                    default_tracks_json TEXT NOT NULL, member_count INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS daily_workouts (
                    id TEXT PRIMARY KEY, box_id TEXT NOT NULL REFERENCES boxes(id),
                    workout_date TEXT NOT NULL, track_name TEXT NOT NULL, version_number INTEGER NOT NULL,
                    share_code TEXT UNIQUE NOT NULL, content_json TEXT NOT NULL, stages_json TEXT NOT NULL,
                    author_nickname TEXT, revision_note TEXT, sync_count INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL, UNIQUE (box_id, workout_date, track_name, version_number)
                );
            """)

    @contextmanager
    def connection(self, *, write=False):
        db = sqlite3.connect(self.path, timeout=4)
        db.row_factory = sqlite3.Row
        try:
            db.execute("PRAGMA foreign_keys = ON")
            with db:
                if write:
                    db.execute("BEGIN IMMEDIATE")
                yield db
        finally:
            db.close()

    @staticmethod
    def box(row):
        result = dict(row)
        result["default_tracks"] = json.loads(result.pop("default_tracks_json"))
        return result

    @staticmethod
    def workout(row):
        result = dict(row)
        result["content"] = json.loads(result.pop("content_json"))
        result["stages"] = json.loads(result.pop("stages_json"))
        result["share_path"] = "/s/" + result["share_code"]
        return result

    @staticmethod
    def find_box(db, box_id):
        row = db.execute("SELECT * FROM boxes WHERE id = ?", (box_id,)).fetchone()
        if row is None:
            raise APIError(404, "Box not found")
        return row

    def lookup_box(self, box_id):
        with self.connection() as db:
            return self.box(self.find_box(db, box_id))

    def search(self, query):
        query = text(query, 120, "search query", allow_empty=True).casefold()
        with self.connection() as db:
            db.create_function("casefold", 1, str.casefold, deterministic=True)
            terms = query.split()
            where = " AND ".join("instr(casefold(name || ' ' || city), ?) > 0" for _ in terms) or "1"
            rows = db.execute(f"SELECT * FROM boxes WHERE {where} ORDER BY name, city, id LIMIT 100", terms)
            return {"boxes": [self.box(row) for row in rows]}

    def create(self, body):
        fields(body, ("name", "city"), ("default_tracks", "creation_id"))
        name = text(body["name"], 80, "box name")
        city = text(body["city"], 60, "city")
        tracks = body.get("default_tracks", DEFAULT_TRACKS)
        if not isinstance(tracks, list) or not 1 <= len(tracks) <= 16:
            fail("Expected 1–16 default tracks")
        tracks = [text(track, 60, "track name") for track in tracks]
        if len(set(tracks)) != len(tracks):
            fail("Duplicate track names")
        box_id = uuid_string(body["creation_id"]) if "creation_id" in body else str(uuid4())
        with self.connection(write=True) as db:
            previous = db.execute("SELECT * FROM boxes WHERE id = ?", (box_id,)).fetchone()
            if previous:
                result = self.box(previous)
                if (result["name"], result["city"], result["default_tracks"]) != (name, city, tracks):
                    raise APIError(409, "Creation ID already used")
                return 200, result
            db.execute("INSERT INTO boxes (id, name, city, default_tracks_json, created_at) VALUES (?, ?, ?, ?, ?)",
                       (box_id, name, city, json.dumps(tracks, ensure_ascii=False), now()))
            return 201, self.box(self.find_box(db, box_id))

    def daily(self, box_id, day):
        day = workout_date(day)
        with self.connection() as db:
            box = self.box(self.find_box(db, box_id))
            rows = db.execute("""
                SELECT *, ? AS box_name FROM daily_workouts WHERE box_id = ? AND workout_date = ?
                ORDER BY track_name, version_number DESC
            """, (box["name"], box_id, day))
            grouped = {track: [] for track in box["default_tracks"]}
            for row in rows:
                grouped.setdefault(row["track_name"], []).append(self.workout(row))
            return {"box": box, "workout_date": day, "tracks": [
                {"track_name": track, "latest": versions[0] if versions else None, "history": versions[1:]}
                for track, versions in grouped.items()
            ]}

    def publish(self, box_id, body):
        fields(body, ("workout_date", "track_name", "content", "stages"),
               ("author_nickname", "revision_note", "based_on_version", "publication_id"))
        day = workout_date(body["workout_date"])
        track = text(body["track_name"], 60, "track name")
        author = text(body.get("author_nickname", ""), 40, "author nickname", allow_empty=True) or None
        note = text(body.get("revision_note", ""), 500, "revision note", allow_empty=True) or None
        content, stages = body["content"], body["stages"]
        validate_workout(content, stages)
        based_on = number(body["based_on_version"], "base version") if "based_on_version" in body else None
        if based_on is not None and note is None:
            fail("A revision note is required")
        publication_id = uuid_string(body["publication_id"]) if "publication_id" in body else str(uuid4())
        with self.connection(write=True) as db:
            self.find_box(db, box_id)
            previous = db.execute("SELECT * FROM daily_workouts WHERE id = ?", (publication_id,)).fetchone()
            if previous:
                result = self.lookup_code(db, previous["share_code"])
                keys = ("box_id", "workout_date", "track_name", "content", "stages", "author_nickname", "revision_note")
                if tuple(result[key] for key in keys) != (box_id, day, track, content, stages, author, note):
                    raise APIError(409, "Publication ID already used")
                return 200, result
            latest = db.execute("""
                SELECT COALESCE(MAX(version_number), 0) FROM daily_workouts
                WHERE box_id = ? AND workout_date = ? AND track_name = ?
            """, (box_id, day, track)).fetchone()[0]
            if based_on is not None and based_on != latest:
                raise APIError(409, "A newer revision is available")
            for _ in range(16):
                code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(6))
                # L0 is reserved for device-only codes and never routed to this service.
                if not code.startswith("L0") and not db.execute(
                    "SELECT 1 FROM daily_workouts WHERE share_code = ?", (code,)
                ).fetchone():
                    break
            else:
                raise APIError(503, "Could not allocate a share code")
            db.execute("""
                INSERT INTO daily_workouts (id, box_id, workout_date, track_name, version_number, share_code,
                    content_json, stages_json, author_nickname, revision_note, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, (publication_id, box_id, day, track, latest + 1, code, json.dumps(content, ensure_ascii=False),
                  json.dumps(stages, ensure_ascii=False), author, note, now()))
            return 201, self.lookup_code(db, code)

    @staticmethod
    def lookup_code(db, code):
        row = db.execute("""
            SELECT daily_workouts.*, boxes.name AS box_name FROM daily_workouts
            JOIN boxes ON boxes.id = daily_workouts.box_id WHERE share_code = ?
        """, (code,)).fetchone()
        if row is None:
            raise APIError(404, "Share code not found")
        return BoxChannel.workout(row)

    def share(self, code, *, claim=False):
        if not re.fullmatch(r"[A-Z0-9]{6}", code):
            fail("Expected a six-character share code")
        with self.connection(write=claim) as db:
            if claim:
                db.execute("UPDATE daily_workouts SET sync_count = sync_count + 1 WHERE share_code = ?", (code,))
            return self.lookup_code(db, code)


def strict_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        fail("Duplicate JSON field")
    return result


def landing_page(title, subtitle, deep_link):
    return (f'<!doctype html><html lang="zh-CN"><meta charset="utf-8">'
            f'<meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<title>{html.escape(title)}</title><main><h1>{html.escape(title)}</h1>'
            f'<p>{html.escape(subtitle)}</p>'
            f'<p><a href="{html.escape(deep_link, quote=True)}">在 SlashWOD 中打开</a></p></main></html>')


class Handler(BaseHTTPRequestHandler):
    timeout = 8

    def log_message(self, format, *args):
        # Request URLs may contain workout codes.
        if not self.server.quiet:
            super().log_message("%s", "Box Channel request")

    def do_GET(self):
        self.handle_api("GET")

    def do_POST(self):
        self.handle_api("POST")

    def handle_api(self, method):
        try:
            status, payload = self.route(method)
        except APIError as error:
            status, payload = error.status, {"error": str(error)}
        except (ValueError, UnicodeError, RecursionError):
            status, payload = 400, {"error": "Invalid request"}
        except sqlite3.Error:
            status, payload = 503, {"error": "Box Channel storage unavailable"}
        except TimeoutError:
            status, payload = 408, {"error": "Request timed out"}
        is_json = not isinstance(payload, str)
        data = (json.dumps(payload, ensure_ascii=False) if is_json else payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ("application/json" if is_json else "text/html") + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(data)

    def body(self, *, optional=False):
        lengths = self.headers.get_all("Content-Length", [])
        if self.headers.get("Transfer-Encoding") or len(lengths) > 1:
            fail("Unsupported request framing")
        if not lengths and optional:
            return {}
        if not lengths or not re.fullmatch(r"[0-9]{1,12}", lengths[0]):
            fail("Invalid Content-Length")
        length = int(lengths[0])
        if length > MAX_BODY:
            raise APIError(413, "Request body exceeds 256 KiB")
        if not length and optional:
            return {}
        if self.headers.get_content_type() != "application/json":
            raise APIError(415, "Expected application/json")
        raw = self.rfile.read(length)
        if len(raw) != length:
            fail("Incomplete request body")
        return json.loads(raw.decode("utf-8"), object_pairs_hook=strict_object,
                          parse_constant=lambda _: fail("Invalid JSON constant"))

    def route(self, method):
        target = urlsplit(self.path)
        path = target.path.split("/")[1:]
        query = parse_qs(target.query, keep_blank_values=True, max_num_fields=8)
        store = self.server.store
        if path == ["api", "v1", "boxes"]:
            if method == "POST":
                return store.create(self.body())
            return 200, store.search(self.query_value(query, "q", default=""))
        if path[:3] == ["api", "v1", "boxes"]:
            if len(path) == 4 and method == "GET":
                return 200, store.lookup_box(path[3])
            if len(path) == 5 and path[4] == "daily":
                if method == "POST":
                    return store.publish(path[3], self.body())
                return 200, store.daily(path[3], self.query_value(query, "date"))
        if path[:3] == ["api", "v1", "share-codes"]:
            if len(path) == 4 and method == "GET":
                return 200, store.share(unquote(path[3]))
            if len(path) == 5 and path[4] == "claim" and method == "POST":
                fields(self.body(optional=True), ())
                return 200, store.share(unquote(path[3]), claim=True)
        if method == "GET" and len(path) == 2:
            if path[0] == "s":
                workout = store.share(unquote(path[1]))
                code = workout["share_code"]
                return 200, landing_page(workout["track_name"], "课表口令 " + code, "slashwod://share?code=" + code)
            if path[0] == "b":
                box = store.lookup_box(path[1])
                return 200, landing_page(box["name"], box["city"], "slashwod://box?id=" + box["id"])
        raise APIError(404, "Route not found")

    @staticmethod
    def query_value(query, key, *, default=None):
        values = query.get(key, [default])
        if len(values) != 1 or values[0] is None:
            fail(f"Expected one {key} parameter")
        return values[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--db", default="box-channel.sqlite3")
    args = parser.parse_args()
    store = BoxChannel(args.db)
    with ThreadingHTTPServer((args.host, args.port), Handler) as server:
        server.store, server.quiet = store, False
        print(f"Box Channel listening on {args.host}:{server.server_port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
