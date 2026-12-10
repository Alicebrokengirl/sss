"""Адаптер MTG Active Fire Monitoring CAP; каталог не є списком пожеж."""

import base64
import hashlib
import json
import os
import xml.etree.ElementTree as ET
from datetime import timedelta
from urllib.parse import urlsplit
from urllib.request import Request, urlopen

from monitoring import UkraineBoundary, fetch_bytes, parse_time, timestamp, utc_now


CATALOG = "https://api.eumetsat.int/data/search-products/1.0.0/os?format=json&pi=EO:EUM:DAT:0801&c=1"
PUBLIC_PAGE = "https://data.eumetsat.int/data/map/EO:EUM:DAT:0801"
NS = {"cap": "urn:oasis:names:tc:emergency:cap:1.2"}


def parse_cap(raw, product_id, observed_at, boundary):
    if b"<!DOCTYPE" in raw.upper() or b"<!ENTITY" in raw.upper():
        raise ValueError("Unsupported CAP XML declarations")
    root = ET.fromstring(raw)
    alerts = [root] if root.tag.endswith("}alert") else root.findall(".//cap:alert", NS)
    if not alerts:
        raise ValueError("No CAP alert document")
    results = []
    for alert in alerts:
        if alert.findtext("cap:status", namespaces=NS) != "Actual":
            continue
        for index, area in enumerate(alert.findall(".//cap:area", NS)):
            polygon = area.findtext("cap:polygon", namespaces=NS)
            circle = area.findtext("cap:circle", namespaces=NS)
            if polygon:
                points = [tuple(map(float, point.split(","))) for point in polygon.split()]
                latitude = (min(point[0] for point in points) + max(point[0] for point in points)) / 2
                longitude = (min(point[1] for point in points) + max(point[1] for point in points)) / 2
            elif circle:
                latitude, longitude = map(float, circle.split()[0].split(","))
            else:
                continue
            if not boundary.contains(longitude, latitude):
                continue
            identity = f"meteosat:{product_id}:{index}:{latitude}:{longitude}"
            results.append({"id": hashlib.sha256(identity.encode()).hexdigest()[:20], "latitude": latitude,
                "longitude": longitude, "observed_at": observed_at, "source_id": "meteosat", "instrument": "FCI / CAP",
                "confidence": "unknown", "frp_mw": None, "source_stale": False,
                "note": "Центр області CAP; це супутниковий сигнал, не підтвердження наземною службою."})
    return results


def authenticated_fetch(url, token):
    if urlsplit(url).scheme != "https" or urlsplit(url).hostname != "api.eumetsat.int":
        raise ValueError("Unexpected EUMETSAT download host")
    with urlopen(Request(url, headers={"Authorization": "Bearer " + token, "User-Agent": "LastBusResearch/1.0"}), timeout=12) as response:
        raw = response.read(8_000_001)
    if len(raw) > 8_000_000:
        raise ValueError("CAP response too large")
    return raw


class MeteosatSource:
    def __init__(self, *, fetch=fetch_bytes, clock=utc_now):
        self.fetch, self.clock = fetch, clock
        self.boundary = UkraineBoundary()
        self.last_check = None
        self.records = []
        self.metadata = {"status": "starting", "name": "Meteosat MTG Active Fire Monitoring", "url": PUBLIC_PAGE}
        self.token = None
        self.token_until = None

    def _token(self, now):
        if self.token and now < self.token_until:
            return self.token
        key, secret = os.environ.get("EUMETSAT_CONSUMER_KEY", ""), os.environ.get("EUMETSAT_CONSUMER_SECRET", "")
        basic = base64.b64encode((key + ":" + secret).encode()).decode()
        request = Request("https://api.eumetsat.int/token", b"grant_type=client_credentials",
                          {"Authorization": "Basic " + basic, "Content-Type": "application/x-www-form-urlencoded"})
        with urlopen(request, timeout=12) as response:
            payload = json.load(response)
        self.token = payload["access_token"]
        self.token_until = now + timedelta(seconds=max(1, int(payload.get("expires_in", 300)) - 30))
        return self.token

    def poll(self):
        now = self.clock()
        if self.last_check and 0 <= (now - self.last_check).total_seconds() < 600:
            return
        self.last_check = now
        last_success = self.metadata.get("fetched_at")
        self.metadata = {"name": "Meteosat MTG Active Fire Monitoring (CAP)", "url": PUBLIC_PAGE,
                         "checked_at": timestamp(now), "collection": "EO:EUM:DAT:0801", "status": "unavailable"}
        if last_success:
            self.metadata["fetched_at"] = last_success
        try:
            payload = json.loads(self.fetch(CATALOG))
            product = payload["features"][0]
            properties = product["properties"]
            observed_at = properties["date"].split("/")[-1]
            self.metadata.update(catalog_status="available", latest_product_at=observed_at)
            if not os.environ.get("EUMETSAT_CONSUMER_KEY") or not os.environ.get("EUMETSAT_CONSUMER_SECRET"):
                self.metadata.update(status="credentials_missing", reason="Каталог доступний. Для перевірки завантаження CAP задайте облікові дані EUMETSAT у середовищі сервера.")
                return
            if not 0 <= (now - parse_time(observed_at)).total_seconds() <= 3600:
                raise ValueError("Meteosat product is not current")
            entry = next(link for link in properties["links"]["sip-entries"] if link["title"] not in ("manifest.xml", "EOPMetadata.xml"))
            raw = authenticated_fetch(entry["href"], self._token(now))
            self.records = parse_cap(raw, product["id"], observed_at, self.boundary)
            self.metadata.update(status="ready", fetched_at=timestamp(now), observations=len(self.records))
        except (OSError, ValueError, KeyError, IndexError, StopIteration, ET.ParseError):
            self.metadata.update(status="unavailable", reason="Не вдалося отримати й перевірити CAP. Сигнали з каталогу не створювалися.")

    def observations(self):
        now = self.clock()
        return [{**point, "source_stale": self.metadata["status"] != "ready"} for point in self.records
                if 0 <= (now - parse_time(point["observed_at"])).total_seconds() <= 86400]
