import 'package:flutter/material.dart';

import 'design_system.dart';
import 'scenario_data.dart';

/// Спочатку причина та час загрози, потім результат евакуації.
class ThreatPanel extends StatelessWidget {
  const ThreatPanel({super.key, required this.village, required this.result});

  final Village village;
  final ScenarioResult result;

  @override
  Widget build(BuildContext context) {
    final threat = result.threat;
    if (threat == null) return const SizedBox.shrink();
    final conditions = threat.conditions;
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '01 / ПОЖЕЖНА ЗАГРОЗА',
              style: theme.textTheme.labelSmall?.copyWith(
                color: AppColors.muted,
                letterSpacing: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              conditions == null
                  ? 'Задані перекриття'
                  : 'Недоступний осередок → загроза дорогам',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(result.scenario.description, style: theme.textTheme.bodySmall),
            if (conditions != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  const StatusPill(
                    icon: Icons.local_fire_department_outlined,
                    text: 'Без гасіння',
                    color: AppColors.amber,
                    background: AppColors.paleAmber,
                  ),
                  StatusPill(
                    icon: Icons.near_me_outlined,
                    text: 'Вітер → ${conditions.windToward.round()}°',
                  ),
                ],
              ),
            ],
            const Divider(height: 28),
            Text(
              threat.firstRoadClosure == null
                  ? 'У межах сценарію перекриття доріг не визначено.'
                  : 'Перше перекриття дороги · ${modelTime(threat.firstRoadClosure)}',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              threat.refugeAvailable
                  ? 'Пункт прийому доступний до кінця сценарію за умовами моделі.'
                  : 'Пункт прийому не залишається доступним до кінця сценарію. Потрібен інший пункт або інший план.',
            ),
            if (threat.events.isNotEmpty)
              ExpansionTile(
                key: PageStorageKey('threat-${result.scenario.id}'),
                tilePadding: EdgeInsets.zero,
                title: const Text('Кому й коли загрожує перекриття'),
                subtitle: const Text('Час від оповіщення · хв:с'),
                children: [
                  for (final event in threat.events)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        event.kind == 'road'
                            ? Icons.block
                            : Icons.location_off_outlined,
                      ),
                      title: Text(
                        '${modelTime(event.time)} · ${event.name(village)}',
                      ),
                      subtitle: Text(
                        event.isDeclared
                            ? 'Задане перекриття'
                            : 'За моделлю пожежі, з урахуванням резерву',
                      ),
                    ),
                ],
              ),
            if (conditions != null)
              ExpansionTile(
                key: PageStorageKey('conditions-${result.scenario.id}'),
                tilePadding: EdgeInsets.zero,
                title: const Text('Припущення та метод'),
                childrenPadding: const EdgeInsets.only(bottom: 8),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Припущення: доступу до осередку немає, гасіння не моделюється. '
                    'Це умова досліду, а не дані про поточну доступність території.',
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Резерв ${modelTime(conditions.reserve)} · буфер ${conditions.buffer.round()} м',
                  ),
                  const Text(
                    'Напрямок — куди рухається повітря; 0° — північ, 90° — схід.',
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Час перекриття = найраніша загроза біля об’єкта мінус резерв. '
                    'Час перекриття може передувати видимому вогню на дорозі.',
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
