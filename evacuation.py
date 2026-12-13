"""Розрахунок евакуації на малій мережі з обмеженнями в часі."""

import json
from collections import Counter, defaultdict
from dataclasses import asdict, dataclass, field
from heapq import heappop, heappush
from math import ceil, dist
from pathlib import Path

from draw_map import load_map, walkway_id
from wildfire import project_closures, simulate_fire


def load_scenarios(observations_path=None):
    directory = Path(__file__).parent
    config = json.loads((directory / "scenarios.json").read_text(encoding="utf-8"))
    config["sites"] = json.loads((directory / "regional_sites.json").read_text(encoding="utf-8"))
    if observations_path is not None:
        from observations import attach_snapshot
        attach_snapshot(config, json.loads(Path(observations_path).read_text(encoding="utf-8")))
    return config


@dataclass(frozen=True)
class Hazard:
    """Кожне перекриття є остаточним. Відсутній ключ = відкрито до горизонту."""

    horizon_s: int
    roads: dict[str, int] = field(default_factory=dict)
    walkways: dict[str, int] = field(default_factory=dict)
    nodes: dict[str, int] = field(default_factory=dict)

    def before(self, time_s, closes):
        return time_s <= self.horizon_s and (closes is None or time_s < closes)

    def at_node(self, node, time_s):
        return self.before(time_s, self.nodes.get(node))


@dataclass(frozen=True)
class Passenger:
    ready_s: int
    district: str


@dataclass(frozen=True)
class RoadLeg:
    road: str
    start: str
    end: str
    arrived_s: int
    entered_s: int
    exited_s: int


@dataclass(frozen=True)
class Trip:
    boarded: dict[str, int]
    start_s: int
    pickup_arrival_s: int
    departure_s: int
    arrival_s: int
    longest_wait_s: int
    longest_wait_district: str
    inbound: tuple[RoadLeg, ...]
    outbound: tuple[RoadLeg, ...]
    margin_s: int | None


def walking_arrival(walking, hazard, group, stop):
    source = group["node"]
    start_s = group["preparation_s"]
    if not hazard.at_node(source, start_s):
        return None
    frontier = [(start_s, source)]
    arrivals = {source: start_s}
    while frontier:
        time_s, node = heappop(frontier)
        if time_s != arrivals[node]:
            continue
        if node == stop:
            return time_s
        for neighbor, length_m in walking[node]:
            arrival_s = time_s + ceil(length_m / group["walk_m_per_s"])
            closes = hazard.walkways.get(walkway_id(node, neighbor))
            if (arrival_s < arrivals.get(neighbor, float("inf"))
                    and hazard.before(arrival_s, closes) and hazard.at_node(neighbor, arrival_s)):
                arrivals[neighbor] = arrival_s
                heappush(frontier, (arrival_s, neighbor))
    return None


def walking_network(village):
    edges = defaultdict(list)
    for first, second in village["walkways"]:
        length_m = village.get("walkway_lengths_m", {}).get(walkway_id(first, second))
        if length_m is None:
            length_m = dist(village["nodes"][first]["xy_m"], village["nodes"][second]["xy_m"])
        edges[first].append((second, length_m))
        edges[second].append((first, length_m))
    return edges


def road_routes(village, source, target):
    """На малій карті перебираємо прості маршрути, зокрема об’їзди."""
    edges = defaultdict(list)
    for road in village["roads"]:
        first, second = road["ends"]
        edges[first].append((second, road))
        edges[second].append((first, road))

    def paths(node, visited):
        if node == target:
            yield ()
            return
        for neighbor, road in edges[node]:
            if neighbor not in visited:
                for remaining in paths(neighbor, visited | {neighbor}):
                    yield ((node, neighbor, road), *remaining)

    return list(paths(source, {source}))


def timed_driver(village, hazard):
    """Earliest feasible arrival on approved corridors with fixed travel times."""
    edges = defaultdict(list)
    for road in village["roads"]:
        first, second = road["ends"]
        if road.get("forward", True):
            edges[first].append((second, road))
        if road.get("backward", True):
            edges[second].append((first, road))

    def route(source, target, start_s, reservations):
        if not hazard.at_node(source, start_s):
            return None
        frontier = [(start_s, source)]
        best, previous = {source: start_s}, {}
        while frontier:
            time_s, node = heappop(frontier)
            if time_s != best[node]:
                continue
            if node == target:
                legs = []
                while node != source:
                    leg = previous[node]
                    legs.append(leg)
                    node = leg.start
                return time_s, tuple(reversed(legs)), reservations
            for neighbor, road in edges[node]:
                arrival = time_s + road["bus_travel_s"]
                if (arrival < best.get(neighbor, float("inf"))
                        and hazard.before(arrival, hazard.roads.get(road["id"]))
                        and hazard.at_node(neighbor, arrival)):
                    best[neighbor] = arrival
                    previous[neighbor] = RoadLeg(road["id"], node, neighbor, time_s, time_s, arrival)
                    heappush(frontier, (arrival, neighbor))
        return None

    return route


def traffic_arrivals(batches):
    arrivals = defaultdict(list)
    for batch in batches:
        arrivals[(batch["road"], batch["from"])].extend(
            batch["first_s"] + i * batch["every_s"] for i in range(batch["count"])
        )
    return {key: sorted(times) for key, times in arrivals.items()}


def reserve_road(arrived_s, headway_s, car_times, reserved):
    """Машини з таким самим часом прибуття стоять перед автобусом."""
    cursor, next_slot = reserved
    while cursor < len(car_times) and car_times[cursor] <= arrived_s:
        next_slot = max(next_slot, car_times[cursor]) + headway_s
        cursor += 1
    entered_s = max(arrived_s, next_slot)
    return entered_s, (cursor, entered_s + headway_s)


def drive(path, start_s, hazard, traffic, previous):
    reservations = previous.copy()
    legs = []
    time_s = start_s
    for start, end, road in path:
        key = (road["id"], start)
        entered_s, reservations[key] = reserve_road(
            time_s, road.get("headway_s", 0), traffic.get(key, ()), reservations.get(key, (0, 0))
        )
        exited_s = entered_s + road["bus_travel_s"]
        if not (hazard.at_node(start, entered_s) and hazard.at_node(end, exited_s)
                and hazard.before(exited_s, hazard.roads.get(road["id"]))):
            return None
        legs.append(RoadLeg(road["id"], start, end, time_s, entered_s, exited_s))
        time_s = exited_s
    return time_s, tuple(legs), reservations


def margin(hazard, legs, stop, departure_s):
    margins = []
    if stop in hazard.nodes:
        margins.append(hazard.nodes[stop] - departure_s)
    for leg in legs:
        if leg.road in hazard.roads:
            margins.append(hazard.roads[leg.road] - leg.exited_s)
        if leg.start in hazard.nodes:
            margins.append(hazard.nodes[leg.start] - leg.entered_s)
        if leg.end in hazard.nodes:
            margins.append(hazard.nodes[leg.end] - leg.exited_s)
    return min(margins, default=None)


def trip_options(queue, seats, boarding_s, at_stop_s, stop, hazard):
    boarded = Counter()
    complete_s = at_stop_s
    longest_wait_s, waiting_district = -1, ""
    for count, passenger in enumerate(queue[:seats], 1):
        boarding_start_s = max(complete_s, passenger.ready_s)
        wait_s = boarding_start_s - passenger.ready_s
        if wait_s > longest_wait_s:
            longest_wait_s, waiting_district = wait_s, passenger.district
        complete_s = boarding_start_s + boarding_s
        if not hazard.at_node(stop, complete_s):
            break
        boarded[passenger.district] += 1
        yield count, complete_s, dict(boarded), longest_wait_s, waiting_district


def schedules(village, stop, queue, hazard, traffic):
    bus = village["bus"]
    refuge = village["refuge"]
    if village.get("routing") == "earliest_arrival":
        route = timed_driver(village, hazard)

        def directions(source, target):
            def run(time_s, reservations):
                result = route(source, target, time_s, reservations)
                if result is not None:
                    yield result
            return run
    else:
        def directions(source, target):
            paths = road_routes(village, source, target)

            def run(time_s, reservations):
                for path in paths:
                    result = drive(path, time_s, hazard, traffic, reservations)
                    if result is not None:
                        yield result
            return run

    initial = directions(bus["garage"], stop)
    returns = directions(refuge, stop)
    outgoing = directions(stop, refuge)

    def search(trips, remaining, start_s, roads, reservations):
        yield trips
        if not remaining or len(trips) >= bus["max_trips"]:
            return
        for inbound in roads(start_s, reservations):
            at_stop_s, inbound_legs, after_inbound = inbound
            for count, departure_s, boarded, wait_s, district in trip_options(
                remaining, bus["seats"], bus["boarding_s_per_person"], at_stop_s, stop, hazard
            ):
                for outbound in outgoing(departure_s, after_inbound):
                    arrival_s, outbound_legs, after_outbound = outbound
                    trip = Trip(
                        boarded, start_s, at_stop_s, departure_s, arrival_s, wait_s, district,
                        inbound_legs, outbound_legs,
                        margin(hazard, inbound_legs + outbound_legs, stop, departure_s),
                    )
                    next_start_s = arrival_s + bus["turnaround_s"]
                    yield from search(trips + (trip,), remaining[count:], next_start_s, returns, after_outbound)

    return search((), queue, 0, initial, {})


def trip_score(trips):
    return (
        sum(sum(trip.boarded.values()) for trip in trips),
        -trips[-1].arrival_s if trips else 0,
    )


def solve_stop(village, stop, hazard, traffic, walking, demand):
    queue, approaches, unreachable = [], {}, Counter()
    for group in village["groups"]:
        district = group["node"]
        ready_s = walking_arrival(walking, hazard, group, stop)
        if district in approaches:
            previous = approaches[district]
            approaches[district] = max(previous, ready_s) if previous is not None and ready_s is not None else None
        else:
            approaches[district] = ready_s
        if ready_s is None:
            unreachable[district] += group["people"]
        else:
            queue.extend(Passenger(ready_s, district) for _ in range(group["people"]))
    queue.sort(key=lambda passenger: passenger.ready_s)
    refuge = village["refuge"]
    # Весь період перебування в пункті прийому має бути в межах сценарію.
    trips = ()
    if hazard.at_node(refuge, hazard.horizon_s):
        trips = max(
            schedules(village, stop, queue, hazard, traffic),
            key=lambda candidate: (*trip_score(candidate), sum(candidate[0].boarded.values()) if candidate else 0),
        )
    boarded = Counter()
    for trip in trips:
        boarded.update(trip.boarded)
    longest_wait = max(trips, key=lambda trip: trip.longest_wait_s, default=None)
    return {
        "stop": stop,
        "delivered": sum(boarded.values()),
        "total": sum(demand.values()),
        "last_arrival_s": trips[-1].arrival_s if trips else None,
        "road_and_stop_margin_s": min((trip.margin_s for trip in trips if trip.margin_s is not None), default=None),
        "longest_wait_s": longest_wait.longest_wait_s if longest_wait else None,
        "longest_wait_district": longest_wait.longest_wait_district if longest_wait else None,
        "mean_approach_s": sum(passenger.ready_s for passenger in queue) / len(queue) if queue and not unreachable else None,
        "approach_s": approaches,
        "unreachable_by_district": dict(unreachable),
        "unserved_by_district": dict(demand - boarded),
        "trips": [asdict(trip) for trip in trips],
    }


def ranking(plan):
    return plan["delivered"], -(plan["last_arrival_s"] or 0)


def compare(village, hazard, batches):
    traffic = traffic_arrivals(batches)
    walking = walking_network(village)
    demand = Counter()
    for group in village["groups"]:
        demand[group["node"]] += group["people"]
    plans = [
        solve_stop(village, key, hazard, traffic, walking, demand)
        for key, node in village["nodes"].items() if node["kind"] == "stop"
    ]
    best = max(map(ranking, plans), default=(0, 0))
    nearest = {plan["stop"]: plan["mean_approach_s"] for plan in plans if plan["mean_approach_s"] is not None}
    nearest_score = min(nearest.values(), default=None)
    return {
        "recommended": [plan["stop"] for plan in plans if best[0] and ranking(plan) == best],
        "nearest": [stop for stop, score in nearest.items() if score == nearest_score],
        "plans": plans,
    }


def hazard_for(config, scenario):
    return Hazard(
        config["horizon_s"], scenario.get("road_closes_s", {}),
        scenario.get("walkway_closes_s", {}), scenario.get("node_closes_s", {}),
    )


def earliest_closures(projected, declared):
    deadlines = projected.copy()
    for key, time_s in declared.items():
        deadlines[key] = min(deadlines.get(key, time_s), time_s)
    return deadlines


def threat_assessment(village, hazard, declared, weather=None):
    """Пояснення перекриттів на тій самій шкалі часу, що й рейси.

    Недоступний осередок і відсутність гасіння — припущення сценарію,
    а не висновок про фактичний стан місцевості.
    """
    events = []
    for kind, deadlines, known in (
        ("road", hazard.roads, declared.roads),
        ("node", hazard.nodes, declared.nodes),
    ):
        for target, time_s in deadlines.items():
            if time_s > hazard.horizon_s:
                continue
            if kind == "node" and village["nodes"][target]["kind"] == "gate":
                continue
            events.append({
                "kind": kind,
                "target": target,
                "time_s": time_s,
                "source": "declared" if known.get(target) == time_s else "fire_model",
            })
    events.sort(key=lambda event: (event["time_s"], event["kind"], event["target"]))
    return {
        "source": "fire_model" if weather is not None else "declared",
        "refuge_available_through_horizon": hazard.at_node(village["refuge"], hazard.horizon_s),
        "first_road_closure_s": min(
            (event["time_s"] for event in events if event["kind"] == "road"), default=None,
        ),
        "events": events,
        "fire_conditions": None if weather is None else {
            "suppression": "none",
            "access": "unavailable_assumption",
            **{key: weather[key] for key in (
                "ignition_xy_m", "wind_toward_deg", "wind_effect", "dryness_factor",
                "forest_m_per_s", "open_m_per_s", "buffer_m", "reserve_s",
            )},
            "ignition_s": weather.get("ignition_s", 0),
        },
    }


def calculate(village, config, scenario):
    hazard = hazard_for(config, scenario)
    profile = config.get("sites", {}).get(scenario.get("site"))
    traffic = config["traffic"]
    if profile is not None:
        village, traffic = profile["map"], profile["traffic"]
        if "focus_closes_s" in scenario:
            hazard = Hazard(
                hazard.horizon_s, earliest_closures(
                    hazard.roads, {profile["focus_road"]: scenario["focus_closes_s"]}
                ), hazard.walkways, hazard.nodes,
            )
    declared = hazard
    fire = None
    if "fire" in scenario:
        weather = scenario["fire"]
        grid = simulate_fire(village, weather, hazard.horizon_s + weather["reserve_s"])
        roads, walkways, nodes = project_closures(village, grid, weather["buffer_m"], weather["reserve_s"])
        hazard = Hazard(
            hazard.horizon_s, earliest_closures(roads, hazard.roads),
            earliest_closures(walkways, hazard.walkways), earliest_closures(nodes, hazard.nodes),
        )
        fire = grid.for_display()
    return {
        "scenario": scenario_info(scenario),
        "hazard": asdict(hazard),
        "fire": fire,
        "threat": threat_assessment(village, hazard, declared, scenario.get("fire")),
        "observations": config.get("observations", {}).get(scenario.get("site")),
        **({"map": village} if profile is not None else {}),
        **compare(village, hazard, traffic),
    }


def scenario_info(scenario):
    return {
        **{key: scenario[key] for key in ("id", "name", "description", "site", "data_status") if key in scenario},
        "hazard_source": "fire_model" if "fire" in scenario else "declared",
    }


if __name__ == "__main__":
    config = load_scenarios()
    village = load_map()
    print(json.dumps([calculate(village, config, case) for case in config["scenarios"]], ensure_ascii=False, indent=2))
