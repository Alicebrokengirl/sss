import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import 'scenario_data.dart' show Json;

LatLng geoPoint(List<dynamic> point) =>
    LatLng((point[1] as num).toDouble(), (point[0] as num).toDouble());

class SpreadSite {
  SpreadSite.fromJson(Json json)
    : id = json['id'] as String,
      name = json['name'] as String,
      center = geoPoint(json['center'] as List),
      bounds = (json['bounds'] as List)
          .map((value) => (value as num).toDouble())
          .toList(),
      source = json['geography_source'] as String,
      onDemand = json['on_demand'] == true;
  final String id;
  final String name;
  final LatLng center;
  final List<double> bounds;
  final String source;
  final bool onDemand;
  bool contains(LatLng point) =>
      point.longitude >= bounds[0] &&
      point.longitude < bounds[2] &&
      point.latitude > bounds[1] &&
      point.latitude <= bounds[3];
  List<LatLng> get frame => [
    LatLng(bounds[1], bounds[0]),
    LatLng(bounds[3], bounds[0]),
    LatLng(bounds[3], bounds[2]),
    LatLng(bounds[1], bounds[2]),
  ];
}

class SpreadPatch {
  SpreadPatch(Json feature)
    : points =
          (((feature['geometry'] as Json)['coordinates'] as List).first as List)
              .map((point) => geoPoint(point as List))
              .toList(),
      until = (feature['properties'] as Json)['to_s'] as int;
  final List<LatLng> points;
  final int until;
}

class SpreadArea {
  SpreadArea(Json feature)
    : rings = (((feature['geometry'] as Json)['coordinates']) as List)
          .map(
            (ring) =>
                (ring as List).map((point) => geoPoint(point as List)).toList(),
          )
          .toList();
  final List<List<LatLng>> rings;
  List<LatLng> get points => rings.first;
  List<List<LatLng>> get holes => rings.skip(1).toList();
}

class SpreadTarget {
  SpreadTarget(Json json)
    : name = json['name'] as String,
      kind = json['kind'] as String,
      threat = json['threat_s'] as int?,
      deadline = json['planning_deadline_s'] as int?,
      points = (json['geometry'] as Json)['type'] == 'Point'
          ? [geoPoint((json['geometry'] as Json)['coordinates'] as List)]
          : ((json['geometry'] as Json)['coordinates'] as List)
                .map((point) => geoPoint(point as List))
                .toList();
  final String name;
  final String kind;
  final int? threat;
  final int? deadline;
  final List<LatLng> points;
}

class EvacuationPlace {
  EvacuationPlace(Json json)
    : name = json['name'] as String,
      point = geoPoint(json['coordinates'] as List);

  final String name;
  final LatLng point;
}

class BusLeg {
  BusLeg(Json data)
    : start = data['start'] as int,
      end = data['end'] as int,
      points = (data['points'] as List).cast<List>().map(geoPoint).toList();
  final int start;
  final int end;
  final List<LatLng> points;
  static const distance = Distance(roundResult: false);
  late final lengths = [
    for (var i = 1; i < points.length; i++) distance(points[i - 1], points[i]),
  ];
  LatLng position(double second) {
    if (second <= start) return points.first;
    if (second >= end) return points.last;
    var remaining =
        lengths.fold<double>(0, (sum, d) => sum + d) *
        (second - start) /
        (end - start);
    for (final (i, length) in lengths.indexed) {
      if (length > 0 && remaining <= length) {
        final a = points[i], b = points[i + 1];
        return LatLng(
          a.latitude + (b.latitude - a.latitude) * remaining / length,
          a.longitude + (b.longitude - a.longitude) * remaining / length,
        );
      }
      remaining -= length;
    }
    return points.last;
  }
}

class EvacuationTrip {
  EvacuationTrip(Json json)
    : people = json['people'] as int,
      legs = (json['legs'] as List? ?? [])
          .cast<Json>()
          .map(BusLeg.new)
          .toList(),
      pickupArrival = json['pickup_arrival_s'] as int,
      departure = json['departure_s'] as int,
      arrival = json['arrival_s'] as int,
      inbound = (json['inbound'] as List)
          .map((point) => geoPoint(point as List))
          .toList(),
      outbound = (json['outbound'] as List)
          .map((point) => geoPoint(point as List))
          .toList();

  final int people;
  final List<BusLeg> legs;
  final int pickupArrival;
  final int departure;
  final int arrival;
  final List<LatLng> inbound;
  final List<LatLng> outbound;
}

class EvacuationPlan {
  EvacuationPlan(Json json)
    : id = json['id'] as String,
      pickup = EvacuationPlace(json['pickup'] as Json),
      delivered = json['delivered'] as int,
      lastArrival = json['last_arrival_s'] as int?,
      margin = json['margin_s'] as int?,
      unserved = (json['unserved'] as List).cast<Json>(),
      trips = (json['trips'] as List)
          .cast<Json>()
          .map(EvacuationTrip.new)
          .toList();

  final String id;
  final EvacuationPlace pickup;
  final int delivered;
  final int? lastArrival;
  final int? margin;
  final List<Json> unserved;
  final List<EvacuationTrip> trips;
  int deliveredAt(num seconds) => trips
      .where((trip) => trip.arrival <= seconds)
      .fold(0, (sum, trip) => sum + trip.people);
  LatLng? positionAt(double seconds) {
    LatLng? last;
    for (final leg in trips.expand((trip) => trip.legs)) {
      if (leg.points.isEmpty) continue;
      if (seconds < leg.start) return last ?? leg.points.first;
      if (seconds <= leg.end) return leg.position(seconds);
      last = leg.points.last;
    }
    return last;
  }
}

class MapEvacuation {
  MapEvacuation(Json json)
    : message = json['message'] as String?,
      name = json['name'] as String?,
      sourceUrl = json['source_url'] as String?,
      sourceCheckedAt = json['source_checked_at'] as String?,
      total = json['total'] as int?,
      busSeats = json['bus_seats'] as int?,
      refuge = json['refuge'] == null
          ? null
          : EvacuationPlace(json['refuge'] as Json),
      refugeAvailable = json['refuge_available'] == true,
      recommended = (json['recommended'] as List? ?? []).cast<String>(),
      nearest = (json['nearest'] as List? ?? []).cast<String>(),
      plans = (json['plans'] as List? ?? [])
          .cast<Json>()
          .map(EvacuationPlan.new)
          .toList();

  final String? message;
  final String? name;
  final String? sourceUrl;
  final String? sourceCheckedAt;
  final int? total;
  final int? busSeats;
  final EvacuationPlace? refuge;
  final bool refugeAvailable;
  final List<String> recommended;
  final List<String> nearest;
  final List<EvacuationPlan> plans;

  EvacuationPlan? get best =>
      plans.where((plan) => recommended.contains(plan.id)).firstOrNull;
}

class ArrivalCell {
  ArrivalCell(List values)
    : seconds = (values[0] as num).toDouble(),
      squareMeters = (values[1] as num).toDouble(),
      corners = [
        for (final (x, y) in [(2, 3), (4, 3), (4, 5), (2, 5)])
          LatLng((values[y] as num).toDouble(), (values[x] as num).toDouble()),
      ];
  final double seconds;
  final double squareMeters;
  final List<LatLng> corners;
}

class SpreadAssessment {
  SpreadAssessment.fromJson(Json json)
    : training = json['training'] == true,
      terrain = json['terrain'] as Json?,
      origin = json['seed'] == null
          ? null
          : LatLng(
              (json['seed']['latitude'] as num).toDouble(),
              (json['seed']['longitude'] as num).toDouble(),
            ),
      cells = (json['arrival_cells'] as List? ?? [])
          .cast<List>()
          .map(ArrivalCell.new)
          .toList(),
      site = SpreadSite.fromJson(json['site'] as Json),
      calculatedAt = DateTime.parse(json['calculated_at'] as String),
      horizon = json['horizon_s'] as int,
      weather = json['weather'] as Json,
      parameters = json['parameters'] as Json,
      patches = ((json['bands'] as Json)['features'] as List)
          .map((feature) => SpreadPatch(feature as Json))
          .toList(),
      forests = ((json['forests'] as Json)['features'] as List)
          .map((feature) => SpreadArea(feature as Json))
          .toList(),
      targets = (json['targets'] as List)
          .map((target) => SpreadTarget(target as Json))
          .toList(),
      reachesBoundary = json['reaches_map_boundary'] as bool,
      assumptions = List<String>.from(json['assumptions'] as List),
      validation = json['validation'] as String,
      geography = json['geography'] as Json?,
      comparison = json['comparison'] as Json?,
      evacuation = json['evacuation'] == null
          ? null
          : MapEvacuation(json['evacuation'] as Json),
      water = ((json['water'] as Json?)?['features'] as List? ?? [])
          .map((feature) => SpreadArea(feature as Json))
          .toList();
  final SpreadSite site;
  final bool training;
  final Json? terrain;
  final LatLng? origin;
  final List<ArrivalCell> cells;
  double hectaresAt(num seconds) =>
      cells
          .takeWhile((cell) => cell.seconds <= seconds)
          .fold<double>(0, (sum, cell) => sum + cell.squareMeters) /
      10000;
  final DateTime calculatedAt;
  final int horizon;
  final Json weather;
  final Json parameters;
  late final winds =
      (parameters['wind_periods'] as List? ??
              [
                {...weather, 'start_s': 0},
              ])
          .cast<Json>()
          .where((p) => (p['start_s'] as num) < horizon)
          .toList();
  final List<SpreadPatch> patches;
  final List<SpreadArea> forests;
  final List<SpreadTarget> targets;
  final bool reachesBoundary;
  final List<String> assumptions;
  final String validation;
  final Json? geography;
  final Json? comparison;
  final MapEvacuation? evacuation;
  final List<SpreadArea> water;
}

class Firebreak {
  const Firebreak(this.first, this.second, {this.width = 50, this.factor = .1});
  final LatLng first;
  final LatLng second;
  final double width;
  final double factor;
  Json toJson() => {
    'points': [
      [first.longitude, first.latitude],
      [second.longitude, second.latitude],
    ],
    'width_m': width,
    'spread_factor': factor,
  };
  List<LatLng> get outline {
    final lonScale =
        111320 *
        math.cos((first.latitude + second.latitude) / 2 * math.pi / 180);
    final dx = (second.longitude - first.longitude) * lonScale;
    final dy = (second.latitude - first.latitude) * 111200;
    final length = math.sqrt(dx * dx + dy * dy);
    if (length == 0) return [];
    final lon = -dy / length * width / 2 / lonScale;
    final lat = dx / length * width / 2 / 111200;
    return [
      LatLng(first.latitude + lat, first.longitude + lon),
      LatLng(second.latitude + lat, second.longitude + lon),
      LatLng(second.latitude - lat, second.longitude - lon),
      LatLng(first.latitude - lat, first.longitude - lon),
    ];
  }
}

class AssessmentFailure implements Exception {
  const AssessmentFailure(this.message);
  final String message;
}

abstract class SpreadSource {
  Future<List<SpreadSite>> sites();
  Future<List<SpreadSite>> trainingSites() => sites();
  Future<SpreadAssessment> assess(
    SpreadSite site,
    LatLng seed,
    int minutes, {
    List<Firebreak> firebreaks = const [],
  });
  Future<SpreadAssessment> assessTraining(
    SpreadSite site,
    LatLng seed,
    int minutes,
    String runId,
  ) => assess(site, seed, minutes);
  void dispose() {}
}

class SpreadApi extends SpreadSource {
  SpreadApi(this.base, {http.Client? client})
    : _client = client ?? http.Client();
  final Uri base;
  final http.Client _client;
  Uri _url(String path) => base.replace(
    pathSegments: [
      ...base.pathSegments.where((part) => part.isNotEmpty),
      'api',
      'spread',
      if (path.isNotEmpty) path,
    ],
    query: '',
    fragment: '',
  );

  dynamic _decode(http.Response response) {
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (response.statusCode != 200) {
      throw AssessmentFailure(
        data is Json && data['error'] is String
            ? data['error'] as String
            : 'Не вдалося виконати оцінку.',
      );
    }
    return data;
  }

  @override
  Future<List<SpreadSite>> sites() async => (_decode(
    await _client.get(_url('sites')).timeout(const Duration(seconds: 15)),
  ) as List).map((site) => SpreadSite.fromJson(site as Json)).toList();
  @override
  Future<List<SpreadSite>> trainingSites() async => (_decode(
    await _client
        .get(_trainingUrl('sites'))
        .timeout(const Duration(seconds: 15)),
  ) as List).map((site) => SpreadSite.fromJson(site as Json)).toList();
  Uri _trainingUrl(String path) => base.replace(
    pathSegments: [
      ...base.pathSegments.where((part) => part.isNotEmpty),
      'api',
      'training',
      path,
    ],
    query: '',
    fragment: '',
  );
  @override
  Future<SpreadAssessment> assessTraining(
    SpreadSite site,
    LatLng seed,
    int minutes,
    String runId,
  ) async => SpreadAssessment.fromJson(
    _decode(
      await _client
          .post(
            _trainingUrl('assess'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'run_id': runId}),
          )
          .timeout(const Duration(seconds: 75)),
    ) as Json,
  );
  @override
  Future<SpreadAssessment> assess(
    SpreadSite site,
    LatLng seed,
    int minutes, {
    List<Firebreak> firebreaks = const [],
  }) async => SpreadAssessment.fromJson(
    _decode(
      await _client
          .post(
            _url(''),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'site': site.id,
              'latitude': seed.latitude,
              'longitude': seed.longitude,
              'horizon_minutes': minutes,
              if (firebreaks.isNotEmpty)
                'firebreaks': firebreaks
                    .map((strip) => strip.toJson())
                    .toList(),
            }),
          )
          .timeout(const Duration(seconds: 75)),
    ) as Json,
  );
  @override
  void dispose() => _client.close();
}
