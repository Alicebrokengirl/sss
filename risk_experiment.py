"""Reproduce the next-day fire-label experiment using the pinned UCI dataset."""

import csv
import hashlib
import io
import json
import math
import statistics
import zipfile
from datetime import date, timedelta
from pathlib import Path

from monitoring import fetch_bytes

URL = 'https://archive.ics.uci.edu/static/public/547/algerian+forest+fires+dataset.zip'
SHA = '3be9ea1575c093cf6bfa7b56110cedc827aa8ca7953bf571530f8cd9990e0a0c'
REPORT = Path(__file__).with_name('risk_experiment_result.json')
CUTOFF = date(2012, 9, 1)


def examples(raw):
    """Use only the first seven columns and final label, not derived fire indices."""
    region = None
    days = {}
    for fields in csv.reader(io.StringIO(raw.decode('utf-8'))):
        if not fields:
            continue
        if 'Region Dataset' in fields[0]:
            region = fields[0].split(' Region')[0]
            continue
        if fields[0] == 'day':
            continue
        day, month, year = map(int, fields[:3])
        label = fields[-1].strip()
        if region is None or label not in ('fire', 'not fire'):
            raise ValueError('Invalid observation')
        days[region, date(year, month, day)] = (tuple(map(float, fields[3:7])), int(label == 'fire'))
    for (region, day), (features, previous) in sorted(days.items()):
        tomorrow = day + timedelta(days=1)
        if (region, tomorrow) in days:
            yield region, tomorrow, features, previous, days[region, tomorrow][1]


def probability(weights, inputs):
    z = sum(a*b for a, b in zip(weights, inputs))
    return 1 / (1 + math.exp(-max(-40, min(40, z))))


def fit(train):
    columns = list(zip(*(row[2] for row in train)))
    means = [statistics.mean(c) for c in columns]
    scales = [statistics.pstdev(c) or 1 for c in columns]

    def standardize(values):
        return [1] + [(v-m)/s for v, m, s in zip(values, means, scales)]

    data = [(standardize(row[2]), row[-1]) for row in train]
    weights = [0.] * 5
    for _ in range(600):
        grad = [0.] * 5
        for inputs, y in data:
            error = probability(weights, inputs) - y
            for i, x in enumerate(inputs):
                grad[i] += error * x
        for i, g in enumerate(grad):
            weights[i] -= .25 * (g / len(data) + (.01 * weights[i] if i else 0))
    return weights, means, scales, standardize


def metrics(truth, predictions):
    tp = sum(y == 1 and p == 1 for y, p in zip(truth, predictions))
    tn = sum(y == 0 and p == 0 for y, p in zip(truth, predictions))
    positives = sum(truth)
    return {'correct': tp+tn, 'missed': positives-tp, 'false_alarms': len(truth)-positives-tn,
            'accuracy': round((tp+tn)/len(truth), 4),
            'balanced_accuracy': round((tp/positives + tn/(len(truth)-positives))/2, 4)}


def select_threshold(train):
    """Select by August balanced accuracy; prefer the nearest to 0.50 on ties."""
    split = date(2012, 8, 1)
    early = [r for r in train if r[1] < split]
    validation = [r for r in train if split <= r[1] < CUTOFF]
    weights, _, _, standardize = fit(early)
    scores = [probability(weights, standardize(r[2])) for r in validation]
    truth = [r[-1] for r in validation]

    def rank(percent):
        result = metrics(truth, [int(p >= percent / 100) for p in scores])
        return result['balanced_accuracy'], -abs(percent - 50), percent

    return max(range(5, 100, 5), key=rank) / 100


def evaluate(rows):
    train = [row for row in rows if row[1] < CUTOFF]
    threshold = select_threshold(train)
    test = [row for row in rows if row[1] >= CUTOFF]
    weights, means, scales, standardize = fit(train)
    scores = [probability(weights, standardize(row[2])) for row in test]
    truth = [row[-1] for row in test]
    predicted = [int(p >= .5) for p in scores]
    result = {'source': 'https://doi.org/10.24432/C5KW4N', 'sha256': SHA,
            'features': ['temperature_c', 'humidity_pct', 'wind_kmh', 'rain_mm'],
            'means': means, 'scales': scales, 'weights_with_intercept': weights,
            'train': len(train), 'test': len(test), 'positives': sum(truth),
            'august_threshold': threshold,
            'august_selected': metrics(truth, [int(p >= threshold) for p in scores]),
            'logistic': metrics(truth, predicted), 'persistence': metrics(truth, [row[3] for row in test]),
            'cases': [{'region': row[0], 'day': row[1].isoformat(), 'previous_weather': row[2],
                       'previous_label': row[3], 'observed': row[-1], 'predicted': y, 'score': round(p, 4)}
                      for row, p, y in zip(test, scores, predicted)]}
    return result


def main():
    with zipfile.ZipFile(io.BytesIO(fetch_bytes(URL))) as archive:
        raw = archive.read('Algerian_forest_fires_dataset_UPDATE.csv')
    if hashlib.sha256(raw).hexdigest() != SHA:
        raise ValueError('UCI data changed; review before rerunning')
    rows = list(examples(raw))
    report = evaluate(rows)
    # Restrict both partitions to previously negative days to study transitions.
    report['transitions'] = evaluate([row for row in rows if row[3] == 0])
    REPORT.write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
    for subset in (report, report['transitions']):
        print({k: subset[k] for k in ('train', 'test', 'positives', 'logistic', 'august_threshold', 'august_selected', 'persistence')})


if __name__ == '__main__':
    main()
