"""Сценарна оцінка поширення на географії пілота; не оперативний прогноз."""

import hashlib
import json
from copy import deepcopy
from dataclasses import replace
from datetime import datetime, timezone
from math import cos, isfinite, radians
from threading import BoundedSemaphore, Lock
from urllib.parse import urlencode

from evacuation_map import evacuation_graph, evacuation_plan
from import_geography import SITES
from monitoring import fetch_bytes, timestamp, utc_now
from observations import project_point
from wildfire import closure_time, simulate_fire
from geography import GeographyProvider, LocalFrame


class WeatherUnavailable(Exception):
    pass


class AssessmentBusy(Exception):
    pass


def wind_effect(speed):
    # Scenario response anchored to the original 3 m/s example, capped below 1.
    return 0 if speed <= .5 else min(.75, .42 * ((speed - .5) / 2.5) ** .5)


def wind_schedule(weather, now, duration):
    periods = []
    def add(start, speed, direction):
        periods.append({'start_s': start, 'wind_speed_m_per_s': speed,
                        'wind_toward_deg': direction, 'wind_effect': wind_effect(speed)})
    add(0, weather['wind_speed_m_per_s'], weather['wind_toward_deg'])
    epoch = now.timestamp()
    boundary = (int(epoch) // 3600 + 1) * 3600
    for stamp, speed, direction in weather.get('hourly_wind', []):
        if stamp <= epoch:
            continue
        if stamp != boundary or stamp >= epoch + duration:
            break
        if (type(speed) not in (float, int) or type(direction) not in (float, int)
                or not 0 <= speed <= 120 or not 0 <= direction <= 360):
            break
        add(stamp - epoch, speed, (direction + 180) % 360)
        boundary += 3600
    return periods


def unproject(site, x, y, village):
    if "georeference" in village:
        reference = village["georeference"]
        return LocalFrame(reference["latitude"], reference["longitude"], village["width_m"], village["height_m"]).unproject(x, y)
    _, _, latitude, longitude = SITES[site]
    return [round(longitude + (x - village["width_m"] / 2) / (111_320 * cos(radians(latitude))), 7),
            round(latitude - (y - village["height_m"] / 2) / 111_200, 7)]


class SpreadAssessmentService:
    def __init__(self, config, *, fetch=fetch_bytes, clock=utc_now, geography=None, communities=None, mode="live", terrain=None):
        self.config, self.fetch, self.clock = config, fetch, clock
        self.weather_cache = {}
        self.weather_lock = Lock()
        self.slots = BoundedSemaphore(2)
        self.geography = geography or GeographyProvider(".local/geography", fetch=fetch, clock=clock)
        self.communities, self.mode = communities, mode
        self.terrain = terrain

    def sites(self):
        results = [{"id": "ukraine", "name": "Будь-де в Україні", "center": [31, 49],
                    "bounds": [22, 44, 40.3, 52.5], "forest_polygons": None, "on_demand": True,
                    "geography_source": "OpenStreetMap · географія навколо вибраної точки",
                    "coverage": "Ділянка 3×3 км завантажується на запит; доступність і повноту даних показано окремо."}]
        if self.mode == "live":
            return results
        if self.mode == "training":
            results = []
        for site in (("maiaky",) if self.mode == "training" else SITES):
            village = self.config["sites"][site]["map"]
            west, north = unproject(site, 0, 0, village)
            east, south = unproject(site, village["width_m"], village["height_m"], village)
            results.append({"id": site, "name": SITES[site][0], "center": [SITES[site][3], SITES[site][2]],
                            "bounds": [west, south, east, north], "forest_polygons": len(village["forest_polygons"]),
                            "geography_source": "OpenStreetMap; offline extract 2026-12-10",
                            "coverage": "Вибрані вуличні коридори та лісові контури, не повний граф місцевості."})
        return results

    def _weather(self, site, now, coordinates=None):
        if self.mode == "training":
            return {"status": "training", "source": "Задані умови навчання", "valid_at": timestamp(now),
                    "wind_speed_m_per_s": 3, "wind_toward_deg": 90,
                    "temperature_c": 22, "relative_humidity_pct": 40}
        with self.weather_lock:
            cache_key = tuple(coordinates) if coordinates else site
            saved = self.weather_cache.get(cache_key)
            if saved and 0 <= (now - saved[0]).total_seconds() < 600:
                return deepcopy(saved[1])
            latitude, longitude = coordinates if coordinates else SITES[site][2:]
            url = "https://api.open-meteo.com/v1/forecast?" + urlencode({
                "latitude": latitude, "longitude": longitude, "timezone": "GMT", "timeformat": "unixtime",
                "wind_speed_unit": "ms",
                "current": "temperature_2m,relative_humidity_2m,wind_speed_10m,wind_direction_10m",
                "hourly": "wind_speed_10m,wind_direction_10m", "forecast_hours": 5,
            })
            try:
                raw = self.fetch(url)
                payload = json.loads(raw)
                units, values = payload["current_units"], payload["current"]
                if (payload.get("utc_offset_seconds") != 0 or units.get("wind_speed_10m") != "m/s"
                        or units.get("temperature_2m") != "°C" or units.get("relative_humidity_2m") != "%"
                        or units.get("wind_direction_10m") != "°"):
                    raise ValueError("Unexpected weather units")
                valid = datetime.fromtimestamp(values["time"], timezone.utc)
                if not 0 <= (now - valid).total_seconds() <= 3600:
                    raise ValueError("Weather is outside the current hour")
                temperature, humidity, speed, direction = [float(values[key]) for key in (
                    "temperature_2m", "relative_humidity_2m", "wind_speed_10m", "wind_direction_10m")]
                if (not all(isfinite(value) for value in (temperature, humidity, speed, direction))
                        or not 0 <= humidity <= 100 or speed < 0 or not 0 <= direction <= 360):
                    raise ValueError("Invalid weather values")
                result = {"status": "current_model", "source": "Open-Meteo Forecast API", "url": url,
                          "sha256": hashlib.sha256(raw).hexdigest(), "fetched_at": timestamp(now), "valid_at": timestamp(valid),
                          "temperature_c": temperature, "relative_humidity_pct": humidity,
                          "wind_speed_m_per_s": speed, "wind_from_deg": direction, "wind_toward_deg": (direction + 180) % 360,
                          "grid_point": [payload["longitude"], payload["latitude"]]}
                hourly = payload.get('hourly')
                if (payload.get('hourly_units') == {'time': 'unixtime', 'wind_speed_10m': 'm/s', 'wind_direction_10m': '°'}
                        and isinstance(hourly, dict) and all(isinstance(hourly.get(k), list)
                        for k in ('time', 'wind_speed_10m', 'wind_direction_10m'))
                        and all(type(t) is int for t in hourly['time'])):
                    result['hourly_wind'] = list(zip(hourly['time'], hourly['wind_speed_10m'], hourly['wind_direction_10m']))
            except (OSError, ValueError, KeyError, TypeError, OverflowError) as error:
                raise WeatherUnavailable("Поточна погода недоступна або застаріла. Повторіть пізніше.") from error
            self.weather_cache[cache_key] = now, result
            return deepcopy(result)

    def assess(self, request):
        if not isinstance(request, dict) or set(request) - {"site", "latitude", "longitude", "horizon_minutes", "firebreaks"}:
            raise ValueError("Непідтримувані параметри оцінки.")
        site = request.get("site")
        if not isinstance(site, str) or site not in {item["id"] for item in self.sites()}:
            raise ValueError("Оберіть підтримувану пілотну місцевість.")
        coordinates = [request.get("latitude"), request.get("longitude")]
        if any(type(value) not in (int, float) or not isfinite(value) for value in coordinates):
            raise ValueError("Потрібні скінченні числові координати осередку.")
        latitude, longitude = coordinates
        village = self.config["sites"][site]["map"] if site != "ukraine" else None
        if village is not None:
            x, y = project_point(site, latitude, longitude, village["width_m"], village["height_m"])
            if not 0 <= x < village["width_m"] or not 0 <= y < village["height_m"]:
                raise ValueError("Оберіть осередок усередині позначеної пілотної ділянки.")
        minutes = request.get("horizon_minutes", 90)
        if type(minutes) is not int or minutes not in (30, 60, 90, 120):
            raise ValueError("Горизонт оцінки: 30, 60, 90 або 120 хвилин.")
        declared_strips = request.get("firebreaks", [])
        if not isinstance(declared_strips, list) or len(declared_strips) > 3:
            raise ValueError("Можна порівняти до трьох прямих смуг.")
        for strip in declared_strips:
            if not isinstance(strip, dict) or set(strip) != {"points", "width_m", "spread_factor"}:
                raise ValueError("Смуга повинна містити points, width_m та spread_factor.")
            points = strip["points"]
            if (not isinstance(points, list) or len(points) != 2 or any(not isinstance(point, list) or len(point) != 2 for point in points)
                    or not all(type(value) in (float, int) and isfinite(value) for point in points for value in point)
                    or type(strip["width_m"]) not in (int, float) or not 10 <= strip["width_m"] <= 200
                    or type(strip["spread_factor"]) not in (int, float) or not .05 <= strip["spread_factor"] <= .9):
                raise ValueError("Смуга: дві координати [довгота, широта], ширина 10–200 м, коефіцієнт 0,05–0,9.")
        if not self.slots.acquire(blocking=False):
            raise AssessmentBusy("Виконуються інші розрахунки. Повторіть за кілька секунд.")
        try:
            now = self.clock()
            geography = None
            site_info = next(item for item in self.sites() if item["id"] == site)
            if site == "ukraine":
                profile = self.geography.get(latitude, longitude)
                village, geography = profile["map"], profile["geography"]
                reference = village["georeference"]
                frame = LocalFrame(reference["latitude"], reference["longitude"], village["width_m"], village["height_m"])
                x, y = frame.project(longitude, latitude)
                site_info = {**site_info, "name": village["name"], "center": [reference["longitude"], reference["latitude"]],
                             "bounds": frame.bounds, "forest_polygons": len(village["forest_polygons"]),
                             "geography_source": geography["source"] + " · " + geography["fetched_at"]}
            else:
                frame = LocalFrame(SITES[site][2], SITES[site][3], village["width_m"], village["height_m"])
            weather = self._weather(site, now, [frame.latitude, frame.longitude] if site == "ukraine" else None)
            conditions = deepcopy(next(case["fire"] for case in self.config["scenarios"]
                                       if case["id"] == "natalyne-fire"))
            conditions.update(ignition_xy_m=[x, y], ignition_s=0, wind_toward_deg=weather["wind_toward_deg"])
            horizon = minutes * 60
            periods = wind_schedule(weather, now, horizon + conditions['reserve_s'])
            conditions['wind_periods'] = periods
            conditions['wind_effect'] = periods[0]['wind_effect']
            strips = []
            for strip in declared_strips:
                ends = [frame.project(lon, lat) for lon, lat in strip["points"]]
                if any(not 0 <= point[0] <= village["width_m"] or not 0 <= point[1] <= village["height_m"] for point in ends):
                    raise ValueError("Смуга повинна розміщуватися в межах завантаженої ділянки.")
                if ends[0] == ends[1]:
                    raise ValueError("Кінці смуги мають бути різними.")
                strips.append({"ends_xy_m": ends, "width_m": strip["width_m"], "spread_factor": strip["spread_factor"]})
            flat_village = village
            relief = {'status': 'flat'}
            if self.terrain:
                village, relief = self.terrain(village, frame, conditions['cell_m'])
            baseline_grid = simulate_fire(village, conditions, horizon) if strips else None
            if strips:
                conditions["firebreaks"] = strips
            if relief['status'] == 'available':
                flat_grid = simulate_fire(flat_village, conditions, horizon)
                relief['flat_ha'] = round(sum(
                    min(flat_grid.cell_m, village['width_m'] - col * flat_grid.cell_m) *
                    min(flat_grid.cell_m, village['height_m'] - row * flat_grid.cell_m)
                    for col, row in flat_grid.arrivals) / 10000, 3)
            reason = None
            if self.mode != "live":
                graph = evacuation_graph(self.config["sites"], site, frame, (x, y), conditions["buffer_m"])
            elif self.communities is not None:
                graph, reason = self.communities.select(frame, latitude, longitude, now, horizon, conditions["buffer_m"])
            else:
                graph, reason = None, "Дані громади для евакуації не підключено. Потрібні місця посадки, пункт прийому, групи, автобус і перевірені коридори."
            grid = simulate_fire(village, conditions, horizon + (conditions["reserve_s"] if graph else 0))
            evacuation = evacuation_plan(graph, frame, grid, horizon, conditions, reason)
            if graph:
                grid = replace(grid, arrivals={cell: time for cell, time in grid.arrivals.items() if time <= horizon})
            # Retain the simulated arrival times, independent of the 30-minute display bands.
            cells = []
            for (col, row), seconds in sorted(grid.arrivals.items(), key=lambda entry: entry[1]):
                west, north = col * grid.cell_m, row * grid.cell_m
                east = min(west + grid.cell_m, village['width_m'])
                south = min(north + grid.cell_m, village['height_m'])
                cells.append([round(seconds, 3), (east - west) * (south - north),
                              *unproject(site, west, north, village), *unproject(site, east, south, village)])
            bands = []
            for upper in range(1800, horizon + 1, 1800):
                lower = upper - 1800
                for row in range(grid.rows):
                    run_start = None
                    for col in range(grid.columns + 1):
                        arrival = grid.arrivals.get((col, row))
                        included = arrival is not None and (lower < arrival <= upper or lower == 0 and arrival == 0)
                        if included and run_start is None:
                            run_start = col
                        if not included and run_start is not None:
                            left, right = run_start * grid.cell_m, min(col * grid.cell_m, village["width_m"])
                            top, bottom = row * grid.cell_m, min((row + 1) * grid.cell_m, village["height_m"])
                            ring = [unproject(site, a, b, village) for a, b in (
                                (left, top), (right, top), (right, bottom), (left, bottom), (left, top))]
                            bands.append({"type": "Feature", "properties": {"from_s": lower, "to_s": upper},
                                          "geometry": {"type": "Polygon", "coordinates": [ring]}})
                            run_start = None
            targets = []
            for road in village["roads"]:
                geometry = road.get("geometry_xy_m", [village["nodes"][key]["xy_m"] for key in road["ends"]])
                times = [closure_time(grid, first, second, conditions["buffer_m"], 0)
                         for first, second in zip(geometry, geometry[1:])]
                earliest = min((value for value in times if value is not None), default=None)
                targets.append({"id": road["id"], "name": road.get("name", road["id"]), "kind": "road",
                                "threat_s": earliest, "planning_deadline_s": None if earliest is None else max(0, earliest - conditions["reserve_s"]),
                                "geometry": {"type": "LineString", "coordinates": [unproject(site, a, b, village) for a, b in geometry]}})
            objects = village.get("objects", [{"id": "settlement-reference", "name": f'{site_info["name"]} · опорна точка місцевості',
                "kind": "settlement_reference", "geometry_xy_m": [[village["width_m"] / 2, village["height_m"] / 2]] * 2}])
            for item in objects:
                geometry = item["geometry_xy_m"]
                arrival = min((value for a, b in zip(geometry, geometry[1:])
                               if (value := closure_time(grid, a, b, conditions["buffer_m"], 0)) is not None), default=None)
                targets.append({"id": item["id"], "name": item["name"], "kind": item["kind"], "threat_s": arrival,
                                "planning_deadline_s": None if arrival is None else max(0, arrival - conditions["reserve_s"]),
                                "geometry": {"type": "Point" if item["kind"] == "settlement_reference" else "LineString",
                                             "coordinates": unproject(site, *geometry[0], village) if item["kind"] == "settlement_reference"
                                             else [unproject(site, a, b, village) for a, b in geometry]}})
            targets.sort(key=lambda item: (item["threat_s"] is None, item["threat_s"] or 0, item["id"]))
            forests = []
            for polygon in village["forest_polygons"]:
                ring = [unproject(site, a, b, village) for a, b in polygon]
                if ring[0] != ring[-1]:
                    ring.append(ring[0])
                forests.append({"type": "Feature", "properties": {}, "geometry": {"type": "Polygon", "coordinates": [ring]}})
            comparison = None
            if baseline_grid is not None:
                geometries = {item["id"]: item.get("geometry_xy_m", []) for item in [*village["roads"], *objects]}
                changes = []
                for target in targets:
                    geometry = geometries.get(target["id"], [])
                    baseline = min((value for a, b in zip(geometry, geometry[1:])
                                    if (value := closure_time(baseline_grid, a, b, conditions["buffer_m"], 0)) is not None), default=None)
                    protected = target["threat_s"]
                    changes.append({"id": target["id"], "name": target["name"], "baseline_threat_s": baseline,
                                    "with_firebreak_threat_s": protected,
                                    "gain_s": protected - baseline if protected is not None and baseline is not None else None,
                                    "gain_lower_bound_s": horizon - baseline if baseline is not None and protected is None else None})
                comparison = {"changes": changes, "note": "Виграш часу в моделі; коефіцієнт смуги заданий, не виміряний. Доступність місця смуги не підтверджена."}
            water = [{"type": "Feature", "properties": {}, "geometry": {"type": "Polygon", "coordinates":
                [[unproject(site, a, b, village) for a, b in area["outer"]]]}} for area in village.get("water_areas", [])]
            return {"status": "experimental_scenario", "training": self.mode == "training", "site": site_info, "geography": geography,
                    "calculated_at": timestamp(now), "horizon_s": horizon, "terrain": relief,
                    "seed": {"latitude": latitude, "longitude": longitude, "source": "training_signal" if self.mode == "training" else "user_defined", "start_at": timestamp(now)},
                    "weather": weather, "parameters": conditions, "targets": targets, "evacuation": evacuation,
                    "arrival_cells": cells, "bands": {"type": "FeatureCollection", "features": bands},
                    "forests": {"type": "FeatureCollection", "features": forests},
                    "water": {"type": "FeatureCollection", "features": water}, "firebreaks": declared_strips, "comparison": comparison,
                    "reaches_map_boundary": any(col in (0, grid.columns - 1) or row in (0, grid.rows - 1) for col, row in grid.arrivals),
                    "assumptions": [
                         ("Осередок отримано з навчального сигналу." if self.mode == "training" else
                          "Місце осередку задано для сценарію; початок поширення — момент розрахунку, не встановлений час займання."),
                        "Осередок недоступний; гасіння не моделюється. Це припущення, не підтверджений статус території.",
                         ("Вітер задано для відтворюваності навчання." if self.mode == "training" else
                           "Вітер Open-Meteo оновлюється за доступними погодинними значеннями. Після останнього відомого значення вітер сталий."),
                        "Швидкості горіння й коефіцієнт вітру сценарні, не калібровані. Вологість повітря не підміняє вологість пального.",
                          "Перенесення іскор і пориви не враховані. Схема диму не визначає концентрації або видимості. Вузькі перешкоди можуть не розрізнятися на сітці 50 м.",
                        "Повнота картографування OSM не гарантована; відсутність полігона лісу не означає відсутність лісу. Опорна точка не є контуром усього населеного пункту.",
                        "Час загрози та резерв — результат моделі, а не фактичне перекриття дороги.",
                    ], "validation": "Ретроспективна перевірка EMSR435 показала значне переоцінювання площі простою моделлю. "
                       "Це сценарний інструмент; точність оперативного прогнозу й часу загрози дорогам не підтверджена."}
        finally:
            self.slots.release()
