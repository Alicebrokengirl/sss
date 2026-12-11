"""Прив’язка плану евакуації до тієї самої сітки пожежі, що й основна карта."""

from math import dist

from evacuation import Hazard, compare, ranking
from geography import LocalFrame
from import_geography import SITES
from wildfire import project_closures


def evacuation_graph(sites, site, frame, seed, buffer_m):
    """Вибрати підготовлений граф, який цілком покриває сітка з буфером."""
    candidates = []
    for key, profile in sites.items():
        if key not in SITES or site not in ("ukraine", key):
            continue
        village = profile["map"]
        source = LocalFrame(*SITES[key][2:], village["width_m"], village["height_m"])
        center = frame.project(source.longitude, source.latitude)
        candidates.append((dist(seed, center), key, profile, source))

    for _, key, profile, source in sorted(candidates):
        village = profile["map"]

        def project(point):
            # Проєкції обох карт лінійні. Не округлюємо координати до побудови дедлайнів.
            if (source.latitude, source.longitude, source.width, source.height) == (
                frame.latitude, frame.longitude, frame.width, frame.height
            ):
                return point
            x, y = point
            return [
                frame.width / 2 + (source.longitude - frame.longitude) * frame.lon_scale
                + (x - source.width / 2) * frame.lon_scale / source.lon_scale,
                frame.height / 2 + (frame.latitude - source.latitude) * 111_200
                + y - source.height / 2,
            ]

        nodes = {node_id: {**node, "xy_m": project(node["xy_m"])}
                 for node_id, node in village["nodes"].items()}
        roads = [{**road, "geometry_xy_m": [project(point) for point in road["geometry_xy_m"]]}
                 for road in village["roads"]]
        points = [node["xy_m"] for node in nodes.values()]
        points.extend(point for road in roads for point in road["geometry_xy_m"])
        if all(buffer_m <= x <= frame.width - buffer_m and buffer_m <= y <= frame.height - buffer_m
               for x, y in points):
            return key, {**village, "nodes": nodes, "roads": roads}, profile["traffic"]
    return None


def evacuation_plan(graph, frame, grid, horizon, conditions):
    if graph is None:
        return {
            "status": "unavailable",
            "message": "Ділянка не покриває підготовленого графа евакуації. "
                       "Пілотні місцевості: Наталине та Маяки. Для іншої точки потрібні дані громади.",
        }
    key, village, traffic = graph
    buffer_m, reserve_s = conditions["buffer_m"], conditions["reserve_s"]
    hazard = Hazard(horizon, *project_closures(village, grid, buffer_m, reserve_s))
    result = compare(village, hazard, traffic)
    nodes = village["nodes"]
    roads = {road["id"]: road for road in village["roads"]}

    def place(node_id):
        node = nodes[node_id]
        return {"name": node["name"], "coordinates": frame.unproject(*node["xy_m"])}

    def route(legs):
        points = []
        for leg in legs:
            road = roads[leg["road"]]
            geometry = road["geometry_xy_m"]
            if road["ends"][0] != leg["start"]:
                geometry = geometry[::-1]
            points.extend(geometry[1:] if points else geometry)
        return [frame.unproject(*point) for point in points]

    plans = []
    for plan in sorted(result["plans"], key=ranking, reverse=True):
        stop = plan["stop"]
        plans.append({
            "id": stop, "pickup": place(stop), "delivered": plan["delivered"],
            "last_arrival_s": plan["last_arrival_s"], "margin_s": plan["road_and_stop_margin_s"],
            "unserved": [{"name": nodes[group]["name"], "people": count,
                          "unreachable": plan["unreachable_by_district"].get(group, 0)}
                         for group, count in plan["unserved_by_district"].items()],
            "trips": [
                {"people": sum(trip["boarded"].values()), "pickup_arrival_s": trip["pickup_arrival_s"],
                 "departure_s": trip["departure_s"], "arrival_s": trip["arrival_s"],
                 "inbound": route(trip["inbound"]), "outbound": route(trip["outbound"])}
                for trip in plan["trips"]
            ],
        })
    refuge_available = hazard.at_node(village["refuge"], horizon)
    return {
        "status": "ready" if result["recommended"] else "no_feasible_plan",
        "site": key, "name": village["name"], "data_status": "pilot_assumptions",
        "refuge": place(village["refuge"]), "refuge_available": refuge_available,
        "total": sum(group["people"] for group in village["groups"]), "bus_seats": village["bus"]["seats"],
        "recommended": result["recommended"], "nearest": result["nearest"], "plans": plans,
    }
