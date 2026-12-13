import 'dart:async';

import 'package:flutter/foundation.dart';

import 'transport_data.dart';

/// One publication owner for the map and its community trips screen.
class TransportUpdates extends ChangeNotifier {
  TransportUpdates(
    this.load, {
    this.interval = const Duration(seconds: 30),
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _monotonicClock();

  final Future<TransportBoard> Function() load;
  final Duration interval;
  final Duration Function() _elapsed;
  static const maxUnverifiedAge = Duration(seconds: 60);
  Duration? _lastCheck;
  DateTime? _clockAnchor;
  TransportBoard? _board;
  Timer? _poll;
  Timer? _deadline;
  bool _loading = false;
  bool _failed = false;
  bool _disposed = false;
  bool _needsFreshCheck = true;
  bool _active = false;
  int _generation = 0;

  static Duration Function() _monotonicClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  TransportBoard? get board => _board;
  bool get loading => _loading;
  DateTime? get lastCheckedAt => _clockAnchor;
  Duration get _age =>
      _lastCheck == null ? Duration.zero : _elapsed() - _lastCheck!;
  DateTime get now => _clockAnchor?.add(_age) ?? DateTime.now().toUtc();
  TransportStatus? get status {
    if (_failed) return TransportStatus.unavailable;
    final publishedStatus = _board?.statusAt(now);
    if (publishedStatus == TransportStatus.current &&
        (_needsFreshCheck || _age >= maxUnverifiedAge)) {
      return TransportStatus.unavailable;
    }
    return publishedStatus;
  }

  List<PublishedTrip> get trips =>
      status == TransportStatus.current ? _board!.trips : const [];
  Iterable<PublishedTrip> get activePickups {
    final time = now;
    return trips.where((trip) => trip.canShowPickup(time));
  }

  void setActive(bool active) {
    if (_disposed || _active == active) return;
    _active = active;
    _poll?.cancel();
    if (!active) {
      _generation++;
      _needsFreshCheck = true;
      notifyListeners();
      return;
    }
    unawaited(refresh());
    _poll = Timer.periodic(interval, (_) => unawaited(refresh()));
  }

  Future<void> refresh() async {
    if (_loading || _disposed) return;
    final generation = _generation;
    _loading = true;
    notifyListeners();
    try {
      final next = await load();
      if (_disposed || generation != _generation) return;
      _board = next;
      _lastCheck = _elapsed();
      _clockAnchor = next.checkedAt ?? DateTime.now().toUtc();
      _failed = false;
      _needsFreshCheck = false;
    } catch (_) {
      if (_disposed || generation != _generation) return;
      _failed = true;
    } finally {
      if (!_disposed) {
        _loading = false;
        _scheduleDeadline();
        notifyListeners();
        if (_active && generation != _generation) unawaited(refresh());
      }
    }
  }

  void _scheduleDeadline() {
    _deadline?.cancel();
    if (status != TransportStatus.current) return;
    final time = now;
    var next = _board!.validUntil!;
    final recheckAt = _clockAnchor!.add(maxUnverifiedAge);
    if (recheckAt.isBefore(next)) next = recheckAt;
    for (final trip in _board!.trips.where(
      (trip) => trip.canShowPickup(time),
    )) {
      final end = trip.boardingEnds;
      if (end != null && end.isBefore(next)) next = end;
    }
    _deadline = Timer(next.difference(time), () {
      _scheduleDeadline();
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _deadline?.cancel();
    super.dispose();
  }
}
