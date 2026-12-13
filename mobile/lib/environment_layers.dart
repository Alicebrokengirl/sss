import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng, Distance;

import 'language.dart';
import 'spread_data.dart';

/// Illustrative passive tracer puffs from recently reached cells.
/// The radius is a display convention, not a concentration or exposure contour.
typedef SmokePuff = ({LatLng point, double radius, double intensity});

List<SmokePuff> smokePuffs(SpreadAssessment data, double elapsed) {
  if (data.cells.isEmpty || data.winds.isEmpty) return [];
  final periods = data.winds.takeWhile((p) => p['start_s'] <= elapsed).toList();
  if (periods.isEmpty ||
      periods.any(
        (p) => p['wind_speed_m_per_s'] == null || p['wind_toward_deg'] == null,
      )) {
    return [];
  }
  final wind = periods
      .map((p) => (p['wind_speed_m_per_s'] as num).toDouble())
      .reduce(math.max);
  final puffs = <SmokePuff>[];
  const distance = Distance();
  // Integrate in short time steps so faster winds still leave a continuous trail.
  final step = (60 / math.max(1, wind)).clamp(5, 30).floor();
  final recent = Queue<ArrivalCell>();
  var cursor = 0;
  double lat = 0, lon = 0;
  for (
    int release = math.max(0, ((elapsed - 900) / step).ceil() * step);
    release <= elapsed;
    release += step
  ) {
    final age = elapsed - release;
    while (cursor < data.cells.length &&
        data.cells[cursor].seconds <= release) {
      final cell = data.cells[cursor++];
      if (cell.seconds <= release - 600) continue;
      lat += (cell.corners.first.latitude + cell.corners[2].latitude) / 2;
      lon += (cell.corners.first.longitude + cell.corners[2].longitude) / 2;
      recent.add(cell);
    }
    while (recent.isNotEmpty && recent.first.seconds <= release - 600) {
      final cell = recent.removeFirst();
      lat -= (cell.corners.first.latitude + cell.corners[2].latitude) / 2;
      lon -= (cell.corners.first.longitude + cell.corners[2].longitude) / 2;
    }
    final count = recent.length;
    if (count == 0) continue;
    var center = LatLng(lat / count, lon / count);
    for (final (index, period) in periods.indexed) {
      final start = math.max(release, period['start_s'] as num);
      final stop = index + 1 < periods.length
          ? periods[index + 1]['start_s'] as num
          : elapsed;
      if (stop <= start) continue;
      center = distance.offset(
        center,
        (stop - start) * (period['wind_speed_m_per_s'] as num).toDouble(),
        (period['wind_toward_deg'] as num).toDouble(),
      );
    }
    final radius = 100 + 9 * math.sqrt(age);
    puffs.add((
      point: center,
      radius: radius,
      intensity: (1 - age / 900) * math.max(0.05, wind * step / radius * .72),
    ));
  }
  return puffs.reversed.toList();
}

class SmokeLayer extends StatelessWidget {
  const SmokeLayer(this.data, this.elapsed, {super.key});
  final SpreadAssessment data;
  final double elapsed;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(
      painter: _SmokePainter(MapCamera.of(context), smokePuffs(data, elapsed)),
    ),
  );
}

class _SmokePainter extends CustomPainter {
  _SmokePainter(this.camera, this.puffs);
  final MapCamera camera;
  final List<SmokePuff> puffs;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    const distance = Distance();
    for (final puff in puffs) {
      final center = camera.latLngToScreenOffset(puff.point);
      final radius =
          (camera.latLngToScreenOffset(
                    distance.offset(puff.point, puff.radius, 90),
                  ) -
                  center)
              .distance;
      if (radius < .5) continue;
      final rect = Rect.fromCircle(center: center, radius: radius);
      if (!rect.overlaps(Offset.zero & size)) continue;
      paint.shader = RadialGradient(
        colors: [
          const Color(0xff332456)
              .withValues(alpha: puff.intensity.clamp(0, .65)),
          const Color(0x00443759),
        ],
      ).createShader(rect);
      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(_SmokePainter old) =>
      camera != old.camera || puffs != old.puffs;
}

class TerrainSummary extends StatelessWidget {
  const TerrainSummary(this.data, {super.key});
  final SpreadAssessment data;
  @override
  Widget build(BuildContext context) {
    final dem = data.terrain;
    if (dem == null) return const SizedBox.shrink();
    if (dem['status'] != 'available') {
      return Text(
        context.tr(
          'Висоти недоступні · розрахунок без схилів',
          'Elevation unavailable · flat terrain assumed',
        ),
      );
    }
    final values = (dem['profile_m'] as List).cast<num>();
    final low = (dem['min_m'] as num).toDouble(),
        high = (dem['max_m'] as num).toDouble();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xffeff4f2),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text(
                context.tr('Рельєф ділянки', 'Terrain range'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text('$low … $high ${context.tr('м', 'm')}'),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 36,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final v in values)
                  Expanded(
                    child: Container(
                      height: 2 + 34 * (v - low) / math.max(1, high - low),
                      color: const Color(0xff38786e),
                    ),
                  ),
              ],
            ),
          ),
          Text(
            context.tr(
              'Захід → схід · переріз через центр',
              'West → east · central transect',
            ),
            style: const TextStyle(fontSize: 11),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(
              'На ${data.horizon ~/ 60} хв: ${data.hectaresAt(data.horizon).toStringAsFixed(2)} га зі схилами, ${dem['flat_ha']} га без них.',
              'At ${data.horizon ~/ 60} min: ${data.hectaresAt(data.horizon).toStringAsFixed(2)} ha with slopes, ${dem['flat_ha']} ha on flat ground.',
            ),
          ),
          Text(
            '${dem['source']} · ${context.tr('експериментальна поправка', 'experimental slope factor')}',
            style: const TextStyle(fontSize: 11),
          ),
        ],
      ),
    );
  }
}
