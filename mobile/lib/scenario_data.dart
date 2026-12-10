import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

Future<Json> loadJsonAsset(String path) async {
  final bytes = await rootBundle.load(path);
  return jsonDecode(
    utf8.decode(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    ),
  ) as Json;
}

List<Point> pointsFrom(List<dynamic> list) =>
    list.map((point) => Point.fromList(point as List)).toList();

class Point {
  const Point(this.x, this.y);

  factory Point.fromList(List<dynamic> values) =>
      Point((values[0] as num).toDouble(), (values[1] as num).toDouble());

  final double x;
  final double y;
}

class VillageNode {
  VillageNode(this.id, Json json)
    : name = json['name'] as String,
      kind = json['kind'] as String,
      point = Point.fromList(json['xy_m'] as List);

  final String id;
  final String name;
  final String kind;
  final Point point;
}

class Road {
  Road(Json json)
    : id = json['id'] as String,
      name = json['name'] as String?,
      geometry = pointsFrom(json['geometry_xy_m'] as List? ?? const []),
      ends = List<String>.from(json['ends'] as List);

  final String id;
  final String? name;
  final List<Point> geometry;
  final List<String> ends;
}

class Village {
  Village(Json json)
    : width = (json['width_m'] as num).toDouble(),
      height = (json['height_m'] as num).toDouble(),
      refuge = json['refuge'] as String,
      garage = (json['bus'] as Json)['garage'] as String,
      contextRoads = (json['context_roads'] as List? ?? const [])
          .map((road) => pointsFrom(road as List))
          .toList(),
      forest = (json['forest_outline'] as List)
          .map((e) => Point.fromList(e as List))
          .toList(),
      forestPolygons = (json['forest_polygons'] as List? ?? const [])
          .map((ring) => pointsFrom(ring as List))
          .toList(),
      nodes = (json['nodes'] as Json).map(
        (id, node) => MapEntry(id, VillageNode(id, node as Json)),
      ),
      walkways = (json['walkways'] as List)
          .map((path) => List<String>.from(path as List))
          .toList(),
      roads = (json['roads'] as List)
          .map((road) => Road(road as Json))
          .toList();

  final double width;
  final double height;
  final String refuge;
  final String garage;
  final List<Point> forest;
  final List<List<Point>> forestPolygons;
  final List<List<Point>> contextRoads;
  final Map<String, VillageNode> nodes;
  final List<List<String>> walkways;
  final List<Road> roads;

  String nameOf(String id) => nodes[id]?.name ?? id;

  String roadName(Road road) {
    if (road.name case final String name) return name;
    for (final id in road.ends) {
      if (nodes[id]?.kind == 'gate') {
        return '${nameOf(id)} · ${nameOf(road.ends.firstWhere((end) => end != id))}';
      }
    }
    return road.ends.map(nameOf).join(' → ');
  }
}

class Scenario {
  Scenario(Json json)
    : id = json['id'] as String,
      site = json['site'] as String?,
      isFireModel = json['hazard_source'] == 'fire_model',
      isObservationSeeded =
          json['data_status'] == 'observation_seeded_scenario',
      name = json['name'] as String,
      description = json['description'] as String;

  final String id;
  final String? site;
  final bool isFireModel;
  final bool isObservationSeeded;
  final String name;
  final String description;
}

class RoadLeg {
  RoadLeg(Json json)
    : road = json['road'] as String,
      start = json['start'] as String,
      end = json['end'] as String,
      arrived = json['arrived_s'] as int,
      entered = json['entered_s'] as int,
      exited = json['exited_s'] as int;

  final String road;
  final String start;
  final String end;
  final int arrived;
  final int entered;
  final int exited;
}

class Trip {
  Trip(Json json)
    : passengers = (json['boarded'] as Json).values.cast<int>().fold(
        0,
        (total, count) => total + count,
      ),
      start = json['start_s'] as int,
      pickup = json['pickup_arrival_s'] as int,
      departure = json['departure_s'] as int,
      arrival = json['arrival_s'] as int,
      inbound = (json['inbound'] as List)
          .map((leg) => RoadLeg(leg as Json))
          .toList(),
      outbound = (json['outbound'] as List)
          .map((leg) => RoadLeg(leg as Json))
          .toList();

  final int passengers;
  final int start;
  final int pickup;
  final int departure;
  final int arrival;
  final List<RoadLeg> inbound;
  final List<RoadLeg> outbound;
  Set<String> get roads =>
      [...inbound, ...outbound].map((leg) => leg.road).toSet();
}

class Plan {
  Plan(Json json)
    : stop = json['stop'] as String,
      delivered = json['delivered'] as int,
      total = json['total'] as int,
      lastArrival = json['last_arrival_s'] as int?,
      margin = json['road_and_stop_margin_s'] as int?,
      longestWait = json['longest_wait_s'] as int?,
      longestWaitDistrict = json['longest_wait_district'] as String?,
      unserved = Map<String, int>.from(json['unserved_by_district'] as Json),
      unreachable = Map<String, int>.from(
        json['unreachable_by_district'] as Json,
      ),
      trips = (json['trips'] as List)
          .map((trip) => Trip(trip as Json))
          .toList();

  final String stop;
  final int delivered;
  final int total;
  final int? lastArrival;
  final int? margin;
  final int? longestWait;
  final String? longestWaitDistrict;
  final Map<String, int> unserved;
  final Map<String, int> unreachable;
  final List<Trip> trips;
}

class FireLayer {
  FireLayer(Json json)
    : cell = (json['cell_m'] as num).toDouble(),
      arrivals = (json['arrival_s'] as List)
          .map((row) => List<int?>.from(row as List))
          .toList();

  final double cell;
  final List<List<int?>> arrivals;
}

class FireConditions {
  FireConditions(Json json)
    : ignition = Point.fromList(json['ignition_xy_m'] as List),
      ignitionTime = json['ignition_s'] as int,
      windToward = (json['wind_toward_deg'] as num).toDouble(),
      reserve = json['reserve_s'] as int,
      buffer = (json['buffer_m'] as num).toDouble();

  final Point ignition;
  final int ignitionTime;
  final double windToward;
  final int reserve;
  final double buffer;
}

class ThreatEvent {
  ThreatEvent(Json json)
    : kind = json['kind'] as String,
      target = json['target'] as String,
      time = json['time_s'] as int,
      isDeclared = json['source'] == 'declared';

  final String kind;
  final String target;
  final int time;
  final bool isDeclared;

  String name(Village village) => kind == 'road'
      ? village.roadName(village.roads.firstWhere((road) => road.id == target))
      : village.nameOf(target);
}

class ThreatAssessment {
  ThreatAssessment(Json json)
    : conditions = json['fire_conditions'] == null
          ? null
          : FireConditions(json['fire_conditions'] as Json),
      firstRoadClosure = json['first_road_closure_s'] as int?,
      refugeAvailable = json['refuge_available_through_horizon'] as bool,
      events = (json['events'] as List)
          .map((event) => ThreatEvent(event as Json))
          .toList();

  final FireConditions? conditions;
  final int? firstRoadClosure;
  final bool refugeAvailable;
  final List<ThreatEvent> events;
}

class ObservedHotspot {
  ObservedHotspot(Json json)
    : point = Point.fromList(json['xy_m'] as List),
      observedAt = json['observed_at'] as String;
  final Point point;
  final String observedAt;
}

class ObservationSnapshot {
  ObservationSnapshot(Json json)
    : alertAt = json['alert_at'] as String,
      capturedAt = json['captured_at'] as String,
      hotspots = (json['hotspots'] as List)
          .map((point) => ObservedHotspot(point as Json))
          .toList(),
      sources = (json['sources'] as List).cast<Json>(),
      weather = json['weather'] as Json?;
  final String alertAt;
  final String capturedAt;
  final List<ObservedHotspot> hotspots;
  final List<Json> sources;
  final Json? weather;
}

class ScenarioResult {
  ScenarioResult(Json json)
    : scenario = Scenario(json['scenario'] as Json),
      village = json['map'] == null ? null : Village(json['map'] as Json),
      horizon = (json['hazard'] as Json)['horizon_s'] as int,
      roadClosures = Map<String, int>.from(
        (json['hazard'] as Json)['roads'] as Json,
      ),
      walkwayClosures = Map<String, int>.from(
        (json['hazard'] as Json)['walkways'] as Json,
      ),
      stopClosures = Map<String, int>.from(
        (json['hazard'] as Json)['nodes'] as Json,
      ),
      fire = json['fire'] == null ? null : FireLayer(json['fire'] as Json),
      threat = json['threat'] == null
          ? null
          : ThreatAssessment(json['threat'] as Json),
      observations = json['observations'] == null
          ? null
          : ObservationSnapshot(json['observations'] as Json),
      recommended = List<String>.from(json['recommended'] as List),
      nearest = List<String>.from(json['nearest'] as List),
      plans = (json['plans'] as List)
          .map((plan) => Plan(plan as Json))
          .toList();

  final Scenario scenario;
  final Village? village;
  final int horizon;
  final Map<String, int> roadClosures;
  final Map<String, int> walkwayClosures;
  final Map<String, int> stopClosures;
  final FireLayer? fire;
  final ThreatAssessment? threat;
  final ObservationSnapshot? observations;
  final List<String> recommended;
  final List<String> nearest;
  final List<Plan> plans;
}

class ScenarioLibrary {
  const ScenarioLibrary(this.village, this.scenarios);

  final Village village;
  final List<Scenario> scenarios;
}

abstract class ScenarioSource {
  bool get isDemo;
  Future<ScenarioLibrary> load();
  Future<ScenarioResult> calculate(String id);
  void dispose() {}
}

class BundledScenarios extends ScenarioSource {
  late final Future<Json> _bundle = loadJsonAsset('assets/scenarios.json');

  @override
  bool get isDemo => true;

  @override
  Future<ScenarioLibrary> load() async {
    final data = await _bundle;
    return ScenarioLibrary(
      Village(data['map'] as Json),
      (data['results'] as List)
          .map((r) => Scenario((r as Json)['scenario'] as Json))
          .toList(),
    );
  }

  @override
  Future<ScenarioResult> calculate(String id) async {
    final data = await _bundle;
    final match = (data['results'] as List).cast<Json>().firstWhere((result) {
      return (result['scenario'] as Json)['id'] == id;
    });
    return ScenarioResult(match);
  }
}

class ApiScenarios extends ScenarioSource {
  ApiScenarios(this.base);

  final Uri base;
  final _client = http.Client();

  @override
  bool get isDemo => false;

  Future<dynamic> _get(String path, [Map<String, String>? query]) async {
    final url = base.replace(
      pathSegments: [
        ...base.pathSegments.where((segment) => segment.isNotEmpty),
        'api',
        path,
      ],
      queryParameters: query,
    );
    final response = await _client
        .get(url)
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError('HTTP ${response.statusCode}');
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  @override
  Future<ScenarioLibrary> load() async {
    final parts = await Future.wait([_get('map'), _get('scenarios')]);
    return ScenarioLibrary(
      Village(parts.first as Json),
      (parts.last as List).map((item) => Scenario(item as Json)).toList(),
    );
  }

  @override
  Future<ScenarioResult> calculate(String id) async =>
      ScenarioResult(await _get('plans', {'scenario': id}) as Json);

  @override
  void dispose() => _client.close();
}

String modelTime(int? seconds) {
  if (seconds == null) return '—';
  final sign = seconds < 0 ? '−' : '';
  final time = seconds.abs();
  return '$sign${time ~/ 60}:${(time % 60).toString().padLeft(2, '0')}';
}
