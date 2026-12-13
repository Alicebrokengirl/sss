import json
import unittest
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.request import urlopen

from server import handler_for
from publish_transport import publish_publication
from transport import MAX_BYTES, PILOT_SOURCE, TransportFeed
from transport_pilot import publish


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

    def test_pickup_coordinates_are_optional_but_partial_or_invalid_pairs_fail(self):
        original = self.document["trips"][0]["boarding"].copy()
        for coordinates in ({}, {"latitude": 46.418, "longitude": 30.278},
                            {"latitude": 46.418}, {"latitude": True, "longitude": 30.278},
                            {"latitude": 51.5, "longitude": -0.12},
                            {"latitude": float("nan"), "longitude": 30.278}):
            with self.subTest(coordinates=coordinates):
                self.document["trips"][0]["boarding"] = original | coordinates
                self.save()
                snapshot = self.feed.snapshot()
                if not coordinates or coordinates == {"latitude": 46.418, "longitude": 30.278}:
                    self.assertEqual(snapshot["trips"][0]["boarding"], original | coordinates)
                else:
                    self.assertEqual((snapshot["status"], snapshot["trips"]), ("unavailable", []))

    def test_pilot_publication_changes_live_over_http_and_stays_marked_demo(self):
        feed = TransportFeed(self.path, PILOT_SOURCE, clock=lambda: self.now)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler_for(
            {}, {"scenarios": []}, transport=feed,
        )) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                def fetch(stage):
                    publish(self.path, stage, clock=lambda: self.now)
                    with urlopen(f"http://127.0.0.1:{server.server_port}/api/transport", timeout=5) as response:
                        payload = json.load(response)
                    self.assertTrue(payload["is_demo"])
                    return payload

                initial, moved, cancelled = [fetch(stage)["trips"][0]
                                              for stage in ("initial", "moved", "cancelled")]
                self.assertEqual({initial["id"], moved["id"], cancelled["id"]}, {"pilot-bus-1"})
                self.assertNotEqual(initial["boarding"]["longitude"], moved["boarding"]["longitude"])
                self.assertEqual(moved["status"], "delayed")
                self.assertEqual(cancelled["status"], "cancelled")
                expired = fetch("expired")
                self.assertEqual((expired["status"], expired["trips"]), ("stale", []))
                self.assertEqual(self.feed.snapshot()["status"], "unavailable")
            finally:
                server.shutdown()
                thread.join()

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

    def test_operator_publication_rejects_outdated_edits_without_replacing_live_file(self):
        incoming = self.path.with_name('incoming.json')
        def submit(*, check_only=False):
            incoming.write_text(json.dumps(self.document), encoding='utf-8')
            return publish_publication(incoming, self.path, SOURCE, clock=lambda: self.now, check_only=check_only)

        submit(check_only=True)
        self.assertFalse(self.path.exists())
        submit()
        original = self.path.read_bytes()
        submit()  # Retries are idempotent.
        self.document['trips'][0]['boarding']['address'] = 'Пункт Б'
        with self.assertRaises(ValueError):
            submit()
        self.assertEqual(self.path.read_bytes(), original)
        self.document['published_at'] = '2026-12-11T09:30:00+02:00'
        submit()
        self.assertEqual(self.feed.snapshot()['trips'][0]['boarding']['address'], 'Пункт Б')
        self.document['published_at'] = '2026-12-11T10:01:00+02:00'
        with self.assertRaises(ValueError):
            submit()
        self.assertEqual(self.feed.snapshot()['published_at'], '2026-12-11T07:30:00Z')
