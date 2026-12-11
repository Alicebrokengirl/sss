import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'monitoring_widgets.dart' show MonitorColors;
import 'transport_data.dart';

class TransportScreen extends StatefulWidget {
  const TransportScreen({super.key, required this.load});

  final Future<TransportBoard> Function() load;

  @override
  State<TransportScreen> createState() => _TransportScreenState();
}

class _TransportScreenState extends State<TransportScreen>
    with WidgetsBindingObserver {
  TransportBoard? _board;
  Timer? _expiry;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _expiry?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    _expiry?.cancel();
    setState(() {
      _loading = true;
      _failed = false;
      _board = null;
    });
    try {
      final board = await widget.load();
      if (!mounted) return;
      setState(() => _board = board);
      final now = DateTime.now();
      if (board.statusAt(now) == TransportStatus.current) {
        _expiry = Timer(board.validUntil!.difference(now), () {
          if (mounted) setState(() {});
        });
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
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

  String _formatTime(DateTime value) =>
      DateFormat('dd.MM.yyyy · HH:mm', 'uk').format(value.toLocal());

  @override
  Widget build(BuildContext context) {
    final board = _board;
    final status = board?.statusAt(DateTime.now());
    final typography = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        title: const Text('Рейси громади'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _refresh,
            tooltip: 'Оновити рейси',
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
                Text('Евакуаційні автобуси', style: typography.headlineSmall),
                const SizedBox(height: 8),
                const Text(
                  'Розклад і стан рейсів за повідомленням громади або перевізника. '
                  'Перед виїздом перевірте останнє повідомлення джерела.',
                ),
                const SizedBox(height: 18),
                if (_loading)
                  const LinearProgressIndicator(
                    semanticsLabel: 'Завантаження рейсів',
                  )
                else if (_failed || status == TransportStatus.unavailable)
                  const Text('Не вдалося отримати дані про рейси.')
                else if (status == TransportStatus.notConfigured)
                  const Text('Офіційне джерело рейсів ще не підключено.')
                else if (status == TransportStatus.stale)
                  const Text(
                    'Термін дії публікації минув. Рейси приховано до оновлення.',
                  )
                else if (status == TransportStatus.current &&
                    board!.trips.isEmpty)
                  const Text('У поточній публікації немає рейсів.'),
                if (!_loading &&
                    (status != TransportStatus.current || board!.trips.isEmpty))
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.route_outlined),
                        label: const Text('До моделі евакуації'),
                      ),
                    ),
                  ),
                if (board?.source
                    case final PublishedTransportSource source) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Джерело: ${source.name}',
                    style: typography.titleMedium,
                  ),
                  Text('Опубліковано: ${_formatTime(board!.publishedAt!)}'),
                  Text(
                    'Дійсно до: ${_formatTime(board.validUntil!)}. Час пристрою.',
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => _openSource(source.url),
                      label: const Text('Відкрити джерело'),
                    ),
                  ),
                ],
                if (status == TransportStatus.current)
                  for (final trip in board!.trips)
                    Card(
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
                              trip.status.label,
                              style: typography.labelLarge?.copyWith(
                                color: MonitorColors.ink,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text('Посадка: ${trip.pickupName}'),
                            Text(trip.pickupAddress),
                            Text(
                              'За розкладом: ${_formatTime(trip.scheduledDeparture)}',
                            ),
                            if (trip.estimatedDeparture
                                case final DateTime estimate)
                              Text('Оновлений час: ${_formatTime(estimate)}'),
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
