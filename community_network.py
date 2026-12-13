"""Build a local routing graph from an operator-approved plan and an OSM extract."""

import json
from math import ceil, dist, isfinite
from pathlib import Path

from draw_map import walkway_id
from monitoring import UkraineBoundary, parse_time
from transport import public_source_url, text

CAR = {"primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service", "trunk", "motorway"}
FOOT = (CAR - {"trunk", "motorway"}) | {"footway", "path", "pedestrian", "steps", "track"}
RESTRICTED = {"no", "private", "destination", "customers", "delivery", "agricultural", "forestry", "permit"}


def read_json(path, limit):
    with path.open("rb") as stream:
        data = stream.read(limit + 1)
    if len(data) > limit:
        raise ValueError("Файл перевищує дозволений розмір.")
    return json.loads(data.decode("utf-8-sig"))


def number(value, low, high, name, *, integer=False):
    types = (int,) if integer else (int, float)
    if type(value) not in types or not low <= value <= high or not isfinite(value):
        raise ValueError(f"Некоректне поле {name}.")
    return value


def positive_id(value):
    return number(value, 1, 2**53 - 1, "OSM ID", integer=True)


def directions(tags, *, foot=False):
    if tags.get("highway") not in (FOOT if foot else CAR):
        return ()
    keys = ("foot",) if foot else ("bus", "psv", "motor_vehicle", "vehicle")
    access = next((tags[key] for key in keys if key in tags), tags.get("access"))
    if access in RESTRICTED or any(key.endswith(":conditional") for key in tags):
        return ()
    key = "oneway:foot" if foot else "oneway:bus"
    default = "no" if foot else tags.get("oneway", "yes" if tags.get("junction") == "roundabout" or tags.get("highway") == "motorway" else "no")
    oneway = tags.get(key, default)
    choices = (1,) if oneway in ("yes", "1", "true") else (-1,) if oneway == "-1" else (1, -1) if oneway in ("no", "0", "false") else ()
    return tuple(direction for direction in choices if not any(
        tags.get(f"{mode}:{'forward' if direction == 1 else 'backward'}") in RESTRICTED
        for mode in (*keys, "access")
    ))


class CommunityNetworks:
    """Each configured directory contains a plan.json and its reviewed osm.json."""

    def __init__(self, directory, source_url):
        self.directory = Path(directory)
        self.source_url = public_source_url(source_url)
        self.boundary = UkraineBoundary()

    def select(self, frame, latitude, longitude, now, horizon, buffer_m):
        reasons = []
        candidates = []
        for path in sorted(self.directory.glob("*/plan.json"))[:100]:
            try:
                plan = read_json(path, 256 * 1024)
                if not isinstance(plan, dict):
                    raise ValueError("Публікація має бути JSON-об’єктом.")
                coverage = plan.get("bounds")
                if not isinstance(coverage, list) or len(coverage) != 4:
                    raise ValueError("Потрібні межі громади.")
                west, south, east, north = (number(value, -180, 180, "bounds") for value in coverage)
                if not west <= longitude <= east or not south <= latitude <= north:
                    continue
                if plan.get("schema_version") != 1 or plan.get("source_url") != self.source_url:
                    raise ValueError("Схема або джерело плану не збігається з налаштуванням сервера.")
                start = parse_time(text(plan, "checked_at"))
                expires = parse_time(text(plan, "valid_until"))
                age = (expires - start).total_seconds()
                if not 0 < age <= 86400 or not start <= now or (expires - now).total_seconds() < horizon:
                    raise ValueError("Строк дії даних громади не покриває горизонт розрахунку.")
                village = build_network(plan, read_json(path.with_name("osm.json"), 8 * 1024 * 1024), frame,
                                        buffer_m, self.boundary, now)
                candidates.append((start, path.parent.name, village))
            except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError) as error:
                reasons.append(str(error) if isinstance(error, ValueError) else "Неповні або недоступні дані громади.")
        if candidates:
            _, key, village = max(candidates, key=lambda item: item[:2])
            return (key, village, []), None
        return None, (reasons[0] if reasons else "Для цієї місцевості немає підключеного плану громади: потрібні місця посадки, пункт прийому, групи, автобус і перевірені дорожні коридори.")


def build_network(plan, osm, frame, buffer_m, boundary, now):
    if not isinstance(osm, dict) or osm.get("remark") or not isinstance(osm.get("elements"), list):
        raise ValueError("Потрібен повний витяг OSM із вузлами, шляхами та обмеженнями поворотів.")
    elements = osm["elements"]
    nodes = {entry["id"]: entry for entry in elements if entry["type"] == "node"}
    ways = {entry["id"]: entry for entry in elements if entry["type"] == "way"}
    restricted_ways = {
        member["ref"] for entry in elements if entry["type"] == "relation"
        and entry.get("tags", {}).get("type") == "restriction"
        for member in entry.get("members", []) if member["type"] == "way"
    }
    points, roads, walkway_shapes, lengths, declared_closures = {}, [], {}, {}, {}

    def position(node_id):
        node = nodes[node_id]
        lat = number(node["lat"], -90, 90, "latitude")
        lon = number(node["lon"], -180, 180, "longitude")
        xy = frame.project(lon, lat)
        if not (buffer_m <= xy[0] <= frame.width - buffer_m and buffer_m <= xy[1] <= frame.height - buffer_m):
            raise ValueError("Завантажена сітка не покриває весь затверджений граф громади з буфером.")
        if not boundary.contains(lon, lat):
            raise ValueError("Граф громади містить точку поза межами України.")
        return xy

    def anchor(node_id, name=None, kind="gate"):
        key = str(positive_id(node_id))
        if key in points and kind != "gate" and points[key]["kind"] != "gate":
            raise ValueError("Точки груп, посадок і пункту прийому мають бути різними вузлами.")
        if key not in points or kind != "gate":
            points[key] = {"xy_m": position(node_id), "name": name or key, "kind": kind}
        return key

    closed = plan.get("closed_ways")
    if not isinstance(closed, list) or len(closed) > 600:
        raise ValueError("Потрібен список перевірених перекриттів closed_ways (може бути порожнім).")
    for item in closed:
        way_id = positive_id(item["way"])
        opens = parse_time(text(item, "closed_from"))
        delay = max(0, int((opens - now).total_seconds()))
        declared_closures[way_id] = min(declared_closures.get(way_id, delay), delay)

    links = plan["corridors"]
    if not isinstance(links, list) or not 1 <= len(links) <= 600:
        raise ValueError("Потрібно від 1 до 600 перевірених коридорів.")
    road_closes, walk_closes = {}, {}
    seen = set()
    interiors = set()
    for link in links:
        way_id, first, last = (positive_id(link[key]) for key in ("way", "from", "to"))
        way, chain = ways[way_id], ways[way_id]["nodes"]
        if first == last or chain.count(first) != 1 or chain.count(last) != 1:
            raise ValueError("Кінці коридору повинні однозначно належати вказаному шляху OSM.")
        a, b = chain.index(first), chain.index(last)
        direction = 1 if a < b else -1
        pair = way_id, min(a, b), max(a, b)
        if pair in seen:
            raise ValueError("Дубль коридору OSM.")
        seen.add(pair)
        path = chain[a:b + 1] if direction == 1 else chain[b:a + 1][::-1]
        interiors.update(str(node) for node in path[1:-1])
        xy = [position(node) for node in path]
        length = sum(dist(x, y) for x, y in zip(xy, xy[1:]))
        if length <= 0:
            raise ValueError("Коридор має нульову довжину.")
        start, end = anchor(first), anchor(last)
        tags = way.get("tags", {})
        bus_s, walk = link.get("bus_travel_s"), link.get("walk")
        if type(walk) is not bool or (bus_s is None and not walk):
            raise ValueError("Вкажіть walk та/або bus_travel_s для коридору.")
        if bus_s is not None:
            number(bus_s, 1, 7200, "bus_travel_s", integer=True)
            allowed = directions(tags)
            if not allowed or way_id in restricted_ways:
                raise ValueError(f"Коридор {way_id} має обмеження доступу або повороту для автобуса.")
            if "bus_two_way" in link and type(link["bus_two_way"]) is not bool:
                raise ValueError("bus_two_way має бути логічним значенням.")
            if link.get("bus_two_way") is False:
                if direction not in allowed:
                    raise ValueError(f"Коридор {way_id} орієнтовано проти дозволеного руху.")
                allowed = (direction,)
            road_id = f"osm-{way_id}-{min(a, b)}-{max(a, b)}"
            roads.append({"id": road_id, "ends": [start, end], "geometry_xy_m": xy, "bus_travel_s": bus_s,
                          "forward": direction in allowed, "backward": -direction in allowed})
            if way_id in declared_closures:
                road_closes[road_id] = declared_closures[way_id]
        if walk:
            if len(directions(tags, foot=True)) != 2:
                raise ValueError(f"Пішохідний коридор {way_id} не є двостороннім.")
            key = walkway_id(start, end)
            if key in lengths:
                raise ValueError("Пішохідні коридори з однаковими кінцями слід уточнити додатковим вузлом.")
            walkway_shapes[key], lengths[key] = xy, length
            if way_id in declared_closures:
                walk_closes[key] = declared_closures[way_id]
    if not roads or not lengths:
        raise ValueError("Потрібні дозволені автомобільні та пішохідні коридори.")

    def listed(key, limit):
        value = plan[key]
        if not isinstance(value, list) or not 1 <= len(value) <= limit:
            raise ValueError(f"Некоректний список {key}.")
        return value

    for stop in listed("pickups", 12):
        anchor(stop["node"], text(stop, "name"), "stop")
    groups = [{"node": anchor(group["node"], text(group, "name"), "district"),
               "people": number(group["people"], 1, 1000, "people", integer=True),
               "preparation_s": number(group["preparation_s"], 0, 7200, "preparation_s", integer=True),
               "walk_m_per_s": number(group["walk_m_per_s"], .1, 3, "walk_m_per_s")}
              for group in listed("groups", 50)]
    raw_bus, refuge = plan["bus"], plan["refuge"]
    refuge_id = anchor(refuge["node"], text(refuge, "name"), "refuge")
    bus = {"garage": anchor(raw_bus["garage_node"]),
           "seats": number(raw_bus["seats"], 1, 100, "seats", integer=True),
           "max_trips": number(raw_bus["max_trips"], 1, 2, "max_trips", integer=True),
           "boarding_s_per_person": number(raw_bus["boarding_s_per_person"], 1, 120, "boarding_s_per_person", integer=True),
           "turnaround_s": number(raw_bus["turnaround_s"], 0, 3600, "turnaround_s", integer=True)}
    if interiors.intersection(points):
        raise ValueError("Розділіть коридори в місцях стику та в точках посадки або прийому.")
    bus_nodes = {node for road in roads for node in road["ends"]}
    walk_nodes = {node for key in lengths for node in key.split(":")}
    if (bus["garage"] not in bus_nodes or refuge_id not in bus_nodes
            or any(key not in bus_nodes or key not in walk_nodes for key, point in points.items() if point["kind"] == "stop")
            or any(group["node"] not in walk_nodes for group in groups)):
        raise ValueError("Не всі точки посадки, прийому, подачі автобуса та групи приєднані до відповідної мережі.")
    return {"name": text(plan, "name"), "source_url": plan["source_url"], "checked_at": plan["checked_at"], "nodes": points,
            "roads": roads, "walkways": [tuple(key.split(":")) for key in lengths], "walkway_lengths_m": lengths,
            "walkway_geometry_xy_m": walkway_shapes, "groups": groups, "refuge": refuge_id, "bus": bus,
            "declared_road_closures": road_closes, "declared_walkway_closures": walk_closes, "routing": "earliest_arrival"}
