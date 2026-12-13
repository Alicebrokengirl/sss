import 'package:latlong2/latlong.dart';

import 'scenario_data.dart' show Json;

enum TransportStatus {
  notConfigured,
  unavailable,
  stale,
  current;

  static TransportStatus parse(String value) => switch (value) {
    'not_configured' => notConfigured,
    'unavailable' => unavailable,
    'stale' => stale,
    'current' => current,
    _ => throw const FormatException('Unknown transport feed status'),
  };
}

enum TransportTripStatus {
  scheduled('Заплановано'),
  delayed('Затримано'),
  departed('Виїхав'),
  cancelled('Скасовано');

  const TransportTripStatus(this.label);
  final String label;
}

class PublishedTransportSource {
  PublishedTransportSource.fromJson(Json json)
    : name = json['name'] as String,
      url = Uri.parse(json['url'] as String) {
    if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty) {
      throw const FormatException('Invalid transport source URL');
    }
  }

  final String name;
  final Uri url;
}

class PublishedTrip {
  PublishedTrip.fromJson(Json json)
    : id = json['id'] as String,
      locality = json['locality'] as String,
      destination = json['destination'] as String,
      pickupName = (json['boarding'] as Json)['name'] as String,
      pickupAddress = (json['boarding'] as Json)['address'] as String,
      pickupPoint = _pickupPoint(json['boarding'] as Json),
      scheduledDeparture = _timeWithOffset(json['departure_at'] as String),
      estimatedDeparture = _readTime(json['estimated_departure_at']),
      status = TransportTripStatus.values.byName(json['status'] as String);

  final String id;
  final String locality;
  final String destination;
  final String pickupName;
  final String pickupAddress;
  final LatLng? pickupPoint;
  final DateTime scheduledDeparture;
  final DateTime? estimatedDeparture;
  final TransportTripStatus status;

  DateTime? get boardingEnds => switch (status) {
    TransportTripStatus.scheduled => scheduledDeparture,
    TransportTripStatus.delayed => estimatedDeparture,
    _ => null,
  };

  bool departureTimePassed(DateTime now) =>
      boardingEnds != null && !now.isBefore(boardingEnds!);

  bool canShowPickup(DateTime now) {
    final end = boardingEnds;
    return pickupPoint != null &&
        (status == TransportTripStatus.scheduled ||
            status == TransportTripStatus.delayed) &&
        end != null &&
        now.isBefore(end);
  }
}

LatLng? _pickupPoint(Json boarding) {
  final lat = boarding['latitude'];
  final lon = boarding['longitude'];
  if (lat == null && lon == null) return null;
  if (lat is! num ||
      lon is! num ||
      !lat.isFinite ||
      !lon.isFinite ||
      lat < -90 ||
      lat > 90 ||
      lon < -180 ||
      lon > 180) {
    throw const FormatException('Invalid pickup coordinates');
  }
  return LatLng(lat.toDouble(), lon.toDouble());
}

DateTime? _readTime(Object? raw) =>
    raw == null ? null : _timeWithOffset(raw as String);

DateTime _timeWithOffset(String value) {
  if (!RegExp(r'(?:Z|[+-]\d{2}:?\d{2})$').hasMatch(value)) {
    throw const FormatException('Transport times must include a UTC offset');
  }
  return DateTime.parse(value).toUtc();
}

class TransportBoard {
  const TransportBoard.unconfigured()
    : status = TransportStatus.notConfigured,
      isDemo = false,
      source = null,
      checkedAt = null,
      publishedAt = null,
      validUntil = null,
      trips = const [];

  TransportBoard.fromJson(Json json)
    : status = TransportStatus.parse(json['status'] as String),
      isDemo = json['is_demo'] == true,
      source = json['source'] == null
          ? null
          : PublishedTransportSource.fromJson(json['source'] as Json),
      checkedAt = _readTime(json['checked_at']),
      publishedAt = _readTime(json['published_at']),
      validUntil = _readTime(json['valid_until']),
      trips = List<PublishedTrip>.unmodifiable(
        (json['trips'] as List).cast<Json>().map(PublishedTrip.fromJson),
      ) {
    if (trips.map((trip) => trip.id).toSet().length != trips.length) {
      throw const FormatException('Duplicate transport trip IDs');
    }
    if (source != null ||
        status == TransportStatus.current ||
        status == TransportStatus.stale) {
      final published = publishedAt;
      final expires = validUntil;
      if (source == null ||
          published == null ||
          expires == null ||
          !expires.isAfter(published) ||
          expires.difference(published) > const Duration(hours: 24) ||
          (status == TransportStatus.current &&
              checkedAt != null &&
              (checkedAt!.isBefore(published) ||
                  !checkedAt!.isBefore(expires)))) {
        throw const FormatException('Invalid transport publication metadata');
      }
    }
  }

  final TransportStatus status;
  final bool isDemo;
  final PublishedTransportSource? source;
  final DateTime? checkedAt;
  final DateTime? publishedAt;
  final DateTime? validUntil;
  final List<PublishedTrip> trips;

  TransportStatus statusAt(DateTime now) =>
      status == TransportStatus.current && !now.isBefore(validUntil!)
      ? TransportStatus.stale
      : status;
}
