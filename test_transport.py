import json
import unittest
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.request import urlopen

from server import handler_for
from transport import MAX_BYTES, TransportFeed


SOURCE = "https://publisher.example/evacuation"


class TransportTest(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "transport.json"
        self.now = datetime(2026, 12, 11, 8, 0, tzinfo=timezone.utc)
        self.feed = TransportFeed(self.path, SOURCE, clock=lambda: self.now)
        self.document = {
            "schema_version": 1,
            "source": {"name": "Тестовий видавець", "url": SOURCE},
            "published_at": "2026-12-11T09:00:00+02:00",
            "valid_until": "2026-12-11T12:00:00+02:00",
            "trips": [{
                "id": "case-2",
                "locality": "Умовне село",
                "destination": "Умовний пункт прийому",
                "boarding": {"name": "Зупинка Б", "address": "Приклад 1"},
                "departure_at": "2026-12-11T10:15:00+02:00",
                "estimated_departure_at": "2026-12-11T10:40:00+02:00",
                "status": "delayed",
                "private_fields": "not for publication",
            }],
        }

    def save(self):
        self.path.write_text(json.dumps(self.document, ensure_ascii=False), encoding="utf-8")

    def test_distinguishes_no_configuration_missing_and_empty_publication(self):
        self.assertEqual(TransportFeed().snapshot()["status"], "not_configured")
        self.assertEqual(self.feed.snapshot()["status"], "unavailable")
        self.document["trips"] = []
        self.save()
        self.assertEqual(self.feed.snapshot()["status"], "current")
        self.assertEqual(self.feed.snapshot()["trips"], [])

    def test_reads_update_normalizes_times_and_does_not_expose_extra_fields(self):
        self.save()
        first = self.feed.snapshot()
        trip = first["trips"][0]
        self.assertEqual(first["source"], {"name": "Тестовий видавець", "url": SOURCE})
        self.assertEqual(first["published_at"], "2026-12-11T07:00:00Z")
        self.assertEqual(trip["boarding"]["address"], "Приклад 1")
        self.assertEqual(trip["estimated_departure_at"], "2026-12-11T08:40:00Z")
        self.assertNotIn("private_fields", trip)
        self.document["trips"][0].update(status="cancelled", estimated_departure_at=None)
        replacement = self.path.with_suffix(".tmp")
        replacement.write_text(json.dumps(self.document), encoding="utf-8")
        replacement.replace(self.path)
        self.assertEqual(self.feed.snapshot()["trips"][0]["status"], "cancelled")

    def test_expired_or_future_publication_never_exposes_trips(self):
        self.save()
        self.now += timedelta(hours=2)
        stale = self.feed.snapshot()
        self.assertEqual((stale["status"], stale["trips"]), ("stale", []))
        self.assertEqual(stale["source"]["url"], SOURCE)
        self.now -= timedelta(hours=4)
        future = self.feed.snapshot()
        self.assertEqual((future["status"], future["trips"]), ("unavailable", []))

    def test_rejects_unverified_source_invalid_trip_and_oversize(self):
        for field, value in (
            ("source", {"url": "https://other.example/notice", "name": "Інший"}),
            ("trips", self.document["trips"] * 2),
            ("trips", [self.document["trips"][0] | {"status": "cancelled"}]),
            ("trips", [self.document["trips"][0] | {"departure_at": "2026-12-11T08:15:00"}]),
        ):
            with self.subTest(field=field, value=value):
                self.path.write_text(json.dumps(self.document | {field: value}), encoding="utf-8")
                self.assertEqual(self.feed.snapshot()["status"], "unavailable")
        self.path.write_bytes(b" " * (MAX_BYTES + 1))
        self.assertEqual(self.feed.snapshot()["status"], "unavailable")
        with self.assertRaises(ValueError):
            TransportFeed(self.path)
        with self.assertRaises(ValueError):
            TransportFeed(self.path, "https://user:token@publisher.example/feed")

    def test_api_publishes_snapshot_without_http_caching(self):
        self.save()
        with ThreadingHTTPServer(("127.0.0.1", 0), handler_for(
            {}, {"scenarios": []}, transport=self.feed,
        )) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                with urlopen(f"http://127.0.0.1:{server.server_port}/api/transport", timeout=5) as response:
                    self.assertEqual(response.headers["Cache-Control"], "no-store")
                    self.assertEqual(json.load(response), self.feed.snapshot())
            finally:
                server.shutdown()
                thread.join()
