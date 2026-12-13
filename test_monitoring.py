import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from threading import Event, Thread
from http.server import ThreadingHTTPServer
from urllib.error import HTTPError
from urllib.request import urlopen

from draw_map import load_map
from evacuation import load_scenarios
from monitoring import FireFeed, PlaceSearch, UkraineBoundary, parse_hotspots
from server import handler_for


CSV = ("latitude,longitude,acq_date,acq_time,confidence,frp,instrument\n"
       "50.45466,30.5238,2026-12-10,1100,n,4.1,VIIRS\n"
       "50.45466,30.5238,2026-12-10,1100,n,4.1,VIIRS\n"
       "51.5,0,2026-12-10,1000,h,9,VIIRS\n"
       "50.45466,30.5238,2026-12-08,1100,h,8,VIIRS\n"
       "50.45466,30.5238,2026-12-10,1300,h,8,VIIRS\n").encode()


class MonitoringTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        self.sources = (("first", "First sensor", "https://example.org/first"),
                        ("second", "Second sensor", "https://example.org/second"))

    def test_boundary_includes_crimea_and_excludes_other_countries(self):
        boundary = UkraineBoundary()
        self.assertTrue(boundary.contains(30.5238, 50.45466))
        self.assertTrue(boundary.contains(34.1, 44.95))
        self.assertFalse(boundary.contains(37.6173, 55.7558))
        self.assertFalse(boundary.contains(27.5667, 53.9))
        self.assertFalse(boundary.contains(28.86, 47.01))

    def test_parser_filters_future_old_foreign_and_duplicate_points(self):
        records, rejected = parse_hotspots(CSV, "first", UkraineBoundary(), self.now)
        self.assertEqual(len(records), 1)
        self.assertEqual(rejected, 0)
        self.assertEqual(records[0]["observed_at"], "2026-12-10T11:00:00Z")
        with self.assertRaises(ValueError):
            parse_hotspots(b"<html>error</html>", "first", UkraineBoundary(), self.now)

    def test_cache_throttles_upstream_and_keeps_stale_data_on_failure(self):
        calls = []
        broken = set()

        def fetch(url):
            calls.append(url)
            if url in broken:
                raise OSError("upstream failure")
            return CSV

        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory) / "feed.json"
            feed = FireFeed(cache, fetch=fetch, clock=lambda: self.now, sources=self.sources)
            self.assertEqual(feed.snapshot()["status"], "ready")
            self.assertEqual(len(calls), 2)
            feed.snapshot()
            self.assertEqual(len(calls), 2)
            self.now += timedelta(hours=1)
            broken.add(self.sources[0][2])
            partial = feed.snapshot()
            self.assertEqual(partial["status"], "partial")
            # Запис о 13:00 став доступним лише в новому успішному джерелі.
            self.assertEqual(len(partial["observations"]), 3)
            self.assertTrue(any(point["source_stale"] for point in partial["observations"]))
            self.now += timedelta(minutes=1)
            feed.snapshot()
            self.assertEqual(calls.count(self.sources[1][2]), 2)
            broken.update(source[2] for source in self.sources)
            restarted = FireFeed(cache, fetch=fetch, clock=lambda: self.now, sources=self.sources)
            self.assertEqual(restarted.snapshot()["status"], "partial")

    def test_unavailable_is_distinct_from_successful_zero_observations(self):
        def fail(url):
            raise OSError("network unavailable")

        feed = FireFeed(fetch=fail, clock=lambda: self.now, sources=self.sources)
        self.assertEqual(feed.snapshot()["status"], "unavailable")
        empty = FireFeed(fetch=lambda url: CSV.splitlines()[0] + b"\n", clock=lambda: self.now, sources=self.sources)
        self.assertEqual(empty.snapshot()["status"], "ready")
        self.assertEqual(empty.snapshot()["observations"], [])

    def test_snapshot_can_be_served_without_waiting_for_background_download(self):
        downloading, release = Event(), Event()

        def fetch(url):
            downloading.set()
            if not release.wait(5):
                raise OSError("Test did not release the upstream")
            return CSV

        feed = FireFeed(fetch=fetch, clock=lambda: self.now, sources=self.sources)
        worker = Thread(target=feed.snapshot)
        worker.start()
        try:
            self.assertTrue(downloading.wait(2))
            cached = feed.snapshot(refresh=False)
            self.assertTrue(cached["refreshing"])
            self.assertEqual(cached["status"], "unavailable")
        finally:
            release.set()
            worker.join(timeout=5)
        self.assertFalse(worker.is_alive())
        self.assertEqual(feed.snapshot(refresh=False)["status"], "ready")

    def test_search_keeps_ukraine_disambiguation_and_caches(self):
        calls = []

        def fetch(url):
            calls.append(url)
            return json.dumps({"results": [
                {"id": 1, "name": "Київ", "country_code": "UA", "latitude": 50.45, "longitude": 30.52,
                 "admin1": "Місто Київ", "admin2": ""},
                {"id": 2, "name": "Kyiv", "country_code": "XX", "latitude": 0, "longitude": 0},
            ]}).encode()

        search = PlaceSearch(fetch=fetch, clock=lambda: self.now)
        result = search.search("Київ")
        self.assertEqual(len(result["results"]), 1)
        self.assertEqual(result["results"][0]["region"], "Місто Київ")
        search.search("київ")
        self.assertEqual(len(calls), 1)
        with self.assertRaises(ValueError):
            search.search("x")

    def test_http_feed_search_and_static_path_boundary(self):
        feed = FireFeed(fetch=lambda url: CSV, clock=lambda: self.now, sources=self.sources)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "web"
            root.mkdir()
            (root / "index.html").write_text("<!doctype html>preview", encoding="utf-8")
            (Path(directory) / "secret.txt").write_text("outside", encoding="utf-8")
            handler = handler_for(load_map(), load_scenarios(), feed=feed, places=PlaceSearch(), web_dir=root)
            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
                thread = Thread(target=server.serve_forever)
                thread.start()
                origin = f"http://127.0.0.1:{server.server_port}"
                try:
                    with urlopen(origin + "/api/fire-feed", timeout=5) as response:
                        self.assertEqual(json.load(response)["status"], "ready")
                    with urlopen(origin + "/", timeout=5) as response:
                        self.assertIn(b"preview", response.read())
                    for path in ("/api/places?q=x", "/%2e%2e/secret.txt"):
                        with self.assertRaises(HTTPError):
                            urlopen(origin + path, timeout=5)
                finally:
                    server.shutdown()
                    thread.join()

    def test_small_village_falls_back_to_osm_and_rejects_foreign_places(self):
        def fetch(url):
            if "open-meteo" in url:
                return b'{"results":[]}'
            return json.dumps({"features": [
                {"properties": {"osm_key": "place", "osm_id": 3550767, "name": "Natalyne", "countrycode": "UA",
                                "state": "Kharkiv Oblast"}, "geometry": {"type": "Point", "coordinates": [35.47588, 49.346809]}},
                {"properties": {"osm_key": "place", "osm_id": 2, "name": "Foreign", "countrycode": "RU"},
                 "geometry": {"type": "Point", "coordinates": [37.8, 51.7]}},
            ]}).encode()
        result = PlaceSearch(fetch=fetch, clock=lambda: self.now).search("Наталине")
        self.assertEqual(result["source"], "OpenStreetMap / Photon")
        self.assertEqual(len(result["results"]), 1)
        self.assertEqual(result["results"][0]["latitude"], 49.346809)


if __name__ == "__main__":
    unittest.main()
