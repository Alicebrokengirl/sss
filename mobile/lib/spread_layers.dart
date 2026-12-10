import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'monitoring_widgets.dart';
import 'spread_data.dart';
import 'spread_panel.dart';

List<Widget> spreadLayers({
  SpreadAssessment? result,
  SpreadSite? coverage,
  List<Firebreak> firebreaks = const [],
  List<LatLng> draft = const [],
}) => [
  if (coverage != null)
    PolygonLayer(
      polygons: [
        Polygon(
          points: coverage.frame,
          color: const Color(0x08265d9d),
          borderColor: const Color(0xff265d9d),
          borderStrokeWidth: 2,
        ),
      ],
    ),
  if (result != null) ...[
    PolygonLayer(
      polygons: [
        for (final forest in result.forests)
          Polygon(
            points: forest.points,
            holePointsList: forest.holes,
            color: const Color(0x55366d42),
            borderStrokeWidth: .8,
            borderColor: const Color(0xff467c4a),
          ),
      ],
    ),
    PolygonLayer(
      polygons: [
        for (final area in result.water)
          Polygon(
            points: area.points,
            holePointsList: area.holes,
            color: const Color(0xcc9ecde0),
            borderStrokeWidth: .5,
            borderColor: const Color(0xff6098b1),
          ),
      ],
    ),
    PolygonLayer(
      polygons: [
        for (final patch in result.patches)
          Polygon(
            points: patch.points,
            color: spreadColor(patch.until).withValues(alpha: .5),
            borderStrokeWidth: 0,
          ),
      ],
    ),
    PolylineLayer(
      polylines: [
        for (final target in result.targets.where(
          (target) => target.kind != 'settlement_reference',
        ))
          Polyline(
            points: target.points,
            strokeWidth: target.threat == null ? 2 : 4,
            color: target.threat == null
                ? MonitorColors.muted
                : MonitorColors.amber,
          ),
      ],
    ),
  ],
  if (firebreaks.isNotEmpty)
    PolygonLayer(
      polygons: [
        for (final strip in firebreaks)
          Polygon(
            points: strip.outline,
            color: const Color(0x882c6cac),
            borderColor: const Color(0xff265d9d),
            borderStrokeWidth: 1.5,
          ),
      ],
    ),
  if (draft.isNotEmpty)
    MarkerLayer(
      markers: [
        for (final point in draft)
          Marker(
            point: point,
            width: 25,
            height: 25,
            child: const Tooltip(
              message: 'Початок захисної смуги',
              child: Icon(Icons.radio_button_checked, color: Color(0xff265d9d)),
            ),
          ),
      ],
    ),
];
