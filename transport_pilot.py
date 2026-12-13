"""Опублікувати навчальний знімок автобусних рейсів для локальної перевірки."""

import argparse
import json
import os
from datetime import timedelta
from pathlib import Path
from tempfile import NamedTemporaryFile

from monitoring import timestamp, utc_now
from transport import PILOT_SOURCE


PILOT_PATH = Path(__file__).resolve().parent / ".local/transport-pilot.json"
STAGES = ("initial", "moved", "cancelled", "expired")


def pilot_document(stage, now):
    if stage not in STAGES:
        raise ValueError("Невідомий етап пілота.")
    expired = stage == "expired"
    pickup = ({"name": "Місце А (навчальне)", "address": "Умовна адреса А",
               "latitude": 46.418, "longitude": 30.278} if stage == "initial" else
              {"name": "Місце Б (навчальне)", "address": "Умовна адреса Б",
               "latitude": 46.419, "longitude": 30.282})
    departure = now + timedelta(minutes=20)
    return {
        "schema_version": 1,
        "source": {"name": "Навчальна публікація Last Bus", "url": PILOT_SOURCE},
        "published_at": timestamp(now - timedelta(minutes=2) if expired else now),
        "valid_until": timestamp(now - timedelta(minutes=1) if expired else now + timedelta(minutes=15)),
        "trips": [{"id": "pilot-bus-1", "locality": "Маяки (пілот)", "destination": "Умовний пункт прийому",
                   "boarding": pickup, "departure_at": timestamp(departure),
                   "estimated_departure_at": timestamp(departure + timedelta(minutes=10)) if stage == "moved" else None,
                   "status": "cancelled" if stage == "cancelled" else "delayed" if stage == "moved" else "scheduled"}],
    }


def publish(path, stage, *, clock=utc_now):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        try:
            json.dump(pilot_document(stage, clock()), stream, ensure_ascii=False, indent=2)
            stream.close()
            os.replace(temporary, path)
        finally:
            stream.close()
            temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=STAGES)
    args = parser.parse_args()
    publish(PILOT_PATH, args.stage)
    print(f"Навчальний знімок ({args.stage}): {PILOT_PATH}")


if __name__ == "__main__":
    main()
