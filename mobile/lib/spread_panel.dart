import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import 'map_evacuation_panel.dart';
import 'monitoring_widgets.dart';
import 'spread_data.dart';
import 'scenario_data.dart' show Json;
import 'spread_comparison.dart';
import 'environment_layers.dart';
import 'language.dart';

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
    this.training = false,
    this.playback = false,
    this.onTogglePlayback,
    this.signalAt,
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
  final bool training;
  final bool playback;
  final VoidCallback? onTogglePlayback;
  final DateTime? signalAt;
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
                context.tr(
                  '${site.name} · оцінка поширення',
                  '${context.place(site.name)} · spread assessment',
                ),
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (!training)
              IconButton(
                onPressed: onClose,
                tooltip: context.tr(
                  'Повернутися до спостережень',
                  'Back to observations',
                ),
                icon: const Icon(Icons.close),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            'Сценарій без гасіння на реальній географії. Це експериментальний розрахунок, не підтверджене попередження.',
            'Experimental scenario on real terrain, assuming no suppression. This is not a confirmed warning.',
          ),
        ),
        const SizedBox(height: 14),
        Text(
          context.english
              ? (training
                    ? 'The ignition and weather are simulated.'
                    : seed == null
                    ? 'Select an ignition point in Ukraine. The local 3 × 3 km map loads on demand.'
                    : 'Origin: ${seed!.latitude.toStringAsFixed(5)}, ${seed!.longitude.toStringAsFixed(5)}')
              : training
              ? 'Отримано навчальний сигнал${signalAt == null ? '' : ' · ${localTime(signalAt)}'}. '
                    'Осередок і умови належать до навчальної сцени.'
              : seed == null
              ? site.onDemand
                    ? '1. Торкніться карти в Україні, щоб задати осередок. Географія 3×3 км завантажиться на запит.'
                    : '1. Торкніться карти всередині синьої рамки, щоб задати осередок.'
              : 'Осередок задано вручну: ${seed!.latitude.toStringAsFixed(5)}, ${seed!.longitude.toStringAsFixed(5)}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        if (!training)
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final value in [30, 60, 90, 120])
                ChoiceChip(
                  label: Text('$value ${context.tr('хв', 'min')}'),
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
              drawingFirebreak
                  ? context.tr('Скасувати малювання', 'Cancel drawing')
                  : context.tr('Додати захисну смугу', 'Add firebreak'),
            ),
          ),
          if (drawingFirebreak)
            Text(
              draftPoints == 0
                  ? context.tr(
                      'Торкніться початку смуги всередині синьої рамки.',
                      'Select a start point inside the blue frame.',
                    )
                  : context.tr(
                      'Торкніться кінця смуги. Ширина — 50 м; сценарна швидкість — 10% початкової.',
                      'Select the end point. Width: 50 m; modelled speed: 10% of baseline.',
                    ),
            ),
          for (final (index, strip) in firebreaks.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                context.tr(
                  'Смуга ${index + 1} · ${strip.width.round()} м · ${(strip.factor * 100).round()}% швидкості',
                  'Firebreak ${index + 1} · ${strip.width.round()} m · ${(strip.factor * 100).round()}% speed',
                ),
              ),
              trailing: IconButton(
                onPressed: busy ? null : () => onRemoveFirebreak?.call(index),
                tooltip: context.tr(
                  'Видалити смугу ${index + 1}',
                  'Remove firebreak ${index + 1}',
                ),
                icon: const Icon(Icons.delete_outline),
              ),
            ),
          Text(
            context.tr(
              'Розташування й ефект смуги задані користувачем. Доступність території та фактичну ефективність не підтверджено.',
              'Firebreak location and effectiveness are assumptions. Field access and actual performance are unverified.',
            ),
            style: const TextStyle(fontSize: 12, color: MonitorColors.muted),
          ),
          const SizedBox(height: 12),
        ],
        if (!training || error != null)
          FilledButton.icon(
            onPressed: seed == null || busy || drawingFirebreak
                ? null
                : onCalculate,
            icon: const Icon(Icons.analytics_outlined),
            label: Text(
              busy
                  ? context.tr(
                      'Завантажуємо дані й рахуємо…',
                      'Loading data and calculating…',
                    )
                  : training
                  ? context.tr('Повторити розрахунок', 'Retry calculation')
                  : firebreaks.isEmpty
                  ? context.tr('Побудувати оцінку', 'Calculate spread')
                  : context.tr('Порівняти зі смугою', 'Compare with firebreak'),
            ),
          ),
        if (busy)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(
              semanticsLabel: context.tr(
                'Розрахунок поширення',
                'Calculating spread…',
              ),
            ),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              context.tr(
                error!,
                'Calculation unavailable. Check the location and data connection, then retry.\n$error',
              ),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (result case final SpreadAssessment assessment) ...[
          TerrainSummary(assessment),
          if (assessment.cells.isNotEmpty && onTogglePlayback != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: onTogglePlayback,
              icon: Icon(
                playback ? Icons.layers_outlined : Icons.play_circle_outline,
              ),
              label: Text(
                playback
                    ? context.tr('Повернути часові зони', 'Show time bands')
                    : context.tr('Відтворити поширення', 'Play spread'),
              ),
            ),
            if (playback)
              Text(
                context.tr(
                  'Бордовий — пройдена площа, червоний — останні 10 хв, жовтий — наступні 30 хв.',
                  'Maroon: reached earlier. Red: last 10 min. Yellow: next 30 min.',
                ),
                style: const TextStyle(fontSize: 12),
              ),
          ],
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
            '${context.tr('Розраховано', 'Calculated')} ${localTime(assessment.calculatedAt)}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            '${context.tr('Вітер', 'Wind')} ${assessment.weather['wind_speed_m_per_s']} ${context.tr('м/с', 'm/s')} → ${assessment.weather['wind_toward_deg']}°',
          ),
          Text(
            assessment.training
                ? context.tr(
                    'Погода задана для навчальної сцени.',
                    'Simulated weather.',
                  )
                : '${context.tr('Погода', 'Weather')}: ${localTime(DateTime.parse(assessment.weather['valid_at'] as String))} · Open-Meteo · ${assessment.winds.length > 1 ? context.tr('погодинний вітер', 'hourly wind') : context.tr('сталий вітер', 'constant wind')}',
            style: const TextStyle(fontSize: 12, color: MonitorColors.muted),
          ),
          const SizedBox(height: 14),
          Text(
            context.tr(
              'Час наближення вогню в моделі',
              'Modelled exposure times',
            ),
            style: const TextStyle(fontWeight: FontWeight.w700),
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
            Text(
              context.tr(
                'За заданих умов модель не досягла перевірених об’єктів у межах горизонту. Це не гарантія безпеки.',
                'No assessed targets reached within the time horizon. This does not establish safety.',
              ),
            ),
          if (assessment.reachesBoundary)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                context.tr(
                  'Поширення досягло межі ділянки. За її межами ця оцінка нічого не визначає.',
                  'Fire reaches the grid edge. Spread beyond the boundary is unknown.',
                ),
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: MonitorColors.amber,
                ),
              ),
            ),
          ExpansionTile(
            key: PageStorageKey('spread-assumptions-${assessment.site.id}'),
            tilePadding: EdgeInsets.zero,
            title: Text(
              context.tr(
                'Дані, припущення й точність',
                'Data, assumptions and accuracy',
              ),
            ),
            children: [
              Text(site.source),
              if (assessment.geography != null) ...[
                Text(
                  assessment.geography!['stale'] == true
                      ? context.tr(
                          'Географія зі застарілого кешу.',
                          'Stale cached geography.',
                        )
                      : context.tr(
                          'Географія завантажена для цієї ділянки.',
                          'Local geography loaded.',
                        ),
                ),
                if (assessment.geography!['quality']
                    case final Json quality) ...[
                  Text(
                    context.tr(
                      'Полігонів лісу: ${quality['forest_polygons']} · води: ${quality['water_polygons']} · ділянок доріг: ${quality['roads']}',
                      'Forest polygons: ${quality['forest_polygons']} · water: ${quality['water_polygons']} · road segments: ${quality['roads']}',
                    ),
                  ),
                  if (quality['power_lines'] == null)
                    Text(
                      context.tr(
                        'Повного шару ЛЕП у цьому джерелі немає.',
                        'Power line coverage is incomplete.',
                      ),
                    ),
                  for (final limitation
                      in quality['limitations'] as List? ?? [])
                    Text(limitation as String),
                ],
              ],
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'Клітинка ${assessment.parameters['cell_m']} м · буфер ${assessment.parameters['buffer_m']} м · резерв ${assessment.parameters['reserve_s']} с',
                  'Cell ${assessment.parameters['cell_m']} m · buffer ${assessment.parameters['buffer_m']} m · reserve ${assessment.parameters['reserve_s']} s',
                ),
              ),
              Text(
                context.tr(
                  'Сценарні швидкості: ліс ${assessment.parameters['forest_m_per_s']} м/с; відкрита поверхня ${assessment.parameters['open_m_per_s']} м/с.',
                  'Assumed speeds: forest ${assessment.parameters['forest_m_per_s']} m/s; open ground ${assessment.parameters['open_m_per_s']} m/s.',
                ),
              ),
              for (final assumption
                  in context.english
                      ? [
                          'Wind is held constant after the last available forecast. Spread rates are assumed. Narrow barriers may be lost at grid resolution. Spot fires and suppression are excluded. Smoke drift is illustrative only.',
                        ]
                      : assessment.assumptions)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(assumption),
                ),
              const SizedBox(height: 12),
              Text(
                context.tr(
                  assessment.validation,
                  'Experimental model. Exposure times and road safety have not been validated.',
                ),
              ),
              if (assessment.weather['url'] case final String url)
                TextButton.icon(
                  onPressed: () => openLink(Uri.parse(url)),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: Text(context.tr('Джерело погоди', 'Weather source')),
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
          Text(
            context.tr(
              'Сценарна оцінка · час до вогню',
              'Scenario · fire arrival',
            ),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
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
                      '${(end - 1800) ~/ 60}–${end ~/ 60} ${context.tr('хв', 'min')}',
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
