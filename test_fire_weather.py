import json
import unittest
from datetime import datetime, timezone
from unittest.mock import Mock

from fire_weather import FireWeather, POINTS, UNITS, fosberg


class WeatherTest(unittest.TestCase):
    def setUp(self):
        self.time = datetime(2026, 8, 1, 12, tzinfo=timezone.utc)
        self.rows = [
            {'latitude': lat, 'longitude': lon, 'hourly_units': dict(UNITS), 'utc_offset_seconds': 0,
             'hourly': {'time': [int(self.time.timestamp()) + i * 3600 for i in range(25)],
                        'temperature_2m': [30] * 25, 'relative_humidity_2m': [25] * 25, 'wind_speed_10m': [5] * 25}}
            for _, lat, lon in POINTS
        ]
        self.fetch = Mock(side_effect=lambda url: json.dumps(self.rows))
        self.service = FireWeather(self.fetch, lambda: self.time)

    def test_index_scales_and_bounds(self):
        self.assertEqual([fosberg(30, h, 5) for h in (5, 25, 70)], [34.5, 26.5, 14.8])
        self.assertLess(fosberg(30, 25, 1), fosberg(30, 25, 5))
        self.assertEqual(fosberg(40, 2, 50), 100)

    def test_missing_data_and_unit_errors_do_not_become_low_scores(self):
        self.rows[0]['hourly']['temperature_2m'][4] = None
        self.rows[1]['hourly_units']['wind_speed_10m'] = 'km/h'
        self.rows[2]['hourly']['relative_humidity_2m'][6] = 110
        result = self.service.snapshot()
        self.assertEqual(len(result['points']), len(POINTS) - 3)
        self.assertEqual(result['points'][0]['name'], POINTS[3][0])
        self.assertEqual(result['points'][0]['series'][-1]['index'], 26.5)

    def test_hour_change_rejects_stale_forecast_and_limits_retries(self):
        self.assertIsNotNone(self.service.snapshot())
        self.service.snapshot()
        self.assertEqual(self.fetch.call_count, 1)
        self.time = self.time.replace(hour=13)
        self.assertIsNone(self.service.snapshot())
        self.assertIsNone(self.service.snapshot())
        self.assertEqual(self.fetch.call_count, 2)
