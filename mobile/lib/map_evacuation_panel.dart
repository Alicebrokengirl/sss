import 'package:flutter/material.dart';

import 'monitoring_widgets.dart';
import 'scenario_data.dart' show modelTime;
import 'spread_data.dart';

const evacuationOutboundColor = Color(0xff006b61);
const evacuationInboundColor = Color(0xff345f9c);

class MapEvacuationPanel extends StatelessWidget {
  const MapEvacuationPanel({
    super.key,
    required this.result,
    required this.selected,
    required this.onSelect,
    required this.onFocus,
  });

  final MapEvacuation result;
  final EvacuationPlan? selected;
  final ValueChanged<EvacuationPlan> onSelect;
  final ValueChanged<EvacuationPlan> onFocus;

  @override
  Widget build(BuildContext context) {
    final plan = selected;
    final best = result.best;
    final total = result.total;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'План евакуації',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            if (result.message case final String message)
              Text(message)
            else ...[
              Text(
                '${result.name} · $total людей · 1 автобус на ${result.busSeats} місць',
              ),
              const Text(
                'Пілотний розрахунок: групи людей і місця посадки умовні. '
                'Можливість зупинки автобуса, стан доріг і рейси не підтверджені.',
                style: TextStyle(fontSize: 12, color: MonitorColors.muted),
              ),
              const SizedBox(height: 10),
              if (best == null)
                Text(
                  result.refugeAvailable
                      ? 'Немає здійсненного рейсу за цих умов. Нікого не вивезено.'
                      : 'Пункт прийому під загрозою в межах сценарію. Нікого не вивезено.',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.error,
                  ),
                )
              else
                Text(
                  best.delivered == total
                      ? 'Усіх $total можна вивезти за моделлю.'
                      : 'Усіх вивезти не вдається: максимум ${best.delivered} з $total.',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              if (result.recommended.length > 1)
                const Text('Кілька місць посадки мають однаковий результат.'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final option in result.plans)
                    ChoiceChip(
                      label: Text(
                        '${option.pickup.name} · ${option.delivered}',
                      ),
                      selected: option.id == plan?.id,
                      onSelected: (_) => onSelect(option),
                    ),
                ],
              ),
              if (plan != null) ...[
                const SizedBox(height: 10),
                Text(
                  result.recommended.contains(plan.id)
                      ? 'Найкраща посадка: ${plan.pickup.name}'
                      : 'Варіант посадки в моделі: ${plan.pickup.name}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (result.nearest.contains(plan.id))
                  const Text('Найменший середній час пішого підходу.'),
                Text(
                  'Прибудуть до пункту прийому: ${plan.delivered} із $total.',
                ),
                if (plan.trips.isNotEmpty) ...[
                  Text('Останнє прибуття: ${modelTime(plan.lastArrival)}.'),
                  Text(
                    plan.margin == null
                        ? 'Для використаних ділянок немає модельного дедлайну в межах розрахунку.'
                        : 'Найменший запас на дорозі та місці посадки: ${modelTime(plan.margin)}.',
                  ),
                  TextButton.icon(
                    onPressed: () => onFocus(plan),
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Показати маршрут на карті'),
                  ),
                  const Text(
                    'Синій пунктир — подача автобуса; зелена лінія — рейс до пункту прийому.',
                    style: TextStyle(fontSize: 12, color: MonitorColors.muted),
                  ),
                  ExpansionTile(
                    key: ValueKey('evacuation-trips-${plan.id}'),
                    title: const Text('Рейси й час від початку оцінки'),
                    tilePadding: EdgeInsets.zero,
                    children: [
                      for (final (index, trip) in plan.trips.indexed)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Рейс ${index + 1} · ${trip.people} осіб',
                          ),
                          subtitle: Text(
                            'Подача ${modelTime(trip.pickupArrival)} · '
                            'виїзд ${modelTime(trip.departure)} · '
                            'прибуття ${modelTime(trip.arrival)}',
                          ),
                        ),
                    ],
                  ),
                ],
                if (plan.unserved.isNotEmpty) ...[
                  const Text(
                    'Не вивезені за групами',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  for (final group in plan.unserved)
                    Text(
                      '${group['name']}: ${group['people']}'
                      '${group['unreachable'] == 0 ? '' : ' · не дісталися посадки: ${group['unreachable']}'}',
                    ),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}
