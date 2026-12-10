import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'design_system.dart';
import 'scenario_data.dart';
import 'village_map.dart';

const _east = Color(0xff42756b);
const _south = Color(0xffbe873b);

class UkraineMap extends StatefulWidget {
  const UkraineMap({
    super.key,
    required this.openSite,
    required this.availableSites,
  });

  final ValueChanged<String> openSite;
  final Set<String> availableSites;

  @override
  State<UkraineMap> createState() => _UkraineMapState();
}

class _UkraineMapState extends State<UkraineMap> {
  late Future<_Country> _map = _loadMap();
  String? _group;

  Future<_Country> _loadMap() async =>
      _Country(await loadJsonAsset('assets/ukraine.json'));

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Карта України', style: text.headlineMedium),
        const SizedBox(height: 8),
        const Text(
          'Виберіть пілотну місцевість на сході чи півдні. Межі областей і вулиці — географічні дані; групи людей і перекриття — умови моделі.',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            for (final (group, label) in [
              (null, 'Усі'),
              ('east', 'Схід'),
              ('south', 'Південь'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: _group == group,
                onSelected: (_) => setState(() => _group = group),
              ),
          ],
        ),
        const SizedBox(height: 12),
        FutureBuilder(
          future: _map,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Column(
                children: [
                  const Text('Не вдалося завантажити карту.'),
                  TextButton(
                    onPressed: () => setState(() => _map = _loadMap()),
                    child: const Text('Повторити'),
                  ),
                ],
              );
            }
            final data = snapshot.data;
            if (data == null) return const LinearProgressIndicator();
            final sites = data.sites.where((site) {
              return _group == null || data.areas[site.area]?.group == _group;
            }).toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: AspectRatio(
                    aspectRatio: 1.48,
                    child: InteractiveViewer(
                      maxScale: 4,
                      child: Semantics(
                        label: 'Оглядова карта областей України. Нижче є список пілотних місцевостей.',
                        child: CustomPaint(
                          painter: _CountryPainter(data, _group, sites),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text('Пілотні місцевості', style: text.titleLarge),
                for (final (number, site) in sites.indexed)
                  Card(
                    child: ListTile(
                      leading: CircleAvatar(child: Text('${number + 1}')),
                      title: Text(site.name),
                      subtitle: Text(
                        '${data.areas[site.area]?.name ?? ''} область',
                      ),
                      trailing: const Icon(Icons.arrow_forward),
                      onTap: widget.availableSites.contains(site.id)
                          ? () => widget.openSite(site.id)
                          : null,
                    ),
                  ),
                const SizedBox(height: 14),
                const Text(
                  'Межі: ДНВП «Картографія» / OCHA, CC BY 3.0 IGO. Вулиці: © OpenStreetMap contributors, ODbL.',
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Area {
  _Area(Json json)
    : name = json['name'] as String,
      group = json['group'] as String?,
      polygons = (json['polygons'] as List).map((polygon) {
        return (polygon as List)
            .map((ring) => pointsFrom(ring as List))
            .toList();
      }).toList();

  final String name;
  final String? group;
  final List<List<List<Point>>> polygons;
}

class _Site {
  _Site(Json json)
    : id = json['id'] as String,
      name = json['name'] as String,
      area = json['area'] as String,
      point = Point.fromList(json['point'] as List);

  final String id;
  final String name;
  final String area;
  final Point point;
}

class _Country {
  _Country(Json json)
    : areas = {
        for (final item in (json['areas'] as List).cast<Json>())
          item['id'] as String: _Area(item),
      },
      sites = (json['sites'] as List)
          .map((site) => _Site(site as Json))
          .toList();

  final Map<String, _Area> areas;
  final List<_Site> sites;
}

class _CountryPainter extends CustomPainter {
  const _CountryPainter(this.data, this.group, this.sites);

  final _Country data;
  final String? group;
  final List<_Site> sites;

  @override
  void paint(Canvas canvas, Size size) {
    const west = 22000.0, north = 52500.0;
    const spanX = 18400 * .67, spanY = 8500.0;
    final scale = math.min(
      (size.width - 20) / spanX,
      (size.height - 20) / spanY,
    );
    final origin = Offset(
      (size.width - spanX * scale) / 2,
      (size.height - spanY * scale) / 2,
    );
    Offset project(Point p) =>
        origin + Offset((p.x - west) * .67, north - p.y) * scale;

    canvas.drawColor(const Color(0xffe5efed), BlendMode.src);
    for (final area in data.areas.values) {
      final highlighted = group == null || group == area.group;
      final fill = switch (highlighted ? area.group : null) {
        'east' => _east,
        'south' => _south,
        _ => const Color(0xffced9cc),
      };
      final path = Path()..fillType = PathFillType.evenOdd;
      for (final polygon in area.polygons) {
        for (final ring in polygon) {
          path.addPolygon(ring.map(project).toList(), true);
        }
      }
      canvas.drawPath(path, Paint()..color = fill);
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white
          ..strokeWidth = .8
          ..style = PaintingStyle.stroke,
      );
    }
    for (final (index, site) in sites.indexed) {
      final marker = project(site.point);
      canvas.drawCircle(marker, 10, Paint()..color = Colors.white);
      canvas.drawCircle(marker, 8.5, Paint()..color = routeColor);
      final text = TextPainter(
        text: TextSpan(
          text: '${index + 1}',
          style: const TextStyle(
            fontFamily: appFontFamily,
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, marker - Offset(text.width / 2, text.height / 2));
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_CountryPainter oldDelegate) =>
      data != oldDelegate.data || group != oldDelegate.group;
}
