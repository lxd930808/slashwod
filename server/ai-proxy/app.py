"""SlashWOD AI proxy with Apple App Attest verification and SQLite rate limiting.

Runs with Python 3.10+ standard library, SQLite, and OpenSSL CLI (zero pip dependencies).
Keeps DEEPSEEK_API_KEY strictly on the server and never logs request/response bodies.
"""

from __future__ import annotations

import argparse
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import hmac
import json
import os
import secrets
import sqlite3
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Callable
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from attestation import (
    AttestationError,
    compute_request_client_data_hash,
    verify_assertion,
    verify_attestation,
)


DEEPSEEK_ENDPOINT = "https://api.deepseek.com/chat/completions"
MAX_CHAT_BODY_BYTES = 12 * 1024 * 1024  # 12 MiB (covers up to 12 compressed whiteboard images)
MAX_CONTROL_BODY_BYTES = 64 * 1024  # 64 KiB for challenge / attestation
MAX_UPSTREAM_RESPONSE_BYTES = 4 * 1024 * 1024
CHALLENGE_TTL_SECONDS = 120
DEFAULT_ALLOWED_MODELS = (
    "deepseek-flash",
    "deepseek-v4-pro",
    "deepseek-v4-flash",
    "deepseek-v4-flash-vision-exp",
)
ALLOWED_CHAT_TOP_LEVEL_FIELDS = frozenset(
    {"model", "messages", "stream", "thinking", "reasoning_effort", "response_format"}
)


class ProxyError(Exception):
    def __init__(self, status: int, code: str, message: str, *, retry_after: int | None = None):
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message
        self.retry_after = retry_after


@dataclass(frozen=True)
class ProxyConfig:
    db_path: str
    deepseek_api_key: str
    app_id: str
    root_ca_pem_path: str
    allowed_models: frozenset[str] = frozenset(DEFAULT_ALLOWED_MODELS)
    allow_development_attest: bool = False
    device_rpm: int = 10
    device_daily_limit: int = 60
    global_daily_limit: int = 1000
    challenge_rpm_per_ip: int = 30
    upstream_timeout_seconds: int = 150
    upstream_endpoint: str = DEEPSEEK_ENDPOINT
    dev_bypass_token: str | None = None
    trust_proxy_headers: bool = False


class _NoRedirectHandler(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def forward_to_deepseek(
    body: bytes,
    *,
    api_key: str,
    endpoint: str = DEEPSEEK_ENDPOINT,
    timeout: int = 150,
) -> tuple[int, bytes]:
    if not api_key or api_key == "LOCAL_ONLY_REPLACE_ME":
        raise ProxyError(503, "upstream_unconfigured", "AI service is not configured on server")
    req = Request(
        endpoint,
        data=body,
        method="POST",
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "SlashWOD-AI-Proxy/1.0",
        },
    )
    opener = build_opener(_NoRedirectHandler())
    try:
        with opener.open(req, timeout=timeout) as resp:
            status = resp.status
            data = resp.read(MAX_UPSTREAM_RESPONSE_BYTES + 1)
            if len(data) > MAX_UPSTREAM_RESPONSE_BYTES:
                raise ProxyError(502, "upstream_too_large", "Upstream response exceeded limit")
            return status, data
    except HTTPError as exc:
        code = exc.code
        # Never leak raw upstream auth/error internals to public clients.
        if code in (401, 403):
            raise ProxyError(503, "upstream_auth_error", "Upstream AI provider unavailable") from exc
        if code == 429:
            raise ProxyError(429, "upstream_rate_limited", "Upstream rate limited", retry_after=30) from exc
        if 500 <= code <= 599:
            raise ProxyError(502, "upstream_error", "Upstream AI provider error") from exc
        raise ProxyError(502, "upstream_rejected", "Upstream rejected request") from exc
    except TimeoutError as exc:
        raise ProxyError(504, "upstream_timeout", "Upstream AI provider timed out") from exc
    except URLError as exc:
        raise ProxyError(502, "upstream_unreachable", "Failed to reach upstream AI provider") from exc


UpstreamSender = Callable[[bytes], tuple[int, bytes]]


class ProxyStore:
    def __init__(self, db_path: str):
        self.db_path = db_path
        parent = os.path.dirname(os.path.abspath(db_path))
        if parent:
            os.makedirs(parent, exist_ok=True)
        with self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS attested_devices (
                    key_id TEXT PRIMARY KEY,
                    public_key_pem TEXT NOT NULL,
                    environment TEXT NOT NULL,
                    sign_count INTEGER NOT NULL,
                    created_at INTEGER NOT NULL,
                    last_used_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS challenges (
                    challenge TEXT PRIMARY KEY,
                    created_at INTEGER NOT NULL,
                    expires_at INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_challenges_expires ON challenges(expires_at);
                CREATE TABLE IF NOT EXISTS rate_counters (
                    bucket TEXT PRIMARY KEY,
                    count INTEGER NOT NULL,
                    expires_at INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_rate_expires ON rate_counters(expires_at);
                """
            )

    @contextmanager
    def _connect(self):
        conn = sqlite3.connect(self.db_path, timeout=10.0, isolation_level=None)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA synchronous=NORMAL")
        conn.execute("PRAGMA busy_timeout=5000")
        try:
            yield conn
        finally:
            conn.close()

    @staticmethod
    def _day_bucket(ts: int) -> str:
        return datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%d")

    @staticmethod
    def _minute_bucket(ts: int) -> int:
        return ts // 60

    def _increment_counter_in_tx(
        self, conn: sqlite3.Connection, bucket: str, limit: int, expires_at: int
    ) -> bool:
        row = conn.execute("SELECT count FROM rate_counters WHERE bucket = ?", (bucket,)).fetchone()
        current = int(row["count"]) if row else 0
        if current >= limit:
            return False
        conn.execute(
            """
            INSERT INTO rate_counters(bucket, count, expires_at)
            VALUES (?, 1, ?)
            ON CONFLICT(bucket) DO UPDATE SET count = count + 1, expires_at = excluded.expires_at
            """,
            (bucket, expires_at),
        )
        return True

    def issue_challenge(self, *, client_ip: str, ip_rpm_limit: int, now_ts: int) -> tuple[str, int]:
        ip_hash = hashlib.sha256(client_ip.encode("utf-8")).hexdigest()[:24]
        minute = self._minute_bucket(now_ts)
        bucket = f"chg:{ip_hash}:{minute}"
        challenge = secrets.token_urlsafe(32)
        expires_at = now_ts + CHALLENGE_TTL_SECONDS
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            try:
                conn.execute("DELETE FROM challenges WHERE expires_at < ?", (now_ts,))
                conn.execute("DELETE FROM rate_counters WHERE expires_at < ?", (now_ts,))
                if not self._increment_counter_in_tx(conn, bucket, ip_rpm_limit, (minute + 2) * 60):
                    conn.execute("ROLLBACK")
                    raise ProxyError(429, "challenge_rate_limited", "Too many challenge requests", retry_after=60)
                conn.execute(
                    "INSERT INTO challenges(challenge, created_at, expires_at) VALUES (?, ?, ?)",
                    (challenge, now_ts, expires_at),
                )
                conn.execute("COMMIT")
            except Exception:
                if conn.in_transaction:
                    conn.execute("ROLLBACK")
                raise
        return challenge, expires_at

    def consume_challenge(self, challenge: str, now_ts: int) -> bool:
        if not challenge or len(challenge) > 128:
            return False
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            try:
                cur = conn.execute(
                    "DELETE FROM challenges WHERE challenge = ? AND expires_at >= ?",
                    (challenge, now_ts),
                )
                consumed = cur.rowcount == 1
                conn.execute("COMMIT")
                return consumed
            except Exception:
                if conn.in_transaction:
                    conn.execute("ROLLBACK")
                raise

    def save_device(self, *, key_id: str, public_key_pem: str, environment: str, now_ts: int) -> None:
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            try:
                existing = conn.execute(
                    "SELECT key_id FROM attested_devices WHERE key_id = ?", (key_id,)
                ).fetchone()
                if existing is not None:
                    conn.execute("ROLLBACK")
                    raise ProxyError(409, "key_already_attested", "Device key is already registered")
                conn.execute(
                    """
                    INSERT INTO attested_devices(key_id, public_key_pem, environment, sign_count, created_at, last_used_at)
                    VALUES (?, ?, ?, 0, ?, ?)
                    """,
                    (key_id, public_key_pem, environment, now_ts, now_ts),
                )
                conn.execute("COMMIT")
            except Exception:
                if conn.in_transaction:
                    conn.execute("ROLLBACK")
                raise

    def get_device(self, key_id: str) -> dict[str, Any] | None:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT key_id, public_key_pem, environment, sign_count FROM attested_devices WHERE key_id = ?",
                (key_id,),
            ).fetchone()
            return dict(row) if row else None

    def commit_assertion_and_consume_quota(
        self,
        *,
        key_id: str,
        new_sign_count: int | None,
        device_rpm: int,
        device_daily_limit: int,
        global_daily_limit: int,
        now_ts: int,
    ) -> None:
        """Atomically advance sign_count (if App Attest) and enforce per-device + global quotas."""
        day = self._day_bucket(now_ts)
        minute = self._minute_bucket(now_ts)
        day_expires = now_ts + 2 * 86400
        min_expires = (minute + 2) * 60
        key_hash = hashlib.sha256(key_id.encode("utf-8")).hexdigest()[:24]

        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            try:
                conn.execute("DELETE FROM rate_counters WHERE expires_at < ?", (now_ts,))
                if new_sign_count is not None:
                    cur = conn.execute(
                        """
                        UPDATE attested_devices
                        SET sign_count = ?, last_used_at = ?
                        WHERE key_id = ? AND sign_count < ?
                        """,
                        (new_sign_count, now_ts, key_id, new_sign_count),
                    )
                    if cur.rowcount != 1:
                        conn.execute("ROLLBACK")
                        raise ProxyError(401, "replayed_assertion", "Assertion counter did not advance")

                if not self._increment_counter_in_tx(
                    conn, f"dev_min:{key_hash}:{minute}", device_rpm, min_expires
                ):
                    conn.execute("ROLLBACK")
                    raise ProxyError(429, "device_rpm_limited", "Too many requests from this device", retry_after=60)

                if not self._increment_counter_in_tx(
                    conn, f"dev_day:{key_hash}:{day}", device_daily_limit, day_expires
                ):
                    conn.execute("ROLLBACK")
                    raise ProxyError(429, "device_daily_limited", "Daily device quota reached", retry_after=3600)

                if not self._increment_counter_in_tx(
                    conn, f"global_day:{day}", global_daily_limit, day_expires
                ):
                    conn.execute("ROLLBACK")
                    raise ProxyError(429, "global_daily_limited", "Service daily quota reached", retry_after=3600)

                conn.execute("COMMIT")
            except Exception:
                if conn.in_transaction:
                    conn.execute("ROLLBACK")
                raise


class AIProxyService:
    def __init__(
        self,
        config: ProxyConfig,
        *,
        upstream: UpstreamSender | None = None,
        clock: Callable[[], int] | None = None,
    ):
        self.config = config
        self.store = ProxyStore(config.db_path)
        self.clock = clock or (lambda: int(time.time()))
        self.upstream: UpstreamSender = upstream or (
            lambda body: forward_to_deepseek(
                body,
                api_key=config.deepseek_api_key,
                endpoint=config.upstream_endpoint,
                timeout=config.upstream_timeout_seconds,
            )
        )

    def handle_challenge(self, client_ip: str) -> dict[str, Any]:
        now_ts = self.clock()
        challenge, expires_at = self.store.issue_challenge(
            client_ip=client_ip,
            ip_rpm_limit=self.config.challenge_rpm_per_ip,
            now_ts=now_ts,
        )
        return {"challenge": challenge, "expires_in": max(1, expires_at - now_ts)}

    def handle_attest(self, raw_body: bytes) -> dict[str, Any]:
        payload = self._parse_json_object(raw_body)
        key_id = self._require_str(payload, "key_id", max_len=128)
        challenge = self._require_str(payload, "challenge", max_len=128)
        attestation = self._require_str(payload, "attestation", max_len=32768)

        now_ts = self.clock()
        if not self.store.consume_challenge(challenge, now_ts):
            raise ProxyError(401, "invalid_challenge", "Challenge is missing, expired, or already used")

        try:
            verified = verify_attestation(
                key_id_b64=key_id,
                challenge=challenge,
                attestation_b64=attestation,
                app_id=self.config.app_id,
                root_ca_pem_path=self.config.root_ca_pem_path,
                allow_development=self.config.allow_development_attest,
            )
        except AttestationError as exc:
            raise ProxyError(401, "invalid_attestation", str(exc)) from exc

        self.store.save_device(
            key_id=verified.key_id,
            public_key_pem=verified.public_key_pem,
            environment=verified.environment,
            now_ts=now_ts,
        )
        return {"status": "attested", "environment": verified.environment}

    def handle_chat_completions(
        self,
        *,
        path: str,
        headers: dict[str, str],
        raw_body: bytes,
    ) -> tuple[int, bytes, str]:
        now_ts = self.clock()
        lower_headers = {k.lower(): v.strip() for k, v in headers.items()}

        # Validate body JSON & model whitelist before burning quota or calling upstream.
        sanitized_body, model_name = self._validate_chat_body(raw_body)

        dev_token = lower_headers.get("x-slashwod-dev-token", "")
        if (
            self.config.dev_bypass_token
            and dev_token
            and hmac.compare_digest(dev_token, self.config.dev_bypass_token)
        ):
            self.store.commit_assertion_and_consume_quota(
                key_id="dev-bypass",
                new_sign_count=None,
                device_rpm=self.config.device_rpm,
                device_daily_limit=self.config.device_daily_limit,
                global_daily_limit=self.config.global_daily_limit,
                now_ts=now_ts,
            )
            status, response_body = self.upstream(sanitized_body)
            return status, response_body, model_name

        key_id = lower_headers.get("x-slashwod-key-id", "")
        challenge = lower_headers.get("x-slashwod-challenge", "")
        assertion = lower_headers.get("x-slashwod-assertion", "")
        if not key_id or not challenge or not assertion:
            raise ProxyError(401, "missing_attestation_headers", "Missing App Attest request headers")

        device = self.store.get_device(key_id)
        if device is None:
            raise ProxyError(401, "device_not_attested", "Device key is not attested")

        if not self.store.consume_challenge(challenge, now_ts):
            raise ProxyError(401, "invalid_challenge", "Challenge is missing, expired, or already used")

        # Bind signature to exact raw_body bytes sent by the client.
        client_data_hash = compute_request_client_data_hash(challenge, "POST", path, raw_body)
        try:
            verified = verify_assertion(
                assertion_b64=assertion,
                public_key_pem=device["public_key_pem"],
                last_sign_count=int(device["sign_count"]),
                app_id=self.config.app_id,
                client_data_hash=client_data_hash,
            )
        except AttestationError as exc:
            raise ProxyError(401, "invalid_assertion", str(exc)) from exc

        self.store.commit_assertion_and_consume_quota(
            key_id=key_id,
            new_sign_count=verified.sign_count,
            device_rpm=self.config.device_rpm,
            device_daily_limit=self.config.device_daily_limit,
            global_daily_limit=self.config.global_daily_limit,
            now_ts=now_ts,
        )

        status, response_body = self.upstream(sanitized_body)
        return status, response_body, model_name

    @staticmethod
    def _parse_json_object(raw_body: bytes) -> dict[str, Any]:
        try:
            obj = json.loads(raw_body.decode("utf-8"))
        except Exception as exc:
            raise ProxyError(400, "invalid_json", "Request body must be valid UTF-8 JSON") from exc
        if not isinstance(obj, dict):
            raise ProxyError(400, "invalid_json", "Request body must be a JSON object")
        return obj

    @staticmethod
    def _require_str(payload: dict[str, Any], field: str, *, max_len: int) -> str:
        value = payload.get(field)
        if not isinstance(value, str) or not value.strip() or len(value) > max_len:
            raise ProxyError(400, "invalid_field", f"Missing or invalid field: {field}")
        return value.strip()

    def _validate_chat_body(self, raw_body: bytes) -> tuple[bytes, str]:
        payload = self._parse_json_object(raw_body)
        unknown = set(payload.keys()) - ALLOWED_CHAT_TOP_LEVEL_FIELDS
        if unknown:
            raise ProxyError(400, "unsupported_fields", "Request contains unsupported fields")

        model = payload.get("model")
        if not isinstance(model, str) or model not in self.config.allowed_models:
            raise ProxyError(400, "disallowed_model", "Requested model is not allowed")

        if payload.get("stream", False) is not False:
            raise ProxyError(400, "streaming_disabled", "Streaming responses are not enabled")

        messages = payload.get("messages")
        if not isinstance(messages, list) or not (1 <= len(messages) <= 16):
            raise ProxyError(400, "invalid_messages", "messages must be a non-empty list")
        for msg in messages:
            if not isinstance(msg, dict) or msg.get("role") not in ("system", "user", "assistant"):
                raise ProxyError(400, "invalid_messages", "Invalid message entry")
            if "content" not in msg:
                raise ProxyError(400, "invalid_messages", "Message missing content")

        # Forward exact validated bytes so nothing unintended is injected.
        return raw_body, model


def make_handler(service: AIProxyService):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args: Any) -> None:
            # Suppress default stderr logging; we emit redacted metadata logs explicitly.
            return

        def _client_ip(self) -> str:
            if service.config.trust_proxy_headers:
                forwarded = self.headers.get("X-Forwarded-For", "").strip()
                if forwarded:
                    # Single trusted reverse proxy writes/appends the real peer IP on the right;
                    # ignore X-Real-IP so proxies that only manage X-Forwarded-For cannot be spoofed.
                    parts = [part.strip() for part in forwarded.split(",") if part.strip()]
                    if parts:
                        return parts[-1]
            return self.client_address[0] if self.client_address else "unknown"

        def _read_body(self, max_bytes: int) -> bytes:
            raw_len = self.headers.get("Content-Length")
            if raw_len is None:
                raise ProxyError(411, "length_required", "Content-Length header is required")
            try:
                length = int(raw_len)
            except ValueError as exc:
                raise ProxyError(400, "invalid_length", "Invalid Content-Length") from exc
            if length < 0 or length > max_bytes:
                raise ProxyError(413, "payload_too_large", "Request body exceeds maximum allowed size")
            data = self.rfile.read(length) if length else b""
            if len(data) != length:
                raise ProxyError(400, "truncated_body", "Incomplete request body")
            return data

        def _send_json(
            self,
            status: int,
            body: dict[str, Any],
            *,
            retry_after: int | None = None,
            auth_error: str | None = None,
        ) -> None:
            raw = json.dumps(body, ensure_ascii=False).encode("utf-8")
            self._send_raw(status, raw, retry_after=retry_after, auth_error=auth_error)

        def _send_raw(
            self,
            status: int,
            raw: bytes,
            *,
            retry_after: int | None = None,
            auth_error: str | None = None,
        ) -> None:
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "no-store")
            if retry_after is not None:
                self.send_header("Retry-After", str(retry_after))
            if auth_error:
                self.send_header("X-SlashWOD-Auth-Error", auth_error)
            self.end_headers()
            self.wfile.write(raw)

        @staticmethod
        def _emit_meta_log(path: str, status: int, started: float, *, model: str = "-", code: str = "ok") -> None:
            ms = int((time.monotonic() - started) * 1000)
            ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            sys.stderr.write(f"{ts} path={path} status={status} duration_ms={ms} model={model} code={code}\n")

        def do_GET(self) -> None:
            path = urlsplit(self.path).path
            if path == "/healthz":
                self._send_json(200, {"status": "ok"})
                return
            self._send_json(404, {"error": "not_found"})

        def do_POST(self) -> None:
            started = time.monotonic()
            path = urlsplit(self.path).path
            model = "-"
            try:
                if path == "/api/v1/ai/challenge":
                    _ = self._read_body(MAX_CONTROL_BODY_BYTES)
                    result = service.handle_challenge(self._client_ip())
                    self._send_json(200, result)
                    self._emit_meta_log(path, 200, started)
                    return

                if path == "/api/v1/ai/attest":
                    body = self._read_body(MAX_CONTROL_BODY_BYTES)
                    result = service.handle_attest(body)
                    self._send_json(200, result)
                    self._emit_meta_log(path, 200, started)
                    return

                if path == "/api/v1/ai/chat/completions":
                    body = self._read_body(MAX_CHAT_BODY_BYTES)
                    hdrs = {k: v for k, v in self.headers.items()}
                    status, resp_bytes, model = service.handle_chat_completions(
                        path=path, headers=hdrs, raw_body=body
                    )
                    self._send_raw(status, resp_bytes)
                    self._emit_meta_log(path, status, started, model=model)
                    return

                self._send_json(404, {"error": "not_found"})
                self._emit_meta_log(path, 404, started, code="not_found")
            except ProxyError as exc:
                self._send_json(
                    exc.status,
                    {"error": exc.code, "message": exc.message},
                    retry_after=exc.retry_after,
                    auth_error=exc.code if exc.status == 401 else None,
                )
                self._emit_meta_log(path, exc.status, started, model=model, code=exc.code)
            except Exception:
                self._send_json(500, {"error": "internal_error", "message": "Internal proxy error"})
                self._emit_meta_log(path, 500, started, model=model, code="internal_error")

    return Handler


def create_server(host: str, port: int, service: AIProxyService) -> ThreadingHTTPServer:
    return ThreadingHTTPServer((host, port), make_handler(service))


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name, "").strip()
    return int(raw) if raw else default


def main() -> None:
    parser = argparse.ArgumentParser(description="SlashWOD AI Proxy Server")
    parser.add_argument("--host", default=os.environ.get("SLASHWOD_PROXY_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=_env_int("SLASHWOD_PROXY_PORT", 8081))
    parser.add_argument("--db", default=os.environ.get("SLASHWOD_PROXY_DB", "./ai-proxy.sqlite3"))
    parser.add_argument("--app-id", default=os.environ.get("SLASHWOD_APP_ID", ""))
    parser.add_argument("--root-ca", default=os.environ.get("APPLE_APP_ATTEST_ROOT_CA", ""))
    parser.add_argument(
        "--allow-development",
        action="store_true",
        default=os.environ.get("SLASHWOD_ALLOW_DEV_ATTEST", "0") == "1",
    )
    args = parser.parse_args()

    api_key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    if not api_key:
        raise SystemExit("DEEPSEEK_API_KEY environment variable is required")
    if not args.app_id:
        raise SystemExit("SLASHWOD_APP_ID (e.g. TEAMID.com.slashwod.SlashWOD) is required")
    if not args.root_ca or not os.path.isfile(args.root_ca):
        raise SystemExit("APPLE_APP_ATTEST_ROOT_CA must point to the Apple App Attest Root CA PEM file")

    models_raw = os.environ.get("SLASHWOD_ALLOWED_MODELS", "").strip()
    allowed_models = (
        frozenset(m.strip() for m in models_raw.split(",") if m.strip())
        if models_raw
        else frozenset(DEFAULT_ALLOWED_MODELS)
    )

    config = ProxyConfig(
        db_path=args.db,
        deepseek_api_key=api_key,
        app_id=args.app_id,
        root_ca_pem_path=args.root_ca,
        allowed_models=allowed_models,
        allow_development_attest=args.allow_development,
        device_rpm=_env_int("SLASHWOD_DEVICE_RPM", 10),
        device_daily_limit=_env_int("SLASHWOD_DEVICE_DAILY_LIMIT", 60),
        global_daily_limit=_env_int("SLASHWOD_GLOBAL_DAILY_LIMIT", 1000),
        challenge_rpm_per_ip=_env_int("SLASHWOD_CHALLENGE_RPM_PER_IP", 30),
        upstream_timeout_seconds=_env_int("SLASHWOD_UPSTREAM_TIMEOUT", 150),
        dev_bypass_token=os.environ.get("SLASHWOD_DEV_BYPASS_TOKEN", "").strip() or None,
        trust_proxy_headers=os.environ.get("SLASHWOD_TRUST_PROXY_HEADERS", "0") == "1",
    )
    service = AIProxyService(config)
    server = create_server(args.host, args.port, service)
    sys.stderr.write(
        f"SlashWOD AI proxy listening on http://{args.host}:{args.port} "
        f"(app_id={config.app_id}, dev_attest={config.allow_development_attest})\n"
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
