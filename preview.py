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
        candidates.append(Path(os.environ["LOCALAPPDATA"]) / "Temp/opencode/flutter-studio/bin/flutter.bat")
        candidates.append(Path(os.environ["LOCALAPPDATA"]) / "Temp/opencode/flutter-sdk/bin/flutter.bat")
        candidates.append(Path(os.environ["LOCALAPPDATA"]) / "Temp/opencode/flutter/bin/flutter.bat")
    return next((str(candidate) for candidate in candidates
                 if candidate.is_file() and (candidate.parent / "cache/dart-sdk/bin" / ("dart.exe" if os.name == "nt" else "dart")).is_file()), None)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8081)
    parser.add_argument("--skip-build", action="store_true", help="відкрити вже зібрану версію")
    parser.add_argument("--no-open", action="store_true", help="не відкривати браузер автоматично")
    parser.add_argument("--training", action="store_true", help="відкрити окрему навчальну карту")
    parser.add_argument("--no-training-overlay", action="store_true", help="вимкнути навчальний шар основної карти")
    parser.add_argument("--transport-feed", type=Path, help="файл публікації рейсів")
    parser.add_argument("--transport-source-url", help="перевірена HTTPS-адреса публікації")
    parser.add_argument("--community-dir", type=Path, help="каталог перевірених планів громад")
    parser.add_argument("--community-source-url", help="узгоджене HTTPS-джерело планів")
    args = parser.parse_args()
    if args.training and args.no_training_overlay:
        parser.error("Окрема навчальна карта не поєднується з --no-training-overlay.")
    if (args.transport_feed is None) != (args.transport_source_url is None):
        parser.error("Вкажіть і --transport-feed, і --transport-source-url.")
    if bool(args.community_dir) != bool(args.community_source_url):
        parser.error("Вкажіть і --community-dir, і --community-source-url.")
    if args.training and (args.transport_feed or args.community_dir):
        parser.error("Навчальний сервер не приймає файлів робочих даних.")
    web = ROOT / "mobile/build/web"
    if not args.skip_build:
        flutter = flutter_command()
        if flutter is None:
            parser.exit(1, "Flutter 3.47.9 не знайдено. Додайте його до PATH або задайте FLUTTER_ROOT.\n")
        try:
            subprocess.run([flutter, "pub", "get", "--enforce-lockfile"], cwd=ROOT / "mobile", check=True)
            subprocess.run([flutter, "build", "web", "--release", "--no-pub", "--no-wasm-dry-run", "--no-web-resources-cdn"], cwd=ROOT / "mobile", check=True)
        except subprocess.CalledProcessError as error:
            parser.exit(error.returncode, "Не вдалося зібрати карту.\n")
    if not (web / "index.html").is_file():
        parser.exit(1, "Спочатку виконайте python preview.py без --skip-build.\n")
    url = f"http://127.0.0.1:{args.port}"
    try:
        with urlopen(url + "/api/health", timeout=1) as response:
            existing = json.load(response)
        if existing.get("service") == "last-bus-fire-monitor":
            if (existing.get("training") != args.training or
                    existing.get("training_overlay", False) != (not args.training and not args.no_training_overlay) or
                    args.transport_feed or args.community_dir):
                parser.exit(1, "Зупиніть попередній перегляд або виберіть інший --port.\n")
            print(f"Карта вже працює: {url}", flush=True)
            if not args.no_open:
                webbrowser.open(url)
            return
    except (OSError, ValueError):
        pass
    command = [sys.executable, str(ROOT / "server.py"), "--port", str(args.port), "--web-dir", str(web)]
    if args.training:
        command.append("--training")
    elif not args.no_training_overlay:
        command.append("--training-overlay")
    if args.transport_feed is not None:
        command += ["--transport-feed", str(args.transport_feed), "--transport-source-url", args.transport_source_url]
    if args.community_dir is not None:
        command += ["--community-dir", str(args.community_dir), "--community-source-url", args.community_source_url]
    process = subprocess.Popen(command)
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
