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
    : locality = json['locality'] as String,
      destination = json['destination'] as String,
      pickupName = (json['boarding'] as Json)['name'] as String,
      pickupAddress = (json['boarding'] as Json)['address'] as String,
      scheduledDeparture = DateTime.parse(json['departure_at'] as String),
      estimatedDeparture = _readTime(json['estimated_departure_at']),
      status = TransportTripStatus.values.byName(json['status'] as String);

  final String locality;
  final String destination;
  final String pickupName;
  final String pickupAddress;
  final DateTime scheduledDeparture;
  final DateTime? estimatedDeparture;
  final TransportTripStatus status;
}

DateTime? _readTime(Object? raw) =>
    raw == null ? null : DateTime.parse(raw as String);

class TransportBoard {
  const TransportBoard.unconfigured()
    : status = TransportStatus.notConfigured,
      source = null,
      publishedAt = null,
      validUntil = null,
      trips = const [];

  TransportBoard.fromJson(Json json)
    : status = TransportStatus.parse(json['status'] as String),
      source = json['source'] == null
          ? null
          : PublishedTransportSource.fromJson(json['source'] as Json),
      publishedAt = _readTime(json['published_at']),
      validUntil = _readTime(json['valid_until']),
      trips = (json['trips'] as List)
          .cast<Json>()
          .map(PublishedTrip.fromJson)
          .toList() {
    if (source != null ||
        status == TransportStatus.current ||
        status == TransportStatus.stale) {
      final published = publishedAt;
      final expires = validUntil;
      if (source == null ||
          published == null ||
          expires == null ||
          !expires.isAfter(published)) {
        throw const FormatException('Invalid transport publication metadata');
      }
    }
  }

  final TransportStatus status;
  final PublishedTransportSource? source;
  final DateTime? publishedAt;
  final DateTime? validUntil;
  final List<PublishedTrip> trips;

  TransportStatus statusAt(DateTime now) =>
      status == TransportStatus.current && !now.isBefore(validUntil!)
      ? TransportStatus.stale
      : status;
}
