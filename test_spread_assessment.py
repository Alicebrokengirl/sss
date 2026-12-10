import json
import unittest
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from threading import Thread
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from draw_map import load_map
from evacuation import load_scenarios
from server import handler_for
from spread_assessment import SpreadAssessmentService, WeatherUnavailable
from geography import LocalFrame


class SpreadAssessmentTests(unittest.TestCase):
    def setUp(self):
        self.config = load_scenarios()
        self.now = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        self.calls = 0
        self.payload = {
            "utc_offset_seconds": 0, "latitude": 49.35, "longitude": 35.5,
            "current_units": {"temperature_2m": "°C", "relative_humidity_2m": "%", "wind_speed_10m": "m/s", "wind_direction_10m": "°"},
            "current": {"time": int(self.now.timestamp()), "temperature_2m": 7, "relative_humidity_2m": 90,
                        "wind_speed_10m": 3, "wind_direction_10m": 270},
        }

        def fetch(url):
            self.calls += 1
            return json.dumps(self.payload).encode()

        self.service = SpreadAssessmentService(self.config, fetch=fetch, clock=lambda: self.now)
        self.request = {"site": "natalyne", "latitude": 49.346809, "longitude": 35.47588, "horizon_minutes": 90}

    def test_current_weather_and_real_geometry_remain_distinct_from_assumptions(self):
        result = self.service.assess(self.request)
        self.assertEqual(result["status"], "experimental_scenario")
        self.assertEqual(result["weather"]["wind_toward_deg"], 90)
        self.assertEqual(result["parameters"]["wind_toward_deg"], 90)
        self.assertEqual(result["parameters"]["dryness_factor"], .92)
        self.assertEqual(result["seed"]["source"], "user_defined")
        self.assertEqual(len(result["forests"]["features"]), 5)
        self.assertEqual({target["kind"] for target in result["targets"]}, {"road", "settlement_reference"})
        self.assertTrue(all("Зупинка" not in target["name"] and "Група" not in target["name"] for target in result["targets"]))
        for target in result["targets"]:
            if target["threat_s"] is not None:
                self.assertEqual(target["planning_deadline_s"], max(0, target["threat_s"] - 120))

    def test_geographic_bands_are_closed_inside_coverage_and_time_horizon(self):
        result = self.service.assess(self.request)
        west, south, east, north = result["site"]["bounds"]
        self.assertTrue(result["bands"]["features"])
        for feature in result["bands"]["features"]:
            ring = feature["geometry"]["coordinates"][0]
            self.assertEqual(ring[0], ring[-1])
            self.assertLessEqual(feature["properties"]["to_s"], result["horizon_s"])
            for lon, lat in ring:
                self.assertTrue(west <= lon <= east and south <= lat <= north)

    def test_invalid_requests_fail_before_weather_fetch(self):
        for request in (None, {**self.request, "site": {}}, {**self.request, "latitude": float("nan")},
                        {**self.request, "latitude": True}, {**self.request, "longitude": 30},
                        {**self.request, "horizon_minutes": 91}, {**self.request, "speed": 10}):
            with self.subTest(request=request), self.assertRaises(ValueError):
                self.service.assess(request)
        self.assertEqual(self.calls, 0)

    def test_stale_or_wrong_unit_weather_is_not_replaced_by_demo_weather(self):
        self.payload["current_units"]["wind_speed_10m"] = "km/h"
        with self.assertRaises(WeatherUnavailable):
            self.service.assess(self.request)
        self.payload["current_units"]["wind_speed_10m"] = "m/s"
        self.payload["current"]["time"] -= 7200
        with self.assertRaises(WeatherUnavailable):
            self.service.assess(self.request)

    def test_weather_cache_is_short_lived_and_responses_do_not_mutate_it(self):
        first = self.service.assess(self.request)
        first["weather"]["wind_toward_deg"] = 0
        self.now += timedelta(minutes=1)
        second = self.service.assess(self.request)
        self.assertEqual(self.calls, 1)
        self.assertEqual(second["weather"]["wind_toward_deg"], 90)
        self.now += timedelta(minutes=10)
        self.service.assess(self.request)
        self.assertEqual(self.calls, 2)

    def test_http_sites_assessment_and_bad_request(self):
        handler = handler_for(load_map(), self.config, assessments=self.service)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            origin = f"http://127.0.0.1:{server.server_port}"
            try:
                with urlopen(origin + "/api/spread/sites", timeout=5) as response:
                    self.assertTrue(any(site["id"] == "ukraine" for site in json.load(response)))
                request = Request(origin + "/api/spread", json.dumps(self.request).encode(), {"Content-Type": "application/json"})
                with urlopen(request, timeout=5) as response:
                    self.assertEqual(json.load(response)["weather"]["wind_toward_deg"], 90)
                bad = Request(origin + "/api/spread", b'{"site":"unknown"}', {"Content-Type": "application/json"})
                with self.assertRaises(HTTPError) as error:
                    urlopen(bad, timeout=5)
                self.assertEqual(error.exception.code, 400)
                self.payload["current_units"]["wind_speed_10m"] = "km/h"
                self.service.weather_cache.clear()
                with self.assertRaises(HTTPError) as error:
                    urlopen(request, timeout=5)
                self.assertEqual(error.exception.code, 503)
            finally:
                server.shutdown()
                thread.join()

    def test_countrywide_request_uses_requested_geography_and_compares_a_strip(self):
        frame = LocalFrame(50.45, 30.52, 500, 500)
        village = {'width_m': 500, 'height_m': 500, 'forest_outline': [], 'forest_polygons': [],
                   'roads': [{'id': 'road', 'name': 'Test road', 'geometry_xy_m': [[400, 0], [400, 500]], 'ends': []}],
                   'nodes': {}, 'objects': [], 'georeference': {'latitude': 50.45, 'longitude': 30.52}, 'name': 'Requested area'}
        class Provider:
            def get(self, latitude, longitude):
                if (latitude, longitude) != (50.45, 30.52):
                    raise AssertionError('Wrong coordinates')
                return {'map': village, 'geography': {'source': 'test fixture', 'fetched_at': '2026-12-10T12:00:00Z', 'quality': {}}}
        service = SpreadAssessmentService(self.config, fetch=self.service.fetch, clock=lambda: self.now, geography=Provider())
        request = {'site': 'ukraine', 'latitude': 50.45, 'longitude': 30.52, 'horizon_minutes': 30,
                   'firebreaks': [{'points': [frame.unproject(300, 5), frame.unproject(300, 495)], 'width_m': 50, 'spread_factor': .1}]}
        result = service.assess(request)
        self.assertEqual(result['site']['name'], 'Requested area')
        self.assertEqual(result['site']['center'], [30.52, 50.45])
        self.assertEqual(len(result['targets']), 1)
        change = result['comparison']['changes'][0]
        self.assertIsNotNone(change['baseline_threat_s'])
        self.assertTrue(change['gain_s'] is None or change['gain_s'] >= 0)


if __name__ == "__main__":
    unittest.main()
