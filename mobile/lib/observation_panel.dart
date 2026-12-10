import 'package:flutter/material.dart';

import 'design_system.dart';
import 'scenario_data.dart';

class ObservationPanel extends StatelessWidget {
  const ObservationPanel({
    super.key,
    required this.snapshot,
    required this.appliedToModel,
  });
  final ObservationSnapshot snapshot;
  final bool appliedToModel;

  @override
  Widget build(BuildContext context) {
    final weather = snapshot.weather;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const StatusPill(icon: Icons.satellite_alt, text: 'АРХІВНІ ДАНІ'),
            const SizedBox(height: 10),
            Text(
              'Спостереження та джерела',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text('Початок відліку · ${snapshot.alertAt}'),
            Text(
              'Термоточок у межах карти до старту: ${snapshot.hotspots.length}',
            ),
            if (snapshot.hotspots.isEmpty)
              const Text(
                'Цей знімок не містить термоточок у межах карти. Це не доводить відсутність пожежі.',
              ),
            if (weather != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  MetricTile('${weather['temperature_c']} °C', 'Температура'),
                  MetricTile(
                    '${weather['wind_speed_m_per_s']} м/с',
                    'Вітер на висоті 10 м',
                  ),
                  MetricTile(
                    '${weather['relative_humidity_pct']} %',
                    'Відносна вологість',
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Open-Meteo / ERA5 · ${weather['valid_at']} · реаналіз, не прогноз, доступний у минулому.',
              ),
            ],
            const SizedBox(height: 10),
            Text(
              appliedToModel
                  ? 'У розрахунку використано обрану термоточку та напрямок вітру, якщо погода є у знімку. '
                        'Час виявлення як початок горіння — припущення; швидкості поширення й евакуаційні параметри залишаються сценарними.'
                  : 'Спостереження показано для контексту. Умови цього демонстраційного сценарію не підміняються автоматично.',
            ),
            ExpansionTile(
              key: PageStorageKey('sources-${snapshot.alertAt}'),
              tilePadding: EdgeInsets.zero,
              title: const Text('Походження даних'),
              children: [
                Text('Знімок збережено · ${snapshot.capturedAt}'),
                for (final source in snapshot.sources)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(source['name'] as String),
                    subtitle: SelectableText(
                      '${source['url']}\nSHA-256: ${source['sha256']}',
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
