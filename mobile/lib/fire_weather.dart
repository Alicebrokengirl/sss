import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import 'monitoring_widgets.dart';
import 'language.dart';
import 'scenario_data.dart' show Json;

final _number = NumberFormat('0.0', 'uk');
final _time = DateFormat('dd.MM · HH:mm');
const _deep = Color(0xff102e32);
const _hint = TextStyle(fontSize: 12, color: Color(0xff485f64));

// Fixed colour anchors, not official warning thresholds.
Color _shade(num value) => Color.lerp(
  const Color(0xff106e72),
  const Color(0xffb63416),
  (value / 40).clamp(0, 1).toDouble(),
)!;

class WeatherPoint {
  WeatherPoint(Json json)
    : name = json['name'] as String,
      location = LatLng(
        (json['latitude'] as num).toDouble(),
        (json['longitude'] as num).toDouble(),
      ),
      series = (json['series'] as List).cast<Json>();
  final String name;
  final LatLng location;
  final List<Json> series;
  num score(int h) => series[h]['index'] as num;
  late final int peak = List.generate(
    series.length,
    (i) => i,
  ).reduce((a, b) => score(a) >= score(b) ? a : b);
}

class WeatherForecast {
  WeatherForecast(Json json)
    : times = (json['times'] as List)
          .cast<int>()
          .map((s) => DateTime.fromMillisecondsSinceEpoch(s * 1000))
          .toList(),
      points = (json['points'] as List)
          .cast<Json>()
          .map(WeatherPoint.new)
          .toList(),
      total = json['total'] as int,
      fetched = DateTime.parse(json['fetched_at'] as String) {
    if (times.length != 25 ||
        points.isEmpty ||
        points.any((p) => p.series.length != times.length)) {
      throw const FormatException('Incomplete weather forecast');
    }
    selected = ranked.first;
  }
  final List<DateTime> times;
  final List<WeatherPoint> points;
  final DateTime fetched;
  final int total;
  int hour = 0;
  late WeatherPoint selected;
  List<WeatherPoint> get ranked =>
      [...points]..sort((a, b) => b.score(hour).compareTo(a.score(hour)));
}

class WeatherMarkers extends StatelessWidget {
  const WeatherMarkers(this.forecast, this.onSelect, {super.key});
  final WeatherForecast forecast;
  final ValueChanged<WeatherPoint> onSelect;
  @override
  Widget build(BuildContext context) {
    final zoom = MapCamera.of(context).zoom;
    final width = zoom < 5.5
        ? 24.0
        : zoom < 6.5
        ? 32.0
        : 42.0;
    return MarkerLayer(
      markers: [
        for (final point in [
          ...forecast.points.where((p) => p != forecast.selected),
          forecast.selected,
        ])
          Marker(
            point: point.location,
            width: point == forecast.selected && width < 32 ? 32 : width,
            height: point == forecast.selected && width < 32 ? 32 : width,
            child: Builder(
              builder: (context) {
                final value = point.score(forecast.hour);
                final active = point == forecast.selected;
                return Tooltip(
                  message:
                      '${context.place(point.name)} · FFWI ${context.english ? value.toStringAsFixed(1) : _number.format(value)}',
                  child: Material(
                    shape: CircleBorder(
                      side: BorderSide(
                        color: active ? const Color(0xffffcc70) : Colors.white,
                        width: active ? 3 : 1.5,
                      ),
                    ),
                    elevation: active ? 6 : 2,
                    color: _shade(value),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => onSelect(point),
                      child: Center(
                        child: FittedBox(
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Text(
                              width < 32 && !active
                                  ? value.round().toString()
                                  : context.english
                                  ? value.toStringAsFixed(1)
                                  : _number.format(value),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class WeatherPanel extends StatelessWidget {
  const WeatherPanel({
    super.key,
    required this.forecast,
    required this.controller,
    required this.failed,
    required this.close,
    required this.retry,
    required this.onHour,
    required this.onSelect,
    required this.source,
  });
  final WeatherForecast? forecast;
  final ScrollController? controller;
  final bool failed;
  final VoidCallback close, retry, source;
  final ValueChanged<int> onHour;
  final ValueChanged<WeatherPoint> onSelect;

  @override
  Widget build(BuildContext context) {
    final f = forecast;
    return ListView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (MediaQuery.sizeOf(context).width < 950)
          Center(
            child: Container(width: 42, height: 4, color: MonitorColors.border),
          ),
        Row(
          children: [
            Expanded(
              child: Text(
                context.tr('Пожежна погода', 'Fire weather'),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 21,
                ),
              ),
            ),
            IconButton(
              onPressed: close,
              tooltip: context.tr('До спостережень', 'Back to observations'),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        if (failed) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              context.tr(
                'Прогноз недоступний. Перевірте з’єднання й повторіть через 30 с.',
                'Forecast unavailable. Check your connection and retry in 30 seconds.',
              ),
            ),
          ),
          OutlinedButton(
            onPressed: retry,
            child: Text(context.tr('Повторити запит', 'Retry')),
          ),
        ] else if (f == null)
          LinearProgressIndicator(
            semanticsLabel: context.tr(
              'Отримуємо погодні дані…',
              'Loading weather…',
            ),
          )
        else ...[
          Text(
            '${_time.format(f.times[f.hour])} · ${context.tr('місцевий час пристрою', 'device local time')}',
            style: _hint,
          ),
          Semantics(
            label: context.tr('Година прогнозу', 'Forecast hour'),
            child: Slider(
              value: f.hour.toDouble(),
              min: 0,
              max: 24,
              divisions: 24,
              label: _time.format(f.times[f.hour]),
              semanticFormatterCallback: (v) =>
                  _time.format(f.times[v.round()]),
              onChanged: (v) => onHour(v.round()),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final hour in [0, 6, 12, 18, 24])
                Flexible(
                  child: TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: f.hour == hour
                          ? const Color(0xffdceee9)
                          : null,
                    ),
                    onPressed: () => onHour(hour),
                    child: Text(
                      hour == 0 ? context.tr('0 год', '0 h') : '+$hour',
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          _pointCard(context, f),
          const SizedBox(height: 14),
          Text(
            context.tr(
              'Індекс Фосберга · 0–100',
              'Fosberg Fire Weather Index · 0–100',
            ),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          Text(
            context.tr(
              'Вищий бал означає сприятливішу погоду для поширення вогню. Це не ймовірність займання. Сніг, опади й стан рослинності не враховано.',
              'Higher values indicate conditions more favourable to fire spread. This is not an ignition probability. Snow, precipitation and vegetation condition are excluded.',
            ),
            style: _hint,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('0'),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  height: 7,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(5),
                    gradient: LinearGradient(colors: [_shade(0), _shade(40)]),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const Text('40+'),
            ],
          ),
          const Divider(height: 26),
          Text(
            '${context.tr('Точки за індексом', 'Sites by index')} · ${f.points.length}/${f.total}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          Text(
            'Open-Meteo · ${context.tr('отримано', 'retrieved')} ${localTime(f.fetched)}',
            style: _hint,
          ),
          TextButton.icon(
            onPressed: source,
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text(context.tr('Джерело прогнозу', 'Forecast source')),
          ),
          for (final p in f.ranked)
            ListTile(
              selected: p == f.selected,
              selectedTileColor: const Color(0xffe9f2ef),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              onTap: () => onSelect(p),
              dense: true,
              leading: Icon(
                Icons.circle,
                size: 13,
                color: _shade(p.score(f.hour)),
              ),
              title: Text(context.place(p.name)),
              trailing: Text(
                context.english
                    ? p.score(f.hour).toStringAsFixed(1)
                    : _number.format(p.score(f.hour)),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
        ],
      ],
    );
  }

  Widget _pointCard(BuildContext context, WeatherForecast f) {
    final format = context.english ? NumberFormat('0.0', 'en') : _number;
    final point = f.selected;
    final v = point.series[f.hour];
    final peak = point.score(point.peak);
    return Material(
      color: _deep,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: DefaultTextStyle(
          style: const TextStyle(color: Colors.white, fontSize: 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.place(point.name),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Text(
                    'FFWI  ${format.format(point.score(f.hour))}',
                    style: const TextStyle(
                      color: Color(0xffffcf8e),
                      fontWeight: FontWeight.bold,
                      fontSize: 17,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 6,
                children: [
                  Text('${format.format(v['temperature'])} °C'),
                  Text(
                    '${context.tr('Вологість', 'Humidity')} ${v['humidity']}%',
                  ),
                  Text(
                    '${format.format(v['wind'])} ${context.tr('м/с', 'm/s')}',
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 54,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < f.times.length; i++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 1),
                          child: Container(
                            height:
                                2 +
                                (peak == 0 ? 0 : point.score(i) / peak * 52),
                            decoration: BoxDecoration(
                              color: i == f.hour
                                  ? const Color(0xffffac6b)
                                  : const Color(0xff75bfba),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  padding: EdgeInsets.zero,
                ),
                onPressed: () => onHour(point.peak),
                child: Text(
                  '${context.tr('Максимум', 'Peak')} ${format.format(peak)} · ${_time.format(f.times[point.peak])} →',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
