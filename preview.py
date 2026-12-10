"""Зібрати карту та запустити локальний перегляд з API: python preview.py."""

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
import webbrowser
from pathlib import Path
from urllib.error import URLError
from urllib.request import urlopen


ROOT = Path(__file__).parent


def flutter_command():
    available = shutil.which("flutter")
    if available:
        return available
    candidates = []
    if os.environ.get("FLUTTER_ROOT"):
        candidates.append(Path(os.environ["FLUTTER_ROOT"]) / "bin" / ("flutter.bat" if os.name == "nt" else "flutter"))
    if os.environ.get("LOCALAPPDATA"):
        candidates.append(Path(os.environ["LOCALAPPDATA"]) / "Temp/opencode/flutter/bin/flutter.bat")
    return next((str(candidate) for candidate in candidates if candidate.is_file()), None)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8081)
    parser.add_argument("--skip-build", action="store_true", help="відкрити вже зібрану версію")
    parser.add_argument("--no-open", action="store_true", help="не відкривати браузер автоматично")
    args = parser.parse_args()
    web = ROOT / "mobile/build/web"
    if not args.skip_build:
        flutter = flutter_command()
        if flutter is None:
            parser.exit(1, "Flutter 3.47.9 не знайдено. Додайте його до PATH або задайте FLUTTER_ROOT.\n")
        try:
            subprocess.run([flutter, "pub", "get", "--enforce-lockfile"], cwd=ROOT / "mobile", check=True)
            subprocess.run([flutter, "build", "web", "--release", "--no-pub", "--no-wasm-dry-run"], cwd=ROOT / "mobile", check=True)
        except subprocess.CalledProcessError as error:
            parser.exit(error.returncode, "Не вдалося зібрати карту.\n")
    if not (web / "index.html").is_file():
        parser.exit(1, "Спочатку виконайте python preview.py без --skip-build.\n")
    url = f"http://127.0.0.1:{args.port}"
    try:
        with urlopen(url + "/api/health", timeout=1) as response:
            existing = json.load(response)
        if existing.get("service") == "last-bus-fire-monitor":
            print(f"Карта вже працює: {url}", flush=True)
            if not args.no_open:
                webbrowser.open(url)
            return
    except (OSError, ValueError):
        pass
    process = subprocess.Popen([sys.executable, str(ROOT / "server.py"), "--port", str(args.port), "--web-dir", str(web)])
    try:
        for _ in range(40):
            if process.poll() is not None:
                parser.exit(1, "Сервер не запущено. Можливо, порт уже використовується; задайте інший --port.\n")
            try:
                with urlopen(url + "/api/health", timeout=1) as response:
                    if response.status == 200 and json.load(response).get("service") == "last-bus-fire-monitor":
                        break
            except (OSError, URLError, ValueError):
                time.sleep(.2)
        else:
            parser.exit(1, "Сервер не відповів вчасно.\n")
        print(f"Карта: {url}\nДля зупинки натисніть Ctrl+C.", flush=True)
        if not args.no_open:
            webbrowser.open(url)
        if process.wait() != 0:
            parser.exit(process.returncode, "Сервер завершився з помилкою.\n")
    except KeyboardInterrupt:
        pass
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=5)


if __name__ == "__main__":
    main()
