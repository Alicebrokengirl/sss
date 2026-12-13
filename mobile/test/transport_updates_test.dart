import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/transport_data.dart';
import 'package:last_bus/transport_updates.dart';

TransportBoard publication({
  int departure = 90,
  int valid = 120,
  bool delayWithoutEstimate = false,
}) {
  final checked = DateTime.utc(2026, 12, 11, 10);
  String time(int seconds) =>
      checked.add(Duration(seconds: seconds)).toIso8601String();
  return TransportBoard.fromJson({
    'status': 'current',
    'checked_at': time(0),
    'published_at': time(-60),
    'valid_until': time(valid),
    'source': {'name': 'Тест', 'url': 'https://publisher.example/transport'},
    'trips': [
      {
        'id': 'trip-1',
        'locality': 'Маяки',
        'destination': 'Умовний пункт',
        'boarding': {
          'name': 'Місце А',
          'address': 'Умовна адреса',
          'latitude': 46.418,
          'longitude': 30.278,
        },
        'departure_at': time(departure),
        'status': delayWithoutEstimate ? 'delayed' : 'scheduled',
      },
    ],
  });
}

void main() {
  test(
    'pins expire by server time even when the phone clock is different',
    () async {
      var elapsed = Duration.zero;
      final store = TransportUpdates(
        () async => publication(departure: 15, valid: 45),
        elapsed: () => elapsed,
      );
      addTearDown(store.dispose);
      await store.refresh();
      expect(store.activePickups, hasLength(1));
      elapsed = const Duration(seconds: 15);
      expect(store.trips.single.departureTimePassed(store.now), isTrue);
      expect(store.activePickups, isEmpty);
      elapsed = const Duration(seconds: 45);
      expect(store.status, TransportStatus.stale);
      expect(store.trips, isEmpty);
    },
  );

  test(
    'failed and overdue checks immediately stop publishing active pickups',
    () async {
      var elapsed = Duration.zero;
      var broken = false;
      final store = TransportUpdates(() async {
        if (broken) throw StateError('offline');
        return publication();
      }, elapsed: () => elapsed);
      addTearDown(store.dispose);
      await store.refresh();
      elapsed = TransportUpdates.maxUnverifiedAge;
      expect(store.status, TransportStatus.unavailable);
      expect(store.activePickups, isEmpty);
      await store.refresh();
      expect(store.activePickups, hasLength(1));
      broken = true;
      await store.refresh();
      expect(store.activePickups, isEmpty);
      expect(store.lastCheckedAt, DateTime.utc(2026, 12, 11, 10));
    },
  );

  test('background-to-foreground requires a fresh check even with a request in flight', () async {
    final requests = <Completer<TransportBoard>>[];
    final store = TransportUpdates(() {
      final request = Completer<TransportBoard>();
      requests.add(request);
      return request.future;
    }, elapsed: () => Duration.zero);
    addTearDown(store.dispose);
    store.setActive(true);
    requests[0].complete(publication());
    await Future<void>.delayed(Duration.zero);
    expect(store.activePickups, hasLength(1));
    final pending = store.refresh();
    store.setActive(false);
    store.setActive(true);
    expect(store.activePickups, isEmpty);
    requests[1].complete(publication());
    await pending;
    expect(store.activePickups, isEmpty);
    requests[2].complete(publication(delayWithoutEstimate: true));
    await Future<void>.delayed(Duration.zero);
    expect(store.trips.single.status, TransportTripStatus.delayed);
    expect(store.activePickups, isEmpty);
  });
}
