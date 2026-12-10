"""Імпорт FIRMS CSV та архівної погоди в датований офлайн-знімок."""

import argparse
import csv
import hashlib
import io
import json
from copy import deepcopy
from datetime import datetime, timezone
from math import cos, isfinite, radians
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from import_geography import SITES


WEATHER_URL = "https://archive-api.open-meteo.com/v1/archive"
WEATHER_FIELDS = ("temperature_2m", "relative_humidity_2m", "wind_speed_10m", "wind_direction_10m")


def utc_time(value):
    moment = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if moment.tzinfo is None:
        raise ValueError("Час повинен містити часовий пояс, наприклад 2024-08-15T12:00:00Z.")
    return moment.astimezone(timezone.utc)


def iso(moment):
    return moment.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def number(value, name, low=None, high=None):
    result = float(value)
    if not isfinite(result) or (low is not None and result < low) or (high is not None and result > high):
        raise ValueError(f"Неприпустиме значення {name}: {value}")
    return result


def project_point(site, latitude, longitude, width=2000, height=1800):
    """Та сама локальна проєкція, що й у import_geography.profile_for."""
    _, _, center_lat, center_lon = SITES[site]
    return [
        round(width / 2 + (longitude - center_lon) * 111_320 * cos(radians(center_lat)), 2),
        round(height / 2 - (latitude - center_lat) * 111_200, 2),
    ]


def parse_firms(text, site, alert_at, width=2000, height=1800):
    reader = csv.DictReader(io.StringIO(text.lstrip("\ufeff")))
    required = {"latitude", "longitude", "acq_date", "acq_time"}
    if not required.issubset(reader.fieldnames or []):
        raise ValueError("FIRMS CSV повинен містити latitude, longitude, acq_date, acq_time.")
    hotspots, future_count, outside_count = [], 0, 0
    seen = set()
    for line, row in enumerate(reader, 2):
        try:
            latitude = number(row["latitude"], "latitude", -90, 90)
            longitude = number(row["longitude"], "longitude", -180, 180)
            clock = row["acq_time"].strip().zfill(4)
            if len(clock) != 4 or not clock.isdigit():
                raise ValueError("acq_time має бути HHMM")
            observed = utc_time(f'{row["acq_date"]}T{clock[:2]}:{clock[2:]}:00Z')
            point = project_point(site, latitude, longitude, width, height)
            if not (0 <= point[0] < width and 0 <= point[1] < height):
                outside_count += 1
                continue
            if observed > alert_at:
                future_count += 1
                continue
            key = (latitude, longitude, observed, row.get("satellite", ""), row.get("instrument", ""))
            if key in seen:
                continue
            seen.add(key)
            hotspots.append({
                "latitude": latitude, "longitude": longitude, "xy_m": point,
                "observed_at": iso(observed), "time_s": int((observed - alert_at).total_seconds()),
                "satellite": row.get("satellite", ""), "instrument": row.get("instrument", ""),
                "confidence": row.get("confidence", ""),
                "frp_mw": number(row["frp"], "frp", 0) if row.get("frp") else None,
            })
        except (ValueError, TypeError) as error:
            raise ValueError(f"FIRMS CSV, рядок {line}: {error}") from error
    hotspots.sort(key=lambda point: (point["observed_at"], point["latitude"], point["longitude"]))
    return hotspots, {"future_rows_excluded": future_count, "outside_map_rows_excluded": outside_count}


def weather_request(site, alert_at):
    _, _, latitude, longitude = SITES[site]
    date = alert_at.date().isoformat()
    return WEATHER_URL + "?" + urlencode({
        "latitude": latitude, "longitude": longitude, "start_date": date, "end_date": date,
        "hourly": ",".join(WEATHER_FIELDS), "wind_speed_unit": "ms", "timezone": "GMT",
        "timeformat": "unixtime", "models": "era5",
    })


def parse_weather(payload, alert_at):
    if payload.get("utc_offset_seconds") != 0:
        raise ValueError("Архів погоди має бути в UTC (timezone=GMT).")
    units = payload.get("hourly_units", {})
    if units.get("wind_speed_10m") != "m/s" or units.get("wind_direction_10m") != "°":
        raise ValueError("Потрібні одиниці wind_speed_10m=m/s та wind_direction_10m=°.")
    if units.get("temperature_2m") != "°C" or units.get("relative_humidity_2m") != "%":
        raise ValueError("Потрібні температура в °C та відносна вологість у %.")
    hourly = payload["hourly"]
    times = []
    for value in hourly["time"]:
        if isinstance(value, (int, float)):
            times.append(datetime.fromtimestamp(value, timezone.utc))
        else:
            moment = datetime.fromisoformat(value.replace("Z", "+00:00"))
            times.append(moment.replace(tzinfo=timezone.utc) if moment.tzinfo is None else moment.astimezone(timezone.utc))
    if not times or any(len(hourly[field]) != len(times) for field in WEATHER_FIELDS):
        raise ValueError("Неповні погодинні дані.")
    available = [(moment, index) for index, moment in enumerate(times) if moment <= alert_at]
    if not available:
        raise ValueError("Немає погоди на момент старту або раніше.")
    moment, index = max(available)
    if (alert_at - moment).total_seconds() >= 3600:
        raise ValueError("Погодинний запис застарілий для обраного моменту.")
    direction = number(hourly["wind_direction_10m"][index], "wind direction", 0, 360)
    return {
        "valid_at": iso(moment), "status": "reanalysis",
        "temperature_c": number(hourly["temperature_2m"][index], "temperature"),
        "relative_humidity_pct": number(hourly["relative_humidity_2m"][index], "humidity", 0, 100),
        "wind_speed_m_per_s": number(hourly["wind_speed_10m"][index], "wind speed", 0),
        "wind_from_deg": direction, "wind_toward_deg": (direction + 180) % 360,
        "grid_latitude": payload["latitude"], "grid_longitude": payload["longitude"],
    }


def attach_snapshot(config, snapshot):
    """Приєднати спостереження; змінювати умови моделі лише за явного вибору seed_index."""
    site = snapshot["site"]
    if snapshot.get("schema_version") != 1 or site not in config["sites"] or site not in SITES:
        raise ValueError("Непідтримуваний знімок спостережень або місцевість.")
    alert = utc_time(snapshot["alert_at"])
    utc_time(snapshot["captured_at"])
    width, height = (config["sites"][site]["map"][key] for key in ("width_m", "height_m"))
    for point in snapshot["hotspots"]:
        observed = utc_time(point["observed_at"])
        expected = project_point(site, number(point["latitude"], "latitude", -90, 90),
                                 number(point["longitude"], "longitude", -180, 180), width, height)
        if (observed > alert or point["xy_m"] != expected or not 0 <= expected[0] < width
                or not 0 <= expected[1] < height or point["time_s"] != int((observed - alert).total_seconds())):
            raise ValueError("Знімок містить майбутню термоточку або невідповідність координат/часу.")
    weather_record = snapshot.get("weather")
    if weather_record is not None:
        valid = utc_time(weather_record["valid_at"])
        direction = number(weather_record["wind_from_deg"], "wind_from_deg", 0, 360)
        if (not 0 <= (alert - valid).total_seconds() < 3600
                or weather_record.get("status") != "reanalysis"
                or weather_record["wind_toward_deg"] != (direction + 180) % 360):
            raise ValueError("Погода не відповідає моменту старту або напрямку вітру.")
        number(weather_record["temperature_c"], "temperature")
        number(weather_record["relative_humidity_pct"], "humidity", 0, 100)
        number(weather_record["wind_speed_m_per_s"], "wind speed", 0)
    seed_index = snapshot.get("seed_index")
    if seed_index is None:
        config.setdefault("observations", {})[site] = snapshot
        return
    if not isinstance(seed_index, int) or not 0 <= seed_index < len(snapshot["hotspots"]):
        raise ValueError("seed_index має вказувати на термоточку зі знімка.")
    config.setdefault("observations", {})[site] = snapshot
    point = snapshot["hotspots"][seed_index]
    template = next((case for case in config["scenarios"] if case.get("site") == site and "fire" in case),
                    next(case for case in config["scenarios"] if "fire" in case))
    weather = deepcopy(template["fire"])
    weather.update(ignition_xy_m=point["xy_m"], ignition_s=point["time_s"])
    if snapshot.get("weather") is not None:
        weather["wind_toward_deg"] = snapshot["weather"]["wind_toward_deg"]
    scenario = {
        "id": f"{site}-observed", "site": site,
        "name": f'{SITES[site][0]} · сценарій за спостереженням',
        "description": "Термоточка FIRMS як умовний початковий осередок. Час виявлення не є часом займання. "
                       "Швидкості поширення, гасіння та евакуаційні параметри — припущення.",
        "data_status": "observation_seeded_scenario", "fire": weather,
    }
    config["scenarios"] = [case for case in config["scenarios"] if case["id"] != scenario["id"]] + [scenario]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--site", choices=SITES, required=True)
    parser.add_argument("--alert-at", required=True, help="момент t=0, ISO 8601 з часовим поясом")
    parser.add_argument("--firms", type=Path, help="CSV, завантажений з NASA FIRMS")
    parser.add_argument("--weather", type=Path, help="збережена відповідь Open-Meteo в UTC та m/s")
    parser.add_argument("--fetch-weather", action="store_true", help="завантажити ERA5 через Open-Meteo")
    parser.add_argument("--seed-index", type=int, help="явно використати термоточку як умовний осередок")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if not args.firms and not args.weather and not args.fetch_weather:
        parser.error("Оберіть --firms, --weather або --fetch-weather.")
    if args.weather and args.fetch_weather:
        parser.error("Оберіть лише один спосіб отримання погоди.")
    try:
        alert_at = utc_time(args.alert_at)
        snapshot = {
            "schema_version": 1, "site": args.site, "alert_at": iso(alert_at),
            "captured_at": iso(datetime.now(timezone.utc)), "sources": [], "hotspots": [],
            "weather": None, "seed_index": args.seed_index,
        }
        if args.firms:
            raw = args.firms.read_bytes()
            snapshot["hotspots"], snapshot["filtering"] = parse_firms(raw.decode("utf-8-sig"), args.site, alert_at)
            snapshot["sources"].append({"name": "NASA FIRMS", "status": "satellite_detection",
                "url": "https://firms.modaps.eosdis.nasa.gov/download/", "sha256": hashlib.sha256(raw).hexdigest()})
        if args.weather or args.fetch_weather:
            url = weather_request(args.site, alert_at)
            if args.weather:
                raw = args.weather.read_bytes()
            else:
                with urlopen(Request(url, headers={"User-Agent": "LastBusResearch/1.0"}), timeout=30) as response:
                    raw = response.read()
            snapshot["weather"] = parse_weather(json.loads(raw), alert_at)
            snapshot["sources"].append({"name": "Open-Meteo / ERA5", "status": "reanalysis",
                "url": url if args.fetch_weather else WEATHER_URL, "sha256": hashlib.sha256(raw).hexdigest()})
        # Перевірити пакет до збереження, не підміняючи основні сценарії.
        from evacuation import load_scenarios
        attach_snapshot(load_scenarios(), snapshot)
        args.output.write_text(json.dumps(snapshot, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f'Збережено {args.output}: {len(snapshot["hotspots"])} термоточок, погода: {snapshot["weather"] is not None}.')
    except (ValueError, KeyError, OSError) as error:
        parser.exit(1, f"Не вдалося імпортувати спостереження: {error}\n")


if __name__ == "__main__":
    main()
