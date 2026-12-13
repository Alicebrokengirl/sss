"""One local training scene. A simulator can emit its signal using this CLI."""

import argparse
import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile
from uuid import UUID, uuid4

from community_network import read_json
from geography import LocalFrame
from import_geography import SITES
from monitoring import parse_time, timestamp, utc_now


SITE = "maiaky"
SIGNAL_PATH = Path(__file__).resolve().parent / ".local/training/fire.json"
LONGITUDE, LATITUDE = LocalFrame(*SITES[SITE][2:], 2000, 1800).unproject(100, 100)


def signal_snapshot(path):
    state = {"enabled": True, "status": "waiting", "scene": "Маяки · навчальна пожежа"}
    try:
        event = read_json(Path(path), 4096)
        event_id = event["id"]
        if not isinstance(event_id, str) or len(event_id) != 32 or UUID(event_id).hex != event_id:
            raise ValueError("Invalid training run ID")
        observed_at = timestamp(parse_time(event["observed_at"]))
    except FileNotFoundError:
        return state
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError):
        return state | {"status": "unavailable"}
    return state | {"status": "signal", "event": {
        "id": event_id, "observed_at": observed_at, "site": SITE, "latitude": LATITUDE,
        "longitude": LONGITUDE, "horizon_minutes": 90, "source": "training_scene",
    }}


def emit(path=SIGNAL_PATH):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        try:
            json.dump({"id": uuid4().hex, "observed_at": timestamp(utc_now())}, stream)
            stream.close()
            os.replace(temporary, path)
        finally:
            stream.close()
            temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("emit", "reset"))
    args = parser.parse_args()
    if args.command == "emit":
        emit()
        print(f"Навчальний сигнал: {LATITUDE}, {LONGITUDE}")
    else:
        SIGNAL_PATH.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
