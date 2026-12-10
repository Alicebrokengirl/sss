"""Підготувати офлайн-карту з архіву COD-AB та двох витягів OSM Map API."""

import argparse
import json
from collections import defaultdict
from heapq import heappop, heappush
from math import ceil, cos, dist, radians
from pathlib import Path
from zipfile import ZipFile


ROOT = Path(__file__).parent
REGIONS = {
    "UA12": "east", "UA14": "east", "UA44": "east", "UA63": "east",
    "UA01": "south", "UA23": "south", "UA48": "south", "UA51": "south",
    "UA65": "south", "UA85": "south",
}
SITES = {
    "maiaky": ("Маяки", "UA51", 46.416632, 30.2750575),
    "natalyne": ("Наталине", "UA63", 49.346809, 35.47588),
}
ROAD_TYPES = {"primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service"}


def write_json(path, content):
    path.write_text(json.dumps(content, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")


def area(ring):
    return abs(sum(x * v - u * y for (x, y), (u, v) in zip(ring, ring[1:]))) / 2


def simplify_line(points, tolerance):
    first, last = points[0], points[-1]
    dx, dy = last[0] - first[0], last[1] - first[1]
    length_sq = dx * dx + dy * dy
    largest, split = tolerance, 0
    for index, (x, y) in enumerate(points[1:-1], 1):
        fraction = ((x - first[0]) * dx + (y - first[1]) * dy) / length_sq if length_sq else 0
        fraction = max(0, min(1, fraction))
        difference = dist((x, y), (first[0] + fraction * dx, first[1] + fraction * dy))
        if difference > largest:
            largest, split = difference, index
    if not split:
        return [first, last]
    return simplify_line(points[:split + 1], tolerance)[:-1] + simplify_line(points[split:], tolerance)


def render_regions(archive):
    with ZipFile(archive) as source:
        features = json.loads(source.read("ukr_admin1.geojson"))["features"]
    regions = []
    for feature in features:
        data = feature["properties"]
        code = data["adm1_srcid"]
        polygons = []
        for polygon in feature["geometry"]["coordinates"]:
            # Оглядова карта не потребує субкілометрових островів.
            if area(polygon[0]) < 0.001:
                continue
            rings = []
            for ring in polygon:
                if area(ring) < 0.001:
                    continue
                shortened = simplify_line(ring, .017)
                if len(shortened) >= 4:
                    rings.append([[round(lon * 1000), round(lat * 1000)] for lon, lat in shortened])
            if rings:
                polygons.append(rings)
        regions.append({"id": code, "name": data["adm1_name1"], "group": REGIONS.get(code), "polygons": polygons})
    return {
        "areas": regions,
        "sites": [{"id": key, "name": name, "area": area_code, "point": [round(lon * 1000), round(lat * 1000)]}
                  for key, (name, area_code, lat, lon) in SITES.items()],
    }


def motorway_free(tags):
    return (tags.get("highway") in ROAD_TYPES
            and tags.get("oneway") not in {"yes", "true", "1", "-1", "reversible", "alternating"}
            and tags.get("junction") != "roundabout"
            and all(tags.get(key) not in {"private", "no", "destination"} for key in (
                "access", "motor_vehicle", "vehicle", "motorcar", "foot",
            )))


def shortest_tree(network, source):
    times, parents = {source: 0}, {}
    frontier = [(0, source)]
    while frontier:
        length, node = heappop(frontier)
        if length != times[node]:
            continue
        for target, weight in network[node].items():
            total = length + weight
            if total < times.get(target, float("inf")):
                times[target] = total
                parents[target] = node
                heappush(frontier, (total, target))
    return times, parents


def unnamed_nodes():
    return (
        ("refuge", "Пункт прийому · умовний", "refuge", (1650, 920)),
        ("stop-a", "Зупинка А", "stop", (620, 620)),
        ("stop-b", "Зупинка Б", "stop", (900, 900)),
        ("stop-c", "Зупинка В", "stop", (1120, 450)),
        ("center", "Група 1", "district", (730, 900)),
        ("north", "Група 2", "district", (930, 430)),
        ("edge", "Група 3", "district", (510, 1080)),
    )


def profile_for(raw, site):
    name, area_code, center_lat, center_lon = SITES[site]
    width, height = 2000, 1800
    lon_scale = 111_320 * cos(radians(center_lat))

    def project(node):
        return (
            round(width / 2 + (node["lon"] - center_lon) * lon_scale),
            round(height / 2 - (node["lat"] - center_lat) * 111_200),
        )

    points = {item["id"]: project(item) for item in raw["elements"] if item["type"] == "node"}
    network = defaultdict(dict)
    context_roads = []
    forests = []
    for way in raw["elements"]:
        if way["type"] != "way":
            continue
        tags = way.get("tags", {})
        geometry = [points[key] for key in way["nodes"]]
        if (geometry[0] == geometry[-1] and len(geometry) >= 4
                and (tags.get("landuse") == "forest" or tags.get("natural") == "wood")):
            forests.append(simplify_line(geometry, 6))
        if not motorway_free(tags):
            continue
        context_roads.append(geometry)
        for first, second in zip(way["nodes"], way["nodes"][1:]):
            a, b = points[first], points[second]
            if a == b or not all(0 <= x <= width and 0 <= y <= height for x, y in (a, b)):
                continue
            length = dist(a, b)
            network[first][second] = length
            network[second][first] = length

    context = min(network, key=lambda key: dist(points[key], (width / 2, height / 2)))
    connected, _ = shortest_tree(network, context)
    anchors = {}
    for key, label, kind, target in unnamed_nodes():
        vertex = min(
            (candidate for candidate in connected
             if all(dist(points[candidate], points[old]) > 80 for old in anchors)),
            key=lambda candidate: dist(points[candidate], target),
        )
        anchors[vertex] = (key, label, kind)

    root = next(iter(anchors))
    _, parents = shortest_tree(network, root)
    corridors = defaultdict(set)
    for vertex in anchors:
        while vertex != root:
            previous = parents[vertex]
            if previous in corridors[vertex]:
                break
            corridors[vertex].add(previous)
            corridors[previous].add(vertex)
            vertex = previous

    ends = {node for node, adjacent in corridors.items() if len(adjacent) != 2} | anchors.keys()
    order = {vertex: anchors[vertex][0] if vertex in anchors else f"osm-{vertex}" for vertex in ends}
    nodes = {}
    for vertex, key in order.items():
        _, label, kind = anchors.get(vertex, (key, "Перехід", "gate"))
        nodes[key] = {"name": label, "kind": kind, "xy_m": points[vertex]}

    roads = []
    walkways = []
    lengths = {}
    stop_a = next(vertex for vertex, anchor in anchors.items() if anchor[0] == "stop-a")
    blocked = None
    for first in sorted(ends):
        for following in sorted(corridors[first]):
            chain = [first, following]
            while chain[-1] not in ends:
                chain.append(next(iter(corridors[chain[-1]] - {chain[-2]})))
            last = chain[-1]
            if last < first:
                continue
            geometry = [points[vertex] for vertex in chain]
            length = sum(dist(a, b) for a, b in zip(geometry, geometry[1:]))
            keys = [order[first], order[last]]
            walkways.append(keys)
            lengths[":".join(sorted(keys))] = round(length, 2)
            index = len(roads) + 1
            roads.append({
                "id": f"osm-road-{index}", "name": f"Ділянка {index}", "ends": keys,
                "bus_travel_s": ceil(length / 5), "geometry_xy_m": geometry,
            })
            if ((first == stop_a and chain[1] == parents[stop_a])
                    or (last == stop_a and chain[-2] == parents[stop_a])):
                blocked = roads[-1]

    # Цільове перекриття розташовано на коридорі від умовної зупинки А.
    blocked["headway_s"] = 25
    village = {
        "name": name, "width_m": width, "height_m": height, "forest_outline": [], "forest_polygons": forests,
        "context_roads": context_roads, "nodes": nodes, "walkways": walkways, "walkway_lengths_m": lengths,
        "roads": roads, "groups": [
            {"node": key, "people": people, "preparation_s": delay, "walk_m_per_s": speed}
            for key, people, delay, speed in (("center", 10, 45, 1.2), ("north", 8, 90, 1), ("edge", 6, 125, .8))
        ],
        "bus": {"garage": "refuge", "seats": 12, "boarding_s_per_person": 15, "turnaround_s": 120, "max_trips": 2},
        "refuge": "refuge",
    }
    return {
        "area": area_code, "map": village,
        "focus_road": blocked["id"],
        "traffic": [{"road": blocked["id"], "from": "stop-a", "first_s": 120, "every_s": 8, "count": 8}],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("boundaries", type=Path)
    parser.add_argument("maiaky", type=Path)
    parser.add_argument("natalyne", type=Path)
    args = parser.parse_args()
    write_json(ROOT / "mobile/assets/ukraine.json", render_regions(args.boundaries))
    profiles = {site: profile_for(json.loads(getattr(args, site).read_text(encoding="utf-8")), site) for site in SITES}
    write_json(ROOT / "regional_sites.json", profiles)


if __name__ == "__main__":
    main()
