import 'package:flutter/material.dart';

import 'monitoring_widgets.dart';
import 'scenario_data.dart' show Json;
import 'spread_data.dart';
import 'language.dart';

class ThreatTargets extends StatefulWidget {
  const ThreatTargets({
    super.key,
    required this.targets,
    required this.onTarget,
  });
  final List<SpreadTarget> targets;
  final ValueChanged<SpreadTarget> onTarget;
  @override
  State<ThreatTargets> createState() => _ThreatTargetsState();
}

class _ThreatTargetsState extends State<ThreatTargets> {
  int _limit = 20;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final target in widget.targets.take(_limit))
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            target.kind == 'road'
                ? Icons.route_outlined
                : target.kind == 'power_line'
                ? Icons.electric_bolt_outlined
                : Icons.location_on_outlined,
          ),
          title: Text(context.place(target.name)),
          subtitle: Text(
            context.tr(
              'Приблизно ${(target.threat! / 60).ceil()} хв · резерв вичерпується на ${(target.deadline! / 60).ceil()} хв',
              'About ${(target.threat! / 60).ceil()} min · model deadline ${(target.deadline! / 60).ceil()} min',
            ),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => widget.onTarget(target),
        ),
      if (widget.targets.length > _limit)
        TextButton(
          onPressed: () => setState(() => _limit += 20),
          child: Text(
            context.tr(
              'Показати ще · усього ${widget.targets.length} об’єктів',
              'Show more · ${widget.targets.length} objects',
            ),
          ),
        ),
    ],
  );
}

class FirebreakComparison extends StatefulWidget {
  const FirebreakComparison({super.key, required this.comparison});
  final Json comparison;
  @override
  State<FirebreakComparison> createState() => _FirebreakComparisonState();
}

class _FirebreakComparisonState extends State<FirebreakComparison> {
  int _limit = 20;
  @override
  Widget build(BuildContext context) {
    final changes =
        (widget.comparison['changes'] as List)
            .cast<Json>()
            .where((change) => change['baseline_threat_s'] != null)
            .toList()
          ..sort(
            (a, b) => ((b['gain_s'] ?? b['gain_lower_bound_s'] ?? 0) as num)
                .compareTo(
                  (a['gain_s'] ?? a['gain_lower_bound_s'] ?? 0) as num,
                ),
          );
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xffedf3f8),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('Без смуги / зі смугою', 'Without / with firebreak'),
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(
              widget.comparison['note'] as String,
              'Modelled time gain only. The firebreak effect is assumed, not measured.',
            ),
            style: const TextStyle(fontSize: 12, color: MonitorColors.muted),
          ),
          if (changes.isEmpty)
            Text(
              context.tr(
                'У базовому сценарії перевірені об’єкти не досягнуті в межах горизонту.',
                'No assessed objects reached in the baseline scenario.',
              ),
            ),
          for (final change in changes.take(_limit))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.place(change['name'] as String),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${((change['baseline_threat_s'] as num) / 60).ceil()} ${context.tr('хв', 'min')} → '
                    '${change['with_firebreak_threat_s'] == null ? context.tr('не досягнуто за горизонт', 'not reached') : '${((change['with_firebreak_threat_s'] as num) / 60).ceil()} ${context.tr('хв', 'min')}'}',
                  ),
                  Text(
                    change['gain_s'] == null
                        ? '${context.tr('Виграш у межах моделі: щонайменше', 'Gain of at least')} ${((change['gain_lower_bound_s'] as num) / 60).floor()} ${context.tr('хв', 'min')}'
                        : '${context.tr('Виграш у моделі', 'Modelled gain')}: ${((change['gain_s'] as num) / 60).floor()} ${context.tr('хв', 'min')}',
                  ),
                ],
              ),
            ),
          if (changes.length > _limit)
            TextButton(
              onPressed: () => setState(() => _limit += 20),
              child: Text(
                context.tr('Показати ще порівняння', 'Show more comparisons'),
              ),
            ),
        ],
      ),
    );
  }
}
