import json
import unittest
from datetime import datetime, timezone
from pathlib import Path
from tempfile import TemporaryDirectory

from community_network import CommunityNetworks, build_network
from evacuation_map import evacuation_plan
from geography import LocalFrame
from monitoring import UkraineBoundary
from wildfire import FireGrid
from evacuation import load_scenarios
from spread_assessment import SpreadAssessmentService


class CommunityNetworkTest(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 11, 9, tzinfo=timezone.utc)
        self.frame = LocalFrame(49.84, 24.03)
        self.source = "https://publisher.example/evacuation"
        self.plan = {
            "schema_version": 1, "source_url": self.source, "name": "Тестова громада",
            "bounds": [24, 49.82, 24.06, 49.86],
            "checked_at": "2026-12-11T08:30:00Z", "valid_until": "2026-12-11T11:00:00Z",
            "pickups": [{"node": 2, "name": "Посадка"}],
            "refuge": {"node": 3, "name": "Прийом"},
            "groups": [{"node": 4, "name": "Група", "people": 8, "preparation_s": 30, "walk_m_per_s": 1}],
            "bus": {"garage_node": 1, "seats": 10, "max_trips": 1, "boarding_s_per_person": 5, "turnaround_s": 60},
            "closed_ways": [],
            "corridors": [{"way": 11, "from": 1, "to": 2, "walk": False, "bus_travel_s": 20},
                          {"way": 12, "from": 2, "to": 3, "walk": False, "bus_travel_s": 30},
                          {"way": 13, "from": 4, "to": 2, "walk": True}],
        }
        self.osm = {"elements": [
            *[{"type": "node", "id": node, "lon": lon, "lat": lat} for node, lon, lat in
              ((1, 24.030, 49.840), (2, 24.031, 49.840), (3, 24.032, 49.840), (4, 24.031, 49.841))],
            {"type": "way", "id": 11, "nodes": [1, 2], "tags": {"highway": "residential", "oneway": "yes"}},
            {"type": "way", "id": 12, "nodes": [2, 3], "tags": {"highway": "residential"}},
            {"type": "way", "id": 13, "nodes": [4, 2], "tags": {"highway": "footway"}},
        ]}

    def result(self):
        graph = build_network(self.plan, self.osm, self.frame, 20, UkraineBoundary(), self.now)
        return evacuation_plan(("test", graph, []), self.frame, FireGrid(50, 60, 60, {}), 1800,
                               {"buffer_m": 20, "reserve_s": 120})

    def test_routes_test_community_and_honours_verified_closure(self):
        result = self.result()
        self.assertEqual(result["data_status"], "community_publication")
        self.assertEqual(result["plans"][0]["delivered"], 8)
        self.plan["closed_ways"] = [{"way": 12, "closed_from": "2026-12-11T08:50:00Z"}]
        self.assertEqual(self.result()["status"], "no_feasible_plan")

    def test_routes_do_not_reverse_oneway_or_allow_private_way(self):
        self.osm["elements"][4]["tags"]["oneway"] = "-1"
        self.assertEqual(self.result()["status"], "no_feasible_plan")
        self.osm["elements"][4]["tags"]["access"] = "private"
        with self.assertRaisesRegex(ValueError, "обмеження"):
            self.result()

    def test_uses_only_a_current_matching_community_publication(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "pilot"
            path.mkdir()
            (path / "plan.json").write_text(json.dumps(self.plan), encoding="utf-8")
            (path / "osm.json").write_text(json.dumps(self.osm), encoding="utf-8")
            catalog = CommunityNetworks(directory, self.source)
            self.assertIsNotNone(catalog.select(self.frame, 49.84, 24.03, self.now, 1800, 20)[0])
            self.assertIsNone(catalog.select(self.frame, 49.84, 24.03, self.now, 7201, 20)[0])
            self.assertIsNone(catalog.select(self.frame, 50, 25, self.now, 1800, 20)[0])

    def test_live_assessment_requires_a_current_plan_and_does_not_fall_back_to_pilot(self):
        from copy import deepcopy
        from test_spread_assessment import SpreadAssessmentTests

        sample = SpreadAssessmentTests()
        sample.setUp()
        sample.payload["current"]["time"] = int(self.now.timestamp())
        country = {"width_m": self.frame.width, "height_m": self.frame.height, "forest_outline": [],
                   "forest_polygons": [], "roads": [], "nodes": {}, "objects": [],
                   "georeference": {"latitude": self.frame.latitude, "longitude": self.frame.longitude},
                   "name": "Локальна ділянка"}

        class Geography:
            def get(self, latitude, longitude):
                return {"map": deepcopy(country), "geography": {"source": "OSM", "fetched_at": "2026-12-11T09:00:00Z"}}

        with TemporaryDirectory() as directory:
            service = SpreadAssessmentService(load_scenarios(), fetch=sample.service.fetch,
                                               clock=lambda: self.now, geography=Geography())
            request = {"site": "ukraine", "latitude": 49.84, "longitude": 24.03, "horizon_minutes": 30}
            without = service.assess(request)["evacuation"]
            self.assertEqual(without["status"], "unavailable")
            self.assertFalse(without.get("plans"))

            path = Path(directory) / "local"
            path.mkdir()
            (path / "plan.json").write_text(json.dumps(self.plan), encoding="utf-8")
            (path / "osm.json").write_text(json.dumps(self.osm), encoding="utf-8")
            service.communities = CommunityNetworks(directory, self.source)
            with_plan = service.assess(request)["evacuation"]
            self.assertEqual(with_plan["data_status"], "community_publication")
            self.assertEqual(with_plan["total"], 8)
            self.assertEqual(len(with_plan["plans"]), 1)
            self.assertEqual(with_plan["source_url"], self.source)
