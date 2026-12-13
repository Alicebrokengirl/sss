import 'package:flutter/material.dart';

import 'monitoring_widgets.dart';
import 'scenario_data.dart' show modelTime;
import 'spread_data.dart';
import 'language.dart';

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
              context.tr('План евакуації', 'Evacuation plan'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            if (result.message case final String message)
              Text(
                context.tr(
                  message,
                  'A verified community plan, bus, passenger groups and accessible routes are required. No modelled trip is available for this location.',
                ),
              )
            else ...[
              Text(
                context.tr(
                  '${result.name} · $total людей · 1 автобус на ${result.busSeats} місць',
                  '${context.place(result.name ?? '')} · $total people · 1 bus with ${result.busSeats} seats',
                ),
              ),
              Text(
                result.sourceUrl == null
                    ? context.tr(
                        'Навчальні дані: місця посадки й групи умовні.',
                        'Simulated groups and pickup points.',
                      )
                    : context.tr(
                        'Джерело плану громади: ${Uri.parse(result.sourceUrl!).host}. '
                            'Перевірено: ${localTime(DateTime.parse(result.sourceCheckedAt!))}. '
                            'Результат — оцінка за сценарієм, рейс не оголошено.',
                        'Source: ${Uri.parse(result.sourceUrl!).host}. Checked ${localTime(DateTime.parse(result.sourceCheckedAt!))}. Model output only, no trip announced.',
                      ),
                style: const TextStyle(
                  fontSize: 12,
                  color: MonitorColors.muted,
                ),
              ),
              const SizedBox(height: 10),
              if (best == null)
                Text(
                  result.refugeAvailable
                      ? context.tr(
                          'Немає здійсненного рейсу за цих умов. Нікого не вивезено.',
                          'No feasible trips. No arrivals.',
                        )
                      : context.tr(
                          'Пункт прийому під загрозою в межах сценарію. Нікого не вивезено.',
                          'The reception point is threatened in this scenario. No arrivals.',
                        ),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.error,
                  ),
                )
              else
                Text(
                  best.delivered == total
                      ? context.tr(
                          'Усіх $total можна вивезти за моделлю.',
                          'All $total people arrive in the model.',
                        )
                      : context.tr(
                          'Усіх вивезти не вдається: максимум ${best.delivered} з $total.',
                          'At most ${best.delivered} of $total people arrive.',
                        ),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              if (result.recommended.length > 1)
                Text(
                  context.tr(
                    'Кілька місць посадки мають однаковий результат.',
                    'Several stops have the same result.',
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final option in result.plans)
                    ChoiceChip(
                      label: Text(
                        '${context.place(option.pickup.name)} · ${option.delivered}',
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
                      ? context.tr(
                          'Найкраща посадка: ${plan.pickup.name}',
                          'Best modelled pickup: ${context.place(plan.pickup.name)}',
                        )
                      : context.tr(
                          'Варіант посадки в моделі: ${plan.pickup.name}',
                          'Alternative pickup: ${context.place(plan.pickup.name)}',
                        ),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (result.nearest.contains(plan.id))
                  Text(
                    context.tr(
                      'Найменший середній час пішого підходу.',
                      'Shortest average walking time.',
                    ),
                  ),
                Text(
                  context.tr(
                    'Прибудуть до пункту прийому: ${plan.delivered} із $total.',
                    'Arrivals: ${plan.delivered} of $total.',
                  ),
                ),
                if (plan.trips.isNotEmpty) ...[
                  Text(
                    '${context.tr('Останнє прибуття', 'Last arrival')}: ${modelTime(plan.lastArrival)}.',
                  ),
                  Text(
                    plan.margin == null
                        ? context.tr(
                            'Для використаних ділянок немає модельного дедлайну в межах розрахунку.',
                            'No modelled deadline within this time horizon.',
                          )
                        : context.tr(
                            'Найменший запас на дорозі та місці посадки: ${modelTime(plan.margin)}.',
                            'Minimum modelled margin: ${modelTime(plan.margin)}.',
                          ),
                  ),
                  TextButton.icon(
                    onPressed: () => onFocus(plan),
                    icon: const Icon(Icons.map_outlined),
                    label: Text(
                      context.tr(
                        'Показати маршрут на карті',
                        'Show route on map',
                      ),
                    ),
                  ),
                  Text(
                    context.tr(
                      'Синій пунктир — подача автобуса; зелена лінія — рейс до пункту прийому.',
                      'Dashed blue: approach. Green: trip to the reception point.',
                    ),
                    style: const TextStyle(
                      fontSize: 12,
                      color: MonitorColors.muted,
                    ),
                  ),
                  ExpansionTile(
                    key: ValueKey('evacuation-trips-${plan.id}'),
                    title: Text(
                      context.tr(
                        'Рейси й час від початку оцінки',
                        'Trips and elapsed time',
                      ),
                    ),
                    tilePadding: EdgeInsets.zero,
                    children: [
                      for (final (index, trip) in plan.trips.indexed)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            context.tr(
                              'Рейс ${index + 1} · ${trip.people} осіб',
                              'Trip ${index + 1} · ${trip.people} people',
                            ),
                          ),
                          subtitle: Text(
                            context.tr(
                              'Подача ${modelTime(trip.pickupArrival)} · '
                                  'виїзд ${modelTime(trip.departure)} · '
                                  'прибуття ${modelTime(trip.arrival)}',
                              'Pickup ${modelTime(trip.pickupArrival)} · departure ${modelTime(trip.departure)} · arrival ${modelTime(trip.arrival)}',
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (plan.unserved.isNotEmpty) ...[
                  Text(
                    context.tr('Не вивезені за групами', 'Unserved groups'),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  for (final group in plan.unserved)
                    Text(
                      '${group['name']}: ${group['people']}'
                      '${group['unreachable'] == 0 ? '' : ' · ${context.tr('не дісталися посадки', 'unable to reach pickup')}: ${group['unreachable']}'}',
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
