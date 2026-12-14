"""End-to-end cryptographic and security tests for SlashWOD AI proxy.

Uses system OpenSSL CLI to synthesize a real P-256 Root CA -> Intermediate CA ->
App Attest Leaf Certificate (with OID 1.2.840.113635.100.8.2 nonce extension),
real CBOR attestation objects, and real ECDSA-SHA256 P-256 assertions.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).resolve().parent))

import app as proxy_app
import attestation as att


# ---------------------------------------------------------------------------
# Minimal CBOR encoder for test fixtures
# ---------------------------------------------------------------------------

def _cbor_head(major: int, n: int) -> bytes:
    prefix = major << 5
    if n < 24:
        return bytes([prefix | n])
    if n < 256:
        return bytes([prefix | 24, n])
    if n < 65536:
        return struct.pack(">BH", prefix | 25, n)
    return struct.pack(">BI", prefix | 26, n)


def encode_cbor(value) -> bytes:
    if isinstance(value, int) and not isinstance(value, bool):
        if value >= 0:
            return _cbor_head(0, value)
        return _cbor_head(1, -1 - value)
    if isinstance(value, bytes):
        return _cbor_head(2, len(value)) + value
    if isinstance(value, str):
        raw = value.encode("utf-8")
        return _cbor_head(3, len(raw)) + raw
    if isinstance(value, list):
        return _cbor_head(4, len(value)) + b"".join(encode_cbor(v) for v in value)
    if isinstance(value, dict):
        return _cbor_head(5, len(value)) + b"".join(
            encode_cbor(k) + encode_cbor(v) for k, v in value.items()
        )
    raise TypeError(f"Unsupported CBOR test type: {type(value)}")


def _run_openssl(args: list[str], *, input_bytes: bytes | None = None) -> bytes:
    proc = subprocess.run(
        ["openssl", *args],
        input=input_bytes,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"openssl {' '.join(args)} failed: {proc.stderr.decode('utf-8', errors='replace')}")
    return proc.stdout


def _der_len(n: int) -> bytes:
    if n < 0x80:
        return bytes([n])
    raw = n.to_bytes((n.bit_length() + 7) // 8, "big")
    return bytes([0x80 | len(raw)]) + raw


def _der_tlv(tag: int, body: bytes) -> bytes:
    return bytes([tag]) + _der_len(len(body)) + body


def _encode_apple_nonce_ext_der(nonce32: bytes) -> bytes:
    # SEQUENCE { [1] EXPLICIT OCTET STRING(32) }
    oct_str = _der_tlv(0x04, nonce32)
    ctx_1 = _der_tlv(0xA1, oct_str)
    return _der_tlv(0x30, ctx_1)


class SyntheticAppAttestPKI:
    """Generates a real P-256 Root CA + Intermediate CA + Device Attest Key & Cert."""

    def __init__(self, workdir: Path):
        self.dir = workdir
        self.root_key = self.dir / "root.key.pem"
        self.root_cert = self.dir / "root.cert.pem"
        self.inter_key = self.dir / "inter.key.pem"
        self.inter_csr = self.dir / "inter.csr.pem"
        self.inter_cert_pem = self.dir / "inter.cert.pem"
        self.inter_cert_der = self.dir / "inter.cert.der"

        # Root CA
        _run_openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(self.root_key)])
        root_cfg = self.dir / "root.cnf"
        root_cfg.write_text(
            "[req]\ndistinguished_name=dn\nx509_extensions=v3_ca\nprompt=no\n"
            "[dn]\nCN=Synthetic Apple App Attest Root CA\n"
            "[v3_ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n"
            "subjectKeyIdentifier=hash\n"
        )
        _run_openssl([
            "req", "-x509", "-new", "-key", str(self.root_key), "-sha256", "-days", "30",
            "-config", str(root_cfg), "-out", str(self.root_cert),
        ])

        # Intermediate CA
        _run_openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(self.inter_key)])
        inter_cfg = self.dir / "inter.cnf"
        inter_cfg.write_text(
            "[req]\ndistinguished_name=dn\nprompt=no\n"
            "[dn]\nCN=Synthetic Apple App Attest Intermediate CA\n"
            "[v3_inter]\nbasicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign\n"
            "subjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n"
        )
        _run_openssl(["req", "-new", "-key", str(self.inter_key), "-config", str(inter_cfg), "-out", str(self.inter_csr)])
        _run_openssl([
            "x509", "-req", "-in", str(self.inter_csr),
            "-CA", str(self.root_cert), "-CAkey", str(self.root_key), "-CAcreateserial",
            "-sha256", "-days", "30", "-extfile", str(inter_cfg), "-extensions", "v3_inter",
            "-out", str(self.inter_cert_pem),
        ])
        _run_openssl(["x509", "-in", str(self.inter_cert_pem), "-outform", "DER", "-out", str(self.inter_cert_der)])
        self.inter_der_bytes = self.inter_cert_der.read_bytes()

    def create_device(self, name: str) -> "SyntheticDevice":
        return SyntheticDevice(self, name)


class SyntheticDevice:
    def __init__(self, pki: SyntheticAppAttestPKI, name: str):
        self.pki = pki
        self.key_path = pki.dir / f"{name}.key.pem"
        self.pub_der_path = pki.dir / f"{name}.pub.der"
        _run_openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(self.key_path)])
        _run_openssl(["pkey", "-in", str(self.key_path), "-pubout", "-outform", "DER", "-out", str(self.pub_der_path)])
        # Extract uncompressed 65-byte P-256 point from SPKI BIT STRING
        spki = self.pub_der_path.read_bytes()
        # Last 65 bytes of P-256 SPKI DER are 0x04 || X(32) || Y(32)
        point = spki[-65:]
        assert len(point) == 65 and point[0] == 0x04
        self.key_id_raw = hashlib.sha256(point).digest()
        self.key_id_b64 = base64.b64encode(self.key_id_raw).decode("ascii")
        self.counter = 0

    def build_attestation(
        self,
        *,
        challenge: str,
        app_id: str,
        aaguid: bytes = att.AAGUID_PRODUCTION,
        sign_count: int = 0,
        tamper_nonce: bool = False,
        self_signed_leaf: bool = False,
    ) -> str:
        rp_id_hash = hashlib.sha256(app_id.encode("utf-8")).digest()
        flags = 0x40  # AT bit set
        auth_data = (
            rp_id_hash
            + bytes([flags])
            + struct.pack(">I", sign_count)
            + aaguid
            + struct.pack(">H", len(self.key_id_raw))
            + self.key_id_raw
        )
        client_data_hash = hashlib.sha256(challenge.encode("utf-8")).digest()
        nonce = hashlib.sha256(auth_data + client_data_hash).digest()
        if tamper_nonce:
            nonce = bytes([nonce[0] ^ 0xFF]) + nonce[1:]
        ext_der = _encode_apple_nonce_ext_der(nonce)

        csr_path = self.pki.dir / f"{self.key_id_raw.hex()[:8]}.csr.pem"
        ext_cfg = self.pki.dir / f"{self.key_id_raw.hex()[:8]}.ext.cnf"
        leaf_der_path = self.pki.dir / f"{self.key_id_raw.hex()[:8]}.leaf.der"
        ext_cfg.write_text(
            "[req]\ndistinguished_name=dn\nprompt=no\n"
            "[dn]\nCN=Synthetic Device Attest Leaf\n"
            "[v3_leaf]\nbasicConstraints=critical,CA:FALSE\n"
            f"{att.APPLE_NONCE_OID}=DER:{ext_der.hex()}\n"
        )
        _run_openssl(["req", "-new", "-key", str(self.key_path), "-config", str(ext_cfg), "-out", str(csr_path)])
        if self_signed_leaf:
            _run_openssl([
                "x509", "-req", "-in", str(csr_path), "-signkey", str(self.key_path),
                "-sha256", "-days", "7", "-extfile", str(ext_cfg), "-extensions", "v3_leaf",
                "-outform", "DER", "-out", str(leaf_der_path),
            ])
        else:
            _run_openssl([
                "x509", "-req", "-in", str(csr_path),
                "-CA", str(self.pki.inter_cert_pem), "-CAkey", str(self.pki.inter_key), "-CAcreateserial",
                "-sha256", "-days", "7", "-extfile", str(ext_cfg), "-extensions", "v3_leaf",
                "-outform", "DER", "-out", str(leaf_der_path),
            ])
        leaf_der = leaf_der_path.read_bytes()
        obj = {
            "fmt": "apple-appattest",
            "attStmt": {"x5c": [leaf_der, self.pki.inter_der_bytes]},
            "authData": auth_data,
        }
        return base64.b64encode(encode_cbor(obj)).decode("ascii")

    def build_assertion(
        self,
        *,
        challenge: str,
        method: str,
        path: str,
        body: bytes,
        app_id: str,
        sign_count: int | None = None,
    ) -> str:
        if sign_count is None:
            self.counter += 1
            count = self.counter
        else:
            count = sign_count
        rp_id_hash = hashlib.sha256(app_id.encode("utf-8")).digest()
        auth_data = rp_id_hash + bytes([0x01]) + struct.pack(">I", count)
        client_data_hash = att.compute_request_client_data_hash(challenge, method, path, body)
        nonce = hashlib.sha256(auth_data + client_data_hash).digest()
        sig_der = _run_openssl(
            ["dgst", "-sha256", "-sign", str(self.key_path)],
            input_bytes=nonce,
        )
        obj = {"signature": sig_der, "authenticatorData": auth_data}
        return base64.b64encode(encode_cbor(obj)).decode("ascii")


class AIProxyTests(unittest.TestCase):
    APP_ID = "TESTTEAM01.com.slashwod.SlashWOD"

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="slashwod-ai-proxy-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        pki_dir = self.root / "pki"
        pki_dir.mkdir(exist_ok=True)
        self.pki = SyntheticAppAttestPKI(pki_dir)
        self.now = [1_800_000_000]
        self.upstream_calls: list[bytes] = []
        self.upstream_response = (
            200,
            json.dumps(
                {"choices": [{"finish_reason": "stop", "message": {"content": '{"version":1,"stages":[]}'}}]}
            ).encode("utf-8"),
        )
        self.server = None

    def start_server(self, **config_overrides):
        cfg = proxy_app.ProxyConfig(
            db_path=str(self.root / "proxy.sqlite3"),
            deepseek_api_key="sk-fictional-server-only-key",
            app_id=self.APP_ID,
            root_ca_pem_path=str(self.pki.root_cert),
            **config_overrides,
        )

        def fake_upstream(body: bytes):
            self.upstream_calls.append(body)
            return self.upstream_response

        service = proxy_app.AIProxyService(cfg, upstream=fake_upstream, clock=lambda: self.now[0])
        server = proxy_app.create_server("127.0.0.1", 0, service)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.shutdown)
        self.addCleanup(server.server_close)
        self.base_url = f"http://127.0.0.1:{port}"
        return service

    def http_post(self, path: str, body: bytes, headers: dict[str, str] | None = None) -> tuple[int, dict]:
        req = Request(
            f"{self.base_url}{path}",
            data=body,
            method="POST",
            headers={"Content-Type": "application/json", **(headers or {})},
        )
        try:
            with urlopen(req, timeout=10) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except HTTPError as exc:
            try:
                return exc.code, json.loads(exc.read().decode("utf-8"))
            finally:
                exc.close()

    def get_challenge(self) -> str:
        status, data = self.http_post("/api/v1/ai/challenge", b"{}")
        self.assertEqual(status, 200, data)
        return data["challenge"]

    def attest_device(self, device: SyntheticDevice, **attest_kwargs) -> tuple[int, dict]:
        challenge = self.get_challenge()
        attestation_b64 = device.build_attestation(challenge=challenge, app_id=self.APP_ID, **attest_kwargs)
        payload = json.dumps(
            {"key_id": device.key_id_b64, "challenge": challenge, "attestation": attestation_b64}
        ).encode("utf-8")
        return self.http_post("/api/v1/ai/attest", payload)

    @staticmethod
    def sample_chat_body(model: str = "deepseek-flash", text: str = "5x5 Back Squat") -> bytes:
        return json.dumps(
            {
                "model": model,
                "messages": [
                    {"role": "system", "content": "Return JSON"},
                    {"role": "user", "content": text},
                ],
                "stream": False,
                "thinking": {"type": "enabled"},
                "reasoning_effort": "high",
                "response_format": {"type": "json_object"},
            }
        ).encode("utf-8")

    def test_full_attest_and_assert_chat_flow(self):
        self.start_server()
        device = self.pki.create_device("iphone1")
        status, res = self.attest_device(device)
        self.assertEqual(status, 200, res)
        self.assertEqual(res["environment"], "production")

        # Valid asserted chat call
        body = self.sample_chat_body()
        ch = self.get_challenge()
        assertion = device.build_assertion(
            challenge=ch, method="POST", path="/api/v1/ai/chat/completions", body=body, app_id=self.APP_ID
        )
        status, data = self.http_post(
            "/api/v1/ai/chat/completions",
            body,
            headers={
                "X-SlashWOD-Key-ID": device.key_id_b64,
                "X-SlashWOD-Challenge": ch,
                "X-SlashWOD-Assertion": assertion,
            },
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(len(self.upstream_calls), 1)
        self.assertEqual(self.upstream_calls[0], body)

    def test_rejects_untrusted_cert_tampered_nonce_and_dev_aaguid_by_default(self):
        self.start_server(allow_development_attest=False)

        dev1 = self.pki.create_device("bad-cert")
        status, data = self.attest_device(dev1, self_signed_leaf=True)
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_attestation")

        dev2 = self.pki.create_device("bad-nonce")
        status, data = self.attest_device(dev2, tamper_nonce=True)
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_attestation")

        dev3 = self.pki.create_device("dev-aaguid")
        status, data = self.attest_device(dev3, aaguid=att.AAGUID_DEVELOPMENT)
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_attestation")

        # Wrong sign_count != 0
        dev4 = self.pki.create_device("nonzero-count")
        status, data = self.attest_device(dev4, sign_count=1)
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_attestation")

    def test_rejects_tampered_body_replayed_challenge_and_non_monotonic_counter(self):
        self.start_server()
        device = self.pki.create_device("iphone2")
        self.assertEqual(self.attest_device(device)[0], 200)

        # 1. Tampered body after signing must fail
        original_body = self.sample_chat_body(text="original")
        tampered_body = self.sample_chat_body(text="tampered")
        ch1 = self.get_challenge()
        assertion1 = device.build_assertion(
            challenge=ch1, method="POST", path="/api/v1/ai/chat/completions", body=original_body, app_id=self.APP_ID
        )
        status, data = self.http_post(
            "/api/v1/ai/chat/completions",
            tampered_body,
            headers={
                "X-SlashWOD-Key-ID": device.key_id_b64,
                "X-SlashWOD-Challenge": ch1,
                "X-SlashWOD-Assertion": assertion1,
            },
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_assertion")

        # 2. Replaying consumed challenge must fail even with the untampered body
        status, data = self.http_post(
            "/api/v1/ai/chat/completions",
            original_body,
            headers={
                "X-SlashWOD-Key-ID": device.key_id_b64,
                "X-SlashWOD-Challenge": ch1,
                "X-SlashWOD-Assertion": assertion1,
            },
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_challenge")

        # 3. Valid call advances stored counter to 5
        ch2 = self.get_challenge()
        assertion2 = device.build_assertion(
            challenge=ch2, method="POST", path="/api/v1/ai/chat/completions",
            body=original_body, app_id=self.APP_ID, sign_count=5,
        )
        self.assertEqual(
            self.http_post(
                "/api/v1/ai/chat/completions",
                original_body,
                headers={
                    "X-SlashWOD-Key-ID": device.key_id_b64,
                    "X-SlashWOD-Challenge": ch2,
                    "X-SlashWOD-Assertion": assertion2,
                },
            )[0],
            200,
        )

        # 4. Non-increasing counter (<= 5) must fail
        ch3 = self.get_challenge()
        assertion3 = device.build_assertion(
            challenge=ch3, method="POST", path="/api/v1/ai/chat/completions",
            body=original_body, app_id=self.APP_ID, sign_count=5,
        )
        status, data = self.http_post(
            "/api/v1/ai/chat/completions",
            original_body,
            headers={
                "X-SlashWOD-Key-ID": device.key_id_b64,
                "X-SlashWOD-Challenge": ch3,
                "X-SlashWOD-Assertion": assertion3,
            },
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_assertion")
        self.assertEqual(len(self.upstream_calls), 1)

    def test_enforces_device_rpm_daily_and_global_circuit_breaker(self):
        self.start_server(device_rpm=2, device_daily_limit=3, global_daily_limit=4)
        dev_a = self.pki.create_device("dev-a")
        dev_b = self.pki.create_device("dev-b")
        self.assertEqual(self.attest_device(dev_a)[0], 200)
        self.assertEqual(self.attest_device(dev_b)[0], 200)

        def call(dev: SyntheticDevice):
            body = self.sample_chat_body()
            ch = self.get_challenge()
            a = dev.build_assertion(
                challenge=ch, method="POST", path="/api/v1/ai/chat/completions", body=body, app_id=self.APP_ID
            )
            return self.http_post(
                "/api/v1/ai/chat/completions",
                body,
                headers={
                    "X-SlashWOD-Key-ID": dev.key_id_b64,
                    "X-SlashWOD-Challenge": ch,
                    "X-SlashWOD-Assertion": a,
                },
            )

        self.assertEqual(call(dev_a)[0], 200)
        self.assertEqual(call(dev_a)[0], 200)
        # 3rd call within same minute hits device RPM limit
        status, data = call(dev_a)
        self.assertEqual(status, 429)
        self.assertEqual(data["error"], "device_rpm_limited")

        # Advance 1 minute -> 3rd daily call succeeds, 4th hits device daily limit
        self.now[0] += 61
        self.assertEqual(call(dev_a)[0], 200)
        status, data = call(dev_a)
        self.assertEqual(status, 429)
        self.assertEqual(data["error"], "device_daily_limited")

        # Device B takes the 4th global call, then 5th hits global daily circuit breaker
        self.assertEqual(call(dev_b)[0], 200)
        status, data = call(dev_b)
        self.assertEqual(status, 429)
        self.assertEqual(data["error"], "global_daily_limited")
        self.assertEqual(len(self.upstream_calls), 4)

    def test_enforces_model_whitelist_and_disallows_streaming_and_unknown_fields(self):
        self.start_server()
        device = self.pki.create_device("iphone-val")
        self.assertEqual(self.attest_device(device)[0], 200)

        bad_model = self.sample_chat_body(model="gpt-4o")
        status, data = self.http_post("/api/v1/ai/chat/completions", bad_model)
        self.assertEqual(status, 400)
        self.assertEqual(data["error"], "disallowed_model")

        streaming = json.dumps(
            {"model": "deepseek-flash", "messages": [{"role": "user", "content": "hi"}], "stream": True}
        ).encode("utf-8")
        status, data = self.http_post("/api/v1/ai/chat/completions", streaming)
        self.assertEqual(status, 400)
        self.assertEqual(data["error"], "streaming_disabled")

        unknown = json.dumps(
            {"model": "deepseek-flash", "messages": [{"role": "user", "content": "hi"}], "api_key": "injected"}
        ).encode("utf-8")
        status, data = self.http_post("/api/v1/ai/chat/completions", unknown)
        self.assertEqual(status, 400)
        self.assertEqual(data["error"], "unsupported_fields")
        self.assertEqual(len(self.upstream_calls), 0)

    def test_rejects_expired_challenge_and_unknown_device(self):
        self.start_server()
        device = self.pki.create_device("unregistered")
        body = self.sample_chat_body()
        ch = self.get_challenge()
        assertion = device.build_assertion(
            challenge=ch, method="POST", path="/api/v1/ai/chat/completions", body=body, app_id=self.APP_ID
        )
        status, data = self.http_post(
            "/api/v1/ai/chat/completions",
            body,
            headers={
                "X-SlashWOD-Key-ID": device.key_id_b64,
                "X-SlashWOD-Challenge": ch,
                "X-SlashWOD-Assertion": assertion,
            },
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "device_not_attested")

        # Expired challenge during attest
        ch_exp = self.get_challenge()
        self.now[0] += proxy_app.CHALLENGE_TTL_SECONDS + 1
        attestation_b64 = device.build_attestation(challenge=ch_exp, app_id=self.APP_ID)
        status, data = self.http_post(
            "/api/v1/ai/attest",
            json.dumps({"key_id": device.key_id_b64, "challenge": ch_exp, "attestation": attestation_b64}).encode("utf-8"),
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"], "invalid_challenge")

    def test_challenge_rate_limit_ignores_spoofed_xff_prefix(self):
        self.start_server(trust_proxy_headers=True, challenge_rpm_per_ip=2)

        for spoofed in ("198.51.100.1", "198.51.100.2"):
            status, _ = self.http_post(
                "/api/v1/ai/challenge",
                b"{}",
                headers={"X-Forwarded-For": f"{spoofed}, 203.0.113.9"},
            )
            self.assertEqual(status, 200)

        # Third request from the same real peer IP (rightmost) must still hit rate limit even with new spoofed prefix
        status, data = self.http_post(
            "/api/v1/ai/challenge",
            b"{}",
            headers={"X-Forwarded-For": "198.51.100.3, 203.0.113.9"},
        )
        self.assertEqual(status, 429)
        self.assertEqual(data["error"], "challenge_rate_limited")

        # Spoofed X-Real-IP must not bypass rate limit keyed by rightmost X-Forwarded-For IP
        status, data = self.http_post(
            "/api/v1/ai/challenge",
            b"{}",
            headers={"X-Real-IP": "203.0.113.10", "X-Forwarded-For": "198.51.100.4, 203.0.113.9"},
        )
        self.assertEqual(status, 429)
        self.assertEqual(data["error"], "challenge_rate_limited")

        # Distinct real peer IP still succeeds
        status, _ = self.http_post(
            "/api/v1/ai/challenge",
            b"{}",
            headers={"X-Forwarded-For": "203.0.113.10"},
        )
        self.assertEqual(status, 200)

    def test_assertion_verifies_ecdsa_over_sha256_nonce_not_raw_concat(self):
        device = SyntheticDevice(self.pki, self.root / "dev-nonce")
        pub_pem = _run_openssl(["pkey", "-in", str(device.key_path), "-pubout"]).decode("ascii")
        rp_id_hash = hashlib.sha256(self.APP_ID.encode("utf-8")).digest()
        auth_data = rp_id_hash + bytes([0x01]) + struct.pack(">I", 1)
        client_data_hash = att.compute_request_client_data_hash(
            "chg-1", "POST", "/api/v1/ai/chat/completions", b"{}"
        )

        # Single-SHA256 over raw (auth_data || client_data_hash) must be rejected
        raw_sig = _run_openssl(
            ["dgst", "-sha256", "-sign", str(device.key_path)],
            input_bytes=auth_data + client_data_hash,
        )
        raw_assertion = base64.b64encode(
            encode_cbor({"signature": raw_sig, "authenticatorData": auth_data})
        ).decode("ascii")
        with self.assertRaises(att.AttestationError):
            att.verify_assertion(
                assertion_b64=raw_assertion,
                public_key_pem=pub_pem,
                last_sign_count=0,
                app_id=self.APP_ID,
                client_data_hash=client_data_hash,
            )

        # Apple App Attest signs nonce = SHA256(auth_data || client_data_hash) with ECDSA-SHA256
        nonce_sig = _run_openssl(
            ["dgst", "-sha256", "-sign", str(device.key_path)],
            input_bytes=hashlib.sha256(auth_data + client_data_hash).digest(),
        )
        valid_assertion = base64.b64encode(
            encode_cbor({"signature": nonce_sig, "authenticatorData": auth_data})
        ).decode("ascii")
        verified = att.verify_assertion(
            assertion_b64=valid_assertion,
            public_key_pem=pub_pem,
            last_sign_count=0,
            app_id=self.APP_ID,
            client_data_hash=client_data_hash,
        )
        self.assertEqual(verified.sign_count, 1)


if __name__ == "__main__":
    unittest.main()
