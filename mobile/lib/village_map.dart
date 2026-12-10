import 'package:flutter/material.dart';

import 'scenario_data.dart';

const routeColor = Color(0xff145f59);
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

class _VillageMapState extends State<VillageMap> {
  final _view = TransformationController();
  double _time = 0;

  @override
  void didUpdateWidget(VillageMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result.scenario.id != widget.result.scenario.id) {
      _time = 0;
      _view.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final village = widget.village;
    final result = widget.result;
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
              child: CustomPaint(
                painter: _MapPainter(village, result, widget.plan, _time),
                child: const SizedBox.expand(),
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
          ],
        ),
        const SizedBox(height: 14),
        Text('Час після оповіщення · ${modelTime(_time.round())}'),
        Slider(
          value: _time,
          max: result.horizon.toDouble(),
          divisions: (result.horizon / 60).ceil(),
          label: modelTime(_time.round()),
          semanticFormatterCallback: (value) =>
              '${value.round() ~/ 60} хв після оповіщення',
          onChanged: (value) => setState(() => _time = value),
        ),
        ExpansionTile(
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

    final walkway = Paint()..color = const Color(0xff727d72);
    for (final ends
        in map.contextRoads.isEmpty ? map.walkways : const <List<String>>[]) {
      final start = at(ends.first);
      final end = at(ends.last);
      final length = (end - start).distance;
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
      if (blocked) {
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
        );
      }
    }
    canvas.restore();
  }

  void _mapLabel(
    Canvas canvas,
    Size size,
    String text,
    Offset point,
    Color color,
  ) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 10.5,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width - 4);
    final x = (point.dx - painter.width / 2).clamp(
      2.0,
      size.width - painter.width - 2,
    );
    final y = point.dy.clamp(2.0, size.height - painter.height - 2.0);
    final position = Offset(x.toDouble(), y.toDouble());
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
