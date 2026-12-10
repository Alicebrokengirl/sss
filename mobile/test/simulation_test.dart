import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/scenario_data.dart';
import 'package:last_bus/simulation.dart';

void main() {
  final bundle =
      jsonDecode(File('assets/scenarios.json').readAsStringSync()) as Json;
  final village = Village(bundle['map'] as Json);
  ScenarioResult result(String id) => ScenarioResult(
    (bundle['results'] as List).cast<Json>().firstWhere(
      (item) => (item['scenario'] as Json)['id'] == id,
    ),
  );

  test(
    'delivered changes exactly at arrival, not at boarding or departure',
    () {
      final plan = result('baseline').plans
          .firstWhere((plan) => plan.stop == 'clinic');
      final first = plan.trips.first;
      expect(busAt(village, plan, first.pickup.toDouble())!.delivered, 0);
      expect(
        busAt(village, plan, first.departure.toDouble())!.onboard,
        first.passengers,
      );
      expect(busAt(village, plan, first.arrival - 0.01)!.delivered, 0);
      expect(
        busAt(village, plan, first.arrival.toDouble())!.delivered,
        first.passengers,
      );
      expect(
        busAt(village, plan, first.arrival.toDouble())!.stage,
        BusStage.turnaround,
      );
      final last = plan.trips.last;
      expect(
        busAt(village, plan, last.arrival.toDouble())!.delivered,
        plan.delivered,
      );
      expect(busAt(village, plan, last.arrival.toDouble())!.onboard, 0);
      expect(
        busAt(village, plan, last.arrival.toDouble())!.stage,
        BusStage.finished,
      );
    },
  );

  test('bus waits at the actual queue node before road entry', () {
    final plan = result('baseline').plans
        .firstWhere((plan) => plan.stop == 'school');
    final leg = plan.trips
        .expand((trip) => trip.outbound)
        .firstWhere((leg) => leg.entered > leg.arrived);
    final snapshot = busAt(village, plan, (leg.arrived + leg.entered) / 2)!;
    expect(snapshot.stage, BusStage.queue);
    expect(snapshot.position.x, village.nodes[leg.start]!.point.x);
    expect(snapshot.position.y, village.nodes[leg.start]!.point.y);
    expect(snapshot.onboard, greaterThan(0));
  });

  test('curved geometry uses physical length and supports reverse travel', () {
    final map = Village({
      'width_m': 10,
      'height_m': 40,
      'forest_outline': [],
      'refuge': 'b',
      'bus': {'garage': 'a'},
      'walkways': [],
      'nodes': {
        'a': {
          'name': 'A',
          'kind': 'stop',
          'xy_m': [0, 0],
        },
        'b': {
          'name': 'B',
          'kind': 'refuge',
          'xy_m': [10, 30],
        },
      },
      'roads': [
        {
          'id': 'curve',
          'ends': ['a', 'b'],
          'geometry_xy_m': [
            [0, 0],
            [10, 0],
            [10, 30],
          ],
        },
      ],
    });
    RoadLeg leg(String start, String end) => RoadLeg({
      'road': 'curve',
      'start': start,
      'end': end,
      'arrived_s': 0,
      'entered_s': 10,
      'exited_s': 50,
    });
    // 20 metres of 40: 10 m east, then 10 m south.
    final forward = positionOnLeg(map, leg('a', 'b'), 30);
    expect(forward.x, 10);
    expect(forward.y, 10);
    final reverse = positionOnLeg(map, leg('b', 'a'), 30);
    expect(reverse.x, 10);
    expect(reverse.y, 10);
    expect(positionOnLeg(map, leg('b', 'a'), 0).y, 30);
    expect(positionOnLeg(map, leg('b', 'a'), 50).x, 0);
  });

  test('every bundled road leg starts and ends at its graph nodes', () {
    for (final json in (bundle['results'] as List).cast<Json>()) {
      final scenario = ScenarioResult(json);
      final map = scenario.village ?? village;
      for (final plan in scenario.plans) {
        for (final trip in plan.trips) {
          for (final leg in [...trip.inbound, ...trip.outbound]) {
            final start = positionOnLeg(map, leg, leg.entered.toDouble());
            final end = positionOnLeg(map, leg, leg.exited.toDouble());
            expect(start.x, closeTo(map.nodes[leg.start]!.point.x, 0.001));
            expect(start.y, closeTo(map.nodes[leg.start]!.point.y, 0.001));
            expect(end.x, closeTo(map.nodes[leg.end]!.point.x, 0.001));
            expect(end.y, closeTo(map.nodes[leg.end]!.point.y, 0.001));
          }
        }
      }
    }
  });

  test('no plan produces no bus, but fire closure events remain available', () {
    final scenario = result('natalyne-fire');
    final map = scenario.village!;
    expect(busAt(map, scenario.plans.first, 100), isNull);
    final events = simulationEvents(map, scenario, null);
    expect(events, isNotEmpty);
    expect(events.every((event) => event.isThreat), isTrue);
    expect(
      events.map((event) => event.time),
      orderedEquals(events.map((event) => event.time).toList()..sort()),
    );
  });
}
