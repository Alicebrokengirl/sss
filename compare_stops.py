"""Контрольний розрахунок: одна зупинка на план, один автобус, до двох рейсів."""

import json
from collections import Counter
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Trip:
    passengers: int
    depart_s: int
    safe_s: int
    longest_wait_s: int
    waiting_group: str


def trip_options(queue, bus_at_stop_s, boarding_s, ride_s, closes_s):
    """Можна вирушити після посадки будь-якого пасажира з черги."""
    boarding_done_s = bus_at_stop_s
    longest_wait_s = -1
    waiting_group = ""
    for count, (ready_s, group) in enumerate(queue, start=1):
        boarding_start_s = max(boarding_done_s, ready_s)
        wait_s = boarding_start_s - ready_s
        if wait_s > longest_wait_s:
            longest_wait_s = wait_s
            waiting_group = group
        boarding_done_s = boarding_start_s + boarding_s
        safe_s = boarding_done_s + ride_s
        if safe_s >= closes_s:
            break
        yield Trip(count, boarding_done_s, safe_s, longest_wait_s, waiting_group)


def schedules(queue, bus, stop, closes_s):
    seats = bus["seats"]
    boarding_s = bus["boarding_seconds_per_person"]
    to_stop_s = 60 * stop["empty_drive_minutes"]
    ride_s = 60 * (stop["loaded_drive_minutes"] + stop["queue_delay_minutes"])
    turnaround_s = 60 * bus["turnaround_minutes"]

    yield ()
    for first in trip_options(queue[:seats], to_stop_s, boarding_s, ride_s, closes_s):
        yield (first,)
        back_at_stop_s = first.safe_s + turnaround_s + to_stop_s
        if back_at_stop_s >= closes_s:
            continue
        remaining = queue[first.passengers:first.passengers + seats]
        for second in trip_options(remaining, back_at_stop_s, boarding_s, ride_s, closes_s):
            yield (first, second)


def outcome(trips):
    """Більше людей у безпеці; за рівності — раніше останнє прибуття."""
    if not trips:
        return (0, 0)
    return (sum(trip.passengers for trip in trips), -trips[-1].safe_s)


def timetable_key(trips):
    # Серед рівноцінних розкладів однієї зупинки веземо більше людей першим рейсом.
    first_load = trips[0].passengers if trips else 0
    return (*outcome(trips), first_load)


def clock(seconds):
    minutes, seconds = divmod(seconds, 60)
    return f"{minutes}:{seconds:02d}"


def compare(data, scenario):
    closures = data["road_closes_minutes"] | scenario["closure_overrides_minutes"]
    scores = {}
    print(f"\n{scenario['name']} (час від оповіщення, хв:с)")
    if not any(data["groups"].values()):
        print("  У цьому сценарії нікому не потрібен автобус.")
        return scores
    for stop in data["stops"]:
        name = stop["name"]
        closes_min = closures.get(stop["road"])
        if closes_min is None:
            print(f"  {name}: час закриття дороги невідомий; план не оцінено.")
            continue
        closes_s = 60 * closes_min
        queue = sorted(
            (60 * stop["ready_at_stop_minutes"][group], group)
            for group, count in data["groups"].items()
            for _ in range(count)
        )
        trips = max(schedules(queue, data["bus"], stop, closes_s), key=timetable_key)
        scores[name] = outcome(trips)
        served = scores[name][0]
        print(f"  {name}: {served}/{len(queue)} у пункті прийому.")
        if trips:
            for trip in trips:
                print(f"    {trip.passengers} пас.: виїзд {clock(trip.depart_s)}, прибуття {clock(trip.safe_s)}")
            longest = max(trips, key=lambda trip: trip.longest_wait_s)
            print(f"    Запас: {clock(closes_s - trips[-1].safe_s)}. "
                  f"Найдовше очікування серед вивезених: {clock(longest.longest_wait_s)} ({longest.waiting_group}).")
        remaining = Counter(group for _, group in queue[served:])
        if remaining:
            print("    Не встигли: " + ", ".join(f"{group}: {count}" for group, count in remaining.items()))

    best = max(scores.values(), default=(0, 0))
    if best[0]:
        print("  Найкраща з оцінених зупинок: " + " / ".join(name for name, score in scores.items() if score == best))
    elif scores:
        print("  Жоден із оцінених планів не вивозить людей за цих умов.")
    else:
        print("  Недостатньо даних для оцінки зупинок.")
    return scores


def compare_across_scenarios(results, demand):
    """Шукаємо одне місце посадки, з якого всі встигають у кожному сценарії."""
    if len(results) < 2 or not demand:
        return
    worst_arrivals = {}
    for name in results[0]:
        if all(name in scores and scores[name][0] == demand for scores in results):
            worst_arrivals[name] = max(-scores[name][1] for scores in results)
    if not worst_arrivals:
        print("\nНемає оціненої зупинки, яка вивозить усіх у кожному сценарії.")
        return
    earliest = min(worst_arrivals.values())
    winners = [name for name, latest in worst_arrivals.items() if latest == earliest]
    print(f"\nСпільний вибір для всіх сценаріїв: {' / '.join(winners)}. "
          f"Усі {demand} у пункті прийому до {clock(earliest)} включно в кожному сценарії.")


if __name__ == "__main__":
    village = json.loads(Path(__file__).with_name("village.json").read_text(encoding="utf-8"))
    results = [compare(village, case) for case in village["scenarios"]]
    compare_across_scenarios(results, sum(village["groups"].values()))
