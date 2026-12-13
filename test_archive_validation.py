import unittest

from archive_validation import growth_projection, metrics, observation_time, raster
from geography import LocalFrame


class ArchiveValidationTests(unittest.TestCase):
    def test_growth_uses_common_history_and_earliest_reachable_cells(self):
        history = set(range(10))
        current = {0, 1, 2, 99}
        arrivals = {0: 0, 3: 15, 4: 3, 5: 6, 100: 1}
        self.assertEqual(growth_projection({0}, current, history, 20, 10, arrivals), current | {4})
        self.assertEqual(growth_projection({0, 1, 2, 3}, current, history, 20, 10, arrivals), current)

    def test_raster_respects_holes_and_area_units(self):
        frame = LocalFrame(50, 30, 100, 100)
        outer = [frame.unproject(x, y) for x, y in ((0, 0), (100, 0), (100, 100), (0, 100), (0, 0))]
        hole = [frame.unproject(x, y) for x, y in ((20, 20), (80, 20), (80, 80), (20, 80), (20, 20))]
        mask = raster({'features': [{'geometry': {'type': 'Polygon', 'coordinates': [outer, hole]}}]}, frame, 10)
        self.assertEqual(len(mask), 64)
        self.assertNotIn((5, 5), mask)
        self.assertIn((0, 0), mask)

    def test_metrics_only_use_jointly_observed_domain(self):
        prediction, observed = {(0, 0), (1, 0)}, {(1, 0), (2, 0)}
        result = metrics(prediction, observed, {(0, 0), (1, 0), (2, 0)}, 100)
        self.assertAlmostEqual(result['iou'], 1 / 3)
        self.assertEqual(result['precision'], .5)
        self.assertEqual(result['predicted_ha'], 2)
        limited = metrics(prediction, observed, {(0, 0), (1, 0)}, 100)
        self.assertEqual(limited['recall'], 1)
        self.assertEqual(limited['observed_ha'], 1)

    def test_mixed_acquisition_times_cannot_be_silently_combined(self):
        product = {'layers': {'observedEventA': {'features': [{'properties': {'dmg_src_id': 1}}, {'properties': {'dmg_src_id': 2}}]}},
                   'sources': [{'src_id': '1', 'src_date': '15/04/2020', 'source_tm': 'T09:00:00Z'},
                               {'src_id': '2', 'src_date': '17/04/2020', 'source_tm': 'T09:00:00Z'}]}
        with self.assertRaises(ValueError):
            observation_time(product)


if __name__ == '__main__':
    unittest.main()
