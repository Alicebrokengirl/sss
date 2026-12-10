"""Читання потрібних для вибраної ділянки Shortbread MVT без пакетного скачування."""

import hashlib
import math
import os
import struct
from datetime import datetime, timezone

from geography import clip_line, clip_ring
from monitoring import timestamp


def varint(raw, cursor):
    value = shift = 0
    while cursor < len(raw) and shift <= 63:
        byte = raw[cursor]
        cursor += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, cursor
        shift += 7
    raise ValueError("Invalid protobuf varint")


def fields(raw):
    cursor = 0
    while cursor < len(raw):
        tag, cursor = varint(raw, cursor)
        number, wire = tag >> 3, tag & 7
        if wire == 0:
            value, cursor = varint(raw, cursor)
        elif wire in (1, 5):
            size = 8 if wire == 1 else 4
            value, cursor = raw[cursor:cursor + size], cursor + size
            if len(value) != size:
                raise ValueError("Truncated protobuf field")
        elif wire == 2:
            size, cursor = varint(raw, cursor)
            value, cursor = raw[cursor:cursor + size], cursor + size
            if len(value) != size:
                raise ValueError("Truncated protobuf field")
        else:
            raise ValueError("Unsupported protobuf wire type")
        yield number, value


def packed(raw):
    values, cursor = [], 0
    while cursor < len(raw):
        value, cursor = varint(raw, cursor)
        values.append(value)
    return values


def zigzag(value):
    return (value >> 1) ^ -(value & 1)


def geometry_paths(commands):
    paths, current = [], []
    cursor = x = y = 0
    while cursor < len(commands):
        header = commands[cursor]
        cursor += 1
        command, count = header & 7, header >> 3
        if command in (1, 2):
            for _ in range(count):
                if cursor + 1 >= len(commands):
                    raise ValueError("Truncated MVT geometry")
                x += zigzag(commands[cursor])
                y += zigzag(commands[cursor + 1])
                cursor += 2
                if command == 1 and current:
                    paths.append(current)
                    current = []
                current.append([x, y])
        elif command == 7:
            if current and current[-1] != current[0]:
                current.append(current[0])
        else:
            raise ValueError("Invalid MVT geometry command")
    if current:
        paths.append(current)
    return paths


def decode_tile(raw):
    layers = {}
    for tag, layer in fields(raw):
        if tag != 3:
            continue
        name, extent, keys, values, features = "", 4096, [], [], []
        for number, value in fields(layer):
            if number == 1:
                name = value.decode()
            elif number == 2:
                features.append(value)
            elif number == 3:
                keys.append(value.decode())
            elif number == 4:
                items = list(fields(value))
                kind, item = items[0]
                values.append(item.decode() if kind == 1 else struct.unpack("<f", item)[0] if kind == 2
                              else struct.unpack("<d", item)[0] if kind == 3 else zigzag(item) if kind == 6 else bool(item) if kind == 7 else item)
            elif number == 5:
                extent = value
        decoded = []
        for index, feature in enumerate(features):
            data = dict(fields(feature))
            tags = packed(data.get(2, b""))
            if len(tags) % 2 or any(tags[i] >= len(keys) or tags[i + 1] >= len(values) for i in range(0, len(tags), 2)):
                raise ValueError("Invalid MVT tags")
            properties = {keys[tags[i]]: values[tags[i + 1]] for i in range(0, len(tags), 2)}
            decoded.append({"id": data.get(1, index), "has_id": 1 in data, "properties": properties, "type": data.get(3),
                            "paths": geometry_paths(packed(data.get(4, b"")))})
        layers[name] = {"extent": extent, "features": decoded}
    return layers


def tile_fraction(lon, lat, zoom):
    scale = 2 ** zoom
    latitude = math.radians(lat)
    return ((lon + 180) / 360 * scale,
            (1 - math.asinh(math.tan(latitude)) / math.pi) / 2 * scale)


def local_point(point, x, y, zoom, extent, frame):
    scale = 2 ** zoom
    lon = (x + point[0] / extent) / scale * 360 - 180
    lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y + point[1] / extent) / scale))))
    return frame.project(lon, lat)


def load_geography(frame, cache_dir, fetch, now):
    west, south, east, north = frame.bounds
    zoom = 13
    min_x, min_y = tile_fraction(west, north, zoom)
    max_x, max_y = tile_fraction(east, south, zoom)
    tiles = [(x, y) for x in range(math.floor(min_x), math.floor(max_x) + 1)
             for y in range(math.floor(min_y), math.floor(max_y) + 1)]
    if len(tiles) > 9:
        raise ValueError("Requested vector coverage is too large")
    template = os.environ.get("OSM_VECTOR_TILE_URL", "https://vector.openstreetmap.org/shortbread_v1/{z}/{x}/{y}.mvt")
    if not template.startswith("https://"):
        raise ValueError("Vector source must use HTTPS")
    forests, water, roads, places, names = [], [], [], [], []
    hashes, received = [], []
    for x, y in tiles:
        url = template.format(z=zoom, x=x, y=y)
        path = cache_dir / f'{zoom}_{x}_{y}.mvt' if cache_dir else None
        if path and path.exists() and 0 <= now.timestamp() - path.stat().st_mtime < 7 * 86400:
            raw = path.read_bytes()
            received.append(datetime.fromtimestamp(path.stat().st_mtime, timezone.utc))
        else:
            raw = fetch(url)
            if path:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(raw)
            received.append(now)
        hashes.append(hashlib.sha256(raw).hexdigest())
        layers = decode_tile(raw)
        labels = {feature["id"]: feature["properties"] for feature in layers.get("street_labels", {}).get("features", []) if feature["has_id"]}
        for layer_name in ("land", "water_polygons", "ocean", "streets", "place_labels"):
            layer = layers.get(layer_name)
            if not layer:
                continue
            for feature in layer["features"]:
                props = feature["properties"]
                paths = [[local_point(point, x, y, zoom, layer["extent"], frame) for point in path] for path in feature["paths"]]
                if layer_name in ("land", "water_polygons", "ocean"):
                    if layer_name == "land" and props.get("kind") != "forest":
                        continue
                    target = forests if layer_name == "land" else water
                    current = None
                    for original, points in zip(feature["paths"], paths):
                        ring = clip_ring(points, frame.width, frame.height)
                        if not ring:
                            continue
                        area = sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(original, original[1:]))
                        if area > 0 or current is None:
                            current = {"outer": ring, "holes": []}
                            target.append(current)
                        else:
                            current["holes"].append(ring)
                elif layer_name == "streets" and props.get("kind") in {
                    "motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service"}:
                    name = (labels.get(feature["id"], {}) if feature["has_id"] else {}).get("name", f'Ділянка дороги {feature["id"]}')
                    for index, path_points in enumerate(paths):
                        for part_index, part in enumerate(clip_line(path_points, frame.width, frame.height)):
                            roads.append({"id": f'tile-{x}-{y}-{feature["id"]}-{index}-{part_index}', "name": name,
                                          "geometry_xy_m": part, "ends": []})
                elif layer_name == "place_labels" and props.get("kind") not in {"locality", "island"}:
                    for index, points in enumerate(paths):
                        point = points[0]
                        if 0 <= point[0] <= frame.width and 0 <= point[1] <= frame.height:
                            name = props.get("name", "Місцевість на карті")
                            places.append({"id": f'tile-place-{x}-{y}-{feature["id"]}-{index}', "name": name + ' · опорна точка',
                                           "kind": "settlement_reference", "geometry_xy_m": [point, point]})
                            names.append(name)
    quality = {"forest_polygons": len(forests), "water_polygons": len(water), "roads": len(roads),
               "power_lines": None, "settlement_points": len(places), "incomplete_features": None,
               "limitations": ["Геометрію узагальнено на масштабі z13.", "Shortbread не містить повного шару ЛЕП; їх відсутність тут не означає відсутність на місцевості."]}
    village = {"width_m": frame.width, "height_m": frame.height, "forest_outline": [],
               "forest_polygons": [area["outer"] for area in forests], "forest_areas": forests, "water_areas": water,
               "roads": roads, "nodes": {}, "objects": places, "quality": quality,
               "georeference": {"latitude": frame.latitude, "longitude": frame.longitude},
               "name": names[0] if names else f'Ділянка {frame.latitude:.3f}, {frame.longitude:.3f}'}
    return {"map": village, "geography": {"source": "OpenStreetMap Shortbread vector tiles", "url": "https://vector.openstreetmap.org/shortbread_v1/tilejson.json",
            "fetched_at": timestamp(now), "oldest_tile_received_at": timestamp(min(received)), "stale": False,
            "sha256": hashlib.sha256("".join(hashes).encode()).hexdigest(), "quality": quality, "bounds": frame.bounds, "tiles": len(tiles)}}
