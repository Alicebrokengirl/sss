"""Відтворювана ретроспективна перевірка за векторними продуктами Copernicus EMSR435."""

import argparse
import hashlib
import io
import json
import struct
from datetime import datetime, timezone
from math import ceil
from pathlib import Path
from urllib.request import Request, urlopen
from zipfile import ZipFile

from geography import LocalFrame
from monitoring import fetch_bytes, timestamp
from observations import parse_weather
from wildfire import simulate_fire


BASE = "https://cems-mapping-website.s3.eu-west-1.amazonaws.com/static/activations/EMSR435/"
PRODUCTS = ('EMSR435_AOI01_DEL_PRODUCT_r1_RTP01_v1', *(
    f'EMSR435_AOI01_DEL_MONIT{index:02}_r1_RTP01_v1' for index in range(1, 6)))


def dbf_rows(raw):
    count = struct.unpack_from("<I", raw, 4)[0]
    header, length = struct.unpack_from("<HH", raw, 8)
    fields = []
    for start in range(32, header - 1, 32):
        descriptor = raw[start:start + 32]
        if descriptor[0] == 13:
            break
        fields.append((descriptor[:11].split(b"\0")[0].decode("ascii"), descriptor[16]))
    result = []
    for index in range(count):
        record = raw[header + index * length:header + (index + 1) * length]
        if not record or record[0] == 42:
            continue
        cursor, row = 1, {}
        for name, size in fields:
            row[name] = record[cursor:cursor + size].decode("utf-8", errors="replace").strip()
            cursor += size
        result.append(row)
    return result


def load_product(product, directory):
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / (product + "_vector.zip")
    url = BASE + path.name
    if not path.exists():
        with urlopen(Request(url, headers={"User-Agent": "LastBusResearch/1.0"}), timeout=40) as response:
            raw = response.read(40_000_001)
        if len(raw) > 40_000_000:
            raise ValueError("Archive too large")
        path.write_bytes(raw)
    raw = path.read_bytes()
    archive = ZipFile(io.BytesIO(raw))
    layers = {}
    for name in archive.namelist():
        if name.endswith(".json"):
            layer = next((part for part in ("observedEventA", "naturalLandUseA", "hydrographyA", "imageFootprintA", "areaOfInterestA") if part in name), None)
            if layer:
                layers[layer] = json.loads(archive.read(name))
    source_file = next(name for name in archive.namelist() if "_source_" in name and name.endswith(".dbf"))
    return {"product": product, "url": url, "sha256": hashlib.sha256(raw).hexdigest(),
            "layers": layers, "sources": dbf_rows(archive.read(source_file))}


def polygons(collection):
    for feature in collection["features"]:
        geometry = feature["geometry"]
        if geometry["type"] == "Polygon":
            yield geometry["coordinates"]
        elif geometry["type"] == "MultiPolygon":
            yield from geometry["coordinates"]


def raster_ring(ring, frame, cell):
    points = [frame.project(lon, lat) for lon, lat in ring]
    cells = set()
    if not points:
        return cells
    first_row = max(0, ceil(min(point[1] for point in points) / cell - .5))
    last_row = min(ceil(frame.height / cell) - 1, int(max(point[1] for point in points) / cell - .5))
    for row in range(first_row, last_row + 1):
        y = (row + .5) * cell
        crossings = sorted(a[0] + (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1])
                           for a, b in zip(points, points[1:] + points[:1]) if (a[1] > y) != (b[1] > y))
        for left, right in zip(crossings[::2], crossings[1::2]):
            start = max(0, ceil(left / cell - .5))
            stop = min(ceil(frame.width / cell), ceil(right / cell - .5))
            cells.update((col, row) for col in range(start, stop))
    return cells


def raster(collection, frame, cell):
    result = set()
    for polygon in polygons(collection):
        area = raster_ring(polygon[0], frame, cell)
        for hole in polygon[1:]:
            area -= raster_ring(hole, frame, cell)
        result |= area
    return result


def observation_time(product):
    ids = {str(feature["properties"]["dmg_src_id"]) for feature in product["layers"]["observedEventA"]["features"]}
    sources = [source for source in product["sources"] if source["src_id"] in ids]
    times = [datetime.strptime(source["src_date"] + source["source_tm"], "%d/%m/%YT%H:%M:%SZ").replace(tzinfo=timezone.utc) for source in sources]
    if len(set(times)) != 1:
        raise ValueError("The observed fire product combines multiple acquisition times; choose a single-time product.")
    return times[0], ids


def analysed_mask(product, frame, cell):
    _, ids = observation_time(product)
    footprints = product["layers"]["imageFootprintA"]
    observed = {"features": [feature for feature in footprints["features"]
                            if feature["properties"].get("obj_type") == "Image Footprint" and str(feature["properties"].get("or_src_id")) in ids]}
    unknown = {"features": [feature for feature in footprints["features"] if feature["properties"].get("obj_type") == "Not Analysed"
                            and str(feature["properties"].get("or_src_id")) in ids]}
    return raster(product["layers"]["areaOfInterestA"], frame, cell) & (raster(observed, frame, cell) - raster(unknown, frame, cell))


def metrics(prediction, observed, domain, cell):
    prediction, observed = prediction & domain, observed & domain
    overlap, union = len(prediction & observed), len(prediction | observed)
    return {"iou": overlap / union if union else None,
            "precision": overlap / len(prediction) if prediction else None,
            "recall": overlap / len(observed) if observed else None,
            "predicted_ha": len(prediction) * cell * cell / 10000,
            "observed_ha": len(observed) * cell * cell / 10000,
            "intersection_ha": overlap * cell * cell / 10000,
            "evaluated_ha": len(domain) * cell * cell / 10000}


def weather_for(moment, frame, directory):
    from urllib.parse import urlencode
    path = directory / f'era5-{moment.date().isoformat()}.json'
    url = "https://archive-api.open-meteo.com/v1/archive?" + urlencode({
        "latitude": frame.latitude, "longitude": frame.longitude, "start_date": moment.date().isoformat(),
        "end_date": moment.date().isoformat(), "hourly": "temperature_2m,relative_humidity_2m,wind_speed_10m,wind_direction_10m",
        "wind_speed_unit": "ms", "timezone": "GMT", "timeformat": "unixtime", "models": "era5",
    })
    if not path.exists():
        path.write_bytes(fetch_bytes(url))
    raw = path.read_bytes()
    return {**parse_weather(json.loads(raw), moment), "url": url, "sha256": hashlib.sha256(raw).hexdigest()}


def growth_projection(previous, current, history_domain, elapsed, horizon, arrivals, *, priority=None):
    """Limit expansion to the previous net growth rate; never use the next observation."""
    change = len(current & history_domain) - len(previous & history_domain)
    budget = round(max(0, change) * horizon / elapsed)
    candidates = sorted(((priority(point, time) if priority else time), point) for point, time in arrivals.items()
                        if point not in current and point in history_domain and time <= horizon)
    return current.union(point for _, point in candidates[:budget])


def local_support(recent, cell, radius_m=1000):
    """Taper support linearly in squared distance, retaining the same physical footprint across grids."""
    radius = ceil(radius_m / cell)
    offsets = [(dx, dy, 1 - (dx*dx + dy*dy) * cell**2 / radius_m**2)
               for dx in range(-radius, radius+1) for dy in range(-radius, radius+1)
               if (dx*dx + dy*dy)*cell**2 < radius_m**2]
    support = {}
    for x, y in sorted(recent):
        for dx, dy, weight in offsets:
            key = x + dx, y + dy
            support[key] = support.get(key, 0) + weight
    return support


def front_projection(village, conditions, previous, current, history_domain, elapsed, horizon):
    """Seed only observed growth. Old burn scars cannot transmit the new front."""
    cover = village['landcover_cells'].copy()
    active = {p for p in (current - previous) & history_domain if cover.get(p) != 'water'}
    if not active:
        return current.copy()
    for point in current - active:
        cover[point] = 'water'  # Non-combustible in the propagation graph only.
    grid = simulate_fire(village | {'landcover_cells': cover},
                         conditions | {'initial_cells': sorted(active)}, horizon)
    return growth_projection(previous, current, history_domain, elapsed, horizon, grid.arrivals)


def compare_growth(village, conditions, previous, current, history_domain, elapsed, horizon, arrivals):
    """Build all candidates before comparing against the withheld observation."""
    cell_size = conditions['cell_m']
    cover = village['landcover_cells']
    recent = {p for p in (current - previous) & history_domain if cover.get(p) != 'water'}
    support = local_support(recent, cell_size)

    def priority(point, time):
        return time / (1 + support.get(point, 0) * (cell_size / 200) ** 2)

    def exposure(point, time):
        x, y = point
        adjacent = sum((x + dx, y + dy) in current for dx in (-1, 0, 1) for dy in (-1, 0, 1))
        return time / (1 + adjacent)

    history = previous, current, history_domain, elapsed, horizon
    return {
        ('growth_limited', 'growth_only'): growth_projection(*history, arrivals),
        ('recent_front', 'front_only'): front_projection(village, conditions, *history),
        ('weighted', 'weighted_only'): growth_projection(*history, arrivals, priority=priority),
        ('exposed', 'exposed_only'): growth_projection(*history, arrivals, priority=exposure),
    }


def validate(products, directory, cell=200):
    initial = products[0]
    coordinates = [point for polygon in polygons(initial["layers"]["areaOfInterestA"]) for ring in polygon for point in ring]
    west, east = min(point[0] for point in coordinates), max(point[0] for point in coordinates)
    south, north = min(point[1] for point in coordinates), max(point[1] for point in coordinates)
    provisional = LocalFrame((south + north) / 2, (west + east) / 2)
    width = ceil((east - west) * provisional.lon_scale / cell) * cell
    height = ceil((north - south) * 111_200 / cell) * cell
    frame = LocalFrame(provisional.latitude, provisional.longitude, width, height)
    land = initial["layers"]["naturalLandUseA"]
    forest_collection = {"features": [feature for feature in land["features"] if "forest" in feature["properties"].get("info", "").lower()]}
    forest = raster(forest_collection, frame, cell)
    water = raster(initial["layers"]["hydrographyA"], frame, cell)
    cover = {**{point: "forest" for point in forest}, **{point: "water" for point in water}}
    village = {"width_m": width, "height_m": height, "forest_outline": [], "landcover_cells": cover}
    reports = []
    for index, (before, after) in enumerate(zip(products, products[1:])):
        start, _ = observation_time(before)
        end, _ = observation_time(after)
        horizon = int((end - start).total_seconds())
        if horizon <= 0:
            raise ValueError("Validation products must be in increasing observation order")
        initial_mask = raster(before["layers"]["observedEventA"], frame, cell)
        target_mask = raster(after["layers"]["observedEventA"], frame, cell)
        domain = analysed_mask(before, frame, cell) & analysed_mask(after, frame, cell)
        if not domain or not initial_mask:
            raise ValueError("No jointly observed validation area")
        weather = weather_for(start, frame, directory)
        seed = next(point for point in initial_mask if point not in water)
        conditions = {"cell_m": cell, "ignition_xy_m": [(seed[0] + .5) * cell, (seed[1] + .5) * cell],
                      "initial_cells": sorted(initial_mask - water), "ignition_s": 0,
                      "wind_toward_deg": weather["wind_toward_deg"], "wind_effect": .42,
                      "forest_m_per_s": .25, "open_m_per_s": .13, "dryness_factor": .92}
        arrivals = simulate_fire(village, conditions, horizon).arrivals
        directional = set(arrivals) | initial_mask
        isotropic = set(simulate_fire(village, conditions | {"wind_effect": 0}, horizon).arrivals) | initial_mask
        reports.append({"start_at": timestamp(start), "end_at": timestamp(end), "horizon_s": horizon,
            "initial_product": before["product"], "held_out_product": after["product"],
            "weather": weather, "parameters": {key: value for key, value in conditions.items() if key not in ("initial_cells", "ignition_xy_m")},
            "directional": metrics(directional, target_mask, domain, cell),
            "isotropic": metrics(isotropic, target_mask, domain, cell),
            "persistence": metrics(initial_mask, target_mask, domain, cell)})
        if index:
            prior = products[index - 1]
            elapsed = int((start - observation_time(prior)[0]).total_seconds())
            past = raster(prior['layers']['observedEventA'], frame, cell)
            history_domain = analysed_mask(prior, frame, cell) & analysed_mask(before, frame, cell)
            projections = compare_growth(village, conditions, past, initial_mask, history_domain,
                                         elapsed, horizon, arrivals)
            for (full_key, growth_key), prediction in projections.items():
                reports[-1][full_key] = metrics(prediction, target_mask, domain, cell)
                reports[-1][growth_key] = metrics(prediction - initial_mask, target_mask - initial_mask, domain, cell)
    return {"case": "EMSR435 · Чорнобиль, квітень 2020", "status": "retrospective_benchmark_not_operational_validation",
        "cell_m": cell, "products": [{key: product[key] for key in ("product", "url", "sha256")} for product in products],
        "intervals": reports, "caveats": [
            "Для кожного прогнозу використано лише поточний і попередні контури. Експеримент з обмеженням приросту запропоновано після перегляду початкових результатів; потрібна незалежна перевірка.",
            "Це ретроспективний дослід: векторні контури й ERA5 були підготовлені після моменту знімка; це не доказ доступності даних у той час.",
            "У цій пожежі виконувалося гасіння. Модель без гасіння не відтворює дії служб.",
            "Вітер зафіксовано на початку кожного інтервалу (приблизно 1–5 діб). Зміни між знімками не спостерігаються безперервно.",
            "Оцінено тільки спільно проаналізовану область двох продуктів, без позначених Not Analysed ділянок.",
            "Коефіцієнти взято з початкової моделі без підгонки на цих контурах. Час загрози дорогам цим дослідом не валідовано.",
            "Потрібні калібрування на інших подіях, змінна погода, рельєф, паливо та незалежні випадки перед оперативним використанням.",
        ]}


def markdown(result):
    lines = ["# Архівна перевірка: Чорнобиль, 2020", "", "Джерело контурів: Copernicus EMSR435; © European Union, 2020.",
             f'Растрова оцінка на клітинці {result["cell_m"]} м. Коефіцієнти не підбиралися за контрольними контурами.', "",
             "| Інтервал спостережень UTC | Модель | IoU | Precision | Recall | Прогноз, га | Спостережено, га |", "|---|---|---:|---:|---:|---:|---:|"]
    for interval in result["intervals"]:
        for key, label in (
            ('directional', 'Зі сталим вітром'), ('isotropic', 'Без напрямного ефекту'),
            ('persistence', 'Без нового поширення'), ('growth_limited', 'За попереднім темпом приросту'),
            ('recent_front', 'Від недавнього приросту'), ('weighted', 'Зважена густота приросту'),
            ('exposed', 'За кількістю сусідів'), ('growth_only', 'Нові клітинки · базовий метод'),
            ('front_only', 'Нові клітинки · недавній приріст'), ('weighted_only', 'Нові клітинки · густота'),
            ('exposed_only', 'Нові клітинки · сусіди'),
        ):
            if key not in interval:
                continue
            values = interval[key]
            format_value = lambda value: "—" if value is None else f"{value:.3f}"
            lines.append(f'| {interval["start_at"]} → {interval["end_at"]} | {label} | '
                + " | ".join(format_value(values[name]) for name in ("iou", "precision", "recall", "predicted_ha", "observed_ha")) + " |")
    lines += ["", "## Межі висновку", "", *["- " + caveat for caveat in result["caveats"]], "", "## Відтворити", "",
              "`python -X utf8 archive_validation.py`", "", "Початкові ZIP і погодні відповіді кешуються у `.local/archive/`. URL та SHA-256 збережено в `archive_validation_result.json`."]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache-dir", type=Path, default=Path(__file__).parent / ".local/archive")
    parser.add_argument("--inspect", action="store_true")
    parser.add_argument("--cell-m", type=int, choices=(100, 200, 400), default=200)
    args = parser.parse_args()
    products = [load_product(product, args.cache_dir) for product in PRODUCTS]
    if args.inspect:
        for product in products:
            print(product["product"], product["sha256"])
            print(json.dumps(product["sources"], ensure_ascii=False, indent=2))
            print("Event sources:", sorted({feature["properties"]["dmg_src_id"] for feature in product["layers"]["observedEventA"]["features"]}))
    else:
        result = validate(products, args.cache_dir, args.cell_m)
        root = Path(__file__).parent
        (root / "archive_validation_result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        report = markdown(result)
        (root / "ARCHIVE_VALIDATION.md").write_text(report, encoding="utf-8")
        print(report)


if __name__ == "__main__":
    main()
