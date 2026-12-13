import 'package:flutter/material.dart';

import 'language.dart';

import 'package:url_launcher/url_launcher.dart';

import 'monitoring_widgets.dart' show MonitorColors;
import 'transport_data.dart';
import 'transport_summary.dart';
import 'transport_updates.dart';

class TransportScreen extends StatefulWidget {
  const TransportScreen({super.key, required this.load})
    : updates = null,
      selectedTripId = null,
      onShowPickup = null;

  const TransportScreen.onMap({
    super.key,
    required this.updates,
    this.selectedTripId,
    required this.onShowPickup,
  }) : load = null;

  final Future<TransportBoard> Function()? load;
  final TransportUpdates? updates;
  final String? selectedTripId;
  final ValueChanged<PublishedTrip>? onShowPickup;

  @override
  State<TransportScreen> createState() => _TransportScreenState();
}

class _TransportScreenState extends State<TransportScreen>
    with WidgetsBindingObserver {
  late final TransportUpdates _updates;
  bool get _ownsUpdates => widget.updates == null;

  @override
  void initState() {
    super.initState();
    _updates = widget.updates ?? TransportUpdates(widget.load!);
    if (_ownsUpdates) {
      WidgetsBinding.instance.addObserver(this);
      _updates.setActive(true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _updates.setActive(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    if (_ownsUpdates) {
      WidgetsBinding.instance.removeObserver(this);
      _updates.dispose();
    }
    super.dispose();
  }

  Future<void> _openSource(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The native launcher may not be available on every device.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не вдалося відкрити джерело.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _updates,
    builder: (context, _) => _buildBoard(context),
  );

  Widget _buildBoard(BuildContext context) {
    final board = _updates.board;
    final status = _updates.status;
    final active = _updates.activePickups.map((trip) => trip.id).toSet();
    final trips = _updates.trips;
    final selected = trips
        .where((trip) => trip.id == widget.selectedTripId)
        .firstOrNull;
    final visible = [?selected, ...trips.where((trip) => trip != selected)];
    final typography = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        title: Text(context.tr('Рейси громади', 'Community buses')),
        actions: [
          IconButton(
            onPressed: _updates.loading ? null : _updates.refresh,
            tooltip: context.tr('Оновити рейси', 'Refresh timetable'),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Text(
                  context.tr('Евакуаційні автобуси', 'Evacuation buses'),
                  style: typography.headlineSmall,
                ),
                const SizedBox(height: 8),
                if (board?.isDemo == true)
                  Text(
                    context.tr(
                      'Навчальний пілот · умовні рейси',
                      'Training pilot · simulated trips',
                    ),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  )
                else
                  Text(
                    context.tr(
                      'Розклад і стан рейсів за повідомленням громади або перевізника. '
                          'Перед виїздом перевірте останнє повідомлення джерела.',
                      'Timetable and service status from the community or carrier. Check the latest announcement before travelling.',
                    ),
                  ),
                const SizedBox(height: 18),
                if (_updates.loading)
                  LinearProgressIndicator(
                    semanticsLabel: context.tr(
                      'Завантаження рейсів',
                      'Loading trips…',
                    ),
                  ),
                if (status == TransportStatus.unavailable)
                  Text(
                    context.tr(
                      'Не вдалося перевірити актуальність розкладу. Посадки приховано до оновлення.',
                      'Cannot verify timetable. Pickups hidden until refreshed.',
                    ),
                  )
                else if (status == TransportStatus.notConfigured)
                  Text(
                    context.tr(
                      'Офіційне джерело рейсів ще не підключено.',
                      'No official timetable source connected.',
                    ),
                  )
                else if (status == TransportStatus.stale)
                  Text(
                    context.tr(
                      'Термін дії публікації минув. Рейси приховано до оновлення.',
                      'Timetable expired. Trips hidden until refreshed.',
                    ),
                  )
                else if (status == TransportStatus.current && trips.isEmpty)
                  Text(
                    context.tr(
                      'У поточній публікації немає рейсів.',
                      'No trips are listed.',
                    ),
                  ),
                if (_updates.lastCheckedAt case final DateTime time)
                  Text(
                    '${context.tr('Остання успішна перевірка API', 'Last successful check')}: ${transportClock(time)}.',
                  ),
                if (status == TransportStatus.current &&
                    widget.selectedTripId != null &&
                    selected == null &&
                    trips.isNotEmpty)
                  Text(
                    context.tr(
                      'Вибраного рейсу більше немає в публікації.',
                      'The selected trip is no longer listed.',
                    ),
                  ),
                if (!_updates.loading && trips.isEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.route_outlined),
                        label: Text(
                          widget.onShowPickup == null
                              ? context.tr(
                                  'До моделі евакуації',
                                  'Evacuation model',
                                )
                              : context.tr('До карти пожеж', 'Back to map'),
                        ),
                      ),
                    ),
                  ),
                if (board?.source
                    case final PublishedTransportSource source) ...[
                  const SizedBox(height: 12),
                  Text(
                    '${context.tr('Джерело', 'Source')}: ${source.name}',
                    style: typography.titleMedium,
                  ),
                  Text(
                    '${context.tr('Опубліковано', 'Published')}: ${transportClock(board!.publishedAt!)}',
                  ),
                  Text(
                    context.tr(
                      'Дійсно до: ${transportClock(board.validUntil!)}. Місцевий час пристрою.',
                      'Valid until ${transportClock(board.validUntil!)} · device time.',
                    ),
                  ),
                  if (board.isDemo == false)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () => _openSource(source.url),
                        label: Text(
                          context.tr('Відкрити джерело', 'Open source'),
                        ),
                      ),
                    ),
                ],
                for (final trip in visible)
                  Card(
                    key: ValueKey('published-trip-${trip.id}'),
                    margin: const EdgeInsets.only(top: 10),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${trip.locality} → ${trip.destination}',
                            style: typography.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            trip.departureTimePassed(_updates.now)
                                ? context.tr(
                                    'Час відправлення минув · фактичний виїзд не підтверджено',
                                    'Departure time passed · actual departure unconfirmed',
                                  )
                                : context.tr(
                                    trip.status.label,
                                    trip.status.name,
                                  ),
                            style: typography.labelLarge?.copyWith(
                              color: MonitorColors.ink,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '${context.tr('Посадка', 'Pickup')}: ${trip.pickupName}',
                          ),
                          Text(trip.pickupAddress),
                          Text(
                            '${context.tr('За розкладом', 'Scheduled')}: ${transportClock(trip.scheduledDeparture)}',
                          ),
                          if (trip.estimatedDeparture
                              case final DateTime estimate)
                            Text(
                              '${context.tr('Оновлений час', 'Updated')}: ${transportClock(estimate)}',
                            ),
                          if (!active.contains(trip.id) &&
                              trip.status == TransportTripStatus.delayed &&
                              trip.estimatedDeparture == null)
                            Text(
                              context.tr(
                                'Новий час виїзду не опубліковано.',
                                'New departure time pending.',
                              ),
                            ),
                          if (trip.pickupPoint == null &&
                              (trip.status == TransportTripStatus.scheduled ||
                                  trip.status == TransportTripStatus.delayed))
                            Text(
                              context.tr(
                                'Публікатор не додав координати посадки.',
                                'No pickup coordinates provided.',
                              ),
                            ),
                          if (widget.onShowPickup != null &&
                              active.contains(trip.id))
                            TextButton.icon(
                              onPressed: () => widget.onShowPickup!(trip),
                              icon: const Icon(Icons.location_on_outlined),
                              label: Text(
                                context.tr(
                                  'Показати посадку на карті',
                                  'Show pickup on map',
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
