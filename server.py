"""Локальний HTTP API для сценаріїв «Останнього автобуса»."""

import argparse
import json
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

from draw_map import load_map
from evacuation import calculate, load_scenarios


def handler_for(village, config):
    cases = {scenario["id"]: scenario for scenario in config["scenarios"]}

    class Handler(BaseHTTPRequestHandler):
        def send_json(self, payload, status=HTTPStatus.OK):
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            url = urlsplit(self.path)
            if url.path == "/api/map":
                self.send_json(village)
            elif url.path == "/api/scenarios":
                self.send_json([{key: case[key] for key in ("id", "name", "description")}
                                for case in cases.values()])
            elif url.path == "/api/plans":
                requested = parse_qs(url.query, keep_blank_values=True).get("scenario", [])
                if len(requested) != 1 or requested[0] not in cases:
                    self.send_json({"error": "Вкажіть один відомий ідентифікатор сценарію."}, HTTPStatus.BAD_REQUEST)
                    return
                self.send_json(calculate(village, config, cases[requested[0]]))
            else:
                self.send_json({"error": "Сторінку не знайдено."}, HTTPStatus.NOT_FOUND)

    return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8000)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), handler_for(load_map(), load_scenarios())) as server:
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
