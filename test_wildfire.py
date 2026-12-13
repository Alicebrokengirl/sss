import unittest

from draw_map import load_map
from evacuation import calculate, load_scenarios
from wildfire import FireGrid, closure_time, simulate_fire


class FireTests(unittest.TestCase):
    def setUp(self):
        self.village = {"width_m": 500, "height_m": 500, "forest_outline": []}
        self.conditions = {
            "cell_m": 50, "ignition_xy_m": [225, 225], "wind_effect": 0,
            "wind_toward_deg": 90, "dryness_factor": 1, "open_m_per_s": 1, "forest_m_per_s": 1,
        }

    def test_no_wind_has_equal_arrival_times(self):
        grid = simulate_fire(self.village, self.conditions, 100)
        self.assertEqual(grid.arrivals[(4, 4)], 0)
        for cell in ((3, 4), (5, 4), (4, 3), (4, 5)):
            self.assertEqual(grid.arrivals[cell], 50)
        self.assertIsNone(grid.for_display()["arrival_s"][0][0])

    def test_wind_change_mid_edge_preserves_distance_already_travelled(self):
        conditions = self.conditions | {'wind_periods': [
            {'start_s': 0, 'wind_toward_deg': 90, 'wind_effect': .5},
            {'start_s': 20, 'wind_toward_deg': 270, 'wind_effect': .5},
        ]}
        grid = simulate_fire(self.village, conditions, 100)
        self.assertAlmostEqual(grid.arrivals[5, 4], 20 + (50 - 30) / .5)
        self.assertAlmostEqual(grid.arrivals[3, 4], 20 + (50 - 10) / 1.5)
        self.assertAlmostEqual(grid.arrivals[4, 5], 50)

    def test_wind_changes_relative_arrival_time(self):
        grid = simulate_fire(self.village, self.conditions | {"wind_effect": 0.5}, 250)
        self.assertAlmostEqual(grid.arrivals[(5, 4)], 50 / 1.5)
        self.assertEqual(grid.arrivals[(3, 4)], 100)

    def test_slope_is_directional_and_bounded(self):
        heights = {(col, row): col * 50 for col in range(10) for row in range(10)}
        grid = simulate_fire(self.village | {'elevation_m': heights}, self.conditions, 150)
        self.assertEqual(grid.arrivals[5, 4], 25)
        self.assertEqual(grid.arrivals[3, 4], 100)
        self.assertEqual(grid.arrivals[4, 3], 50)

    def test_terrarium_sampling_across_tile_boundary(self):
        from geography import LocalFrame
        from terrain import grid_heights
        # Four tiles meet at the centre of the equatorial cell.
        def tile(key):
            return bytes([128, 10 if key[0] < 2048 else 20, 128]) * 256**2
        heights = grid_heights(LocalFrame(0, 0, 50, 50), 50, tile)
        self.assertAlmostEqual(heights[0, 0], 15.5)

    def test_buffer_and_time_reserve(self):
        grid = FireGrid(50, 2, 2, {(0, 0): 70, (1, 0): 95})
        self.assertEqual(closure_time(grid, (60, 10), (80, 20), 0, 20), 75)
        self.assertEqual(closure_time(grid, (60, 10), (80, 20), 10, 20), 50)
        self.assertEqual(closure_time(grid, (60, 10), (80, 20), 10, 80), 0)
        self.assertIsNone(closure_time(grid, (0, 80), (80, 80), 10, 20))

    def test_fire_scenarios_affect_plan_and_preserve_earlier_known_closure(self):
        config, village = load_scenarios(), load_map()
        east = config["scenarios"][2]
        southeast = config["scenarios"][3]
        first, second = (calculate(village, config, case) for case in (east, southeast))
        self.assertEqual(first["recommended"], ["clinic"])
        self.assertEqual(first["plans"][0]["delivered"], 15)
        self.assertEqual(second["plans"][0]["delivered"], 12)
        self.assertNotEqual(first["hazard"]["roads"], second["hazard"]["roads"])
        closed = calculate(village, config, east | {"road_closes_s": {"east-exit": 0}})
        self.assertEqual(closed["hazard"]["roads"]["east-exit"], 0)
        self.assertEqual(closed["plans"][1]["delivered"], 0)

    def test_regional_fire_intersects_curved_local_roads(self):
        config = load_scenarios()
        case = next(scenario for scenario in config["scenarios"] if scenario["id"] == "natalyne-fire")
        result = calculate(load_map(), config, case)
        self.assertTrue(result["map"]["forest_polygons"])
        self.assertTrue(result["hazard"]["roads"])
        self.assertLess(result["hazard"]["nodes"]["refuge"], config["horizon_s"])
        self.assertEqual(result["recommended"], [])

    def test_threat_events_use_effective_deadlines_and_preserve_sources(self):
        config, village = load_scenarios(), load_map()
        scenario = config["scenarios"][2] | {"road_closes_s": {"east-exit": 0}}
        result = calculate(village, config, scenario)
        threat = result["threat"]
        self.assertEqual(threat["fire_conditions"]["suppression"], "none")
        self.assertEqual(threat["fire_conditions"]["access"], "unavailable_assumption")
        events = threat["events"]
        self.assertEqual([event["time_s"] for event in events], sorted(event["time_s"] for event in events))
        road = next(event for event in events if event["target"] == "east-exit")
        self.assertEqual((road["time_s"], road["source"]), (0, "declared"))
        self.assertTrue(any(event["source"] == "fire_model" for event in events))
        for event in events:
            limits = result["hazard"]["roads" if event["kind"] == "road" else "nodes"]
            self.assertEqual(event["time_s"], limits[event["target"]])

    def test_declared_scenario_has_no_fire_conditions(self):
        config = load_scenarios()
        result = calculate(load_map(), config, config["scenarios"][0])
        self.assertIsNone(result["threat"]["fire_conditions"])
        self.assertTrue(all(event["source"] == "declared" for event in result["threat"]["events"]))


if __name__ == "__main__":
    unittest.main()
