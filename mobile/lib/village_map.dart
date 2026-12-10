import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'design_system.dart';
import 'scenario_data.dart';
import 'simulation.dart';

const routeColor = AppColors.forest;
const closedColor = Color(0xffa1372d);
const fireColor = Color(0xffb85b21);

class VillageMap extends StatefulWidget {
  const VillageMap({
    super.key,
    required this.village,
    required this.result,
    required this.plan,
  });

  final Village village;
  final ScenarioResult result;
  final Plan? plan;

  @override
  State<VillageMap> createState() => _VillageMapState();
}

class _VillageMapState extends State<VillageMap>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _view = TransformationController();
  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double _time = 0;
  int _speed = 60;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = createTicker((elapsed) {
      final delta =
          (elapsed - _lastTick).inMicroseconds / Duration.microsecondsPerSecond;
      _lastTick = elapsed;
      setState(() {
        _time = math.min(
          widget.result.horizon.toDouble(),
          _time + delta * _speed,
        );
        if (_time >= widget.result.horizon) _ticker.stop();
      });
    });
  }

  void _seek(double value) {
    setState(() {
      _ticker.stop();
      _time = value.clamp(0, widget.result.horizon.toDouble());
    });
  }

  void _togglePlayback() {
    setState(() {
      if (_ticker.isActive) {
        _ticker.stop();
      } else {
        if (_time >= widget.result.horizon) _time = 0;
        _lastTick = Duration.zero;
        _ticker.start();
      }
    });
  }

  void _zoom(double factor) {
    final scale = (_view.value.getMaxScaleOnAxis() * factor).clamp(1.0, 3.0);
    _view.value = Matrix4.diagonal3Values(scale, scale, 1);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _ticker.isActive) {
      setState(() => _ticker.stop());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  void didUpdateWidget(VillageMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result != widget.result || oldWidget.plan != widget.plan) {
      _ticker.stop();
      _time = 0;
      if (oldWidget.village != widget.village) _view.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final village = widget.village;
    final result = widget.result;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final bus = busAt(village, widget.plan, _time);
    final events = simulationEvents(village, result, widget.plan);
    final next = events.where((event) => event.time > _time).firstOrNull;
    final previous = events.where((event) => event.time < _time).lastOrNull;
    final currentEventTime = events
        .where((event) => event.time <= _time)
        .lastOrNull
        ?.time;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: AspectRatio(
            aspectRatio: village.width / village.height,
            child: InteractiveViewer(
              transformationController: _view,
              maxScale: 3,
              child: RepaintBoundary(
                child: Semantics(
                  label:
                      'Карта поширення пожежі та рейсів. Час ${modelTime(_time.floor())}. '
                      '${bus?.label ?? 'Немає запланованих рейсів'}.',
                  child: CustomPaint(
                    painter: _MapPainter(village, result, widget.plan, _time),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            const _LegendItem(Icons.route, routeColor, 'Маршрут автобуса'),
            const _LegendItem(Icons.block, closedColor, 'Дорога закрита'),
            if (village.contextRoads.isEmpty)
              const _LegendItem(Icons.more_horiz, Color(0xff6b736d), 'Пішки'),
            if (result.fire != null)
              const _LegendItem(Icons.grid_on, fireColor, 'Модель пожежі'),
            if (result.observations?.hotspots.isNotEmpty ?? false)
              const _LegendItem(
                Icons.satellite_alt,
                Color(0xff783c86),
                'Термоточка FIRMS',
              ),
          ],
        ),
        const SizedBox(height: 14),
        Text('Час після оповіщення · ${modelTime(_time.floor())}'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              key: const ValueKey('simulation-play'),
              onPressed: result.horizon <= 0
                  ? null
                  : reducedMotion
                  ? (next == null ? null : () => _seek(next.time.toDouble()))
                  : _togglePlayback,
              icon: Icon(_ticker.isActive ? Icons.pause : Icons.play_arrow),
              label: Text(
                reducedMotion
                    ? 'Наступний крок'
                    : _ticker.isActive
                    ? 'Пауза'
                    : 'Запустити симуляцію',
              ),
            ),
            IconButton(
              onPressed: () => _seek(0),
              tooltip: 'На початок',
              icon: const Icon(Icons.replay),
            ),
            for (final speed in [60, 120, 300])
              ChoiceChip(
                label: Text('×$speed'),
                selected: _speed == speed,
                onSelected: (_) => setState(() => _speed = speed),
              ),
            IconButton(
              onPressed: () => _zoom(1.4),
              tooltip: 'Збільшити карту',
              icon: const Icon(Icons.zoom_in),
            ),
            IconButton(
              onPressed: () => _zoom(1 / 1.4),
              tooltip: 'Зменшити карту',
              icon: const Icon(Icons.zoom_out),
            ),
            IconButton(
              onPressed: () => _view.value = Matrix4.identity(),
              tooltip: 'Скинути масштаб',
              icon: const Icon(Icons.fit_screen_outlined),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          bus?.label ??
              'Немає запланованих рейсів. Можна перевірити розвиток загрози.',
        ),
        if (bus != null)
          Text(
            'У пункті прийому: ${bus.delivered} із ${widget.plan!.total} · '
            'У дорозі: ${bus.onboard}',
            key: const ValueKey('simulation-delivered'),
          ),
        Slider(
          value: _time,
          max: result.horizon.toDouble(),
          divisions: result.horizon > 0 ? result.horizon : null,
          label: modelTime(_time.round()),
          semanticFormatterCallback: (value) =>
              '${value.round() ~/ 60} хв після оповіщення',
          onChanged: result.horizon > 0 ? _seek : null,
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: previous == null
                  ? null
                  : () => _seek(previous.time.toDouble()),
              icon: const Icon(Icons.skip_previous),
              label: const Text('Попередня подія'),
            ),
            TextButton.icon(
              onPressed: next == null
                  ? null
                  : () => _seek(next.time.toDouble()),
              icon: const Icon(Icons.skip_next),
              label: const Text('Наступна подія'),
            ),
          ],
        ),
        if (next != null)
          Text('Далі · ${modelTime(next.time)} · ${next.label}'),
        const SizedBox(height: 8),
        const Text(
          'Відтворення розрахованого сценарію. Рух між вузлами рівномірний; '
          'анімація не є незалежною перевіркою точності моделі.',
        ),
        if (events.isNotEmpty)
          ExpansionTile(
            key: PageStorageKey('events-${result.scenario.id}'),
            title: const Text('Події сценарію'),
            tilePadding: EdgeInsets.zero,
            children: [
              for (final event in events)
                ListTile(
                  selected: event.time == currentEventTime,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    event.isThreat
                        ? Icons.block
                        : Icons.directions_bus_outlined,
                  ),
                  title: Text('${modelTime(event.time)} · ${event.label}'),
                  onTap: () => _seek(event.time.toDouble()),
                ),
            ],
          ),
        ExpansionTile(
          key: PageStorageKey('closures-${result.scenario.id}'),
          tilePadding: EdgeInsets.zero,
          title: const Text('Час перекриття доріг і зупинок'),
          children: [
            if (result.roadClosures.isEmpty && result.stopClosures.isEmpty)
              const ListTile(
                title: Text('У цьому сценарії перекриття не задано.'),
              ),
            for (final road in village.roads)
              if (result.roadClosures[road.id] case final int close)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.block, color: closedColor),
                  title: Text(village.roadName(road)),
                  trailing: Text(modelTime(close)),
                ),
            for (final node in village.nodes.values)
              if (node.kind == 'stop' && result.stopClosures[node.id] != null)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.location_off, color: closedColor),
                  title: Text(node.name),
                  trailing: Text(modelTime(result.stopClosures[node.id])),
                ),
          ],
        ),
      ],
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem(this.icon, this.color, this.label);

  final IconData icon;
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, color: color, size: 16),
      const SizedBox(width: 4),
      Flexible(
        child: Text(label, style: Theme.of(context).textTheme.labelMedium),
      ),
    ],
  );
}

class _MapPainter extends CustomPainter {
  const _MapPainter(this.map, this.result, this.plan, this.time);

  final Village map;
  final ScenarioResult result;
  final Plan? plan;
  final double time;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / map.width;
    Offset toOffset(Point point) => Offset(point.x * scale, point.y * scale);
    Offset at(String id) => toOffset(map.nodes[id]!.point);

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawColor(const Color(0xfff2f0e4), BlendMode.src);
    for (final ring in map.forestPolygons) {
      final forest = Path()..addPolygon(ring.map(toOffset).toList(), true);
      canvas.drawPath(forest, Paint()..color = const Color(0xffd2ddc6));
    }
    if (map.forest.isNotEmpty) {
      final forest = Path()
        ..addPolygon(map.forest.map(toOffset).toList(), true);
      canvas.drawPath(forest, Paint()..color = const Color(0xffd2ddc6));
      _mapLabel(
        canvas,
        size,
        'ЛІС',
        Offset(size.width * .12, size.height * .16),
        const Color(0xff42634c),
      );
    }
    final backgroundRoad = Paint()
      ..color = const Color(0xffc4c1ae)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    for (final line in map.contextRoads) {
      canvas.drawPath(
        Path()..addPolygon(line.map(toOffset).toList(), false),
        backgroundRoad,
      );
    }
    if (result.fire case final FireLayer fire) {
      final cell = fire.cell * scale;
      final fill = Paint()..color = fireColor.withValues(alpha: .34);
      for (var row = 0; row < fire.arrivals.length; row++) {
        for (var col = 0; col < fire.arrivals[row].length; col++) {
          final arrival = fire.arrivals[row][col];
          if (arrival != null && arrival <= time) {
            canvas.drawRect(
              Rect.fromLTWH(col * cell, row * cell, cell, cell),
              fill,
            );
          }
        }
      }
    }

    final walkway = Paint();
    for (final ends
        in map.contextRoads.isEmpty ? map.walkways : const <List<String>>[]) {
      final start = at(ends.first);
      final end = at(ends.last);
      final length = (end - start).distance;
      final key = (ends.toList()..sort()).join(':');
      final close = result.walkwayClosures[key];
      walkway.color = close != null && time >= close
          ? closedColor
          : const Color(0xff727d72);
      for (var d = 0.0; d < length; d += 6) {
        canvas.drawCircle(start + (end - start) * (d / length), 1, walkway);
      }
    }
    final selected =
        plan?.trips.expand((trip) => trip.roads).toSet() ?? <String>{};
    for (final road in map.roads) {
      final close = result.roadClosures[road.id];
      final blocked = close != null && time >= close;
      final start = at(road.ends.first);
      final end = at(road.ends.last);
      final featured = selected.contains(road.id);
      final color = blocked
          ? closedColor
          : featured
          ? routeColor
          : const Color(0xff78817b);
      final geometry = road.geometry.isEmpty
          ? [start, end]
          : road.geometry.map(toOffset).toList();
      canvas.drawPath(
        Path()..addPolygon(geometry, false),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = featured ? 4 : 2,
      );
      if (blocked && geometry.length >= 2) {
        final middle = (geometry.length - 1) ~/ 2;
        final center = Offset.lerp(geometry[middle], geometry[middle + 1], .5)!;
        canvas.drawCircle(center, 7, Paint()..color = closedColor);
        final cross = Paint()
          ..color = Colors.white
          ..strokeWidth = 1.5;
        canvas.drawLine(
          center - const Offset(3, 3),
          center + const Offset(3, 3),
          cross,
        );
        canvas.drawLine(
          center - const Offset(3, -3),
          center + const Offset(3, -3),
          cross,
        );
      }
    }

    final labelBounds = <Rect>[
      for (final node in map.nodes.values.where((node) => node.kind != 'gate'))
        Rect.fromCircle(center: toOffset(node.point), radius: 7),
    ];
    for (final node in map.nodes.values) {
      final point = toOffset(node.point);
      final active = node.id == plan?.stop;
      final close = result.stopClosures[node.id];
      final color = close != null && time >= close
          ? closedColor
          : switch (node.kind) {
              'stop' || 'refuge' => routeColor,
              'district' => const Color(0xff515969),
              _ => const Color(0xff6a746c),
            };
      final radius = active
          ? 6.0
          : node.kind == 'gate'
          ? 2.3
          : 4.0;
      canvas.drawCircle(point, radius + 1.5, Paint()..color = Colors.white);
      canvas.drawCircle(point, radius, Paint()..color = color);
      if (node.kind != 'gate') {
        _mapLabel(
          canvas,
          size,
          node.name,
          point.translate(0, node.kind == 'district' ? 8 : -19),
          color,
          occupied: labelBounds,
        );
      }
    }
    for (final point in result.observations?.hotspots ?? <ObservedHotspot>[]) {
      final location = toOffset(point.point);
      canvas.drawCircle(location, 7, Paint()..color = Colors.white);
      canvas.drawCircle(location, 5, Paint()..color = const Color(0xff783c86));
    }
    final conditions = result.threat?.conditions;
    if (conditions != null) {
      final ignition = toOffset(conditions.ignition);
      canvas.drawCircle(ignition, 9, Paint()..color = Colors.white);
      canvas.drawCircle(ignition, 6, Paint()..color = fireColor);
      _mapLabel(canvas, size, 'Осередок', ignition.translate(0, 12), fireColor);
      final angle = conditions.windToward * math.pi / 180;
      final direction = Offset(math.sin(angle), -math.cos(angle));
      final origin = Offset(size.width - 35, 38);
      final tip = origin + direction * 16;
      final windPaint = Paint()
        ..color = const Color(0xff515969)
        ..strokeWidth = 2;
      canvas.drawLine(origin - direction * 12, tip, windPaint);
      final side = Offset(-direction.dy, direction.dx);
      canvas.drawLine(tip, tip - direction * 6 + side * 4, windPaint);
      canvas.drawLine(tip, tip - direction * 6 - side * 4, windPaint);
      _mapLabel(
        canvas,
        size,
        'Вітер',
        Offset(size.width - 35, 62),
        const Color(0xff515969),
      );
    }
    final bus = busAt(map, plan, time);
    if (bus != null) {
      final center = toOffset(bus.position);
      canvas.drawCircle(center, 13, Paint()..color = Colors.white);
      canvas.drawCircle(center, 11, Paint()..color = routeColor);
      final icon = TextPainter(
        text: TextSpan(
          text: String.fromCharCode(Icons.directions_bus.codePoint),
          style: TextStyle(
            fontFamily: Icons.directions_bus.fontFamily,
            fontSize: 16,
            color: Colors.white,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      icon.paint(canvas, center - Offset(icon.width / 2, icon.height / 2));
      icon.dispose();
    }
    canvas.restore();
  }

  void _mapLabel(
    Canvas canvas,
    Size size,
    String text,
    Offset point,
    Color color, {
    List<Rect>? occupied,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: appFontFamily,
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 10.5,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width - 4);
    Offset bounded(Offset anchor) => Offset(
      (anchor.dx - painter.width / 2).clamp(
        2.0,
        size.width - painter.width - 2,
      ),
      anchor.dy.clamp(2.0, size.height - painter.height - 2),
    );
    var position = bounded(point);
    if (occupied != null) {
      for (final offset in const [
        Offset.zero,
        Offset(0, -18),
        Offset(0, 26),
        Offset(36, -18),
        Offset(-36, -18),
        Offset(0, -36),
        Offset(0, 44),
      ]) {
        final candidate = bounded(point + offset);
        final bounds = (candidate & painter.size).inflate(2);
        if (occupied.every((rectangle) => !rectangle.overlaps(bounds))) {
          position = candidate;
          break;
        }
      }
      occupied.add((position & painter.size).inflate(2));
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (position & painter.size).inflate(2),
        const Radius.circular(3),
      ),
      Paint()..color = const Color(0xfff8f7ef).withValues(alpha: .88),
    );
    painter.paint(canvas, position);
    painter.dispose();
  }

  @override
  bool shouldRepaint(_MapPainter oldDelegate) =>
      map != oldDelegate.map ||
      result != oldDelegate.result ||
      plan != oldDelegate.plan ||
      time != oldDelegate.time;
}
