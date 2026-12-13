"""Сценарна модель поширення вогню з кусково-сталим вітром."""

from dataclasses import dataclass
from heapq import heappop, heappush
from math import ceil, cos, floor, hypot, isfinite, radians, sin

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


def inside_area(x, y, area):
    return inside_polygon(x, y, area["outer"]) and not any(inside_polygon(x, y, hole) for hole in area.get("holes", []))


def strip_interval(first, second, strip):
    a, b = strip["ends_xy_m"]
    dx, dy = b[0] - a[0], b[1] - a[1]
    length = hypot(dx, dy)
    def local(point):
        x, y = point[0] - a[0], point[1] - a[1]
        return ((x * dx + y * dy) / length, (-x * dy + y * dx) / length)
    first, second = local(first), local(second)
    near, far = 0.0, 1.0
    for start, end, (low, high) in zip(first, second, ((0, length), (-strip["width_m"] / 2, strip["width_m"] / 2))):
        delta = end - start
        if delta == 0:
            if not low <= start <= high:
                return None
        else:
            enter, leave = sorted(((low - start) / delta, (high - start) / delta))
            near, far = max(near, enter), min(far, leave)
    return (near, far) if near < far else None


def firebreak_cost(first, second, strips):
    intervals = [(interval, strip["spread_factor"]) for strip in strips
                 if (interval := strip_interval(first, second, strip)) is not None]
    if not intervals:
        return 1.0
    boundaries = sorted({0.0, 1.0, *(value for interval, _ in intervals for value in interval)})
    cost = 0.0
    for start, end in zip(boundaries, boundaries[1:]):
        middle = (start + end) / 2
        factor = min((factor for (near, far), factor in intervals if near <= middle <= far), default=1.0)
        cost += (end - start) / factor
    return cost


def wind_factors(weather, dx, dy):
    periods = weather.get('wind_periods') or [dict(weather, start_s=0)]
    factors = []
    for period in periods:
        start = period['start_s']
        effect = period['wind_effect']
        angle = radians(period['wind_toward_deg'])
        if (not isfinite(start) or not isfinite(angle) or not 0 <= effect < 1
                or (start <= factors[-1][0] if factors else start != 0)):
            raise ValueError('Invalid wind schedule')
        alignment = (dx * sin(angle) - dy * cos(angle)) / hypot(dx, dy)
        factors.append((start, 1 + effect * alignment))
    return factors


def wind_arrival(start, work, factors):
    """Integrate still-air travel seconds across wind changes, preserving FIFO."""
    multiplier = factors[0][1]
    for boundary, following in factors[1:]:
        if boundary > start:
            capacity = (boundary - start) * multiplier
            if work <= capacity:
                break
            work -= capacity
            start = boundary
        multiplier = following
    return start + work / multiplier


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
    forest_areas = village.get("forest_areas", [{"outer": polygon} for polygon in polygons])
    water_areas = village.get("water_areas", [])
    strips = weather.get("firebreaks", [])
    elevation = village.get('elevation_m')
    for strip in strips:
        ends = strip.get("ends_xy_m", [])
        if (len(ends) != 2 or any(len(point) != 2 for point in ends)
                or not all(isfinite(value) for point in ends for value in point)
                or hypot(ends[1][0] - ends[0][0], ends[1][1] - ends[0][1]) <= 0
                or not 0 < strip.get("width_m", 0) or not 0 < strip.get("spread_factor", 0) <= 1):
            raise ValueError("Неприпустимі параметри протипожежної смуги.")
    cover_cells = village.get("landcover_cells")
    fuel = {
        (col, row): (0 if cover_cells.get((col, row)) == "water" else weather["forest_m_per_s"]
                    if cover_cells.get((col, row)) == "forest" else weather["open_m_per_s"]) if cover_cells is not None
        else 0 if any(inside_area((col + .5) * cell_m, (row + .5) * cell_m, area) for area in water_areas)
        else weather["forest_m_per_s"] if any(
            inside_area((col + 0.5) * cell_m, (row + 0.5) * cell_m, area) for area in forest_areas
        )
        else weather["open_m_per_s"]
        for col in range(columns) for row in range(rows)
    }
    if fuel[start] == 0 and "initial_cells" not in weather:
        raise ValueError("Осередок потрапив у змодельовану водну клітинку. Оберіть точку на суходолі.")
    neighbors = []
    for dx, dy in ((-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)):
        step = hypot(dx, dy)
        factors = wind_factors(weather, dx, dy)
        if len(factors) == 1:
            neighbors.append((dx, dy, cell_m * step / (factors[0][1] * weather['dryness_factor']), None))
        else:
            neighbors.append((dx, dy, cell_m * step / weather['dryness_factor'], factors))

    ignition_s = weather.get("ignition_s", 0)
    arrivals = {}
    frontier = []
    initial = weather.get("initial_cells", [start])
    if ignition_s <= horizon_s:
        for initial_cell in initial:
            initial_cell = tuple(initial_cell)
            if initial_cell not in fuel:
                raise ValueError("Початкові клітинки мають бути в межах сітки.")
            if fuel[initial_cell] > 0:
                arrivals[initial_cell] = ignition_s
                heappush(frontier, (ignition_s, initial_cell))
    while frontier:
        time_s, cell = heappop(frontier)
        if arrivals[cell] != time_s:
            continue
        col, row = cell
        for dx, dy, distance, factors in neighbors:
            candidate = col + dx, row + dy
            if candidate not in fuel or fuel[candidate] == 0:
                continue
            # Половина переходу в кожному з двох типів покриву.
            step_s = distance * (1 / fuel[cell] + 1 / fuel[candidate]) / 2
            if elevation:
                # Exploratory slope sensitivity, bounded to avoid extreme DEM artefacts.
                grade = (elevation[candidate] - elevation[cell]) / (cell_m * hypot(dx, dy))
                step_s /= 2 ** max(-1, min(1, grade / .30))
            if strips:
                step_s *= firebreak_cost(((col + .5) * cell_m, (row + .5) * cell_m),
                                        ((candidate[0] + .5) * cell_m, (candidate[1] + .5) * cell_m), strips)
            arrival_s = wind_arrival(time_s, step_s, factors) if factors else time_s + step_s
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
    min_col = max(0, floor((min(first[0], second[0]) - buffer_m) / length) - 1)
    max_col = min(grid.columns - 1, floor((max(first[0], second[0]) + buffer_m) / length))
    min_row = max(0, floor((min(first[1], second[1]) - buffer_m) / length) - 1)
    max_row = min(grid.rows - 1, floor((max(first[1], second[1]) + buffer_m) / length))
    for col, row in ((col, row) for col in range(min_col, max_col + 1) for row in range(min_row, max_row + 1)):
        arrival_s = grid.arrivals.get((col, row))
        if arrival_s is None:
            continue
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
        limits((walkway_id(a, b), village.get("walkway_geometry_xy_m", {}).get(
            walkway_id(a, b), roads.get(walkway_id(a, b), [xy[a], xy[b]]))) for a, b in village["walkways"]),
        limits((node, [point, point]) for node, point in xy.items()),
    )
