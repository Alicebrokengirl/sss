"""Локальний HTTP API для сценаріїв «Останнього автобуса»."""

import argparse
import json
import mimetypes
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

from draw_map import load_map
from evacuation import calculate, load_scenarios, scenario_info
from monitoring import FireFeed, PlaceSearch
from early_warning import BackgroundMonitor, SignalHistory, configured_feed
from spread_assessment import AssessmentBusy, SpreadAssessmentService, WeatherUnavailable
from geography import GeographyProvider, GeographyUnavailable
from meteosat import MeteosatSource
from transport import PILOT_SOURCE, TransportFeed
from community_network import CommunityNetworks
from training_fire import SIGNAL_PATH, signal_snapshot
from fire_weather import FireWeather
from terrain import with_terrain


def handler_for(village, config, *, feed=None, places=None, web_dir=None, assessments=None, monitor=None, transport=None,
                research_api=False, training_path=None, training_assessments=None, training_overlay=False):
    cases = {scenario["id"]: scenario for scenario in config["scenarios"]}
    web_root = Path(web_dir).resolve() if web_dir else None
    transport_feed = transport if transport is not None else TransportFeed()
    weather = FireWeather() if training_path is None or training_overlay else None

    class Handler(BaseHTTPRequestHandler):
        def send_json(self, payload, status=HTTPStatus.OK):
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            url = urlsplit(self.path)
            if url.path == "/api/health":
                self.send_json({"status": "ok", "service": "last-bus-fire-monitor", "training": training_path is not None and not training_overlay,
                                "training_overlay": training_overlay})
            elif url.path == "/api/training":
                self.send_json((signal_snapshot(training_path) | {"mode": "overlay" if training_overlay else "standalone"})
                               if training_path is not None else {"enabled": False})
            elif url.path == "/api/training/sites":
                if training_path is None or (training_assessments if training_overlay else assessments) is None:
                    self.send_json({"error": "Навчальну сцену не налаштовано."}, HTTPStatus.NOT_FOUND)
                else:
                    self.send_json((training_assessments if training_overlay else assessments).sites())
            elif url.path == "/api/transport":
                self.send_json(transport_feed.snapshot())
            elif research_api and url.path == "/api/spread/sites":
                self.send_json(assessments.sites() if assessments else [])
            elif url.path == "/api/fire-weather" and weather is not None:
                forecast = weather.snapshot()
                if forecast is None:
                    self.send_json({"error": "Погода недоступна. Повторіть через 30 с."}, HTTPStatus.SERVICE_UNAVAILABLE)
                else:
                    self.send_json(forecast)
            elif url.path == "/api/fire-feed":
                if feed is None:
                    self.send_json({"error": "Канал спостережень не налаштовано."}, HTTPStatus.SERVICE_UNAVAILABLE)
                else:
                    snapshot = feed.snapshot(refresh=monitor is None)
                    if monitor:
                        snapshot = monitor.enrich(snapshot)
                        snapshot["monitor"] = monitor.status()
                    self.send_json(snapshot)
            elif url.path == "/api/signals":
                self.send_json({"monitor": monitor.status(), "signals": monitor.history.recent(monitor.clock())}
                               if monitor else {"monitor": {"running": False}, "signals": []})
            elif url.path == "/api/research/validation":
                report = Path(__file__).parent / "archive_validation_result.json"
                result = json.loads(report.read_text(encoding="utf-8")) if report.exists() else {"status": "not_available"}
                experiment = report.with_name('risk_experiment_result.json')
                if experiment.exists():
                    result['experiment'] = json.loads(experiment.read_text(encoding='utf-8'))
                self.send_json(result)
            elif url.path == "/api/places":
                query = parse_qs(url.query, keep_blank_values=True).get("q", [])
                if len(query) != 1 or not 2 <= len(query[0].strip()) <= 100:
                    self.send_json({"error": "Введіть назву населеного пункту: від 2 до 100 символів."}, HTTPStatus.BAD_REQUEST)
                elif places is None:
                    self.send_json({"error": "Пошук не налаштовано."}, HTTPStatus.SERVICE_UNAVAILABLE)
                else:
                    try:
                        self.send_json(places.search(query[0]))
                    except (OSError, ValueError, KeyError, TimeoutError):
                        self.send_json({"error": "Джерело пошуку недоступне. Повторіть запит пізніше."}, HTTPStatus.SERVICE_UNAVAILABLE)
            elif research_api and url.path == "/api/map":
                self.send_json(village)
            elif research_api and url.path == "/api/scenarios":
                self.send_json([scenario_info(case) for case in cases.values()])
            elif research_api and url.path == "/api/plans":
                requested = parse_qs(url.query, keep_blank_values=True).get("scenario", [])
                if len(requested) != 1 or requested[0] not in cases:
                    self.send_json({"error": "Вкажіть один відомий ідентифікатор сценарію."}, HTTPStatus.BAD_REQUEST)
                    return
                self.send_json(calculate(village, config, cases[requested[0]]))
            elif web_root and not url.path.startswith("/api/"):
                target = (web_root / (unquote(url.path).lstrip("/") or "index.html")).resolve()
                if not target.is_relative_to(web_root) or not target.is_file():
                    self.send_json({"error": "Файл не знайдено."}, HTTPStatus.NOT_FOUND)
                    return
                body = target.read_bytes()
                self.send_response(HTTPStatus.OK)
                content_type = {".wasm": "application/wasm", ".js": "application/javascript"}.get(target.suffix)
                self.send_header("Content-Type", content_type or mimetypes.guess_type(target.name)[0] or "application/octet-stream")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-cache")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.end_headers()
                self.wfile.write(body)
            else:
                self.send_json({"error": "Сторінку не знайдено."}, HTTPStatus.NOT_FOUND)

        def do_POST(self):
            path = urlsplit(self.path).path
            if path != "/api/training/assess" and not (research_api and path == "/api/spread"):
                self.send_json({"error": "Сторінку не знайдено."}, HTTPStatus.NOT_FOUND)
                return
            service = (training_assessments if training_overlay else assessments) if path == "/api/training/assess" else assessments
            if service is None or (path == "/api/training/assess" and training_path is None):
                self.send_json({"error": "Модуль оцінки не налаштовано."}, HTTPStatus.SERVICE_UNAVAILABLE)
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 4096 or self.headers.get_content_type() != "application/json":
                    raise ValueError("Очікується JSON-запит розміром до 4 КБ.")
                request = json.loads(self.rfile.read(length))
                if path == "/api/training/assess":
                    event = signal_snapshot(training_path).get("event")
                    if event is None or request != {"run_id": event["id"]}:
                        raise ValueError("Навчальний сигнал більше не активний.")
                    run_id = event["id"]
                    request = {key: event[key] for key in ("site", "latitude", "longitude", "horizon_minutes")}
                elif training_path is not None and not training_overlay:
                    event = signal_snapshot(training_path).get("event")
                    if event is None or request != {key: event[key] for key in ("site", "latitude", "longitude", "horizon_minutes")}:
                        raise ValueError("У навчальному режимі розрахунок можливий лише від сигналу сцени.")
                result = service.assess(request)
                if path == "/api/training/assess" and signal_snapshot(training_path).get("event", {}).get("id") != run_id:
                    raise ValueError("Навчальний сигнал більше не активний.")
                self.send_json(result)
            except (ValueError, UnicodeError) as error:
                self.send_json({"error": str(error)}, HTTPStatus.BAD_REQUEST)
            except (WeatherUnavailable, AssessmentBusy, GeographyUnavailable) as error:
                self.send_json({"error": str(error)}, HTTPStatus.SERVICE_UNAVAILABLE)

    return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8000)
    parser.add_argument("--observations", help="датований JSON-знімок з observations.py")
    parser.add_argument("--web-dir", type=Path, help="каталог зібраного Flutter web preview; API та UI на одному origin")
    parser.add_argument("--cache-dir", type=Path, default=Path(__file__).parent / ".local", help="кеш поточних спостережень")
    parser.add_argument("--transport-feed", type=Path, help="публічний JSON-знімок рейсів від громади або перевізника")
    parser.add_argument("--transport-source-url", help="перевірена HTTPS-адреса офіційного повідомлення або каналу")
    parser.add_argument("--community-dir", type=Path, help="каталог перевірених планів громад та витягів OSM")
    parser.add_argument("--community-source-url", help="узгоджене HTTPS-джерело планів громад")
    parser.add_argument("--training", action="store_true", help="окремий локальний режим однієї навчальної пожежі")
    parser.add_argument("--training-overlay", action="store_true", help="навчальний шар на основній карті (локальний перегляд)")
    args = parser.parse_args()
    try:
        if args.training and args.training_overlay:
            raise ValueError("Оберіть один спосіб показу навчальної сцени.")
        if args.training and any((args.observations, args.community_dir, args.community_source_url, args.transport_feed, args.transport_source_url)):
            raise ValueError("Навчальний сервер не приймає файлів робочих даних.")
        if args.transport_source_url == PILOT_SOURCE:
            raise ValueError("Навчальні рейси не підключаються до робочої карти.")
        if bool(args.community_dir) != bool(args.community_source_url):
            raise ValueError("Задайте разом --community-dir і --community-source-url.")
        communities = CommunityNetworks(args.community_dir, args.community_source_url) if args.community_dir else None
        transport = TransportFeed(args.transport_feed, args.transport_source_url)
    except ValueError as error:
        parser.error(str(error))
    feed = None if args.training else configured_feed(args.cache_dir)
    monitor = None if args.training else BackgroundMonitor(feed, SignalHistory(args.cache_dir / "signals.sqlite3"), meteosat=MeteosatSource())
    config = load_scenarios(args.observations)
    with ThreadingHTTPServer(("127.0.0.1", args.port), handler_for(
        load_map(), config, feed=feed, places=None if args.training else PlaceSearch(), web_dir=args.web_dir, transport=transport,
        assessments=SpreadAssessmentService(config, geography=GeographyProvider(args.cache_dir / "geography"), communities=communities,
                                            mode="training" if args.training else "live", terrain=with_terrain),
        monitor=monitor, research_api=False, training_path=SIGNAL_PATH if args.training or args.training_overlay else None,
        training_overlay=args.training_overlay,
        training_assessments=SpreadAssessmentService(config, geography=GeographyProvider(args.cache_dir / "training-geography"), mode="training", terrain=with_terrain)
        if args.training_overlay else None,
    )) as server:
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        if monitor:
            monitor.start()
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            if monitor:
                monitor.stop()


if __name__ == "__main__":
    main()
