"""Поточні спостереження FIRMS для України та пошук населених пунктів.

Публічні регіональні CSV оновлюються джерелом періодично. Термоточка —
супутникове спостереження, не підтвердження активної пожежі або перекриття.
"""

import csv
import hashlib
import io
import json
import math
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path
from threading import Lock
from urllib.parse import urlencode
from urllib.request import Request, urlopen


ROOT = Path(__file__).parent
SOURCES = (
    ("noaa20", "VIIRS NOAA-20", "https://firms.modaps.eosdis.nasa.gov/data/active_fire/noaa-20-viirs-c2/csv/J1_VIIRS_C2_Europe_24h.csv"),
    ("noaa21", "VIIRS NOAA-21", "https://firms.modaps.eosdis.nasa.gov/data/active_fire/noaa-21-viirs-c2/csv/J2_VIIRS_C2_Europe_24h.csv"),
)
FIRMS_PAGE = "https://firms.modaps.eosdis.nasa.gov/map/"


def utc_now():
    return datetime.now(timezone.utc)


def timestamp(value):
    return value.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def parse_time(value):
    moment = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if moment.tzinfo is None:
        raise ValueError("UTC offset required")
    return moment.astimezone(timezone.utc)


def fetch_bytes(url):
    request = Request(url, headers={"User-Agent": "LastBusFireMonitor/1.0 (+https://github.com/Alicebrokengirl/sss)"})
    with urlopen(request, timeout=12) as response:
        content = response.read(8_000_001)
    if len(content) > 8_000_000:
        raise ValueError("Source response too large")
    return content


def in_ring(lon, lat, ring):
    inside = False
    for (x1, y1), (x2, y2) in zip(ring, ring[1:] + ring[:1]):
        # Геометрія оглядових меж зберігається у тисячних частках градуса.
        x, y = lon * 1000, lat * 1000
        cross = (x - x1) * (y2 - y1) - (y - y1) * (x2 - x1)
        if abs(cross) < 1e-6 and min(x1, x2) <= x <= max(x1, x2) and min(y1, y2) <= y <= max(y1, y2):
            return True
        if (y1 > y) != (y2 > y) and x < x1 + (x2 - x1) * (y - y1) / (y2 - y1):
            inside = not inside
    return inside


class UkraineBoundary:
    def __init__(self, data=None):
        if data is None:
            data = json.loads((ROOT / "mobile/assets/ukraine.json").read_text(encoding="utf-8"))
        self.polygons = [polygon for area in data["areas"] for polygon in area["polygons"]]

    def contains(self, lon, lat):
        if not 22 <= lon <= 40.3 or not 44 <= lat <= 52.5:
            return False
        return any(in_ring(lon, lat, polygon[0]) and not any(in_ring(lon, lat, hole) for hole in polygon[1:])
                   for polygon in self.polygons)


def parse_hotspots(raw, source_id, boundary, now):
    reader = csv.DictReader(io.StringIO(raw.decode("utf-8-sig")))
    if not {"latitude", "longitude", "acq_date", "acq_time"}.issubset(reader.fieldnames or []):
        raise ValueError("Invalid FIRMS response")
    records, rejected = {}, 0
    earliest = now - timedelta(hours=24)
    for row in reader:
        try:
            lat, lon = float(row["latitude"]), float(row["longitude"])
            if not math.isfinite(lat) or not math.isfinite(lon) or not -90 <= lat <= 90 or not -180 <= lon <= 180:
                raise ValueError("Invalid coordinates")
            if not boundary.contains(lon, lat):
                continue
            clock = row["acq_time"].strip().zfill(4)
            if len(clock) != 4 or not clock.isdigit():
                raise ValueError("Invalid acquisition time")
            observed = parse_time(f'{row["acq_date"]}T{clock[:2]}:{clock[2:]}:00Z')
            if not earliest <= observed <= now:
                continue
            frp = float(row["frp"]) if row.get("frp") else None
            if frp is not None and (not math.isfinite(frp) or frp < 0):
                raise ValueError("Invalid FRP")
            identity = f'{source_id}:{lat}:{lon}:{timestamp(observed)}:{row.get("instrument", "VIIRS")}'
            key = hashlib.sha256(identity.encode()).hexdigest()[:20]
            records[key] = {
                "id": key, "latitude": lat, "longitude": lon, "observed_at": timestamp(observed),
                "source_id": source_id, "instrument": row.get("instrument", "VIIRS"),
                "confidence": row.get("confidence", "unknown"), "frp_mw": frp,
                "scan_km": row.get("scan"), "track_km": row.get("track"),
            }
        except (ValueError, TypeError, KeyError):
            rejected += 1
    return list(records.values()), rejected


class FireFeed:
    def __init__(self, cache_file=None, *, fetch=fetch_bytes, clock=utc_now, boundary=None, sources=SOURCES,
                 refresh_interval_s=3600, public_urls=None):
        self.cache_file = Path(cache_file) if cache_file else None
        self.fetch, self.clock = fetch, clock
        self.boundary = boundary or UkraineBoundary()
        self.sources = sources
        self.refresh_interval_s = refresh_interval_s
        self.public_urls = public_urls or {}
        self.entries = {}
        self.last_attempt = None
        self.lock = Lock()
        self.refresh_lock = Lock()
        self.refreshing = False
        if self.cache_file:
            try:
                cached = json.loads(self.cache_file.read_text(encoding="utf-8"))
                if cached.get("version") == 1:
                    for source, entry in cached["entries"].items():
                        if entry.get("fetched_at"):
                            parse_time(entry["fetched_at"])
                        if isinstance(entry["records"], list) and any(source == item[0] for item in sources):
                            self.entries[source] = entry
            except (OSError, ValueError, KeyError, TypeError):
                self.entries = {}

    def _refresh(self, now):
        def download(source):
            source_id, _, url = source
            try:
                records, rejected = parse_hotspots(self.fetch(url), source_id, self.boundary, now)
                return source_id, {"fetched_at": timestamp(now), "records": records, "rejected_rows": rejected, "error": None}
            except (OSError, ValueError, TimeoutError):
                return source_id, None

        with self.lock:
            pending = [source for source in self.sources if not self.entries.get(source[0], {}).get("fetched_at")
                       or self.entries[source[0]].get("error")
                       or (now - parse_time(self.entries[source[0]]["fetched_at"])).total_seconds() >= self.refresh_interval_s]
        with ThreadPoolExecutor(max_workers=max(1, len(pending))) as pool:
            results = list(pool.map(download, pending))
        with self.lock:
            for source_id, result in results:
                if result is not None:
                    self.entries[source_id] = result
                else:
                    previous = self.entries.get(source_id, {"fetched_at": None, "records": []})
                    self.entries[source_id] = {**previous, "error": "upstream_unavailable"}
            self.last_attempt = now
            entries = self.entries.copy()
        if self.cache_file:
            try:
                self.cache_file.parent.mkdir(parents=True, exist_ok=True)
                temporary = self.cache_file.with_suffix(".tmp")
                temporary.write_text(json.dumps({"version": 1, "entries": entries}, ensure_ascii=False), encoding="utf-8")
                temporary.replace(self.cache_file)
            except OSError:
                pass  # Недоступний диск не повинен приховувати отримані спостереження.

    def _refresh_if_due(self):
        if not self.refresh_lock.acquire(blocking=False):
            return
        try:
            now = self.clock()
            with self.lock:
                successes = [parse_time(entry["fetched_at"]) for entry in self.entries.values() if entry.get("fetched_at")]
                expired = len(successes) < len(self.sources) or any((now - fetched).total_seconds() >= self.refresh_interval_s for fetched in successes)
                failed = any(entry.get("error") for entry in self.entries.values())
                retry_allowed = self.last_attempt is None or (now - self.last_attempt).total_seconds() >= 60
                self.refreshing = (expired or failed) and retry_allowed
            if self.refreshing:
                self._refresh(now)
        finally:
            with self.lock:
                self.refreshing = False
            self.refresh_lock.release()

    def snapshot(self, *, refresh=True):
        if refresh:
            self._refresh_if_due()
        with self.lock:
            now = self.clock()
            sources, records = [], []
            for source_id, label, url in self.sources:
                entry = self.entries.get(source_id, {})
                fetched = entry.get("fetched_at")
                source_status = "unavailable" if not fetched else (
                    "stale" if entry.get("error") or (now - parse_time(fetched)).total_seconds() >= self.refresh_interval_s else "ready")
                sources.append({"id": source_id, "name": label, "url": self.public_urls.get(source_id, url), "status": source_status,
                                "fetched_at": fetched, "error": entry.get("error"), "rejected_rows": entry.get("rejected_rows", 0)})
                for point in entry.get("records", []):
                    try:
                        observed = parse_time(point["observed_at"])
                        if now - timedelta(hours=24) <= observed <= now:
                            records.append({**point, "source_stale": source_status != "ready"})
                    except (ValueError, KeyError, TypeError):
                        continue
            ready = sum(source["status"] == "ready" for source in sources)
            available = sum(source["fetched_at"] is not None for source in sources)
            status = "ready" if ready == len(sources) else "partial" if ready else "stale" if available else "unavailable"
            records.sort(key=lambda point: (point["observed_at"], point["id"]), reverse=True)
            return {"status": status, "generated_at": timestamp(now), "last_attempt_at": timestamp(self.last_attempt) if self.last_attempt else None,
                    "refreshing": self.refreshing,
                    "window_hours": 24, "refresh_interval_s": self.refresh_interval_s, "sources": sources, "observations": records,
                    "boundary_source": "Ukraine COD-AB / OCHA; simplified offline administrative boundaries",
                    "notice": "Термоточки — супутникові сигнали тепла, не підтверджені пожежі та не точний контур вогню."}


class PlaceSearch:
    def __init__(self, *, fetch=fetch_bytes, clock=utc_now):
        self.fetch, self.clock = fetch, clock
        self.cache = {}
        self.lock = Lock()
        self.boundary = UkraineBoundary()

    def search(self, query):
        query = query.strip()
        if not 2 <= len(query) <= 100:
            raise ValueError("Введіть від 2 до 100 символів.")
        key, now = query.casefold(), self.clock()
        with self.lock:
            cached = self.cache.get(key)
            if cached and (now - cached[0]).total_seconds() < 86400:
                return cached[1]
        url = "https://geocoding-api.open-meteo.com/v1/search?" + urlencode({
            "name": query, "count": 8, "language": "uk", "format": "json", "countryCode": "UA",
        })
        source = "Open-Meteo / GeoNames"
        try:
            payload = json.loads(self.fetch(url))
            if not isinstance(payload, dict) or payload.get("error"):
                raise ValueError("Invalid geocoding response")
            points = [
                {"id": point["id"], "name": point["name"], "latitude": point["latitude"], "longitude": point["longitude"],
                 "region": point.get("admin1", ""), "district": point.get("admin2", "")}
                for point in payload.get("results", []) if point.get("country_code") == "UA"
            ]
        except (OSError, ValueError, KeyError, TypeError):
            points = []
        if not points:
            # GeoNames не завжди містить актуальні українські назви малих сіл.
            source = "OpenStreetMap / Photon"
            url = "https://photon.komoot.io/api/?" + urlencode({"q": query, "limit": 12, "bbox": "22,44,40.3,52.5"})
            payload = json.loads(self.fetch(url))
            if not isinstance(payload, dict) or "features" not in payload:
                raise OSError("Geocoding unavailable")
            for feature in payload["features"]:
                point = feature.get("properties", {})
                geometry = feature.get("geometry", {})
                if point.get("countrycode", "").upper() != "UA" or geometry.get("type") != "Point" or point.get("osm_key") != "place":
                    continue
                lon, lat = geometry["coordinates"]
                if not self.boundary.contains(lon, lat):
                    continue
                points.append({"id": point["osm_id"], "name": point["name"], "latitude": lat, "longitude": lon,
                               "region": point.get("state", ""), "district": point.get("county", "")})
        result = {"query": query, "source": source, "results": [{**point, "source": source} for point in points]}
        with self.lock:
            if len(self.cache) >= 256:
                del self.cache[next(iter(self.cache))]
            self.cache[key] = (now, result)
        return result
