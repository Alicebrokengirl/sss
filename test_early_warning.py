import json
import os
import tempfile
import unittest
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from early_warning import BackgroundMonitor, SignalHistory, configured_feed
from monitoring import FireFeed
from test_monitoring import CSV


class EarlyWarningTests(unittest.TestCase):
    def test_history_is_idempotent_persistent_and_does_not_confirm_a_fire(self):
        now = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as directory:
            history = SignalHistory(Path(directory) / "signals.db")
            feed = FireFeed(fetch=lambda url: CSV, clock=lambda: now,
                            sources=(("a", "A", "https://example.org/a"), ("b", "B", "https://example.org/b")))
            snapshot = feed.snapshot()
            self.assertEqual(history.ingest(snapshot, now), 2)
            self.assertEqual(history.ingest(snapshot, now + timedelta(minutes=1)), 0)
            signal = SignalHistory(history.path).recent(now)[0]
            self.assertEqual(signal["detection_count"], 2)
            self.assertEqual(signal["status"], "multiple_sources")
            self.assertEqual(signal["initial_delivery_delay_s"], 3600)

    def test_background_collects_without_an_http_request(self):
        now = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as directory:
            history = SignalHistory(Path(directory) / "signals.db")
            feed = FireFeed(fetch=lambda url: CSV, clock=lambda: now, sources=(("a", "A", "https://example.org/a"),))
            monitor = BackgroundMonitor(feed, history, clock=lambda: now)
            monitor.run_once()
            self.assertEqual(len(history.recent(now)), 1)
            self.assertEqual(monitor.status()["status"], "ready")
            self.assertEqual(monitor.status()["meteosat"]["status"], "not_connected")

    def test_map_key_is_not_exposed_in_source_metadata_or_cache(self):
        key = "a" * 32
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {"FIRMS_MAP_KEY": key}):
            feed = configured_feed(directory)
            feed.fetch = lambda url: CSV
            feed.clock = lambda: datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
            self.assertNotIn(key, json.dumps(feed.snapshot()))
            self.assertNotIn(key, feed.cache_file.read_text())
            self.assertEqual(feed.refresh_interval_s, 300)

    def test_worker_thread_starts_collects_and_stops_cleanly(self):
        now = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as directory:
            history = SignalHistory(Path(directory) / 'signals.db')
            feed = FireFeed(fetch=lambda url: CSV, clock=lambda: now, sources=(("a", "A", "https://example.org/a"),))
            monitor = BackgroundMonitor(feed, history, clock=lambda: now, interval_s=.05)
            monitor.start()
            deadline = time.monotonic() + 2
            while monitor.status()['last_check_at'] is None and time.monotonic() < deadline:
                time.sleep(.01)
            monitor.stop()
            self.assertFalse(monitor.status()['running'])
            self.assertIsNotNone(monitor.status()['last_check_at'])
            self.assertEqual(len(history.recent(now)), 1)


if __name__ == "__main__":
    unittest.main()
