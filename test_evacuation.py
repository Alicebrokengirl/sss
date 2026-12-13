import json
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from urllib.error import HTTPError
from urllib.request import urlopen

from draw_map import load_map
from evacuation import Hazard, calculate, compare, drive, load_scenarios, reserve_road, road_routes, walkway_id
from server import handler_for


class EvacuationTests(unittest.TestCase):
    def setUp(self):
        self.village = load_map()
        self.config = load_scenarios()

    def test_reference_map_and_earlier_closure(self):
        basic, early = [calculate(self.village, self.config, case) for case in self.config["scenarios"][:2]]
        self.assertEqual(basic["nearest"], ["school"])
        self.assertEqual(basic["recommended"], ["clinic"])
        self.assertEqual(early["recommended"], ["junction"])
        clinic = next(plan for plan in early["plans"] if plan["stop"] == "clinic")
        self.assertEqual(clinic["delivered"], 12)
        self.assertEqual(clinic["unserved_by_district"], {"north": 6, "edge": 6})
        for scenario in (basic, early):
            for plan in scenario["plans"]:
                self.assertEqual(plan["delivered"] + sum(plan["unserved_by_district"].values()), 24)
                for trip in plan["trips"]:
                    self.assertGreaterEqual(trip["departure_s"], trip["pickup_arrival_s"])
                    self.assertLessEqual(sum(trip["boarded"].values()), 12)
                    for leg in trip["inbound"] + trip["outbound"]:
                        if leg["road"] in scenario["hazard"]["roads"]:
                            self.assertLess(leg["exited_s"], scenario["hazard"]["roads"][leg["road"]])

    def test_road_boundary_and_alternative_route(self):
        hazard = Hazard(1000, roads={"east-exit": 220})
        forward = road_routes(self.village, "refuge", "clinic")
        self.assertIsNone(drive(forward[0], 0, hazard, {}, {}))
        self.village["roads"].append({"id": "connector", "ends": ["school_gate", "clinic"], "bus_travel_s": 100})
        forward = road_routes(self.village, "refuge", "clinic")
        viable = [route for route in forward if drive(route, 0, hazard, {}, {}) is not None]
        self.assertEqual(len(viable), 1)
        self.assertEqual([leg[2]["id"] for leg in viable[0]], ["school-exit", "connector"])

    def test_walking_detour_and_disconnected_district(self):
        hazard = Hazard(5400, walkways={walkway_id("north", "clinic"): 0})
        open_plans = compare(self.village, Hazard(5400), [])["plans"]
        detour = compare(self.village, hazard, [])["plans"]
        self.assertGreater(detour[1]["approach_s"]["north"], open_plans[1]["approach_s"]["north"])
        hazard.walkways[walkway_id("north", "school")] = 0
        blocked = compare(self.village, hazard, [])["plans"]
        self.assertTrue(all(plan["unreachable_by_district"] == {"north": 8} for plan in blocked))

    def test_waiting_at_closed_stop_and_refuge(self):
        hazard = Hazard(5400, nodes={"clinic": 360})
        plans = compare(self.village, hazard, [])["plans"]
        self.assertEqual(plans[1]["delivered"], 0)
        hazard = Hazard(5400, nodes={"refuge": 5400})
        self.assertEqual(compare(self.village, hazard, [])["recommended"], [])

    def test_fifo_and_bus_reservation(self):
        entered, reservation = reserve_road(10, 5, (5, 10, 12), (0, 0))
        self.assertEqual((entered, reservation), (15, (2, 20)))
        self.assertEqual(reserve_road(19, 5, (5, 10, 12), reservation), (25, (3, 30)))

    def test_regional_profiles_use_their_own_road_geometry_and_deadlines(self):
        for site, profile in self.config["sites"].items():
            cases = [case for case in self.config["scenarios"] if case.get("site") == site and "focus_closes_s" in case]
            normal, early = [calculate(self.village, self.config, case) for case in cases]
            self.assertEqual(normal["map"], profile["map"])
            self.assertTrue(normal["map"]["context_roads"])
            self.assertEqual(early["hazard"]["roads"], {profile["focus_road"]: 650})
            start, modified = [
                next(plan for plan in result["plans"] if plan["stop"] == "stop-a") for result in (normal, early)
            ]
            self.assertGreater(start["delivered"], modified["delivered"])
            for road in normal["map"]["roads"]:
                coords = [normal["map"]["nodes"][end]["xy_m"] for end in road["ends"]]
                self.assertEqual([road["geometry_xy_m"][0], road["geometry_xy_m"][-1]], coords)

    def test_http_contract(self):
        config = load_scenarios(Path(__file__).parent / "examples" / "natalyne-weather.json")
        with ThreadingHTTPServer(("127.0.0.1", 0), handler_for(self.village, config, research_api=True)) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                origin = f"http://127.0.0.1:{server.server_port}"
                with urlopen(origin + "/api/scenarios", timeout=5) as response:
                    self.assertIn("baseline", [case["id"] for case in json.load(response)])
                with urlopen(origin + "/api/plans?scenario=baseline", timeout=5) as response:
                    self.assertEqual(json.load(response)["recommended"], ["clinic"])
                with urlopen(origin + "/api/plans?scenario=natalyne-fire", timeout=5) as response:
                    payload = json.load(response)
                    self.assertEqual(payload["observations"]["weather"]["temperature_c"], 25.8)
                    self.assertEqual(payload["threat"]["source"], "fire_model")
                with self.assertRaises(HTTPError) as invalid:
                    urlopen(origin + "/api/plans?scenario=missing", timeout=5)
                self.assertEqual(invalid.exception.code, 400)
                invalid.exception.close()
            finally:
                server.shutdown()
                thread.join()


if __name__ == "__main__":
    unittest.main()
