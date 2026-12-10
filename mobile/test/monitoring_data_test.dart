import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:last_bus/monitoring_data.dart';

Map<String, dynamic> feedFixture({String status = 'ready', DateTime? at}) {
  final now = at ?? DateTime.now().toUtc();
  return {
    'status': status,
    'generated_at': now.toIso8601String(),
    'sources': [
      {
        'id': 'noaa20',
        'name': 'VIIRS NOAA-20',
        'url': 'https://firms.modaps.eosdis.nasa.gov/map/',
        'status': status,
        'fetched_at': now.toIso8601String(),
      },
    ],
    'observations': [
      for (var i = 0; i < 2; i++)
        {
          'id': 'point-$i',
          'latitude': 50.45 + i * .001,
          'longitude': 30.52,
          'observed_at': now
              .subtract(Duration(hours: i == 0 ? 1 : 5))
              .toIso8601String(),
          'source_id': 'noaa20',
          'instrument': 'VIIRS',
          'confidence': i == 0 ? 'n' : 'l',
          'frp_mw': 4.1,
          'source_stale': false,
        },
    ],
  };
}

class MemorySnapshotStore implements SnapshotStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

void main() {
  test(
    'network success is cached; outage is explicitly a device copy',
    () async {
      final store = MemorySnapshotStore();
      var broken = false;
      final client = MockClient((request) async {
        if (broken) throw http.ClientException('offline');
        expect(request.url.path, '/api/fire-feed');
        return http.Response(jsonEncode(feedFixture()), 200);
      });
      final source = MonitoringApi(
        Uri.parse('http://localhost:8000'),
        client: client,
        store: store,
      );
      expect((await source.loadFeed()).fromDeviceCache, isFalse);
      broken = true;
      final cached = await source.loadFeed();
      expect(cached.fromDeviceCache, isTrue);
      expect(cached.observations, hasLength(2));
      expect(cached.degradedAt(DateTime.now()), isTrue);
      source.dispose();
    },
  );

  test('missing cache and unavailable network throws instead of fabricating empty observations', () async {
    final source = MonitoringApi(
      Uri.parse('http://localhost'),
      store: MemorySnapshotStore(),
      client: MockClient((_) async => http.Response('unavailable', 503)),
    );
    await expectLater(source.loadFeed(), throwsStateError);
    source.dispose();
  });

  test(
    'age and confidence filters retain observation time instead of fetch time',
    () {
      final now = DateTime.now().toUtc();
      final feed = FeedSnapshot.fromJson(feedFixture(at: now));
      expect(feed.filtered(now: now, hours: 3), hasLength(1));
      expect(feed.filtered(now: now, hideLowConfidence: true), hasLength(1));
      expect(feed.filtered(now: now.add(const Duration(days: 2))), isEmpty);
      expect(feed.degradedAt(now.add(const Duration(hours: 2))), isTrue);
    },
  );

  test('clusters preserve all satellite observations without counting them as fires', () {
    final points = FeedSnapshot.fromJson(feedFixture()).observations;
    final clusters = clusterObservations(points, 5);
    expect(clusters, hasLength(1));
    expect(clusters.single.points, hasLength(2));
    expect(clusters.single.center.latitude, closeTo(50.4505, .00001));
  });
}
