import 'dart:math' as math;

import 'scenario_data.dart';

enum BusStage {
  ready,
  inbound,
  queue,
  boarding,
  outbound,
  turnaround,
  finished,
}

class BusSnapshot {
  const BusSnapshot({
    required this.position,
    required this.stage,
    required this.delivered,
    required this.onboard,
    required this.tripNumber,
  });

  final Point position;
  final BusStage stage;
  final int delivered;
  final int onboard;
  final int tripNumber;

  String get label => switch (stage) {
    BusStage.ready => 'Автобус готовий до виїзду',
    BusStage.inbound => 'Рейс $tripNumber · подача автобуса',
    BusStage.queue => 'Рейс $tripNumber · очікування в дорожній черзі',
    BusStage.boarding => 'Рейс $tripNumber · очікування та посадка',
    BusStage.outbound => 'Рейс $tripNumber · до пункту прийому',
    BusStage.turnaround => 'Висадка та розворот',
    BusStage.finished => 'Усі заплановані рейси завершено',
  };
}

/// Рівномірний рух уздовж довжини геометрії, а не кількості її вершин.
/// Тривалість проїзду задана моделлю; локальні прискорення не моделюються.
Point positionOnLeg(Village village, RoadLeg leg, double time) {
  final road = village.roads.firstWhere((road) => road.id == leg.road);
  var points = road.geometry.isEmpty
      ? road.ends.map((id) => village.nodes[id]!.point).toList()
      : road.geometry;
  if (road.ends.first != leg.start) points = points.reversed.toList();
  final progress = leg.exited == leg.entered
      ? 1.0
      : ((time - leg.entered) / (leg.exited - leg.entered)).clamp(0.0, 1.0);
  final lengths = <double>[
    for (var i = 1; i < points.length; i++)
      math.sqrt(
        math.pow(points[i].x - points[i - 1].x, 2) +
            math.pow(points[i].y - points[i - 1].y, 2),
      ),
  ];
  var remaining = lengths.fold(0.0, (sum, length) => sum + length) * progress;
  for (var i = 0; i < lengths.length; i++) {
    if (remaining <= lengths[i] && lengths[i] > 0) {
      final fraction = remaining / lengths[i];
      return Point(
        points[i].x + (points[i + 1].x - points[i].x) * fraction,
        points[i].y + (points[i + 1].y - points[i].y) * fraction,
      );
    }
    remaining -= lengths[i];
  }
  return points.last;
}

/// Відтворення готового плану. Люди доставлені лише після arrival_s.
BusSnapshot? busAt(Village village, Plan? plan, double time) {
  if (plan == null || plan.trips.isEmpty) return null;
  final delivered = plan.trips
      .where((trip) => trip.arrival <= time)
      .fold(0, (sum, trip) => sum + trip.passengers);
  var position = village.nodes[village.garage]!.point;
  BusSnapshot snapshot(BusStage stage, int index, {int onboard = 0}) =>
      BusSnapshot(
        position: position,
        stage: stage,
        delivered: delivered,
        onboard: onboard,
        tripNumber: index + 1,
      );
  for (final (index, trip) in plan.trips.indexed) {
    if (time < trip.start) {
      return snapshot(index == 0 ? BusStage.ready : BusStage.turnaround, index);
    }
    if (time >= trip.arrival) {
      position = village.nodes[village.refuge]!.point;
      continue;
    }
    for (final leg in [...trip.inbound, ...trip.outbound]) {
      if (time >= leg.arrived && time < leg.exited) {
        position = positionOnLeg(village, leg, time);
        final outbound = time >= trip.departure;
        return snapshot(
          time < leg.entered
              ? BusStage.queue
              : outbound
              ? BusStage.outbound
              : BusStage.inbound,
          index,
          onboard: outbound ? trip.passengers : 0,
        );
      }
    }
    position = village.nodes[plan.stop]!.point;
    return snapshot(BusStage.boarding, index);
  }
  return snapshot(BusStage.finished, plan.trips.length - 1);
}

class SimulationEvent {
  const SimulationEvent(this.time, this.label, {this.isThreat = false});

  final int time;
  final String label;
  final bool isThreat;
}

List<SimulationEvent> simulationEvents(
  Village village,
  ScenarioResult result,
  Plan? plan,
) {
  final events = <SimulationEvent>[
    for (final event in result.threat?.events ?? <ThreatEvent>[])
      SimulationEvent(
        event.time,
        '${event.kind == 'road' ? 'Перекриття' : 'Втрата доступності'}: ${event.name(village)}',
        isThreat: true,
      ),
    for (final (index, trip) in (plan?.trips ?? <Trip>[]).indexed) ...[
      SimulationEvent(trip.pickup, 'Рейс ${index + 1} · автобус на зупинці'),
      SimulationEvent(
        trip.departure,
        'Рейс ${index + 1} · виїзд із ${trip.passengers} пас.',
      ),
      SimulationEvent(
        trip.arrival,
        'Рейс ${index + 1} · ${trip.passengers} людей доставлено',
      ),
    ],
  ];
  events.sort((a, b) {
    final byTime = a.time.compareTo(b.time);
    return byTime != 0 ? byTime : a.label.compareTo(b.label);
  });
  return events;
}
