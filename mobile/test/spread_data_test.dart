import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:last_bus/spread_data.dart';
import 'package:last_bus/environment_layers.dart';
import 'package:latlong2/latlong.dart';

Map<String, dynamic> spreadFixture() => {
  'site': {
    'id': 'natalyne',
    'name': 'Наталине',
    'center': [35.47588, 49.346809],
    'bounds': [35.462, 49.338, 35.49, 49.355],
    'geography_source': 'OSM · test fixture',
  },
  'calculated_at': DateTime.now().toUtc().toIso8601String(),
  'horizon_s': 5400,
  'weather': {
    'valid_at': DateTime.now().toUtc().toIso8601String(),
    'wind_speed_m_per_s': 3,
    'wind_toward_deg': 90,
    'url': 'https://api.open-meteo.com/v1/forecast',
  },
  'parameters': {
    'cell_m': 50,
    'buffer_m': 20,
    'reserve_s': 120,
    'forest_m_per_s': .25,
    'open_m_per_s': .13,
  },
  'bands': {
    'features': [
      {
        'properties': {'to_s': 1800},
        'geometry': {
          'coordinates': [
            [
              [35.475, 49.346],
              [35.476, 49.346],
              [35.476, 49.347],
              [35.475, 49.346],
            ],
          ],
        },
      },
    ],
  },
  'forests': {'features': []},
  'targets': [
    {
      'name': 'Ділянка 1',
      'kind': 'road',
      'threat_s': 1800,
      'planning_deadline_s': 1680,
      'geometry': {
        'type': 'LineString',
        'coordinates': [
          [35.475, 49.346],
          [35.476, 49.347],
        ],
      },
    },
  ],
  'reaches_map_boundary': false,
  'assumptions': ['Test assumption'],
  'validation': 'Test validation',
};

void main() {
  test('smoke released before a wind reversal travels both legs', () {
    final data = SpreadAssessment.fromJson({
      ...spreadFixture(),
      'parameters': {
        'wind_periods': [
          {'start_s': 0, 'wind_speed_m_per_s': 3, 'wind_toward_deg': 90},
          {'start_s': 30, 'wind_speed_m_per_s': 3, 'wind_toward_deg': 270},
        ],
      },
      'arrival_cells': [
        [0, 2500, 35.475, 49.347, 35.476, 49.346],
      ],
    });
    final origin = smokePuffs(data, 0).first.point;
    expect(
      const Distance()(origin, smokePuffs(data, 60).last.point),
      lessThan(2),
    );
    // The newest puff is still at the source. The one released at 40 s
    // experienced only the westward wind for 20 seconds.
    final west = smokePuffs(data, 60)[1].point;
    expect(west.longitude, lessThan(origin.longitude));
    expect(const Distance()(origin, west), closeTo(60, 2));
  });
  test('smoke traces follow the wind, rewind, and expire', () {
    final data = SpreadAssessment.fromJson({
      ...spreadFixture(),
      'arrival_cells': [
        [0, 2500, 35.475, 49.347, 35.476, 49.346],
      ],
    });
    final origin = smokePuffs(data, 0).first.point;
    final transported = smokePuffs(data, 60).last.point;
    expect(transported.longitude, greaterThan(origin.longitude));
    expect(const Distance()(origin, transported), closeTo(180, 2));
    expect(smokePuffs(data, 1600), isEmpty);
    expect(smokePuffs(data, 0).first.point, origin);
  });
  test('smoke sources exclude cells more than ten minutes old', () {
    final data = SpreadAssessment.fromJson({
      ...spreadFixture(),
      'arrival_cells': [
        [0, 2500, 35.475, 49.347, 35.476, 49.346],
        [400, 2500, 35.480, 49.347, 35.481, 49.346],
      ],
    });
    expect(
      smokePuffs(data, 600).first.point.longitude,
      closeTo(35.4805, .00001),
    );
  });
  test('bus waits at pickup, follows road segments and counts people only on arrival', () {
    final plan = EvacuationPlan({
      'id': 'stop',
      'pickup': {
        'name': 'stop',
        'coordinates': [31, 49],
      },
      'delivered': 8,
      'unserved': [],
      'trips': [
        {
          'people': 8,
          'pickup_arrival_s': 100,
          'departure_s': 150,
          'arrival_s': 250,
          'inbound': [],
          'outbound': [],
          'legs': [
            {
              'start': 0,
              'end': 100,
              'points': [
                [30, 49],
                [30.25, 49],
                [31, 49],
              ],
            },
            {
              'start': 150,
              'end': 250,
              'points': [
                [31, 49],
                [31, 50],
              ],
            },
          ],
        },
      ],
    });
    expect(plan.positionAt(50)!.longitude, closeTo(30.5, .001));
    expect(plan.positionAt(135), const LatLng(49, 31));
    expect(plan.positionAt(200), const LatLng(49.5, 31));
    expect(plan.deliveredAt(249), 0);
    expect(plan.deliveredAt(250), 8);
    expect(plan.positionAt(300), const LatLng(50, 31));
  });

  test('training sites and run assessment use isolated endpoints', () async {
    final api = SpreadApi(
      Uri.parse('http://localhost:8081'),
      client: MockClient((request) async {
        if (request.method == 'GET') {
          expect(request.url.path, '/api/training/sites');
          return http.Response(
            jsonEncode([spreadFixture()['site']]),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        expect(request.method, 'POST');
        expect(request.url.path, '/api/training/assess');
        expect(jsonDecode(request.body), {'run_id': 'run-1'});
        return http.Response(
          jsonEncode(spreadFixture()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final site = (await api.trainingSites()).single;
    final result = await api.assessTraining(site, site.center, 90, 'run-1');
    expect(result.site.id, site.id);
    api.dispose();
  });

  test(
    'API sends explicit coordinates and keeps experimental geography typed',
    () async {
      final site = SpreadSite.fromJson(
        spreadFixture()['site'] as Map<String, dynamic>,
      );
      final api = SpreadApi(
        Uri.parse('http://localhost:8081'),
        client: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/spread');
          expect(jsonDecode(request.body)['longitude'], 35.47588);
          return http.Response(
            jsonEncode(spreadFixture()),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final result = await api.assess(
        site,
        const LatLng(49.346809, 35.47588),
        90,
      );
      expect(result.patches.single.until, 1800);
      expect(result.patches.single.points.first.latitude, 49.346);
      expect(result.targets.single.deadline, 1680);
      expect(site.contains(const LatLng(49.346809, 35.47588)), isTrue);
      expect(site.contains(const LatLng(50.45, 30.52)), isFalse);
      api.dispose();
    },
  );

  test('weather failure is returned as a usable message instead of a fabricated assessment', () async {
    final site = SpreadSite.fromJson(
      spreadFixture()['site'] as Map<String, dynamic>,
    );
    final api = SpreadApi(
      Uri.parse('http://localhost'),
      client: MockClient(
        (request) async => http.Response(
          jsonEncode({'error': 'Погода недоступна'}),
          503,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );
    await expectLater(
      api.assess(site, site.center, 90),
      throwsA(
        isA<AssessmentFailure>().having(
          (error) => error.message,
          'message',
          'Погода недоступна',
        ),
      ),
    );
    api.dispose();
  });
}
