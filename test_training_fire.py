import json
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from draw_map import load_map
from evacuation import load_scenarios
from server import handler_for
from spread_assessment import SpreadAssessmentService
from training_fire import emit


class TrainingFireTest(unittest.TestCase):
    def test_overlay_on_main_server_is_isolated_and_resettable(self):
        config = load_scenarios()

        class LiveFeed:
            def snapshot(self, refresh=False):
                return {"status": "ready", "observations": [{"id": "real-observation"}]}

        with TemporaryDirectory() as directory:
            signal = Path(directory) / "event.json"
            handler = handler_for(load_map(), config, research_api=False, feed=LiveFeed(), training_path=signal,
                                  training_overlay=True, assessments=SpreadAssessmentService(config),
                                  training_assessments=SpreadAssessmentService(config, mode="training"))
            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
                thread = Thread(target=server.serve_forever, daemon=True)
                thread.start()
                try:
                    def read(endpoint):
                        with urlopen(f"http://127.0.0.1:{server.server_port}{endpoint}", timeout=5) as response:
                            return json.load(response)

                    def post(endpoint, payload):
                        request = Request(f"http://127.0.0.1:{server.server_port}{endpoint}", json.dumps(payload).encode(),
                                          headers={"Content-Type": "application/json"})
                        with urlopen(request, timeout=10) as response:
                            return json.load(response)

                    self.assertTrue(read("/api/health")["training_overlay"])
                    self.assertEqual(read("/api/training")["status"], "waiting")
                    with self.assertRaises(HTTPError) as sites:
                        read('/api/spread/sites')
                    self.assertEqual(sites.exception.code, 404)
                    with self.assertRaises(HTTPError) as manual:
                        post('/api/spread', {'site':'ukraine', 'latitude':49.84, 'longitude':24.03, 'horizon_minutes':90})
                    self.assertEqual(manual.exception.code, 404)
                    self.assertEqual([site["id"] for site in read("/api/training/sites")], ["maiaky"])
                    emit(signal)
                    event = read("/api/training")["event"]
                    self.assertEqual(read("/api/training")["mode"], "overlay")
                    self.assertEqual(read("/api/fire-feed")["observations"], [{"id": "real-observation"}])
                    self.assertEqual(read("/api/signals")["signals"], [])
                    with self.assertRaises(HTTPError) as live:
                        post("/api/spread", {key: event[key] for key in ("site", "latitude", "longitude", "horizon_minutes")})
                    self.assertEqual(live.exception.code, 404)
                    answer = post("/api/training/assess", {"run_id": event["id"]})
                    self.assertTrue(answer["training"])
                    self.assertEqual(answer["seed"]["source"], "training_signal")
                    self.assertTrue(answer["bands"]["features"])
                    cells = answer['arrival_cells']
                    self.assertEqual(cells[0][0], 0)
                    self.assertTrue(0 < cells[-1][0] <= answer['horizon_s'])
                    self.assertEqual([c[0] for c in cells], sorted(c[0] for c in cells))
                    self.assertEqual(len(cells), len({tuple(c[2:]) for c in cells}))
                    self.assertTrue(all(area == 2500 and west < east and north > south
                                        for _, area, west, north, east, south in cells))
                    emit(signal)
                    with self.assertRaises(HTTPError) as stale:
                        post("/api/training/assess", {"run_id": event["id"]})
                    self.assertEqual(stale.exception.code, 400)
                    self.assertNotEqual(event["id"], read("/api/training")["event"]["id"])
                    signal.unlink()
                    self.assertEqual(read("/api/training")["status"], "waiting")
                    with self.assertRaises(HTTPError):
                        post("/api/training/assess", {"run_id": event["id"]})
                    self.assertEqual(read("/api/fire-feed")["observations"], [{"id": "real-observation"}])
                finally:
                    server.shutdown()
                    thread.join(timeout=5)

    def test_same_scene_reaches_training_map_but_not_live_feed_or_old_demos(self):
        config = load_scenarios()
        with TemporaryDirectory() as directory:
            signal = Path(directory) / "event.json"
            live = handler_for(load_map(), config, research_api=False, assessments=SpreadAssessmentService(config))
            training = handler_for(load_map(), config, research_api=False, training_path=signal,
                                   assessments=SpreadAssessmentService(config, mode="training"))
            with ThreadingHTTPServer(("127.0.0.1", 0), training) as trainer, ThreadingHTTPServer(("127.0.0.1", 0), live) as worker:
                for service in (trainer, worker):
                    Thread(target=service.serve_forever, daemon=True).start()
                try:
                    def read(server, endpoint):
                        with urlopen(f"http://127.0.0.1:{server.server_port}{endpoint}", timeout=5) as response:
                            return json.load(response)

                    self.assertEqual(read(trainer, "/api/training")["status"], "waiting")
                    emit(signal)
                    event = read(trainer, "/api/training")["event"]
                    self.assertEqual(read(worker, "/api/training"), {"enabled": False})
                    with self.assertRaises(HTTPError) as sites:
                        read(worker, '/api/spread/sites')
                    self.assertEqual(sites.exception.code, 404)
                    self.assertEqual(read(worker, "/api/transport")["trips"], [])
                    with self.assertRaises(HTTPError) as old:
                        read(worker, "/api/scenarios")
                    self.assertEqual(old.exception.code, 404)
                    with self.assertRaises(HTTPError) as private_feed:
                        read(trainer, "/api/fire-feed")
                    self.assertEqual(private_feed.exception.code, 503)
                    request = {'run_id':event['id']}

                    def run(server, body):
                        request = Request(f"http://127.0.0.1:{server.server_port}/api/training/assess", json.dumps(body).encode(),
                                          headers={"Content-Type": "application/json"})
                        with urlopen(request, timeout=5) as response:
                            return json.load(response)

                    with self.assertRaises(HTTPError) as operational:
                        run(worker, request)
                    self.assertEqual(operational.exception.code, 503)
                    answer = run(trainer, request)
                    self.assertTrue(answer["training"])
                    self.assertEqual(answer["seed"]["source"], "training_signal")
                    self.assertTrue(answer["bands"]["features"])
                    self.assertEqual(answer["evacuation"]["plans"][0]["delivered"], 24)
                    signal.unlink()
                    with self.assertRaises(HTTPError):
                        run(trainer, request)
                finally:
                    trainer.shutdown()
                    worker.shutdown()
