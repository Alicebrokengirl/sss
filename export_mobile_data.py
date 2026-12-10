"""Зібрати демонстраційні розрахунки для роботи Flutter без сервера."""

import argparse
import json
from pathlib import Path

from draw_map import load_map
from evacuation import calculate, load_scenarios


DESTINATION = Path(__file__).parent / "mobile" / "assets" / "scenarios.json"


def export_bundle(village, config):
    return {
        "map": village,
        "results": [calculate(village, config, scenario) for scenario in config["scenarios"]],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--observations", type=Path, help="додати знімок реальних спостережень до офлайн-демо")
    parser.add_argument("--output", type=Path, default=DESTINATION)
    args = parser.parse_args()
    DESTINATION.parent.mkdir(parents=True, exist_ok=True)
    data = export_bundle(load_map(), load_scenarios(args.observations))
    args.output.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
