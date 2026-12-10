"""Сценарна модель поширення вогню зі сталою погодою."""

from dataclasses import dataclass
from heapq import heappop, heappush
from math import ceil, cos, hypot, radians, sin

from draw_map import walkway_id


@dataclass(frozen=True)
class FireGrid:
    cell_m: int
    columns: int
    rows: int
    arrivals: dict[tuple[int, int], float]

    def for_display(self):
        return {
            "cell_m": self.cell_m,
            "columns": self.columns,
            "rows": self.rows,
            "arrival_s": [
                [round(self.arrivals[col, row]) if (col, row) in self.arrivals else None
                 for col in range(self.columns)]
                for row in range(self.rows)
            ],
        }


def inside_polygon(x, y, polygon):
    inside = False
    for (x1, y1), (x2, y2) in zip(polygon, polygon[1:] + polygon[:1]):
        if (y1 > y) != (y2 > y) and x < x1 + (x2 - x1) * (y - y1) / (y2 - y1):
            inside = not inside
    return inside


def simulate_fire(village, weather, horizon_s):
    """Найраніший час досягнення центрів клітинок, без перельоту іскор."""
    cell_m = weather["cell_m"]
    if (cell_m <= 0 or not 0 <= weather["wind_effect"] < 1
            or min(weather["forest_m_per_s"], weather["open_m_per_s"], weather["dryness_factor"]) <= 0):
        raise ValueError("Розмір клітинки та коефіцієнти горіння мають бути додатними; вплив вітру — від 0 до 1.")
    columns = ceil(village["width_m"] / cell_m)
    rows = ceil(village["height_m"] / cell_m)
    x, y = weather["ignition_xy_m"]
    start = int(x // cell_m), int(y // cell_m)
    if not (0 <= x < village["width_m"] and 0 <= y < village["height_m"]):
        raise ValueError("Осередок пожежі має бути в межах карти.")
    polygons = village.get("forest_polygons", [village["forest_outline"]])
    fuel = {
        (col, row): weather["forest_m_per_s"] if any(
            inside_polygon((col + 0.5) * cell_m, (row + 0.5) * cell_m, polygon) for polygon in polygons
        )
        else weather["open_m_per_s"]
        for col in range(columns) for row in range(rows)
    }
    angle = radians(weather["wind_toward_deg"])
    wind = (sin(angle), -cos(angle))
    neighbors = []
    for dx, dy in ((-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)):
        step = hypot(dx, dy)
        alignment = (dx * wind[0] + dy * wind[1]) / step
        wind_factor = 1 + weather["wind_effect"] * alignment
        neighbors.append((dx, dy, cell_m * step / (wind_factor * weather["dryness_factor"])))

    ignition_s = weather.get("ignition_s", 0)
    arrivals = {}
    frontier = []
    if ignition_s <= horizon_s:
        arrivals[start] = ignition_s
        frontier.append((ignition_s, start))
    while frontier:
        time_s, cell = heappop(frontier)
        if arrivals[cell] != time_s:
            continue
        col, row = cell
        for dx, dy, distance in neighbors:
            candidate = col + dx, row + dy
            if candidate not in fuel:
                continue
            # Половина переходу в кожному з двох типів покриву.
            step_s = distance * (1 / fuel[cell] + 1 / fuel[candidate]) / 2
            arrival_s = time_s + step_s
            if arrival_s <= horizon_s and arrival_s < arrivals.get(candidate, float("inf")):
                arrivals[candidate] = arrival_s
                heappush(frontier, (arrival_s, candidate))
    return FireGrid(cell_m, columns, rows, arrivals)


def intersects(first, second, rectangle):
    """Перетин відрізка із прямокутником включно з його межею."""
    near, far = 0, 1
    for start, end, (low, high) in zip(first, second, rectangle):
        delta = end - start
        if delta == 0:
            if not low <= start <= high:
                return False
            continue
        enter, leave = sorted(((low - start) / delta, (high - start) / delta))
        near, far = max(near, enter), min(far, leave)
        if near > far:
            return False
    return True


def closure_time(grid, first, second, buffer_m, reserve_s):
    """Найраніша клітинка біля об’єкта мінус запас на невизначеність."""
    earliest = None
    length = grid.cell_m
    for (col, row), arrival_s in grid.arrivals.items():
        rectangle = (
            (col * length - buffer_m, (col + 1) * length + buffer_m),
            (row * length - buffer_m, (row + 1) * length + buffer_m),
        )
        if (earliest is None or arrival_s < earliest) and intersects(first, second, rectangle):
            earliest = arrival_s
    return max(0, int(earliest - reserve_s)) if earliest is not None else None


def project_closures(village, grid, buffer_m, reserve_s):
    xy = {key: node["xy_m"] for key, node in village["nodes"].items()}

    def limits(objects):
        deadlines = {}
        for key, points in objects:
            times = (closure_time(grid, first, second, buffer_m, reserve_s)
                     for first, second in zip(points, points[1:]))
            earliest = min((time for time in times if time is not None), default=None)
            if earliest is not None:
                deadlines[key] = earliest
        return deadlines

    roads = {walkway_id(*road["ends"]): road.get("geometry_xy_m", [xy[key] for key in road["ends"]])
             for road in village["roads"]}
    return (
        limits((road["id"], road.get("geometry_xy_m", [xy[key] for key in road["ends"]])) for road in village["roads"]),
        limits((walkway_id(a, b), roads.get(walkway_id(a, b), [xy[a], xy[b]])) for a, b in village["walkways"]),
        limits((node, [point, point]) for node, point in xy.items()),
    )
