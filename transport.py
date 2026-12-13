"""Read-only імпорт публічного знімка евакуаційних рейсів."""

import json
import re
from datetime import timedelta
from math import isfinite
from pathlib import Path
from urllib.parse import urlsplit

from monitoring import UkraineBoundary, parse_time, timestamp, utc_now


MAX_BYTES = 512 * 1024
MAX_TRIPS = 500
TRIP_STATUSES = {"scheduled", "delayed", "departed", "cancelled"}
TRIP_ID = re.compile(r"[a-zA-Z0-9._-]{1,80}")
PILOT_SOURCE = "https://lastbus-pilot.invalid/evacuation"


def public_source_url(value):
    if not isinstance(value, str) or not value or len(value) > 2048:
        raise ValueError("Потрібна публічна HTTPS-адреса джерела.")
    if any(char.isspace() or ord(char) < 32 or char == "\\" for char in value):
        raise ValueError("Адреса джерела містить недопустимі символи.")
    url = urlsplit(value)
    if (url.scheme != "https" or not url.hostname or "." not in url.hostname
            or url.username is not None or url.password is not None or url.port not in (None, 443)):
        raise ValueError("Потрібна публічна HTTPS-адреса джерела без облікових даних.")
    return value


def text(record, key, limit=200):
    value = record.get(key)
    if (not isinstance(value, str) or not value.strip() or len(value) > limit
            or any(not char.isprintable() for char in value)):
        raise ValueError(f"Некоректне поле {key}.")
    return value.strip()


def trip_record(raw, boundary):
    if not isinstance(raw, dict):
        raise ValueError("Рейс має бути об’єктом.")
    trip_id = text(raw, "id", 80)
    if not TRIP_ID.fullmatch(trip_id):
        raise ValueError("Некоректний ідентифікатор рейсу.")
    status = text(raw, "status", 16)
    if status not in TRIP_STATUSES:
        raise ValueError("Невідомий статус рейсу.")
    departure = parse_time(text(raw, "departure_at", 40))
    eta = raw.get("estimated_departure_at")
    if eta is not None:
        eta = parse_time(text(raw, "estimated_departure_at", 40))
        if status != "delayed" or eta < departure:
            raise ValueError("Новий час виїзду припустимий лише для затриманого рейсу.")
    boarding = raw.get("boarding")
    if not isinstance(boarding, dict):
        raise ValueError("Не вказано пункт посадки.")
    point = {"name": text(boarding, "name"), "address": text(boarding, "address")}
    if "latitude" in boarding or "longitude" in boarding:
        lat, lon = boarding.get("latitude"), boarding.get("longitude")
        if (type(lat) not in (int, float) or type(lon) not in (int, float)
                or not -90 <= lat <= 90 or not -180 <= lon <= 180
                or not isfinite(lat) or not isfinite(lon) or not boundary.contains(lon, lat)):
            raise ValueError("Потрібні координати пункту посадки в межах України.")
        point.update(latitude=lat, longitude=lon)
    return {
        "id": trip_id,
        "locality": text(raw, "locality"),
        "destination": text(raw, "destination"),
        "boarding": point,
        "departure_at": timestamp(departure),
        "estimated_departure_at": timestamp(eta) if eta is not None else None,
        "status": status,
    }


def validate_snapshot(raw, source_url, boundary):
    if not isinstance(raw, dict) or type(raw.get("schema_version")) is not int or raw["schema_version"] != 1:
        raise ValueError("Потрібен знімок зі schema_version: 1.")
    source = raw.get("source")
    if not isinstance(source, dict) or source.get("url") != source_url:
        raise ValueError("Джерело знімка не збігається з налаштованою адресою.")
    published = parse_time(text(raw, "published_at", 40))
    expires = parse_time(text(raw, "valid_until", 40))
    if not published < expires <= published + timedelta(hours=24):
        raise ValueError("Знімок має бути дійсним не більш як 24 години після публікації.")
    records = raw.get("trips")
    if not isinstance(records, list) or len(records) > MAX_TRIPS:
        raise ValueError("Потрібен масив до 500 рейсів.")
    trips = [trip_record(raw_trip, boundary) for raw_trip in records]
    if len({trip["id"] for trip in trips}) != len(trips):
        raise ValueError("Ідентифікатори рейсів мають бути унікальними.")
    trips.sort(key=lambda trip: (
        parse_time(trip["estimated_departure_at"] or trip["departure_at"]), trip["id"],
    ))
    return {"name": text(source, "name"), "url": source_url}, published, expires, trips


def read_publication(path, source_url, boundary):
    with Path(path).open("rb") as stream:
        data = stream.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ValueError("Знімок перевищує 512 КіБ.")
    validated = validate_snapshot(json.loads(data.decode("utf-8-sig")), source_url, boundary)
    return data, validated


class TransportFeed:
    """Читає файл на кожен запит: публікатор може замінити його атомарно."""

    def __init__(self, path=None, source_url=None, *, clock=utc_now):
        if (path is None) != (source_url is None):
            raise ValueError("Вкажіть і файл рейсів, і перевірену адресу джерела.")
        self.path = Path(path) if path is not None else None
        self.source_url = public_source_url(source_url) if source_url is not None else None
        self.boundary = UkraineBoundary() if self.path is not None else None
        self.clock = clock

    def snapshot(self):
        now = self.clock()
        result = {
            "status": "not_configured",
            "is_demo": self.source_url == PILOT_SOURCE,
            "checked_at": timestamp(now),
            "source": None,
            "published_at": None,
            "valid_until": None,
            "trips": [],
        }
        if self.path is None:
            return result
        try:
            _, (source, published, expires, trips) = read_publication(self.path, self.source_url, self.boundary)
        except (OSError, ValueError, OverflowError, RecursionError):
            return result | {"status": "unavailable"}
        if published > now:
            return result | {"status": "unavailable"}
        result.update(
            source=source, published_at=timestamp(published), valid_until=timestamp(expires),
        )
        if now >= expires:
            return result | {"status": "stale"}
        return result | {"status": "current", "trips": trips}
