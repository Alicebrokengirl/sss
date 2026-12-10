"""Відтворювана перевірка сценаріїв; звіт у Markdown без сторонніх бібліотек."""

import argparse
import json
from collections import Counter
from copy import deepcopy
from pathlib import Path

from draw_map import load_map
from evacuation import calculate, load_scenarios, ranking
from export_mobile_data import DESTINATION, export_bundle


def verify_result(village, result):
    """Перевіряємо збереження людей і часові обмеження, не перераховуючи оптимум."""
    village = result.get("map", village)
    hazard = result["hazard"]
    demand = Counter()
    for group in village["groups"]:
        demand[group["node"]] += group["people"]

    def check(condition, message):
        if not condition:
            raise ValueError(f'{result["scenario"]["id"]}: {message}')

    def before(time_s, deadline=None):
        return time_s <= hazard["horizon_s"] and (deadline is None or time_s < deadline)

    roads = {road["id"]: road for road in village["roads"]}

    def verify_path(legs, source, target, start_s, end_s):
        node, cursor = source, start_s
        for leg in legs:
            road = roads[leg["road"]]
            check(leg["start"] == node and leg["arrived_s"] == cursor, "розрив маршруту або часу")
            check(set(road["ends"]) == {leg["start"], leg["end"]}, "напрямок не відповідає дорозі")
            check(leg["exited_s"] - leg["entered_s"] == road["bus_travel_s"], "неправильна тривалість проїзду")
            node, cursor = leg["end"], leg["exited_s"]
        check(node == target and cursor == end_s, "маршрут не закінчується у потрібному місці й часі")

    for plan in result["plans"]:
        delivered = Counter()
        previous_arrival = None
        check(len(plan["trips"]) <= village["bus"]["max_trips"], "забагато рейсів")
        for trip in plan["trips"]:
            check(all(count > 0 for count in trip["boarded"].values()), "неприпустима кількість пасажирів")
            passengers = sum(trip["boarded"].values())
            check(0 < passengers <= village["bus"]["seats"], "перевищена місткість")
            check(trip["start_s"] <= trip["pickup_arrival_s"] <= trip["departure_s"] <= trip["arrival_s"],
                  "непослідовні моменти рейсу")
            if previous_arrival is not None:
                check(trip["start_s"] >= previous_arrival + village["bus"]["turnaround_s"],
                      "повернення без часу на розворот")
            source = village["bus"]["garage"] if previous_arrival is None else village["refuge"]
            verify_path(trip["inbound"], source, plan["stop"], trip["start_s"], trip["pickup_arrival_s"])
            verify_path(trip["outbound"], plan["stop"], village["refuge"], trip["departure_s"], trip["arrival_s"])
            check(trip["departure_s"] - trip["pickup_arrival_s"] >= passengers * village["bus"]["boarding_s_per_person"],
                  "недостатньо часу на посадку")
            previous_arrival = trip["arrival_s"]
            check(before(trip["departure_s"], hazard["nodes"].get(plan["stop"])), "посадка на закритій зупинці")
            for leg in trip["inbound"] + trip["outbound"]:
                check(leg["arrived_s"] <= leg["entered_s"] <= leg["exited_s"], "непослідовний проїзд")
                check(before(leg["exited_s"], hazard["roads"].get(leg["road"])), "не встигли залишити дорогу")
                check(before(leg["entered_s"], hazard["nodes"].get(leg["start"])), "очікування у закритому вузлі")
                check(before(leg["exited_s"], hazard["nodes"].get(leg["end"])), "прибуття в закритий вузол")
            delivered.update(trip["boarded"])
        check(all(0 <= count <= demand[district] for district, count in delivered.items()), "повторний облік людей")
        check(sum(delivered.values()) == plan["delivered"], "кількість прибулих не відповідає рейсам")
        check(dict(demand - delivered) == plan["unserved_by_district"], "порушено баланс по кварталах")
        check(plan["total"] == sum(demand.values()), "неправильний загальний попит")
        check(plan["last_arrival_s"] == (previous_arrival if plan["trips"] else None), "неправильне останнє прибуття")
        if plan["trips"]:
            check(before(hazard["horizon_s"], hazard["nodes"].get(village["refuge"])),
                  "пункт прийому непридатний до кінця сценарію")


def sensitivity_cases(village, config):
    """Матриця визначена наперед: 2 напрямки × 3 затримки × 3 рівні трафіку."""
    for scenario_id in ("fire-east", "fire-southeast"):
        scenario = next(case for case in config["scenarios"] if case["id"] == scenario_id)
        for preparation_delay in (0, 180, 360):
            for traffic_factor in (0, 1, 2):
                changed_village, changed_config = deepcopy(village), deepcopy(config)
                for group in changed_village["groups"]:
                    group["preparation_s"] += preparation_delay
                for batch in changed_config["traffic"]:
                    batch["count"] *= traffic_factor
                result = calculate(changed_village, changed_config, scenario)
                yield scenario_id, preparation_delay, traffic_factor, changed_village, result


def report(village, config):
    def outcome(plan):
        time_s = plan["last_arrival_s"]
        clock = "—" if time_s is None else f"{time_s // 60}:{time_s % 60:02d}"
        return f'{plan["delivered"]} · {clock}'

    nominal = calculate(village, config, next(case for case in config["scenarios"] if case["id"] == "fire-east"))
    fixed_stop = nominal["recommended"][0]
    nearest_stop = nominal["nearest"][0]
    lines = [
        "# Перевірка «Останнього автобуса»", "",
        "## Контракт і баланс людей", "",
    ]
    for scenario in config["scenarios"]:
        result = calculate(village, config, scenario)
        verify_result(village, result)
        best = max(result["plans"], key=ranking)
        lines.append(f'- `{scenario["id"]}`: перевірено; найкращий результат {best["delivered"]}/{best["total"]}.')
    lines.extend([
        "", "## Чутливість до умов", "",
        "Матриця задана наперед: 2 напрямки вітру × 3 затримки збору × 3 рівні трафіку = 18 запусків.",
        f'Зупинки зафіксовано **до** перевірки на змінених умовах за сценарієм `fire-east`: '
        f'рекомендація — **{village["nodes"][fixed_stop]["name"]}**, найближча — **{village["nodes"][nearest_stop]["name"]}**.',
        "Обидві фіксовані стратегії отримують розклад для поточного сценарію. Адаптивний вибір — верхня межа серед перевірених планів.",
        "У результаті вказано кількість доставлених та останнє прибуття у хв:с від оповіщення.",
        "", "| Сценарій | Затримка збору, с | Трафік × | Фіксована рекомендація | Фіксована найближча | Адаптивний вибір |",
        "|---|---:|---:|---:|---:|---:|",
    ])
    wins = ties = losses = 0
    for scenario_id, delay, traffic, changed, result in sensitivity_cases(village, config):
        verify_result(changed, result)
        plans = {plan["stop"]: plan for plan in result["plans"]}
        fixed, nearest = plans[fixed_stop], plans[nearest_stop]
        best = max(result["plans"], key=ranking)
        wins += ranking(fixed) > ranking(nearest)
        ties += ranking(fixed) == ranking(nearest)
        losses += ranking(fixed) < ranking(nearest)
        lines.append(f'| {scenario_id} | {delay} | {traffic} | {outcome(fixed)} | {outcome(nearest)} | {outcome(best)} |')
    lines.extend([
        "", f"Фіксована рекомендація проти найближчої: {wins} кращих, {ties} рівних, {losses} гірших результатів.",
        "Порядок порівняння: більше доставлених, потім раніше останнє прибуття.",
        "", "## Що доводить ця перевірка", "",
        "- Баланс людей, місткість, час посадки, неперервність маршрутів та часові обмеження збережені у вбудованих та змінених сценаріях.",
        "- Показано стійкість заздалегідь обраної зупинки, включно з випадками її програшу.",
        "- Контрольну арифметику окремо відтворює `python compare_stops.py`; аналітичні випадки пожежі перевіряє `test_wildfire.py`.",
        "- Це синтетичні експерименти, **не перевірка точності на реальних пожежах**. Анімація відтворює модель і не є незалежним доказом її точності.",
        "- Для перевірки на місцевості потрібні датовані незалежні контури пожежі та заміри етапів евакуації; термоточки FIRMS не замінюють контури.",
    ])
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-bundle", action="store_true", help="перевірити актуальність мобільних даних без їх зміни")
    parser.add_argument("--output", type=Path, help="зберегти звіт у Markdown")
    args = parser.parse_args()
    village, config = load_map(), load_scenarios()
    if args.check_bundle:
        expected = json.loads(json.dumps(export_bundle(village, config)))
        if json.loads(DESTINATION.read_text(encoding="utf-8")) != expected:
            parser.exit(1, "Мобільні дані застаріли: python export_mobile_data.py\n")
    text = report(village, config)
    if args.output:
        args.output.write_text(text, encoding="utf-8")
    else:
        print(text, end="")


if __name__ == "__main__":
    main()
