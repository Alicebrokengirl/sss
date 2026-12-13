import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'scenario_data.dart' show Json;
import 'transport_data.dart';

class FireObservation {
  FireObservation.fromJson(Json json)
    : id = json['id'] as String,
      point = LatLng(
        (json['latitude'] as num).toDouble(),
        (json['longitude'] as num).toDouble(),
      ),
      observedAt = DateTime.parse(json['observed_at'] as String).toUtc(),
      sourceId = json['source_id'] as String,
      instrument = json['instrument'] as String,
      confidence = (json['confidence'] as String).toLowerCase(),
      frp = (json['frp_mw'] as num?)?.toDouble(),
      sourceStale = json['source_stale'] == true;

  final String id;
  final LatLng point;
  final DateTime observedAt;
  final String sourceId;
  final String instrument;
  final String confidence;
  final double? frp;
  final bool sourceStale;

  bool get isLowConfidence =>
      confidence == 'l' ||
      confidence == 'low' ||
      (double.tryParse(confidence) != null && double.parse(confidence) < 30);

  String get confidenceLabel => switch (confidence) {
    'h' || 'high' => 'Висока',
    'n' || 'nominal' => 'Номінальна',
    'l' || 'low' => 'Низька',
    _ => double.tryParse(confidence) == null ? 'Не вказана' : '$confidence %',
  };
}

class FeedSourceInfo {
  FeedSourceInfo.fromJson(Json json)
    : id = json['id'] as String,
      name = json['name'] as String,
      status = json['status'] as String,
      url = Uri.parse(json['url'] as String),
      fetchedAt = json['fetched_at'] == null
          ? null
          : DateTime.parse(json['fetched_at'] as String).toUtc();
  final String id;
  final String name;
  final String status;
  final Uri url;
  final DateTime? fetchedAt;
}

class FeedSnapshot {
  FeedSnapshot.fromJson(this.raw, {this.fromDeviceCache = false})
    : status = raw['status'] as String,
      generatedAt = DateTime.parse(raw['generated_at'] as String).toUtc(),
      sources = (raw['sources'] as List)
          .map((item) => FeedSourceInfo.fromJson(item as Json))
          .toList(),
      observations = (raw['observations'] as List)
          .map((item) => FireObservation.fromJson(item as Json))
          .toList(),
      monitor = raw['monitor'] as Json?;

  final Json raw;
  final String status;
  final DateTime generatedAt;
  final bool fromDeviceCache;
  final List<FeedSourceInfo> sources;
  final List<FireObservation> observations;
  final Json? monitor;
  bool get refreshing => !fromDeviceCache && raw['refreshing'] == true;

  DateTime? get fetchedAt {
    final times =
        sources.map((source) => source.fetchedAt).whereType<DateTime>().toList()
          ..sort();
    return times.lastOrNull;
  }

  bool degradedAt(DateTime now) =>
      fromDeviceCache ||
      status != 'ready' ||
      sources.any(
        (source) =>
            source.fetchedAt == null ||
            now.toUtc().difference(source.fetchedAt!).inMinutes >= 60,
      );

  List<FireObservation> filtered({
    required DateTime now,
    int hours = 24,
    bool hideLowConfidence = false,
  }) {
    final start = now.toUtc().subtract(Duration(hours: hours));
    return observations
        .where(
          (point) =>
              !point.observedAt.isBefore(start) &&
              !point.observedAt.isAfter(now.toUtc()) &&
              (!hideLowConfidence || !point.isLowConfidence),
        )
        .toList()
      ..sort((a, b) => b.observedAt.compareTo(a.observedAt));
  }
}

class PlaceResult {
  PlaceResult.fromJson(Json json)
    : id = json['id'] as int,
      name = json['name'] as String,
      region = json['region'] as String,
      district = json['district'] as String,
      source = json['source'] as String? ?? 'Open-Meteo / GeoNames',
      point = LatLng(
        (json['latitude'] as num).toDouble(),
        (json['longitude'] as num).toDouble(),
      );
  final int id;
  final String name;
  final String region;
  final String district;
  final String source;
  final LatLng point;
  String get subtitle =>
      [region, district].where((part) => part.isNotEmpty).join(' · ');
}

abstract class SnapshotStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class PreferencesSnapshotStore implements SnapshotStore {
  @override
  Future<String?> read(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);
  @override
  Future<void> write(String key, String value) async {
    await (await SharedPreferences.getInstance()).setString(key, value);
  }
}

abstract class MonitoringSource {
  Future<Json> fireWeather() async => throw StateError('Weather unavailable');
  Future<Json> trainingState() async => {'enabled': false};
  Future<FeedSnapshot> loadFeed();
  Future<List<PlaceResult>> search(String query);
  Future<Json?> signalHistory() async => null;
  Future<Json?> validationReport() async => null;
  Future<TransportBoard> transportBoard() async =>
      const TransportBoard.unconfigured();
  void dispose() {}
}

class MonitoringApi extends MonitoringSource {
  MonitoringApi(this.base, {http.Client? client, SnapshotStore? store})
    : _client = client ?? http.Client(),
      _store = store ?? PreferencesSnapshotStore();

  final Uri base;
  final http.Client _client;
  final SnapshotStore _store;
  String get _cacheKey => 'fire-feed-v1:${base.origin}${base.path}';

  @override
  Future<Json> trainingState() => _get('training');
  @override
  Future<Json> fireWeather() => _get('fire-weather');

  Future<Json> _get(String path, [Map<String, String>? query]) async {
    final url = base.replace(
      pathSegments: [
        ...base.pathSegments.where((part) => part.isNotEmpty),
        'api',
        path,
      ],
      queryParameters: query,
      fragment: '',
    );
    final response = await _client
        .get(url)
        .timeout(
          Duration(seconds: path == 'transport' || path == 'training' ? 8 : 28),
        );
    if (response.statusCode != 200) {
      throw StateError('HTTP ${response.statusCode}');
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Json;
  }

  @override
  Future<FeedSnapshot> loadFeed() async {
    try {
      final snapshot = FeedSnapshot.fromJson(await _get('fire-feed'));
      if (snapshot.status == 'unavailable') {
        final cached = await _cached();
        return cached ?? snapshot;
      }
      try {
        await _store.write(_cacheKey, jsonEncode(snapshot.raw));
      } catch (_) {
        /* Storage is optional. */
      }
      return snapshot;
    } catch (_) {
      final cached = await _cached();
      if (cached != null) return cached;
      throw StateError(
        'Не вдалося отримати спостереження. Перевірте з’єднання та повторіть.',
      );
    }
  }

  Future<FeedSnapshot?> _cached() async {
    try {
      final saved = await _store.read(_cacheKey);
      return saved == null
          ? null
          : FeedSnapshot.fromJson(
              jsonDecode(saved) as Json,
              fromDeviceCache: true,
            );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<PlaceResult>> search(String query) async {
    final data = await _get('places', {'q': query.trim()});
    return (data['results'] as List)
        .map((item) => PlaceResult.fromJson(item as Json))
        .toList();
  }

  @override
  void dispose() => _client.close();

  @override
  Future<Json?> signalHistory() => _get('signals');

  @override
  Future<TransportBoard> transportBoard() async =>
      TransportBoard.fromJson(await _get('transport'));

  @override
  Future<Json?> validationReport() async {
    final url = base.replace(
      pathSegments: [
        ...base.pathSegments.where((part) => part.isNotEmpty),
        'api',
        'research',
        'validation',
      ],
      query: '',
      fragment: '',
    );
    final response = await _client
        .get(url)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw StateError('Validation report unavailable');
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Json;
  }
}

class ObservationCluster {
  ObservationCluster(this.points);
  final List<FireObservation> points;
  LatLng get center => LatLng(
    points.fold(0.0, (sum, point) => sum + point.point.latitude) /
        points.length,
    points.fold(0.0, (sum, point) => sum + point.point.longitude) /
        points.length,
  );
}

/// Екранна сітка: окремі супутникові спостереження не видаються за кількість пожеж.
List<ObservationCluster> clusterObservations(
  List<FireObservation> points,
  double zoom,
) {
  final cells = <String, List<FireObservation>>{};
  final world = 256 * math.pow(2, zoom);
  for (final point in points) {
    final latitude = point.point.latitude.clamp(-85.0, 85.0) * math.pi / 180;
    final x = (point.point.longitude + 180) / 360 * world;
    final y =
        (1 - math.log(math.tan(latitude) + 1 / math.cos(latitude)) / math.pi) /
        2 *
        world;
    cells
        .putIfAbsent('${(x / 44).floor()}:${(y / 44).floor()}', () => [])
        .add(point);
  }
  return cells.values.map(ObservationCluster.new).toList();
}
