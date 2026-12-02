import io
import json
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

from app import BoxChannel, Handler, MAX_BODY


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

    def request(self, method, path, body=None, *, raw=None, length=None):
        data = json.dumps(body).encode() if body is not None else raw or b""
        header = f"{method} {path} HTTP/1.1\r\nHost: example.org\r\n"
        if method == "POST":
            header += f"Content-Type: application/json\r\nContent-Length: {len(data) if length is None else length}\r\n"
        connection = MemoryConnection((header + "\r\n").encode() + data)
        Handler(connection, ("test", 0), SimpleNamespace(store=self.db, quiet=True))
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
