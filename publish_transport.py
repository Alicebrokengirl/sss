"""Перевірити й опублікувати на сервері JSON-знімок від громади."""

import argparse
import os
from pathlib import Path
from tempfile import NamedTemporaryFile

from monitoring import UkraineBoundary, utc_now
from transport import public_source_url, read_publication


def publish_publication(incoming, destination, source_url, *, check_only=False, clock=utc_now):
    source_url = public_source_url(source_url)
    incoming, destination = Path(incoming), Path(destination)
    if incoming.resolve() == destination.resolve():
        raise ValueError("Вхідний і робочий файли мають бути різними.")
    boundary = UkraineBoundary()
    data, candidate = read_publication(incoming, source_url, boundary)
    source, published, expires, trips = candidate
    now = clock()
    if not published <= now < expires:
        raise ValueError("Публікація ще не набрала чинності або вже прострочена.")

    def same_or_newer():
        try:
            _, existing = read_publication(destination, source_url, boundary)
        except FileNotFoundError:
            return False
        if candidate == existing:
            return True
        if published <= existing[1]:
            raise ValueError("Змінена публікація повинна мати новіший published_at.")
        return False

    if check_only:
        same_or_newer()
    else:
        destination.parent.mkdir(parents=True, exist_ok=True)
        lock = destination.with_name(destination.name + ".lock")
        try:
            guard = lock.open("xb")
        except FileExistsError as error:
            raise ValueError("Публікація вже виконується. Перевірте редактор і повторіть.") from error
        try:
            if not same_or_newer():
                with NamedTemporaryFile(dir=destination.parent, delete=False) as stream:
                    temporary = Path(stream.name)
                    try:
                        stream.write(data)
                        stream.flush()
                        os.fsync(stream.fileno())
                        stream.close()
                        os.replace(temporary, destination)
                    finally:
                        stream.close()
                        temporary.unlink(missing_ok=True)
        finally:
            guard.close()
            lock.unlink(missing_ok=True)
    return source["name"], len(trips), sum("latitude" in trip["boarding"] for trip in trips), expires


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("incoming", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--source-url", required=True)
    parser.add_argument("--check", action="store_true", help="перевірити без публікації")
    args = parser.parse_args()
    try:
        source, trips, geocoded, expires = publish_publication(
            args.incoming, args.destination, args.source_url, check_only=args.check,
        )
    except (OSError, ValueError, OverflowError, RecursionError) as error:
        parser.exit(1, f"Публікацію відхилено: {error}\n")
    print(f"{'Перевірено' if args.check else 'Опубліковано'}: {source}; рейсів {trips}, з координатами {geocoded}; дійсно до {expires.isoformat()}")


if __name__ == "__main__":
    main()
