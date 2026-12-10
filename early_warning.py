"""Незалежний від відкритої карти збір сигналів та журнал першого отримання."""

import json
import math
import os
import re
import sqlite3
from contextlib import contextmanager
from datetime import timedelta
from pathlib import Path
from threading import Event, Lock, Thread

from monitoring import FireFeed, parse_time, timestamp, utc_now


def distance_m(first, second):
    a, b = math.radians(first[0]), math.radians(second[0])
    delta_a, delta_b = b - a, math.radians(second[1] - first[1])
    value = math.sin(delta_a / 2) ** 2 + math.cos(a) * math.cos(b) * math.sin(delta_b / 2) ** 2
    return 6_371_000 * 2 * math.asin(min(1, math.sqrt(value)))


class SignalHistory:
    def __init__(self, path):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self.connection() as db:
            db.execute("PRAGMA journal_mode=WAL")
            db.executescript("""
                CREATE TABLE IF NOT EXISTS signals (
                    id INTEGER PRIMARY KEY, latitude REAL NOT NULL, longitude REAL NOT NULL,
                    first_observed_at TEXT NOT NULL, last_observed_at TEXT NOT NULL,
                    first_received_at TEXT NOT NULL, last_received_at TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS detections (
                    id TEXT PRIMARY KEY, signal_id INTEGER NOT NULL REFERENCES signals(id),
                    source_id TEXT NOT NULL, observed_at TEXT NOT NULL, first_received_at TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS signals_by_time ON signals(last_observed_at);
                CREATE INDEX IF NOT EXISTS detections_by_signal ON detections(signal_id);
                CREATE TABLE IF NOT EXISTS polls (
                    id INTEGER PRIMARY KEY, started_at TEXT NOT NULL, finished_at TEXT NOT NULL,
                    status TEXT NOT NULL, new_detections INTEGER NOT NULL);
            """)

    @contextmanager
    def connection(self):
        db = sqlite3.connect(self.path, timeout=10)
        db.row_factory = sqlite3.Row
        try:
            with db:
                yield db
        finally:
            db.close()

    def ingest(self, snapshot, received_at):
        received = timestamp(received_at)
        count = 0
        with self.connection() as db:
            for point in sorted(snapshot["observations"], key=lambda item: item["observed_at"]):
                if db.execute("SELECT 1 FROM detections WHERE id=?", (point["id"],)).fetchone():
                    continue
                observed = parse_time(point["observed_at"])
                # Кореляція за простором/часом, не підтвердження однієї фізичної пожежі.
                candidates = db.execute("SELECT * FROM signals WHERE last_observed_at>=? AND first_observed_at<=?",
                    (timestamp(observed - timedelta(hours=6)), timestamp(observed + timedelta(hours=6)))).fetchall()
                nearby = [(distance_m((row["latitude"], row["longitude"]), (point["latitude"], point["longitude"])), row)
                          for row in candidates]
                nearby = sorted(((distance, row) for distance, row in nearby if distance <= 2000), key=lambda item: (item[0], item[1]["id"]))
                if nearby:
                    row = nearby[0][1]
                    signal_id = row["id"]
                    db.execute("UPDATE signals SET first_observed_at=min(first_observed_at,?), last_observed_at=max(last_observed_at,?), last_received_at=? WHERE id=?",
                               (point["observed_at"], point["observed_at"], received, signal_id))
                else:
                    cursor = db.execute("INSERT INTO signals(latitude,longitude,first_observed_at,last_observed_at,first_received_at,last_received_at) VALUES(?,?,?,?,?,?)",
                        (point["latitude"], point["longitude"], point["observed_at"], point["observed_at"], received, received))
                    signal_id = cursor.lastrowid
                db.execute("INSERT INTO detections(id,signal_id,source_id,observed_at,first_received_at) VALUES(?,?,?,?,?)",
                           (point["id"], signal_id, point["source_id"], point["observed_at"], received))
                count += 1
        return count

    def log_poll(self, started, finished, status, new_count):
        with self.connection() as db:
            db.execute("INSERT INTO polls(started_at,finished_at,status,new_detections) VALUES(?,?,?,?)",
                       (timestamp(started), timestamp(finished), status, new_count))
            cutoff = timestamp(finished - timedelta(days=30))
            db.execute("DELETE FROM detections WHERE first_received_at<?", (cutoff,))
            db.execute("DELETE FROM signals WHERE id NOT IN (SELECT DISTINCT signal_id FROM detections)")
            db.execute("DELETE FROM polls WHERE started_at<?", (cutoff,))

    def recent(self, now, limit=100):
        with self.connection() as db:
            rows = db.execute("""SELECT s.*, count(d.id) AS detection_count,
                group_concat(DISTINCT d.source_id) AS sources FROM signals s JOIN detections d ON d.signal_id=s.id
                WHERE s.last_observed_at>=? GROUP BY s.id ORDER BY s.last_observed_at DESC LIMIT ?""",
                (timestamp(now - timedelta(hours=48)), limit)).fetchall()
        result = []
        for row in rows:
            value = dict(row)
            value["sources"] = value["sources"].split(",")
            value["status"] = "multiple_sources" if len(value["sources"]) > 1 else "satellite_signal"
            value["initial_delivery_delay_s"] = max(0, int((parse_time(value["first_received_at"]) - parse_time(value["first_observed_at"])).total_seconds()))
            result.append(value)
        return result


class BackgroundMonitor:
    def __init__(self, feed, history, *, clock=utc_now, interval_s=60, meteosat=None):
        self.feed, self.history, self.clock, self.interval_s = feed, history, clock, interval_s
        self.stop_event = Event()
        self.thread = None
        self.state_lock = Lock()
        self.last_run = None
        self.last_status = "starting"
        self.meteosat = meteosat

    def run_once(self):
        started = self.clock()
        try:
            snapshot = self.feed.snapshot()
            count = self.history.ingest(snapshot, self.clock())
            if self.meteosat:
                self.meteosat.poll()
                snapshot = self.enrich(snapshot)
            finished = self.clock()
            count += self.history.ingest(snapshot, finished)
            status = snapshot["status"]
            self.history.log_poll(started, finished, status, count)
        except (OSError, ValueError, KeyError, sqlite3.Error):
            finished, status = self.clock(), "unavailable"
        with self.state_lock:
            self.last_run, self.last_status = finished, status

    def start(self):
        if self.thread and self.thread.is_alive():
            return
        self.stop_event.clear()
        def work():
            while not self.stop_event.is_set():
                self.run_once()
                self.stop_event.wait(self.interval_s)
        self.thread = Thread(target=work, name="fire-signal-monitor", daemon=True)
        self.thread.start()

    def stop(self):
        self.stop_event.set()
        if self.thread:
            self.thread.join(timeout=15)

    def status(self):
        with self.state_lock:
            return {"running": bool(self.thread and self.thread.is_alive()), "check_interval_s": self.interval_s,
                    "last_check_at": timestamp(self.last_run) if self.last_run else None, "status": self.last_status,
                    "meteosat": dict(self.meteosat.metadata) if self.meteosat else {"status": "not_connected", "name": "Meteosat / EUMETSAT",
                        "reason": "Не підключено перевірений канал активних пожеж. Швидший час виявлення не заявляється.",
                        "url": "https://data.eumetsat.int/"}}

    def enrich(self, snapshot):
        if self.meteosat and self.meteosat.records:
            snapshot = {**snapshot, "observations": [*snapshot["observations"], *self.meteosat.observations()],
                        "sources": [*snapshot["sources"], {"id": "meteosat", "name": "MTG FCI / CAP",
                            "url": self.meteosat.metadata["url"], "status": self.meteosat.metadata["status"],
                            "fetched_at": self.meteosat.metadata.get("fetched_at")}]}
            if self.meteosat.metadata["status"] != "ready":
                snapshot["status"] = "partial" if snapshot["status"] == "ready" else snapshot["status"]
        return snapshot


def configured_feed(cache_dir):
    key = os.environ.get("FIRMS_MAP_KEY", "").strip()
    if not key:
        return FireFeed(Path(cache_dir) / "fire-feed.json")
    if not re.fullmatch(r"[A-Za-z0-9_-]{16,128}", key):
        raise ValueError("Некоректний FIRMS_MAP_KEY.")
    sources = tuple((source_id, name, f"https://firms.modaps.eosdis.nasa.gov/api/area/csv/{key}/{product}/22,44,40.3,52.5/1")
                    for source_id, name, product in (("noaa20", "VIIRS NOAA-20 NRT", "VIIRS_NOAA20_NRT"),
                                                    ("noaa21", "VIIRS NOAA-21 NRT", "VIIRS_NOAA21_NRT")))
    return FireFeed(Path(cache_dir) / "fire-feed-api.json", sources=sources, refresh_interval_s=300,
                    public_urls={source[0]: "https://firms.modaps.eosdis.nasa.gov/api/area/" for source in sources})
