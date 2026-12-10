import unittest

from geography import LocalFrame, clip_line, clip_ring, parse_osm
from wildfire import simulate_fire


class GeographyTests(unittest.TestCase):
    def test_projection_round_trip_and_clipping(self):
        frame = LocalFrame(50.45, 30.52)
        point = [30.524, 50.454]
        restored = frame.unproject(*frame.project(*point))
        self.assertAlmostEqual(point[0], restored[0], places=6)
        self.assertAlmostEqual(point[1], restored[1], places=6)
        self.assertEqual(clip_line([[-10, 50], [110, 50]], 100, 100), [[[0, 50], [100, 50]]])
        ring = clip_ring([[-10, -10], [110, -10], [110, 110], [-10, 110], [-10, -10]], 100, 100)
        self.assertTrue(all(0 <= x <= 100 and 0 <= y <= 100 for x, y in ring))

    def test_osm_real_objects_are_not_demo_stops_or_groups(self):
        frame = LocalFrame(50.45, 30.52)
        raw = {"elements": [
            {"type": "node", "id": 1, "lat": 50.45, "lon": 30.52, "tags": {"place": "village", "name": "Приклад"}},
            {"type": "node", "id": 2, "lat": 50.451, "lon": 30.521},
            {"type": "way", "id": 3, "nodes": [1, 2], "tags": {"highway": "residential", "name": "Вулиця"}},
            {"type": "way", "id": 4, "nodes": [1, 2], "tags": {"power": "line"}},
        ]}
        village = parse_osm(raw, frame)
        self.assertEqual(village["roads"][0]["name"], "Вулиця")
        self.assertEqual({item["kind"] for item in village["objects"]}, {"power_line", "settlement_reference"})
        self.assertNotIn("groups", village)

    def test_firebreak_delay_uses_width_not_an_entire_grid_cell(self):
        village = {"width_m": 500, "height_m": 500, "forest_outline": []}
        weather = {"cell_m": 50, "ignition_xy_m": [175, 225], "wind_effect": 0, "wind_toward_deg": 0,
                   "forest_m_per_s": 1, "open_m_per_s": 1, "dryness_factor": 1}
        baseline = simulate_fire(village, weather, 1000)
        protected = simulate_fire(village, weather | {"firebreaks": [
            {"ends_xy_m": [[225, 0], [225, 500]], "width_m": 20, "spread_factor": .1}]}, 1000)
        self.assertAlmostEqual(baseline.arrivals[5, 4], 100)
        self.assertAlmostEqual(protected.arrivals[5, 4], 280)
        self.assertTrue(all(protected.arrivals[cell] >= value for cell, value in baseline.arrivals.items()))

    def test_water_cells_are_not_burnable(self):
        village = {"width_m": 150, "height_m": 50, "forest_outline": [],
                   "water_areas": [{"outer": [[50, 0], [100, 0], [100, 50], [50, 50], [50, 0]], "holes": []}]}
        weather = {"cell_m": 50, "ignition_xy_m": [25, 25], "wind_effect": 0, "wind_toward_deg": 0,
                   "forest_m_per_s": 1, "open_m_per_s": 1, "dryness_factor": 1}
        grid = simulate_fire(village, weather, 1000)
        self.assertNotIn((1, 0), grid.arrivals)
        self.assertNotIn((2, 0), grid.arrivals)


if __name__ == "__main__":
    unittest.main()
