"""Hourly Fosberg fire weather index for a fixed set of reference points."""

import json
from math import hypot
from threading import Lock
from urllib.parse import urlencode

from monitoring import fetch_bytes, timestamp, utc_now


POINTS = (
    ('Ужгород', 48.62, 22.30), ('Львів', 49.84, 24.03), ('Луцьк', 50.75, 25.34),
    ('Рівне', 50.62, 26.25), ('Тернопіль', 49.55, 25.59), ('Івано-Франківськ', 48.92, 24.71),
    ('Чернівці', 48.29, 25.94), ('Хмельницький', 49.42, 26.99), ('Житомир', 50.25, 28.66),
    ('Вінниця', 49.23, 28.47), ('Київ', 50.45, 30.52), ('Чернігів', 51.50, 31.29),
    ('Суми', 50.91, 34.80), ('Черкаси', 49.44, 32.06), ('Кропивницький', 48.51, 32.26),
    ('Полтава', 49.59, 34.55), ('Харків', 49.99, 36.23), ('Дніпро', 48.46, 35.05),
    ('Запоріжжя', 47.84, 35.14), ('Донецьк', 48.02, 37.80), ('Луганськ', 48.57, 39.31),
    ('Одеса', 46.48, 30.73), ('Миколаїв', 46.97, 32.00), ('Херсон', 46.64, 32.62),
    ('Сімферополь', 44.95, 34.10), ('Севастополь', 44.62, 33.53),
)
UNITS = {'time': 'unixtime', 'temperature_2m': '°C', 'relative_humidity_2m': '%', 'wind_speed_10m': 'm/s'}


def fosberg(temp, rh, wind):
    """Fosberg (1978): equilibrium moisture, damping and wind in mph."""
    f = temp * 1.8 + 32
    if rh < 10:
        moisture = .03229 + .281073 * rh - .000578 * rh * f
    elif rh <= 50:
        moisture = 2.22749 + .160107 * rh - .01478 * f
    else:
        moisture = 21.0606 + .005565 * rh**2 - .00035 * rh * f - .483199 * rh
    x = min(1, max(0, moisture / 30))
    damping = 1 - 2*x + 1.5*x*x - .5*x**3
    return round(min(100, damping * hypot(1, wind / .44704) / .3002), 1)


def parse_forecast(payload, hour):
    if not isinstance(payload, list) or len(payload) != len(POINTS):
        raise ValueError('Incomplete forecast')
    times = [hour + 3600 * i for i in range(25)]
    points = []
    for (name, lat, lon), row in zip(POINTS, payload):
        if not isinstance(row, dict) or row.get('utc_offset_seconds') != 0 or row.get('hourly_units') != UNITS:
            continue
        if not (abs(row['latitude'] - lat) < .25 and abs(row['longitude'] - lon) < .25):
            continue
        values = row['hourly']
        if values['time'] != times or any(len(values[k]) != 25 for k in UNITS):
            continue
        series = []
        for t, h, w in zip(values['temperature_2m'], values['relative_humidity_2m'], values['wind_speed_10m']):
            if not all(type(v) in (int, float) for v in (t, h, w)) or not (-80 <= t <= 65 and 0 <= h <= 100 and 0 <= w <= 120):
                break
            series.append({'temperature': t, 'humidity': h, 'wind': w, 'index': fosberg(t, h, w)})
        if len(series) == len(times):
            points.append({'name': name, 'latitude': lat, 'longitude': lon, 'series': series})
    if not points:
        raise ValueError('No valid points')
    return {'times': times, 'points': points, 'total': len(POINTS)}


class FireWeather:
    def __init__(self, fetch=fetch_bytes, clock=utc_now):
        self.fetch, self.clock = fetch, clock
        self.lock = Lock()
        self.cached = None
        self.retry_at = 0

    def snapshot(self):
        with self.lock:
            now = self.clock()
            hour = int(now.timestamp()) // 3600 * 3600
            if self.cached and self.cached['times'][0] == hour:
                return self.cached
            if now.timestamp() < self.retry_at:
                return None
            query = urlencode({
                'latitude': ','.join(str(p[1]) for p in POINTS),
                'longitude': ','.join(str(p[2]) for p in POINTS),
                'hourly': 'temperature_2m,relative_humidity_2m,wind_speed_10m',
                'forecast_hours': 25, 'wind_speed_unit': 'ms', 'timeformat': 'unixtime', 'timezone': 'GMT',
            }, safe=',')
            try:
                data = json.loads(self.fetch('https://api.open-meteo.com/v1/forecast?' + query))
                self.cached = parse_forecast(data, hour) | {'fetched_at': timestamp(now)}
                return self.cached
            except (OSError, ValueError, TypeError, KeyError):
                self.retry_at = self.clock().timestamp() + 30
                return None
