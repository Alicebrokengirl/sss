"""Локальна географія на запит для точки України; жодних демонстраційних об’єктів."""

import hashlib
import json
import os
from math import cos, radians
from pathlib import Path
from threading import Lock
from urllib.parse import urlencode

from monitoring import UkraineBoundary, fetch_bytes, parse_time, timestamp, utc_now


class GeographyUnavailable(Exception):
    pass


class LocalFrame:
    def __init__(self, latitude, longitude, width=3000, height=3000):
        self.latitude, self.longitude = latitude, longitude
        self.width, self.height = width, height
        self.lon_scale = 111_320 * cos(radians(latitude))

    def project(self, lon, lat):
        return [self.width / 2 + (lon - self.longitude) * self.lon_scale,
                self.height / 2 - (lat - self.latitude) * 111_200]

    def unproject(self, x, y):
        return [round(self.longitude + (x - self.width / 2) / self.lon_scale, 7),
                round(self.latitude - (y - self.height / 2) / 111_200, 7)]

    @property
    def bounds(self):
        west, north = self.unproject(0, 0)
        east, south = self.unproject(self.width, self.height)
        return [west, south, east, north]


def join_rings(chains):
    remaining = [list(chain) for chain in chains if len(chain) >= 2]
    closed = []
    while remaining:
        chain = remaining.pop()
        while chain[0] != chain[-1]:
            match = next((i for i, other in enumerate(remaining) if chain[-1] in (other[0], other[-1])), None)
            if match is None:
                break
            other = remaining.pop(match)
            if other[-1] == chain[-1]:
                other.reverse()
            chain.extend(other[1:])
        if chain[0] == chain[-1] and len(chain) >= 4:
            closed.append(chain)
    return closed


def clip_ring(points, width, height):
    result = points[:-1] if points and points[0] == points[-1] else points[:]
    for axis, limit, greater in ((0, 0, True), (0, width, False), (1, 0, True), (1, height, False)):
        clipped = []
        for first, second in zip(result, result[1:] + result[:1]):
            inside_a = first[axis] >= limit if greater else first[axis] <= limit
            inside_b = second[axis] >= limit if greater else second[axis] <= limit
            if inside_a:
                clipped.append(first)
            if inside_a != inside_b:
                fraction = (limit - first[axis]) / (second[axis] - first[axis])
                clipped.append([first[0] + fraction * (second[0] - first[0]), first[1] + fraction * (second[1] - first[1])])
        result = clipped
        if not result:
            break
    return result + [result[0]] if len(result) >= 3 else []


def clip_line(points, width, height):
    parts, current = [], []
    for first, second in zip(points, points[1:]):
        near, far = 0.0, 1.0
        for axis, maximum in ((0, width), (1, height)):
            delta = second[axis] - first[axis]
            if delta == 0:
                if not 0 <= first[axis] <= maximum:
                    near, far = 1, 0
                    break
                continue
            enter, leave = sorted(((0 - first[axis]) / delta, (maximum - first[axis]) / delta))
            near, far = max(near, enter), min(far, leave)
        if near <= far:
            a = [first[i] + near * (second[i] - first[i]) for i in (0, 1)]
            b = [first[i] + far * (second[i] - first[i]) for i in (0, 1)]
            if current and current[-1] != a:
                parts.append(current)
                current = []
            if not current:
                current.append(a)
            current.append(b)
        elif current:
            parts.append(current)
            current = []
    if current:
        parts.append(current)
    return [part for part in parts if len(part) > 1 and part[0] != part[-1]]


def parse_osm(payload, frame):
    if not isinstance(payload.get("elements"), list) or payload.get("remark"):
        raise ValueError("Invalid OSM response")
    merged = {}
    for item in payload["elements"]:
        key = item.get("type"), item.get("id")
        merged[key] = {**merged.get(key, {}), **item}
    elements = list(merged.values())
    nodes = {item["id"]: item for item in elements if item.get("type") == "node"}
    ways = {item["id"]: item for item in elements if item.get("type") == "way"}
    forests, water, roads, objects = [], [], [], []
    incomplete = 0

    def projected(chain):
        return [frame.project(nodes[node]["lon"], nodes[node]["lat"]) for node in chain]

    def cover(tags):
        if tags.get("natural") == "water" or tags.get("waterway") == "riverbank" or tags.get("landuse") == "reservoir":
            return water
        if tags.get("natural") == "wood" or tags.get("landuse") == "forest":
            return forests
        return None

    relation_ways = set()
    for relation in (item for item in elements if item.get("type") == "relation"):
        target = cover(relation.get("tags", {}))
        if target is None:
            continue
        members = [member for member in relation.get("members", []) if member.get("type") == "way"]
        if any(member["ref"] not in ways or any(node not in nodes for node in ways[member["ref"]]["nodes"]) for member in members):
            incomplete += 1
            continue
        outers = join_rings([ways[member["ref"]]["nodes"] for member in members if member.get("role", "outer") != "inner"])
        holes = join_rings([ways[member["ref"]]["nodes"] for member in members if member.get("role") == "inner"])
        projected_holes = [clip_ring(projected(ring), frame.width, frame.height) for ring in holes]
        for ring in outers:
            outer = clip_ring(projected(ring), frame.width, frame.height)
            if outer:
                target.append({"outer": outer, "holes": [hole for hole in projected_holes if hole]})
        relation_ways.update(member["ref"] for member in members)

    for way in ways.values():
        if any(node not in nodes for node in way["nodes"]):
            incomplete += 1
            continue
        points, tags = projected(way["nodes"]), way.get("tags", {})
        target = cover(tags)
        if target is not None and way["id"] not in relation_ways and way["nodes"][0] == way["nodes"][-1]:
            outer = clip_ring(points, frame.width, frame.height)
            if outer:
                target.append({"outer": outer, "holes": []})
        is_road = tags.get("highway") in {"motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "service", "living_street"}
        is_power = tags.get("power") in {"line", "minor_line"}
        if is_road or is_power:
            for index, part in enumerate(clip_line(points, frame.width, frame.height)):
                item = {"id": f'osm-{way["id"]}-{index}', "name": tags.get("name:uk", tags.get("name", tags.get("ref", f'{"Дорога" if is_road else "ЛЕП"} OSM {way["id"]}'))),
                        "geometry_xy_m": part, "ends": []}
                if is_road:
                    roads.append(item)
                else:
                    objects.append({**item, "kind": "power_line"})
    names = []
    for node in nodes.values():
        tags = node.get("tags", {})
        x, y = frame.project(node["lon"], node["lat"])
        if tags.get("place") in {"city", "town", "village", "hamlet", "suburb"} and 0 <= x <= frame.width and 0 <= y <= frame.height:
            name = tags.get("name:uk", tags.get("name", "Населений пункт OSM"))
            objects.append({"id": f'osm-place-{node["id"]}', "name": f'{name} · опорна точка',
                            "kind": "settlement_reference", "geometry_xy_m": [[x, y], [x, y]]})
            names.append(name)
    return {"width_m": frame.width, "height_m": frame.height, "forest_outline": [],
            "forest_polygons": [area["outer"] for area in forests], "forest_areas": forests, "water_areas": water,
            "roads": roads, "nodes": {}, "objects": objects,
            "georeference": {"latitude": frame.latitude, "longitude": frame.longitude},
            "quality": {"forest_polygons": len(forests), "water_polygons": len(water), "roads": len(roads),
                        "power_lines": sum(item["kind"] == "power_line" for item in objects),
                        "settlement_points": len(names), "incomplete_features": incomplete},
            "name": names[0] if names else f'Ділянка {frame.latitude:.3f}, {frame.longitude:.3f}'}


class GeographyProvider:
    def __init__(self, cache_dir=None, *, fetch=fetch_bytes, clock=utc_now, boundary=None):
        self.cache_dir = Path(cache_dir) if cache_dir else None
        self.fetch, self.clock = fetch, clock
        self.boundary = boundary or UkraineBoundary()
        self.lock = Lock()

    def get(self, latitude, longitude):
        if not self.boundary.contains(longitude, latitude):
            raise ValueError("Оберіть точку в межах України.")
        frame = LocalFrame(round(latitude, 3), round(longitude, 3))
        key = f'{frame.latitude:.3f}_{frame.longitude:.3f}'
        path = self.cache_dir / f'{key}.json' if self.cache_dir else None
        with self.lock:
            saved = None
            if path:
                try:
                    saved = json.loads(path.read_text(encoding="utf-8"))
                    if saved.get("schema_version") != 2:
                        saved = None
                        raise ValueError("Old processed geography schema")
                    if 0 <= (self.clock() - parse_time(saved["geography"]["fetched_at"])).total_seconds() < 86400:
                        return saved
                except (OSError, ValueError, KeyError, TypeError):
                    saved = None
            west, south, east, north = frame.bounds
            bbox = f"{south},{west},{north},{east}"
            query = (f'[out:json][timeout:8][maxsize:8000000];('
                     f'way["highway"]({bbox});way["power"~"^(line|minor_line)$"]({bbox});'
                     f'nwr["landuse"~"^(forest|reservoir)$"]({bbox});nwr["natural"~"^(wood|water)$"]({bbox});'
                     f'node["place"~"^(city|town|village|hamlet|suburb)$"]({bbox}););out body;>;out skel qt;')
            url = "https://overpass-api.de/api/interpreter?" + urlencode({"data": query})
            try:
                if os.environ.get("OSM_GEOGRAPHY_SOURCE", "vector") == "vector":
                    from vector_geography import load_geography
                    result = load_geography(frame, self.cache_dir / "tiles" if self.cache_dir else None, self.fetch, self.clock())
                    result["schema_version"] = 2
                    if path:
                        path.parent.mkdir(parents=True, exist_ok=True)
                        temporary = path.with_suffix(".tmp")
                        temporary.write_text(json.dumps(result, ensure_ascii=False), encoding="utf-8")
                        temporary.replace(path)
                    return result
                raw = self.fetch(url)
                village = parse_osm(json.loads(raw), frame)
                result = {"schema_version": 2, "map": village, "geography": {"source": "OpenStreetMap / Overpass API", "url": url,
                    "fetched_at": timestamp(self.clock()), "stale": False, "sha256": hashlib.sha256(raw).hexdigest(),
                    "quality": village["quality"], "bounds": frame.bounds}}
                if path:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    temporary = path.with_suffix(".tmp")
                    temporary.write_text(json.dumps(result, ensure_ascii=False), encoding="utf-8")
                    temporary.replace(path)
                return result
            except (OSError, ValueError, KeyError, TypeError) as error:
                if saved:
                    saved["geography"]["stale"] = True
                    return saved
                raise GeographyUnavailable("Географія ділянки недоступна. Підготовану карту іншої місцевості не підставлено; повторіть запит.") from error
