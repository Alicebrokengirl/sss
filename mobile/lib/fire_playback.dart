import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import 'spread_data.dart';
import 'spread_layers.dart';
import 'environment_layers.dart';
import 'language.dart';

const _ink = Color(0xff102e32);
const _teal = Color(0xff08695d);
const _fire = Color(0xffbb351b);
const _ember = Color(0xffff7545);
const _small = TextStyle(fontSize: 12, color: Color(0xff496066));
const _digits = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
final _decimal = NumberFormat('0.00', 'uk');
String _clock(num t) =>
    '${(t ~/ 60).toString().padLeft(2, '0')}:${(t.floor() % 60).toString().padLeft(2, '0')}';

class FirePlayback extends ChangeNotifier {
  Timer? _timer;
  double seconds = 0;
  int speed = 120;
  int horizon = 0;
  bool smoke = false;
  void toggleSmoke() {
    smoke = !smoke;
    notifyListeners();
  }

  bool get playing => _timer != null;
  void reset(int duration, {bool autoplay = false}) {
    smoke = false;
    horizon = duration;
    seek(0);
    if (autoplay && duration > 0) toggle();
  }

  void seek(double t) {
    _timer?.cancel();
    _timer = null;
    seconds = t.clamp(0, horizon).toDouble();
    notifyListeners();
  }

  void toggle() {
    if (playing) return seek(seconds);
    if (seconds >= horizon) seconds = 0;
    final watch = Stopwatch()..start();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      seconds += watch.elapsedMilliseconds * speed / 1000;
      watch.reset();
      if (seconds >= horizon) return seek(horizon.toDouble());
      notifyListeners();
    });
    notifyListeners();
  }

  void cycleSpeed() {
    speed = switch (speed) {
      60 => 120,
      120 => 300,
      _ => 60,
    };
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class FireProgressLayer extends StatelessWidget {
  const FireProgressLayer(
    this.data,
    this.player, {
    super.key,
    this.compact = false,
    required this.plan,
  });
  final EvacuationPlan? plan;
  final SpreadAssessment data;
  final FirePlayback player;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final t = player.seconds;
        final bus = plan?.positionAt(t);
        return Stack(
          fit: StackFit.expand,
          children: [
            if (player.smoke) SmokeLayer(data, t),
            PolygonLayer(
              polygons: [
                for (final cell in data.cells.takeWhile(
                  (c) => c.seconds <= t + 1800,
                ))
                  Polygon(
                    points: cell.corners,
                    borderStrokeWidth: 0,
                    color: cell.seconds > t
                        ? const Color(0x64ffac36)
                        : t - cell.seconds < 600
                        ? const Color(0xe9ef471e)
                        : const Color(0xb8852422),
                  ),
              ],
            ),
            PolylineLayer(
              polylines: [
                for (final road in data.targets.where(
                  (r) => r.points.length > 1 && r.threat != null,
                ))
                  Polyline(
                    points: road.points,
                    strokeWidth: compact ? 2 : 4,
                    color: road.threat! <= t ? _fire : const Color(0xffab640d),
                    pattern: StrokePattern.dashed(segments: const [6, 4]),
                  ),
              ],
            ),
            if (bus != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: bus,
                    width: compact ? 21 : 36,
                    height: compact ? 21 : 36,
                    child: Tooltip(
                      message: context.tr('Автобус у моделі', 'Simulated bus'),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: _ink,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                        child: Icon(
                          Icons.directions_bus,
                          size: compact ? 13 : 20,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class FireTimeline extends StatelessWidget {
  const FireTimeline(this.player, this.data, this.plan, {super.key});
  final SpreadAssessment data;
  final EvacuationPlan? plan;
  final FirePlayback player;
  @override
  Widget build(BuildContext context) => Material(
    color: _ink,
    borderRadius: BorderRadius.circular(18),
    elevation: 5,
    child: ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final t = player.seconds;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 5, 10, 0),
                child: DefaultTextStyle(
                  style: _digits.copyWith(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                  child: Wrap(
                    spacing: 16,
                    runSpacing: 4,
                    alignment: WrapAlignment.center,
                    children: [
                      Text(
                        data.training
                            ? '${context.place(data.site.name)} · ${context.tr('сценарій', 'simulation')}'
                            : context.tr('Сценарій', 'Simulation'),
                        style: const TextStyle(color: Color(0xffffaa81)),
                      ),
                      Text(
                        context.tr(
                          '${_decimal.format(data.hectaresAt(t))} га',
                          '${data.hectaresAt(t).toStringAsFixed(2)} ha',
                        ),
                      ),
                      if (plan != null)
                        Text(
                          '${context.tr('Прибули', 'Arrived')} ${plan!.deliveredAt(t)}/${data.evacuation!.total}',
                        ),
                      if (MediaQuery.sizeOf(context).width > 1000 &&
                          plan != null)
                        Text(context.place(plan!.pickup.name)),
                      if (player.smoke)
                        Text(
                          context.tr(
                            'Дим · схема переносу',
                            'Smoke · drift sketch',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  IconButton.filled(
                    style: IconButton.styleFrom(
                      backgroundColor: _ember,
                      foregroundColor: _ink,
                    ),
                    onPressed: player.toggle,
                    tooltip: player.playing
                        ? context.tr('Пауза', 'Pause')
                        : t >= player.horizon
                        ? context.tr('Відтворити знову', 'Replay')
                        : context.tr('Відтворити', 'Play'),
                    icon: Icon(
                      player.playing
                          ? Icons.pause_rounded
                          : t >= player.horizon
                          ? Icons.replay
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _clock(t),
                    style: _digits.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Expanded(
                    child: Semantics(
                      label: context.tr('Час сценарію', 'Elapsed time'),
                      child: Slider(
                        value: t,
                        max: player.horizon.toDouble(),
                        activeColor: _ember,
                        inactiveColor: Colors.white24,
                        thumbColor: Colors.white,
                        semanticFormatterCallback: _clock,
                        onChanged: player.seek,
                      ),
                    ),
                  ),
                  if (MediaQuery.sizeOf(context).width >= 500)
                    Text(
                      _clock(player.horizon),
                      style: _digits.copyWith(color: Colors.white70),
                    ),
                  Tooltip(
                    message: context.tr('Змінити швидкість', 'Change speed'),
                    child: TextButton(
                      onPressed: player.cycleSpeed,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      child: Text('×${player.speed}'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
}

class FireStudio extends StatelessWidget {
  const FireStudio({
    super.key,
    required this.data,
    required this.player,
    required this.seed,
    required this.focus,
    required this.details,
    required this.tiles,
    required this.plan,
    required this.select,
    this.error,
  });
  final EvacuationPlan? plan;
  final ValueChanged<EvacuationPlan> select;
  final SpreadAssessment data;
  final FirePlayback player;
  final LatLng seed;
  final VoidCallback focus, details;
  final bool tiles;
  final String? error;

  Future<void> _copyReport(BuildContext context) async {
    final text = StringBuffer()
      ..writeln('THE LAST BUS | Maiaky, Ukraine | Simulation')
      ..writeln(
        'Synthetic ignition, weather and passenger groups. Not a live alert or travel guidance.',
      )
      ..writeln('Calculated: ${data.calculatedAt.toUtc().toIso8601String()}')
      ..writeln(
        'Origin: ${seed.latitude}, ${seed.longitude} | Grid: ${data.parameters['cell_m']} m',
      )
      ..writeln(
        'Wind: ${data.weather['wind_speed_m_per_s']} m/s toward ${data.weather['wind_toward_deg']} degrees',
      )
      ..writeln('Map: ${data.site.source}')
      ..writeln(
        data.terrain?['status'] == 'available'
            ? 'Experimental slope correction: ${data.terrain!['source']} | range ${data.terrain!['min_m']} to ${data.terrain!['max_m']} m | flat baseline ${data.terrain!['flat_ha']} ha'
            : 'Flat terrain assumed',
      )
      ..writeln('\nElapsed minutes\tArea reached within grid (ha)');
    for (var t = 0; t <= data.horizon; t += 900) {
      text.writeln('${t ~/ 60}\t${data.hectaresAt(t).toStringAsFixed(2)}');
    }
    if (data.reachesBoundary) {
      text.writeln(
        'Spread reaches the grid boundary. Area outside the grid is unknown.',
      );
    }
    text.writeln('\nObject\tModelled exposure (mm:ss)');
    for (final r in data.targets.where((r) => r.threat != null)) {
      text.writeln('${englishPlace(r.name)}\t${_clock(r.threat!)}');
    }
    text.writeln('\nPickup\tPeople delivered\tLast arrival (mm:ss)');
    for (final p in data.evacuation?.plans ?? <EvacuationPlan>[]) {
      text.writeln(
        '${englishPlace(p.pickup.name)}\t${p.delivered}/${data.evacuation!.total}\t${p.lastArrival == null ? '—' : _clock(p.lastArrival!)}',
      );
    }
    try {
      await Clipboard.setData(ClipboardData(text: text.toString()));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tr('Англомовний звіт скопійовано', 'Report copied'),
            ),
          ),
        );
      }
    } catch (_) {
      if (context.mounted) {
        showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              context.tr(
                'Виділіть і скопіюйте звіт',
                'Select and copy the report',
              ),
            ),
            content: SingleChildScrollView(
              child: SelectableText(text.toString()),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.tr('Закрити', 'Close')),
              ),
            ],
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final weather = data.weather;
    final wind = weather['wind_toward_deg'] as num?;
    final plan = this.plan;
    final threats = data.targets.where((r) => r.threat != null).toList();
    final total = data.hectaresAt(data.horizon);
    final compact = MediaQuery.sizeOf(context).width < 950;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.local_fire_department, color: _fire),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.place(data.site.name),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    letterSpacing: -.5,
                  ),
                ),
              ),
              Text(
                context.tr('СЦЕНАРІЙ', 'SIMULATION'),
                style: const TextStyle(
                  color: _fire,
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
          Text(
            context.tr(
              'Умовний осередок · не сигнал FIRMS',
              'Simulated ignition · separate from FIRMS',
            ),
            style: _small,
          ),
          if (error != null)
            Semantics(
              liveRegion: true,
              child: Text(error!, style: const TextStyle(color: _fire)),
            ),
          const SizedBox(height: 12),
          if (compact)
            FilledButton.icon(
              onPressed: focus,
              icon: const Icon(Icons.center_focus_strong),
              label: Text(context.tr('Показати на карті', 'Show on map')),
            ),
          if (!compact) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                height: 190,
                child: IgnorePointer(
                  child: FlutterMap(
                    options: MapOptions(
                      initialCameraFit: CameraFit.bounds(
                        bounds: LatLngBounds.fromPoints(data.site.frame),
                        padding: const EdgeInsets.all(12),
                      ),
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.none,
                      ),
                    ),
                    children: [
                      if (tiles)
                        TileLayer(
                          urlTemplate: const String.fromEnvironment(
                            'MAP_TILE_URL',
                            defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                          ),
                          userAgentPackageName: 'org.lastbus.firemonitor',
                        ),
                      ...spreadLayers(
                        result: data,
                        evacuation: plan,
                        training: true,
                        playback: true,
                        miniature: true,
                      ),
                      FireProgressLayer(
                        data,
                        player,
                        compact: true,
                        plan: plan,
                      ),
                      MarkerLayer(
                        markers: [
                          Marker(
                            point: seed,
                            width: 20,
                            height: 20,
                            child: const Icon(
                              Icons.local_fire_department,
                              color: _fire,
                              size: 19,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: focus,
              icon: const Icon(Icons.center_focus_strong, size: 19),
              label: Text(context.tr('Показати на карті', 'Show on map')),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              _Key(const Color(0xff852422), context.tr('Пройдено', 'Reached')),
              _Key(
                const Color(0xffef471e),
                context.tr('Останні 10 хв', 'Last 10 min'),
              ),
              _Key(const Color(0xffeea025), context.tr('+30 хв', '+30 min')),
            ],
          ),
          const SizedBox(height: 14),
          ListenableBuilder(
            listenable: player,
            builder: (context, _) {
              final t = player.seconds;
              final area = data.hectaresAt(t);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    context.tr(
                      'Площа в межах моделі',
                      'Area reached within the grid',
                    ),
                    style: _small,
                  ),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        context.tr(
                          '${_decimal.format(area)} га',
                          '${area.toStringAsFixed(2)} ha',
                        ),
                        key: const ValueKey('area-current'),
                        style: _digits.copyWith(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: _fire,
                        ),
                      ),
                      Text(
                        context.tr(
                          'до ${_decimal.format(total)} га за ${data.horizon ~/ 60} хв',
                          '${total.toStringAsFixed(2)} ha by ${data.horizon ~/ 60} min',
                        ),
                        style: _small,
                      ),
                    ],
                  ),
                  SizedBox(
                    height: 50,
                    child: CustomPaint(painter: _AreaPlot(data, t)),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (var m = 0; m <= data.horizon ~/ 60; m += 30)
                        Flexible(
                          child: TextButton(
                            onPressed: () => player.seek(m * 60.0),
                            child: Text('$m′'),
                          ),
                        ),
                    ],
                  ),
                  if (data.reachesBoundary)
                    Text(
                      context.tr(
                        'До кінця сценарію вогонь досягає межі сітки. Площа поза нею невідома.',
                        'Fire reaches the grid boundary. Area outside the grid is unknown.',
                      ),
                      style: _small,
                    ),
                  const Divider(height: 26),
                  Wrap(
                    spacing: 14,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (wind != null)
                        Transform.rotate(
                          angle: wind * math.pi / 180,
                          child: Icon(
                            Icons.north,
                            color: _teal,
                            size: 19,
                            semanticLabel: context.tr(
                              'Вітер у напрямку $wind°',
                              'Wind toward $wind°',
                            ),
                          ),
                        ),
                      if (weather['wind_speed_m_per_s'] != null)
                        Text(
                          '${weather['wind_speed_m_per_s']} ${context.tr('м/с', 'm/s')}',
                        ),
                      if (weather['temperature_c'] != null)
                        Text('${weather['temperature_c']} °C'),
                      if (weather['relative_humidity_pct'] != null)
                        Text(
                          '${context.tr('Вологість', 'Humidity')} ${weather['relative_humidity_pct']}%',
                        ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: player.smoke,
                    onChanged: (_) => player.toggleSmoke(),
                    title: Text(context.tr('Перенесення диму', 'Smoke drift')),
                    subtitle: Text(
                      context.tr(
                        'Умовний слід за вітром за останні 15 хв. Концентрацію не визначено.',
                        'Illustrative wind drift over the past 15 min. Concentration is unknown.',
                      ),
                      style: _small,
                    ),
                  ),
                  TerrainSummary(data),
                  const SizedBox(height: 16),
                  Text(
                    context.tr(
                      'Час загрози від початку',
                      'Modelled exposure · mm:ss',
                    ),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  if (threats.isEmpty)
                    Text(
                      context.tr(
                        'У межах прогнозу немає перетинів.',
                        'No intersections in this time window.',
                      ),
                      style: _small,
                    ),
                  for (final target in threats.take(4))
                    TextButton(
                      onPressed: () => player.seek(target.threat!.toDouble()),
                      child: Row(
                        children: [
                          Icon(
                            target.threat! <= t
                                ? Icons.warning_amber_rounded
                                : Icons.schedule,
                            size: 17,
                            color: target.threat! <= t ? _fire : _teal,
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: Text(context.place(target.name))),
                          Text(_clock(target.threat!), style: _digits),
                        ],
                      ),
                    ),
                  if (plan != null) ...[
                    const Divider(height: 24),
                    Text(
                      context.tr('Порівняння зупинок', 'Compare pickup points'),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      context.tr(
                        'Оберіть місце посадки. Карта покаже інший маршрут на тій самій хвилині.',
                        'Select a stop to compare routes at the same point in time.',
                      ),
                      style: _small,
                    ),
                    const SizedBox(height: 8),
                    for (final option in data.evacuation!.plans)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Material(
                          color: option.id == plan.id
                              ? const Color(0xffe4f4ef)
                              : const Color(0xfff3f6f7),
                          borderRadius: BorderRadius.circular(12),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            selected: option.id == plan.id,
                            selectedColor: _teal,
                            onTap: () => select(option),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            leading: Icon(
                              option.id == plan.id
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                            ),
                            title: Text(
                              context.place(option.pickup.name),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              option.lastArrival == null
                                  ? context.tr('Рейсів немає', 'No trips')
                                  : '${context.tr('Останнє прибуття', 'Last arrival')} ${_clock(option.lastArrival!)}',
                              style: _small,
                            ),
                            trailing: Text(
                              '${option.delivered}/${data.evacuation!.total}',
                              style: _digits.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 6),
                    Text(
                      context.tr(
                        'Прибули: ${plan.deliveredAt(t)} із ${data.evacuation!.total} осіб',
                        'Arrived: ${plan.deliveredAt(t)} of ${data.evacuation!.total} people',
                      ),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: _teal,
                      ),
                    ),
                    Text(
                      '${context.place(plan.pickup.name)} · ${context.tr('рейсів у моделі', 'simulated trips')}: ${plan.trips.length}',
                      style: _small,
                    ),
                    for (final trip in plan.trips)
                      TextButton(
                        onPressed: () => player.seek(trip.arrival.toDouble()),
                        child: Text(
                          '${_clock(trip.departure)} → ${_clock(trip.arrival)}   ·   ${trip.people} ${context.tr('осіб', 'people')}',
                        ),
                      ),
                  ] else
                    Text(
                      context.tr(
                        'Модель не знайшла доступного рейсу.',
                        'No feasible trip found.',
                      ),
                    ),
                ],
              );
            },
          ),
          OutlinedButton(
            onPressed: details,
            child: Text(context.tr('Деталі сценарію', 'Scenario details')),
          ),
          TextButton.icon(
            onPressed: () => _copyReport(context),
            icon: const Icon(Icons.copy_all_outlined),
            label: Text(
              context.tr('Скопіювати звіт англійською', 'Copy English report'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key(this.color, this.label);
  final Color color;
  final String label;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
      const SizedBox(width: 4),
      Text(label, style: _small),
    ],
  );
}

class _AreaPlot extends CustomPainter {
  _AreaPlot(this.data, this.t);
  final SpreadAssessment data;
  final double t;
  @override
  void paint(Canvas canvas, Size size) {
    final total = data.hectaresAt(data.horizon);
    if (total <= 0) return;
    final path = Path()..moveTo(0, size.height);
    var area = 0.0;
    for (final cell in data.cells) {
      area += cell.squareMeters / 10000;
      path.lineTo(
        size.width * cell.seconds / data.horizon,
        size.height * (1 - area / total),
      );
    }
    path.lineTo(size.width, 0);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = _fire,
    );
    path
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0x20f05627));
    final x = size.width * t / data.horizon;
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, x, size.height));
    canvas.drawPath(path, Paint()..color = _ember);
    canvas.restore();
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = _ink
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_AreaPlot old) => data != old.data || t != old.t;
}
