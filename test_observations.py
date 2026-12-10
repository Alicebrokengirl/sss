import unittest
from copy import deepcopy

from draw_map import load_map
from evacuation import calculate, load_scenarios
from observations import attach_snapshot, iso, parse_firms, parse_weather, project_point, utc_time


class ObservationTests(unittest.TestCase):
    """Синтетичні записи перевіряють імпорт; це не архів реальної пожежі."""

    def setUp(self):
        self.alert = utc_time("2024-08-15T12:00:00Z")
        self.csv = ("latitude,longitude,acq_date,acq_time,satellite,instrument,confidence,frp\n"
                    "49.346809,35.47588,2024-08-15,1130,N,VIIRS,n,4.5\n"
                    "49.346809,35.47588,2024-08-15,1130,N,VIIRS,n,4.5\n"
                    "49.346809,35.47588,2024-08-15,1230,N,VIIRS,h,5\n"
                    "50,36,2024-08-15,1100,N,VIIRS,n,8\n")

    def weather(self):
        return {"latitude": 49.35, "longitude": 35.5, "utc_offset_seconds": 0,
                "hourly_units": {"temperature_2m": "°C", "relative_humidity_2m": "%",
                                 "wind_speed_10m": "m/s", "wind_direction_10m": "°"},
                "hourly": {"time": [1723723200, 1723726800], "temperature_2m": [24, 25],
                           "relative_humidity_2m": [40, 35], "wind_speed_10m": [3, 5],
                           "wind_direction_10m": [270, 180]}}

    def snapshot(self):
        points, filtering = parse_firms(self.csv, "natalyne", self.alert)
        return {"schema_version": 1, "site": "natalyne", "alert_at": iso(self.alert),
                "captured_at": iso(self.alert), "sources": [], "hotspots": points,
                "weather": None, "filtering": filtering, "seed_index": None}

    def test_projection_matches_regional_map_and_future_points_are_withheld(self):
        points, stats = parse_firms(self.csv, "natalyne", self.alert)
        self.assertEqual(project_point("natalyne", 49.346809, 35.47588), [1000, 900])
        self.assertEqual(len(points), 1)
        self.assertEqual(points[0]["time_s"], -1800)
        self.assertEqual(stats, {"future_rows_excluded": 1, "outside_map_rows_excluded": 1})

    def test_weather_uses_current_hour_and_converts_from_to_toward(self):
        weather = parse_weather(self.weather(), self.alert)
        self.assertEqual(weather["wind_from_deg"], 270)
        self.assertEqual(weather["wind_toward_deg"], 90)
        self.assertEqual(weather["temperature_c"], 24)
        invalid = self.weather()
        invalid["hourly_units"]["wind_speed_10m"] = "km/h"
        with self.assertRaises(ValueError):
            parse_weather(invalid, self.alert)
        with self.assertRaises(ValueError):
            parse_weather(self.weather(), utc_time("2024-08-15T11:00:00Z"))

    def test_observations_do_not_silently_replace_demo_conditions(self):
        config = load_scenarios()
        original = deepcopy(config["scenarios"])
        attach_snapshot(config, self.snapshot())
        self.assertEqual(config["scenarios"], original)
        case = next(case for case in config["scenarios"] if case["id"] == "natalyne-fire")
        result = calculate(load_map(), config, case)
        self.assertEqual(result["observations"]["hotspots"][0]["time_s"], -1800)
        self.assertIsNone(calculate(load_map(), config, config["scenarios"][0])["observations"])

    def test_explicit_observation_seed_reaches_calculation(self):
        snapshot = self.snapshot()
        snapshot["seed_index"] = 0
        snapshot["weather"] = parse_weather(self.weather(), self.alert)
        config = load_scenarios()
        attach_snapshot(config, snapshot)
        case = config["scenarios"][-1]
        self.assertEqual(case["fire"]["ignition_xy_m"], [1000, 900])
        self.assertEqual(case["fire"]["ignition_s"], -1800)
        self.assertEqual(case["fire"]["wind_toward_deg"], 90)
        result = calculate(load_map(), config, case)
        self.assertEqual(result["scenario"]["data_status"], "observation_seeded_scenario")
        self.assertIsNotNone(result["fire"])

    def test_invalid_times_coordinates_and_future_snapshot_fail(self):
        with self.assertRaises(ValueError):
            utc_time("2024-08-15T12:00:00")
        with self.assertRaises(ValueError):
            parse_firms(self.csv.replace("49.346809", "nan"), "natalyne", self.alert)
        invalid = self.snapshot()
        invalid["hotspots"][0]["observed_at"] = "2024-08-15T13:00:00Z"
        with self.assertRaises(ValueError):
            attach_snapshot(load_scenarios(), invalid)
        invalid = self.snapshot()
        invalid["weather"] = parse_weather(self.weather(), self.alert)
        invalid["weather"]["valid_at"] = "2024-08-15T13:00:00Z"
        with self.assertRaises(ValueError):
            attach_snapshot(load_scenarios(), invalid)

    def test_committed_weather_snapshot_can_be_loaded_without_network(self):
        from pathlib import Path
        config = load_scenarios(Path(__file__).parent / "examples" / "natalyne-weather.json")
        case = next(case for case in config["scenarios"] if case["id"] == "natalyne-fire")
        result = calculate(load_map(), config, case)
        self.assertEqual(result["observations"]["weather"]["status"], "reanalysis")
        self.assertEqual(result["observations"]["weather"]["temperature_c"], 25.8)
        self.assertEqual(result["observations"]["hotspots"], [])
        self.assertEqual(result["threat"]["fire_conditions"]["wind_toward_deg"], case["fire"]["wind_toward_deg"])


if __name__ == "__main__":
    unittest.main()
