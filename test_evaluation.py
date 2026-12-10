import unittest
from copy import deepcopy

from draw_map import load_map
from evacuation import calculate, load_scenarios
from evaluate import report, sensitivity_cases, verify_result


class EvaluationTests(unittest.TestCase):
    def setUp(self):
        self.village, self.config = load_map(), load_scenarios()

    def test_all_scenarios_and_predeclared_sensitivity_matrix(self):
        for case in self.config["scenarios"]:
            verify_result(self.village, calculate(self.village, self.config, case))
        cases = list(sensitivity_cases(self.village, self.config))
        self.assertEqual(len(cases), 18)
        for _, _, _, village, result in cases:
            verify_result(village, result)
        self.assertEqual(self.village, load_map())
        self.assertEqual(self.config, load_scenarios())

    def test_verifier_rejects_double_counting_and_closed_road_exit(self):
        result = calculate(self.village, self.config, self.config["scenarios"][0])
        invalid = deepcopy(result)
        invalid["plans"][0]["delivered"] += 1
        with self.assertRaises(ValueError):
            verify_result(self.village, invalid)
        invalid = deepcopy(result)
        leg = invalid["plans"][0]["trips"][0]["outbound"][0]
        invalid["hazard"]["roads"][leg["road"]] = leg["exited_s"]
        with self.assertRaises(ValueError):
            verify_result(self.village, invalid)

    def test_report_distinguishes_sensitivity_from_real_world_validation(self):
        text = report(self.village, self.config)
        self.assertIn("18 запусків", text)
        self.assertIn("не перевірка точності на реальних пожежах", text)
        self.assertIn("гірших результатів", text)


if __name__ == "__main__":
    unittest.main()
