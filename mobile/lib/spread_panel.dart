import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import 'map_evacuation_panel.dart';
import 'monitoring_widgets.dart';
import 'spread_data.dart';
import 'scenario_data.dart' show Json;
import 'spread_comparison.dart';

Color spreadColor(int until) => switch (until) {
  <= 1800 => const Color(0xffb74633),
  <= 3600 => const Color(0xffde783d),
  <= 5400 => const Color(0xffe6ac5f),
  _ => const Color(0xffe9cf8b),
};

class SpreadPanel extends StatelessWidget {
  const SpreadPanel({
    super.key,
    required this.site,
    required this.seed,
    required this.minutes,
    required this.busy,
    required this.result,
    required this.error,
    required this.onCalculate,
    required this.onClose,
    required this.onMinutes,
    required this.onTarget,
    required this.openLink,
    this.firebreaks = const [],
    this.drawingFirebreak = false,
    this.draftPoints = 0,
    this.canAddFirebreak = false,
    this.onAddFirebreak,
    this.onRemoveFirebreak,
    required this.evacuationPlan,
    required this.onEvacuationPlan,
    required this.onFocusEvacuation,
  });
  final SpreadSite site;
  final LatLng? seed;
  final int minutes;
  final bool busy;
  final SpreadAssessment? result;
  final String? error;
  final VoidCallback onCalculate;
  final VoidCallback onClose;
  final ValueChanged<int> onMinutes;
  final ValueChanged<SpreadTarget> onTarget;
  final ValueChanged<Uri> openLink;
  final List<Firebreak> firebreaks;
  final bool drawingFirebreak;
  final int draftPoints;
  final bool canAddFirebreak;
  final VoidCallback? onAddFirebreak;
  final ValueChanged<int>? onRemoveFirebreak;
  final EvacuationPlan? evacuationPlan;
  final ValueChanged<EvacuationPlan> onEvacuationPlan;
  final ValueChanged<EvacuationPlan> onFocusEvacuation;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                '${site.name} · оцінка поширення',
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              onPressed: onClose,
              tooltip: 'Повернутися до спостережень',
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'Сценарій без гасіння на реальній географії. Це експериментальний розрахунок, не підтверджене попередження.',
        ),
        const SizedBox(height: 14),
        Text(
          seed == null
              ? site.onDemand
                    ? '1. Торкніться карти в Україні, щоб задати осередок. Географія 3×3 км завантажиться на запит.'
                    : '1. Торкніться карти всередині синьої рамки, щоб задати осередок.'
              : 'Осередок задано вручну: ${seed!.latitude.toStringAsFixed(5)}, ${seed!.longitude.toStringAsFixed(5)}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final value in [30, 60, 90, 120])
              ChoiceChip(
                label: Text('$value хв'),
                selected: minutes == value,
                onSelected: busy ? null : (_) => onMinutes(value),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (canAddFirebreak) ...[
          OutlinedButton.icon(
            onPressed: busy || firebreaks.length >= 3 ? null : onAddFirebreak,
            icon: Icon(drawingFirebreak ? Icons.close : Icons.add_road),
            label: Text(
              drawingFirebreak ? 'Скасувати малювання' : 'Додати захисну смугу',
            ),
          ),
          if (drawingFirebreak)
            Text(
              draftPoints == 0
                  ? 'Торкніться початку смуги всередині синьої рамки.'
                  : 'Торкніться кінця смуги. Ширина — 50 м; сценарна швидкість — 10% початкової.',
            ),
          for (final (index, strip) in firebreaks.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                'Смуга ${index + 1} · ${strip.width.round()} м · ${(strip.factor * 100).round()}% швидкості',
              ),
              trailing: IconButton(
                onPressed: busy ? null : () => onRemoveFirebreak?.call(index),
                tooltip: 'Видалити смугу ${index + 1}',
                icon: const Icon(Icons.delete_outline),
              ),
            ),
          const Text(
            'Розташування й ефект смуги задані користувачем. Доступність території та фактичну ефективність не підтверджено.',
            style: TextStyle(fontSize: 12, color: MonitorColors.muted),
          ),
          const SizedBox(height: 12),
        ],
        FilledButton.icon(
          onPressed: seed == null || busy || drawingFirebreak
              ? null
              : onCalculate,
          icon: const Icon(Icons.analytics_outlined),
          label: Text(
            busy
                ? 'Завантажуємо дані й рахуємо…'
                : firebreaks.isEmpty
                ? 'Побудувати оцінку'
                : 'Порівняти зі смугою',
          ),
        ),
        if (busy)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (result case final SpreadAssessment assessment) ...[
          const Divider(height: 30),
          if (assessment.evacuation case final MapEvacuation evacuation) ...[
            MapEvacuationPanel(
              result: evacuation,
              selected: evacuationPlan,
              onSelect: onEvacuationPlan,
              onFocus: onFocusEvacuation,
            ),
            const SizedBox(height: 16),
          ],
          Text(
            'Розраховано ${localTime(assessment.calculatedAt)}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            'Вітер ${assessment.weather['wind_speed_m_per_s']} м/с → ${assessment.weather['wind_toward_deg']}°',
          ),
          Text(
            'Погода: ${localTime(DateTime.parse(assessment.weather['valid_at'] as String))} · модельні дані Open-Meteo',
            style: const TextStyle(fontSize: 12, color: MonitorColors.muted),
          ),
          const SizedBox(height: 14),
          const Text(
            'Час наближення вогню в моделі',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          if (assessment.comparison != null)
            FirebreakComparison(comparison: assessment.comparison!),
          ThreatTargets(
            targets: assessment.targets
                .where((target) => target.threat != null)
                .toList(),
            onTarget: onTarget,
          ),
          if (assessment.targets.every((target) => target.threat == null))
            const Text(
              'За заданих умов модель не досягла перевірених об’єктів у межах горизонту. Це не гарантія безпеки.',
            ),
          if (assessment.reachesBoundary)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Поширення досягло межі ділянки. За її межами ця оцінка нічого не визначає.',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: MonitorColors.amber,
                ),
              ),
            ),
          ExpansionTile(
            key: PageStorageKey('spread-assumptions-${assessment.site.id}'),
            tilePadding: EdgeInsets.zero,
            title: const Text('Дані, припущення й точність'),
            children: [
              Text(site.source),
              if (assessment.geography != null) ...[
                Text(
                  assessment.geography!['stale'] == true
                      ? 'Географія зі застарілого кешу.'
                      : 'Географія завантажена для цієї ділянки.',
                ),
                if (assessment.geography!['quality']
                    case final Json quality) ...[
                  Text(
                    'Полігонів лісу: ${quality['forest_polygons']} · води: ${quality['water_polygons']} · ділянок доріг: ${quality['roads']}',
                  ),
                  if (quality['power_lines'] == null)
                    const Text('Повного шару ЛЕП у цьому джерелі немає.'),
                  for (final limitation
                      in quality['limitations'] as List? ?? [])
                    Text(limitation as String),
                ],
              ],
              const SizedBox(height: 8),
              Text(
                'Клітинка ${assessment.parameters['cell_m']} м · буфер ${assessment.parameters['buffer_m']} м · резерв ${assessment.parameters['reserve_s']} с',
              ),
              Text(
                'Сценарні швидкості: ліс ${assessment.parameters['forest_m_per_s']} м/с; відкрита поверхня ${assessment.parameters['open_m_per_s']} м/с.',
              ),
              for (final assumption in assessment.assumptions)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(assumption),
                ),
              const SizedBox(height: 12),
              Text(assessment.validation),
              TextButton.icon(
                onPressed: () =>
                    openLink(Uri.parse(assessment.weather['url'] as String)),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Джерело погоди'),
              ),
            ],
          ),
        ],
      ],
    ),
  );
}

class SpreadLegend extends StatelessWidget {
  const SpreadLegend({super.key, required this.result});
  final SpreadAssessment result;
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white.withValues(alpha: .96),
    borderRadius: BorderRadius.circular(10),
    child: Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Сценарна оцінка · час до вогню',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            children: [
              for (var end = 1800; end <= result.horizon; end += 1800)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(width: 12, height: 12, color: spreadColor(end)),
                    const SizedBox(width: 4),
                    Text(
                      '${(end - 1800) ~/ 60}–${end ~/ 60} хв',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
