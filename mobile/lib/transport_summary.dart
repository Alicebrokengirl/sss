import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'transport_data.dart';
import 'transport_updates.dart';
import 'language.dart';

String transportClock(DateTime value) =>
    DateFormat('dd.MM.yyyy · HH:mm', 'uk').format(value.toLocal());

class TransportSummary extends StatelessWidget {
  const TransportSummary({
    super.key,
    required this.updates,
    required this.onOpen,
  });

  final TransportUpdates updates;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updates,
    builder: (context, _) {
      final trips = updates.trips;
      final count = updates.activePickups
          .map((trip) => trip.pickupPoint)
          .toSet()
          .length;
      final demo = updates.board?.isDemo == true;
      final label = switch (updates.status) {
        null => 'Перевіряємо розклад…',
        TransportStatus.notConfigured => 'Джерело розкладу ще не підключене',
        TransportStatus.unavailable => 'Не вдалося перевірити актуальність',
        TransportStatus.stale => 'Публікація прострочена',
        TransportStatus.current when trips.isEmpty =>
          'В актуальній публікації немає рейсів',
        TransportStatus.current when count == 0 =>
          'Немає активних посадок із координатами',
        TransportStatus.current => '$count · активні пункти посадки',
      };
      return Card(
        color: demo ? const Color(0xfffff5e6) : const Color(0xfff1f0f9),
        child: ListTile(
          leading: const Icon(Icons.directions_bus_outlined),
          title: Text(
            demo
                ? context.tr('Рейси громади · тест', 'Community buses · demo')
                : context.tr('Рейси громади', 'Community buses'),
          ),
          subtitle: Text(
            context.tr(label, switch (updates.status) {
              null => 'Checking timetable…',
              TransportStatus.notConfigured => 'No timetable source connected',
              TransportStatus.unavailable => 'Unable to verify service',
              TransportStatus.stale => 'Timetable expired',
              TransportStatus.current => '$count active pickup locations',
            }),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: onOpen,
        ),
      );
    },
  );
}
