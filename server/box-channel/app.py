"""SlashWOD public whiteboard channels. Run with Python 3.10 or later."""

import argparse
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import sqlite3
import string
import sys
import time
from contextlib import contextmanager
from datetime import date, datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit
from uuid import UUID, uuid4

MAX_BODY = 256 * 1024
DEFAULT_TRACKS = ["常规团课 WOD", "举重专项", "Open Gym"]
CODE_ALPHABET = string.ascii_uppercase + string.digits
PARTS = ("strengthAndSkill", "wod", "conditioning")


class APIError(Exception):
    def __init__(self, status, message, *, retry_after=None, auth_error=None):
        super().__init__(message)
        self.status = status
        self.retry_after = retry_after
        self.auth_error = auth_error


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


def landing_page(title, subtitle, deep_link, *, share_code=None):
    escaped_title = html.escape(title)
    escaped_sub = html.escape(subtitle)
    escaped_link = html.escape(deep_link, quote=True)
    code_block = ""
    if share_code:
        escaped_code = html.escape(share_code)
        code_block = (
            f'<div class="code-box"><span class="label">课表口令</span>'
            f'<code id="code">{escaped_code}</code>'
            f'<button type="button" onclick="copyCode()">复制口令</button></div>'
            f'<script>function copyCode(){{var t=document.getElementById("code").textContent;'
            f'if(navigator.clipboard){{navigator.clipboard.writeText(t).then(function(){{'
            f'var b=document.querySelector("button");b.textContent="已复制";}});}}}}</script>'
        )
    return (
        '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        f'<title>{escaped_title} · SlashWOD</title>'
        '<style>'
        ':root{color-scheme:light dark;--bg:#F4F2EE;--card:#FFFFFF;--fg:#151618;--muted:#666A70;--accent:#E65100;}'
        '@media(prefers-color-scheme:dark){:root{--bg:#0B0B0D;--card:#18191D;--fg:#F4F4F6;--muted:#9B9FA6;--accent:#FF7043;}}'
        'body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px;'
        'background:var(--bg);color:var(--fg);font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;}'
        'main{width:100%;max-width:420px;background:var(--card);border-radius:20px;padding:28px 24px;'
        'box-shadow:0 8px 30px rgba(0,0,0,.08);box-sizing:border-box;text-align:center;}'
        'h1{margin:0 0 8px;font-size:22px;line-height:1.3;}'
        'p.sub{margin:0 0 20px;color:var(--muted);font-size:15px;}'
        '.code-box{display:flex;align-items:center;justify-content:space-between;gap:12px;margin:0 0 20px;'
        'padding:12px 14px;border-radius:12px;background:rgba(128,128,128,.1);}'
        '.code-box .label{font-size:13px;color:var(--muted);}'
        '.code-box code{font-size:20px;font-weight:700;letter-spacing:2px;}'
        '.code-box button{border:0;border-radius:8px;padding:6px 12px;background:rgba(128,128,128,.2);color:var(--fg);font-size:13px;cursor:pointer;}'
        'a.cta{display:block;padding:14px 18px;border-radius:12px;background:var(--accent);color:#fff;'
        'text-decoration:none;font-weight:600;font-size:16px;}'
        'p.hint{margin:16px 0 0;font-size:12px;color:var(--muted);}'
        '</style></head><body><main>'
        f'<h1>{escaped_title}</h1><p class="sub">{escaped_sub}</p>'
        f'{code_block}'
        f'<a class="cta" href="{escaped_link}">在 SlashWOD 中打开</a>'
        '<p class="hint">若微信内无法直接唤起，请点右上角选择“在默认浏览器中打开”，或复制口令后在 SlashWOD 内导入。</p>'
        '</main></body></html>'
    )


class BoxRateLimiter:
    """SQLite-backed rate limiter preventing spam box creation, write flooding, and share-code brute force."""

    def __init__(
        self,
        db_path,
        *,
        read_rpm=120,
        create_per_hour=5,
        create_global_daily=100,
        publish_rpm=15,
        publish_daily=100,
        publish_global_daily=2000,
        claim_rpm=30,
        clock=None,
    ):
        self.db_path = str(db_path)
        self.read_rpm = read_rpm
        self.create_per_hour = create_per_hour
        self.create_global_daily = create_global_daily
        self.publish_rpm = publish_rpm
        self.publish_daily = publish_daily
        self.publish_global_daily = publish_global_daily
        self.claim_rpm = claim_rpm
        self.clock = clock or (lambda: int(time.time()))
        with self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS box_rate_counters (
                    bucket TEXT PRIMARY KEY,
                    count INTEGER NOT NULL,
                    expires_at INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_box_rate_expires ON box_rate_counters(expires_at);
                """
            )

    @contextmanager
    def _connect(self):
        conn = sqlite3.connect(self.db_path, timeout=5.0, isolation_level=None)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode = WAL")
        conn.execute("PRAGMA busy_timeout = 5000")
        try:
            yield conn
        finally:
            conn.close()

    @staticmethod
    def _bump(conn, bucket, limit, expires_at):
        row = conn.execute("SELECT count FROM box_rate_counters WHERE bucket = ?", (bucket,)).fetchone()
        if row and int(row["count"]) >= limit:
            return False
        conn.execute(
            """
            INSERT INTO box_rate_counters(bucket, count, expires_at) VALUES (?, 1, ?)
            ON CONFLICT(bucket) DO UPDATE SET count = count + 1, expires_at = excluded.expires_at
            """,
            (bucket, expires_at),
        )
        return True

    def check(self, action, actor_id):
        ts = self.clock()
        actor = hashlib.sha256(actor_id.encode("utf-8")).hexdigest()[:24]
        minute = ts // 60
        hour = ts // 3600
        day = datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%d")
        checks = []
        if action == "read":
            checks.append((f"r:{actor}:{minute}", self.read_rpm, (minute + 2) * 60, 60))
        elif action == "create_box":
            checks.append((f"cb:{actor}:{hour}", self.create_per_hour, (hour + 2) * 3600, 3600))
            checks.append((f"cbg:{day}", self.create_global_daily, ts + 2 * 86400, 3600))
        elif action == "publish":
            checks.append((f"pm:{actor}:{minute}", self.publish_rpm, (minute + 2) * 60, 60))
            checks.append((f"pd:{actor}:{day}", self.publish_daily, ts + 2 * 86400, 3600))
            checks.append((f"pg:{day}", self.publish_global_daily, ts + 2 * 86400, 3600))
        elif action == "claim":
            checks.append((f"cl:{actor}:{minute}", self.claim_rpm, (minute + 2) * 60, 60))
        else:
            return

        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            try:
                conn.execute("DELETE FROM box_rate_counters WHERE expires_at < ?", (ts,))
                for bucket, limit, expires_at, retry_after in checks:
                    if not self._bump(conn, bucket, limit, expires_at):
                        conn.execute("ROLLBACK")
                        raise APIError(429, "Too many requests", retry_after=retry_after)
                conn.execute("COMMIT")
            except Exception:
                if conn.in_transaction:
                    conn.execute("ROLLBACK")
                raise


class BoxAttestVerifier:
    """Optional App Attest verifier for box-channel write endpoints sharing ai-proxy SQLite DB."""

    def __init__(self, ai_proxy_db_path, app_id, *, dev_bypass_token=None, clock=None):
        self.db_path = str(ai_proxy_db_path)
        self.app_id = app_id
        self.dev_bypass_token = dev_bypass_token
        self.clock = clock or (lambda: int(time.time()))
        ai_proxy_dir = str(Path(__file__).resolve().parent.parent / "ai-proxy")
        if ai_proxy_dir not in sys.path:
            sys.path.insert(0, ai_proxy_dir)
        import attestation as _att

        self._att = _att

    @contextmanager
    def _connect(self):
        conn = sqlite3.connect(self.db_path, timeout=5.0, isolation_level=None)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA busy_timeout = 5000")
        try:
            yield conn
        finally:
            conn.close()

    def verify_write(self, *, method, path, headers, raw_body):
        lower = {k.lower(): v.strip() for k, v in headers.items()}
        dev_token = lower.get("x-slashwod-dev-token", "")
        if self.dev_bypass_token and dev_token and hmac.compare_digest(dev_token, self.dev_bypass_token):
            return "dev-bypass"

        key_id = lower.get("x-slashwod-key-id", "")
        challenge = lower.get("x-slashwod-challenge", "")
        assertion = lower.get("x-slashwod-assertion", "")
        if not key_id or not challenge or not assertion:
            raise APIError(401, "Missing App Attest headers", auth_error="missing_attestation_headers")

        ts = self.clock()
        with self._connect() as conn:
            row = conn.execute(
                "SELECT public_key_pem, sign_count FROM attested_devices WHERE key_id = ?",
                (key_id,),
            ).fetchone()
            if row is None:
                raise APIError(401, "Device key is not attested", auth_error="device_not_attested")
            public_key_pem = row["public_key_pem"]
            last_sign_count = int(row["sign_count"])

            conn.execute("BEGIN IMMEDIATE")
            try:
                cur = conn.execute(
                    "DELETE FROM challenges WHERE challenge = ? AND expires_at >= ?",
                    (challenge, ts),
                )
                consumed = cur.rowcount == 1
                conn.execute("COMMIT")
            except Exception:
                if conn.in_transaction:
                    conn.execute("ROLLBACK")
                raise
            if not consumed:
                raise APIError(401, "Invalid or expired challenge", auth_error="invalid_challenge")

        client_data_hash = self._att.compute_request_client_data_hash(challenge, method, path, raw_body)
        try:
            verified = self._att.verify_assertion(
                assertion_b64=assertion,
                public_key_pem=public_key_pem,
                last_sign_count=last_sign_count,
                app_id=self.app_id,
                client_data_hash=client_data_hash,
            )
        except self._att.AttestationError as exc:
            raise APIError(401, str(exc), auth_error="invalid_assertion") from exc

        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            try:
                cur = conn.execute(
                    "UPDATE attested_devices SET sign_count = ?, last_used_at = ? WHERE key_id = ? AND sign_count < ?",
                    (verified.sign_count, ts, key_id, verified.sign_count),
                )
                if cur.rowcount != 1:
                    conn.execute("ROLLBACK")
                    raise APIError(401, "Replayed assertion", auth_error="replayed_assertion")
                conn.execute("COMMIT")
            except Exception:
                if conn.in_transaction:
                    conn.execute("ROLLBACK")
                raise
        return f"key:{key_id}"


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
        retry_after = None
        auth_error = None
        try:
            status, payload = self.route(method)
        except APIError as error:
            status, payload = error.status, {"error": str(error)}
            retry_after = error.retry_after
            auth_error = error.auth_error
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
        if retry_after is not None:
            self.send_header("Retry-After", str(retry_after))
        if auth_error:
            self.send_header("X-SlashWOD-Auth-Error", auth_error)
        self.end_headers()
        self.wfile.write(data)

    def _client_ip(self):
        if getattr(self.server, "trust_proxy_headers", False):
            forwarded = self.headers.get("X-Forwarded-For", "").strip()
            if forwarded:
                # Single trusted reverse proxy writes/appends the real peer IP on the right;
                # ignore X-Real-IP so proxies that only manage X-Forwarded-For cannot be spoofed.
                parts = [part.strip() for part in forwarded.split(",") if part.strip()]
                if parts:
                    return parts[-1]
        return self.client_address[0] if self.client_address else "unknown"

    def _check_rate(self, action, actor=None):
        limiter = getattr(self.server, "rate_limiter", None)
        if limiter is not None:
            limiter.check(action, actor or self._client_ip())

    def body_with_raw(self, *, optional=False):
        lengths = self.headers.get_all("Content-Length", [])
        if self.headers.get("Transfer-Encoding") or len(lengths) > 1:
            fail("Unsupported request framing")
        if not lengths and optional:
            return {}, b""
        if not lengths or not re.fullmatch(r"[0-9]{1,12}", lengths[0]):
            fail("Invalid Content-Length")
        length = int(lengths[0])
        if length > MAX_BODY:
            raise APIError(413, "Request body exceeds 256 KiB")
        if not length and optional:
            return {}, b""
        if self.headers.get_content_type() != "application/json":
            raise APIError(415, "Expected application/json")
        raw = self.rfile.read(length)
        if len(raw) != length:
            fail("Incomplete request body")
        parsed = json.loads(raw.decode("utf-8"), object_pairs_hook=strict_object,
                            parse_constant=lambda _: fail("Invalid JSON constant"))
        return parsed, raw

    def body(self, *, optional=False):
        parsed, _ = self.body_with_raw(optional=optional)
        return parsed

    def _verify_write_attestation(self, method, raw_path, raw_body):
        verifier = getattr(self.server, "attest_verifier", None)
        if verifier is None:
            return self._client_ip()
        hdrs = {k: v for k, v in self.headers.items()}
        return verifier.verify_write(method=method, path=raw_path, headers=hdrs, raw_body=raw_body)

    def route(self, method):
        target = urlsplit(self.path)
        raw_path = target.path
        path = raw_path.split("/")[1:]
        query = parse_qs(target.query, keep_blank_values=True, max_num_fields=8)
        store = self.server.store
        if method == "GET" and path == ["healthz"]:
            return 200, {"status": "ok"}
        if path == ["api", "v1", "boxes"]:
            if method == "POST":
                payload, raw_body = self.body_with_raw()
                actor = self._verify_write_attestation(method, raw_path, raw_body)
                self._check_rate("create_box", actor)
                return store.create(payload)
            self._check_rate("read")
            return 200, store.search(self.query_value(query, "q", default=""))
        if path[:3] == ["api", "v1", "boxes"]:
            if len(path) == 4 and method == "GET":
                self._check_rate("read")
                return 200, store.lookup_box(path[3])
            if len(path) == 5 and path[4] == "daily":
                if method == "POST":
                    payload, raw_body = self.body_with_raw()
                    actor = self._verify_write_attestation(method, raw_path, raw_body)
                    self._check_rate("publish", actor)
                    return store.publish(path[3], payload)
                self._check_rate("read")
                return 200, store.daily(path[3], self.query_value(query, "date"))
        if path[:3] == ["api", "v1", "share-codes"]:
            if len(path) == 4 and method == "GET":
                self._check_rate("read")
                return 200, store.share(unquote(path[3]))
            if len(path) == 5 and path[4] == "claim" and method == "POST":
                fields(self.body(optional=True), ())
                self._check_rate("claim")
                return 200, store.share(unquote(path[3]), claim=True)
        if method == "GET" and len(path) == 2:
            if path[0] == "s":
                self._check_rate("read")
                workout = store.share(unquote(path[1]))
                code = workout["share_code"]
                return 200, landing_page(
                    workout["track_name"],
                    f"{workout['box_name']} · {workout['workout_date']}",
                    "slashwod://share?code=" + code,
                    share_code=code,
                )
            if path[0] == "b":
                self._check_rate("read")
                box = store.lookup_box(path[1])
                return 200, landing_page(box["name"], box["city"], "slashwod://box?id=" + box["id"])
        raise APIError(404, "Route not found")

    @staticmethod
    def query_value(query, key, *, default=None):
        values = query.get(key, [default])
        if len(values) != 1 or values[0] is None:
            fail(f"Expected one {key} parameter")
        return values[0]


def _env_int(name, default):
    raw = os.environ.get(name, "").strip()
    return int(raw) if raw else default


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default=os.environ.get("SLASHWOD_BOX_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=_env_int("SLASHWOD_BOX_PORT", 8080))
    parser.add_argument("--db", default=os.environ.get("SLASHWOD_BOX_DB", "box-channel.sqlite3"))
    parser.add_argument("--require-attest", action="store_true",
                        default=os.environ.get("SLASHWOD_BOX_REQUIRE_ATTEST", "0") == "1")
    parser.add_argument("--ai-proxy-db", default=os.environ.get("SLASHWOD_PROXY_DB", ""))
    parser.add_argument("--app-id", default=os.environ.get("SLASHWOD_APP_ID", ""))
    parser.add_argument("--trust-proxy-headers", action="store_true",
                        default=os.environ.get("SLASHWOD_TRUST_PROXY_HEADERS", "0") == "1")
    args = parser.parse_args()

    store = BoxChannel(args.db)
    limiter = BoxRateLimiter(
        args.db,
        read_rpm=_env_int("SLASHWOD_BOX_READ_RPM", 120),
        create_per_hour=_env_int("SLASHWOD_BOX_CREATE_PER_HOUR", 5),
        create_global_daily=_env_int("SLASHWOD_BOX_CREATE_GLOBAL_DAILY", 100),
        publish_rpm=_env_int("SLASHWOD_BOX_PUBLISH_RPM", 15),
        publish_daily=_env_int("SLASHWOD_BOX_PUBLISH_DAILY", 100),
        publish_global_daily=_env_int("SLASHWOD_BOX_PUBLISH_GLOBAL_DAILY", 2000),
        claim_rpm=_env_int("SLASHWOD_BOX_CLAIM_RPM", 30),
    )
    verifier = None
    if args.require_attest:
        if not args.ai_proxy_db or not args.app_id:
            raise SystemExit("--require-attest requires --ai-proxy-db (SLASHWOD_PROXY_DB) and --app-id (SLASHWOD_APP_ID)")
        verifier = BoxAttestVerifier(
            args.ai_proxy_db,
            args.app_id,
            dev_bypass_token=os.environ.get("SLASHWOD_DEV_BYPASS_TOKEN", "").strip() or None,
        )

    with ThreadingHTTPServer((args.host, args.port), Handler) as server:
        server.store = store
        server.rate_limiter = limiter
        server.attest_verifier = verifier
        server.trust_proxy_headers = args.trust_proxy_headers
        server.quiet = False
        print(
            f"Box Channel listening on {args.host}:{server.server_port} "
            f"(attest_writes={verifier is not None})",
            flush=True,
        )
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
