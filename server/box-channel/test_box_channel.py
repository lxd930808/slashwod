import io
import json
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

from app import BoxAttestVerifier, BoxChannel, BoxRateLimiter, Handler, MAX_BODY


class MemoryConnection:
    """Run the real HTTP request parser and handler without binding a port."""
    def __init__(self, request):
        self.input = io.BytesIO(request)
        self.output = io.BytesIO()

    def settimeout(self, _):
        pass

    def makefile(self, *_):
        return self.input

    def sendall(self, data):
        self.output.write(data)


class BoxChannelTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.db = BoxChannel(Path(directory.name) / "box.sqlite3")

    def request(self, method, path, body=None, *, raw=None, length=None, extra_headers=None,
                rate_limiter=None, attest_verifier=None, trust_proxy_headers=False):
        data = json.dumps(body).encode() if body is not None else raw or b""
        header = f"{method} {path} HTTP/1.1\r\nHost: example.org\r\n"
        if method == "POST":
            header += f"Content-Type: application/json\r\nContent-Length: {len(data) if length is None else length}\r\n"
        for k, v in (extra_headers or {}).items():
            header += f"{k}: {v}\r\n"
        connection = MemoryConnection((header + "\r\n").encode() + data)
        server = SimpleNamespace(
            store=self.db,
            quiet=True,
            rate_limiter=rate_limiter,
            attest_verifier=attest_verifier,
            trust_proxy_headers=trust_proxy_headers,
        )
        Handler(connection, ("test", 0), server)
        headers, _, payload = connection.output.getvalue().partition(b"\r\n\r\n")
        return int(headers.split()[1]), json.loads(payload) if b"application/json" in headers else payload.decode()

    def create_box(self, **fields):
        status, box = self.request("POST", "/api/v1/boxes", {"name": "IronForge 静安", "city": "上海", **fields})
        self.assertEqual(status, 201)
        return box

    def publish(self, box, track="常规团课 WOD", text="12 AMRAP", **fields):
        section = {"text": text, "unitStatus": "notApplicable"}
        empty = {"text": "", "unitStatus": "notApplicable"}
        return self.request("POST", f"/api/v1/boxes/{box['id']}/daily", {
            "workout_date": "2026-11-25", "track_name": track,
            "content": {"strengthAndSkill": empty, "wod": section, "conditioning": empty},
            "stages": [{"id": "wod", "title": "WOD", "partRole": "wod", "text": text, "isWarmup": False,
                        "timer": {"amrap": {"minutes": 12}}}],
            **fields,
        })

    def test_create_and_search_name_city_and_literal_wildcard(self):
        box = self.create_box()
        self.assertEqual(box["default_tracks"], ["常规团课 WOD", "举重专项", "Open Gym"])
        self.assertEqual(self.request("GET", "/api/v1/boxes?q=ironforge+%E4%B8%8A%E6%B5%B7"), (200, {"boxes": [box]}))
        self.assertEqual(self.request("GET", "/api/v1/boxes?q=%25"), (200, {"boxes": []}))
        self.assertEqual(self.request("GET", "/api/v1/boxes?q=%27+OR+1%3D1"), (200, {"boxes": []}))
        self.assertEqual(self.request("GET", "/api/v1/boxes/" + box["id"]), (200, box))
        status, invitation = self.request("GET", "/b/" + box["id"])
        self.assertEqual(status, 200)
        self.assertIn("slashwod://box?id=" + box["id"], invitation)

    def test_daily_groups_and_keeps_previous_revisions_and_their_codes(self):
        box = self.create_box()
        _, v1 = self.publish(box)
        _, lifting = self.publish(box, "举重专项", text="Snatch 5 × 2")
        _, v2 = self.publish(box, text="12 AMRAP · 30kg", revision_note="修正女子重量", based_on_version=1)
        self.assertEqual((v1["version_number"], lifting["version_number"], v2["version_number"]), (1, 1, 2))
        status, daily = self.request("GET", f"/api/v1/boxes/{box['id']}/daily?date=2026-11-25")
        self.assertEqual(status, 200)
        self.assertEqual(daily["tracks"], [
            {"track_name": "常规团课 WOD", "latest": v2, "history": [v1]},
            {"track_name": "举重专项", "latest": lifting, "history": []},
            {"track_name": "Open Gym", "latest": None, "history": []},
        ])
        self.assertNotEqual(v1["share_code"], v2["share_code"])
        self.assertEqual(self.publish(box, based_on_version=1, revision_note="过期修订")[0], 409)
        self.assertEqual(self.request("GET", "/api/v1/share-codes/" + v1["share_code"]), (200, v1))

    def test_multi_date_stage_kinds_round_trip(self):
        box = self.create_box()
        status, first = self.publish(box)
        self.assertEqual(status, 201)
        stages = [
            {"id": "wod", "title": "WOD", "partRole": "wod", "text": "3 rounds", "isWarmup": False,
             "stageKind": "wod", "hasManualTimer": True, "timer": {"free": {}}},
            {"id": "cooldown", "title": "放松", "text": "Stretch", "isWarmup": True, "stageKind": "cooldown"},
        ]
        status, second = self.publish(box, workout_date="2026-11-27", stages=stages)
        self.assertEqual(status, 201)
        self.assertEqual(second["version_number"], 1)
        daily = f"/api/v1/boxes/{box['id']}/daily"
        self.assertEqual(self.request("GET", daily + "?date=2026-11-25")[1]["tracks"][0]["latest"], first)
        self.assertEqual(self.request("GET", daily + "?date=2026-11-27")[1]["tracks"][0]["latest"]["stages"], stages)
        stages[0]["stageKind"] = "invalid"
        self.assertEqual(self.publish(box, workout_date="2026-11-28", stages=stages)[0], 400)

    def test_code_preview_claim_and_browser_link(self):
        box = self.create_box()
        _, workout = self.publish(box)
        code = workout["share_code"]
        self.assertRegex(code, r"^[A-Z0-9]{6}$")
        self.assertEqual(workout["share_path"], "/s/" + code)
        self.assertEqual(self.request("GET", "/api/v1/share-codes/" + code)[1]["sync_count"], 0)
        for count in (1, 2):
            status, claimed = self.request("POST", f"/api/v1/share-codes/{code}/claim")
            self.assertEqual((status, claimed["sync_count"]), (200, count))
        status, page = self.request("GET", "/s/" + code)
        self.assertEqual(status, 200)
        self.assertIn("slashwod://share?code=" + code, page)
        self.assertEqual(self.request("GET", "/api/v1/share-codes/" + code)[1]["sync_count"], 2)

    def test_publish_is_idempotent_and_concurrent_versions_are_unique(self):
        box = self.create_box()
        publication_id = "12345678-1234-1234-1234-123456789abc"
        _, initial = self.publish(box, publication_id=publication_id)
        self.assertEqual(self.publish(box, publication_id=publication_id), (200, initial))
        self.assertEqual(self.publish(box, publication_id=publication_id, text="Different")[0], 409)
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: self.publish(box), range(4)))
        self.assertTrue(all(status == 201 for status, _ in results))
        self.assertEqual(sorted(row["version_number"] for _, row in results), [2, 3, 4, 5])
        self.assertEqual(len({row["share_code"] for _, row in results}), 4)

    def test_rejects_oversized_malformed_and_private_payloads(self):
        box = self.create_box()
        path = f"/api/v1/boxes/{box['id']}/daily"
        self.assertEqual(self.request("POST", path, length=MAX_BODY + 1)[0], 413)
        for data in (b"invalid", b'{"a":NaN}', b'{"a":1,"a":2}', b"[]"):
            self.assertEqual(self.request("POST", path, raw=data)[0], 400)
        for fields in ({"workout_date": "2026-02-29"}, {"heart_rate": 170},
                       {"stages": [{"id": "x", "title": "X", "text": "5 rounds", "heartRate": 170}]},
                       {"stages": [{"id": "x", "title": "X", "text": "run", "isWarmup": True}]},
                       {"content": {"wod": {"text": "run", "dateOfBirth": "2000-01-01"}}}):
            self.assertEqual(self.publish(box, **fields)[0], 400)
        self.assertEqual(self.request("POST", "/api/v1/boxes", {"name": " ", "city": "上海"})[0], 400)
        self.assertEqual(self.request("GET", path + "?date=20261125")[0], 400)
        self.assertEqual(self.request("GET", "/api/v1/share-codes/%3Cbad%3E")[0], 400)
        self.assertEqual(self.request("GET", "/api/v1/share-codes/ZZZZZZ")[0], 404)
        self.assertEqual(self.request("GET", "/api/v1/boxes/nonexistent/daily?date=2026-11-25")[0], 404)

    def test_healthz_and_rate_limiting_protections(self):
        self.assertEqual(self.request("GET", "/healthz"), (200, {"status": "ok"}))
        now = [1_800_000_000]
        limiter = BoxRateLimiter(
            self.db.path,
            read_rpm=2,
            create_per_hour=1,
            create_global_daily=10,
            publish_rpm=2,
            publish_daily=10,
            publish_global_daily=10,
            claim_rpm=2,
            clock=lambda: now[0],
        )
        status, box = self.request("POST", "/api/v1/boxes", {"name": "Box A", "city": "上海"}, rate_limiter=limiter)
        self.assertEqual(status, 201)
        # Second box creation within same hour must be rate-limited
        status, _ = self.request("POST", "/api/v1/boxes", {"name": "Box B", "city": "上海"}, rate_limiter=limiter)
        self.assertEqual(status, 429)

        # Read limit (2/min)
        self.assertEqual(self.request("GET", "/api/v1/boxes?q=Box", rate_limiter=limiter)[0], 200)
        self.assertEqual(self.request("GET", "/api/v1/boxes?q=Box", rate_limiter=limiter)[0], 200)
        self.assertEqual(self.request("GET", "/api/v1/boxes?q=Box", rate_limiter=limiter)[0], 429)

        # Landing page includes copyable share code and deep link
        now[0] += 61
        section = {"text": "5x5 Squat", "unitStatus": "notApplicable"}
        empty = {"text": "", "unitStatus": "notApplicable"}
        status, workout = self.request(
            "POST",
            f"/api/v1/boxes/{box['id']}/daily",
            {
                "workout_date": "2026-12-04",
                "track_name": "常规团课 WOD",
                "content": {"strengthAndSkill": section, "wod": empty, "conditioning": empty},
                "stages": [{"id": "s1", "title": "力量", "partRole": "strengthAndSkill", "text": "5x5 Squat", "isWarmup": False}],
            },
            rate_limiter=limiter,
        )
        self.assertEqual(status, 201)
        status, html_page = self.request("GET", "/s/" + workout["share_code"], rate_limiter=limiter)
        self.assertEqual(status, 200)
        self.assertIn(workout["share_code"], html_page)
        self.assertIn("slashwod://share?code=" + workout["share_code"], html_page)

    def test_optional_app_attest_write_verification_shares_ai_proxy_store(self):
        import importlib.util
        ai_proxy_dir = Path(__file__).resolve().parent.parent / "ai-proxy"
        if str(ai_proxy_dir) not in sys.path:
            sys.path.insert(0, str(ai_proxy_dir))
        spec = importlib.util.spec_from_file_location("ai_proxy_app_mod", ai_proxy_dir / "app.py")
        ai_proxy_app = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = ai_proxy_app
        spec.loader.exec_module(ai_proxy_app)
        spec_test = importlib.util.spec_from_file_location("ai_proxy_test_mod", ai_proxy_dir / "test_ai_proxy.py")
        test_ai_proxy = importlib.util.module_from_spec(spec_test)
        sys.modules[spec_test.name] = test_ai_proxy
        spec_test.loader.exec_module(test_ai_proxy)

        temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(temp_dir.cleanup)
        root = Path(temp_dir.name)
        pki_dir = root / "pki"
        pki_dir.mkdir()
        pki = test_ai_proxy.SyntheticAppAttestPKI(pki_dir)
        app_id = "TESTTEAM01.com.slashwod.SlashWOD"
        ai_db_path = root / "ai-proxy.sqlite3"
        now = [1_800_000_000]

        ai_service = ai_proxy_app.AIProxyService(
            ai_proxy_app.ProxyConfig(
                db_path=str(ai_db_path),
                deepseek_api_key="sk-fictional",
                app_id=app_id,
                root_ca_pem_path=str(pki.root_cert),
            ),
            clock=lambda: now[0],
        )
        device = pki.create_device("box-writer")
        ch = ai_service.handle_challenge("127.0.0.1")["challenge"]
        att_b64 = device.build_attestation(challenge=ch, app_id=app_id)
        ai_service.handle_attest(json.dumps({"key_id": device.key_id_b64, "challenge": ch, "attestation": att_b64}).encode())

        verifier = BoxAttestVerifier(ai_db_path, app_id, clock=lambda: now[0])

        # Unsigned POST /api/v1/boxes must be rejected with 401
        status, _ = self.request("POST", "/api/v1/boxes", {"name": "Unsigned Box", "city": "北京"}, attest_verifier=verifier)
        self.assertEqual(status, 401)

        # Signed POST /api/v1/boxes succeeds
        body_bytes = json.dumps({"name": "Verified Box", "city": "北京"}).encode("utf-8")
        ch2 = ai_service.handle_challenge("127.0.0.1")["challenge"]
        assertion = device.build_assertion(
            challenge=ch2, method="POST", path="/api/v1/boxes", body=body_bytes, app_id=app_id
        )
        status, box = self.request(
            "POST",
            "/api/v1/boxes",
            raw=body_bytes,
            extra_headers={
                "X-SlashWOD-Key-ID": device.key_id_b64,
                "X-SlashWOD-Challenge": ch2,
                "X-SlashWOD-Assertion": assertion,
            },
            attest_verifier=verifier,
        )
        self.assertEqual(status, 201, box)
        self.assertEqual(box["name"], "Verified Box")

        # Public GET endpoints remain accessible without App Attest headers
        self.assertEqual(self.request("GET", "/b/" + box["id"], attest_verifier=verifier)[0], 200)
        self.assertEqual(self.request("GET", "/api/v1/boxes?q=Verified", attest_verifier=verifier)[0], 200)

    def test_rate_limit_ignores_spoofed_xff_prefix(self):
        limiter = BoxRateLimiter(self.db.path, read_rpm=2, clock=lambda: 1_800_000_000)
        for spoofed in ("198.51.100.1", "198.51.100.2"):
            status, _ = self.request(
                "GET",
                "/api/v1/boxes?q=test",
                extra_headers={"X-Forwarded-For": f"{spoofed}, 203.0.113.9"},
                rate_limiter=limiter,
                trust_proxy_headers=True,
            )
            self.assertEqual(status, 200)

        status, body = self.request(
            "GET",
            "/api/v1/boxes?q=test",
            extra_headers={"X-Forwarded-For": "198.51.100.3, 203.0.113.9"},
            rate_limiter=limiter,
            trust_proxy_headers=True,
        )
        self.assertEqual(status, 429)
        self.assertIn("Too many requests", body["error"])

        # Spoofed X-Real-IP must not bypass rate limit keyed by rightmost X-Forwarded-For IP
        status, _ = self.request(
            "GET",
            "/api/v1/boxes?q=test",
            extra_headers={"X-Real-IP": "203.0.113.10", "X-Forwarded-For": "198.51.100.4, 203.0.113.9"},
            rate_limiter=limiter,
            trust_proxy_headers=True,
        )
        self.assertEqual(status, 429)

        status, _ = self.request(
            "GET",
            "/api/v1/boxes?q=test",
            extra_headers={"X-Forwarded-For": "203.0.113.10"},
            rate_limiter=limiter,
            trust_proxy_headers=True,
        )
        self.assertEqual(status, 200)
