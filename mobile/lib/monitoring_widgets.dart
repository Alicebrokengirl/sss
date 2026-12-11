import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'design_system.dart';
import 'monitoring_data.dart';

abstract final class MonitorColors {
  static const ink = Color(0xff203541);
  static const muted = Color(0xff617381);
  static const border = Color(0xffe0e6eb);
  static const background = Color(0xfff5f7f9);
  static const fire = Color(0xffb94b1f);
  static const amber = Color(0xff8d5914);
}

ThemeData buildMonitoringTheme() {
  final base = buildAppTheme();
  return base.copyWith(
    colorScheme: base.colorScheme.copyWith(
      primary: MonitorColors.ink,
      onPrimary: Colors.white,
      primaryContainer: const Color(0xffe6eef3),
      onPrimaryContainer: MonitorColors.ink,
      secondary: MonitorColors.fire,
    ),
    scaffoldBackgroundColor: MonitorColors.background,
  );
}

String localTime(DateTime? value) => value == null
    ? 'ще не отримано'
    : DateFormat('dd.MM · HH:mm').format(value.toLocal());

String observationCount(int count) =>
    '$count ${Intl.plural(count, locale: 'uk', one: 'спостереження', few: 'спостереження', many: 'спостережень', other: 'спостережень')}';

class FeedStatusBanner extends StatelessWidget {
  const FeedStatusBanner({
    super.key,
    required this.feed,
    required this.loading,
    required this.connectionLost,
  });
  final FeedSnapshot? feed;
  final bool loading;
  final bool connectionLost;

  @override
  Widget build(BuildContext context) {
    final degraded =
        connectionLost || (feed?.degradedAt(DateTime.now()) ?? true);
    final title = loading && feed == null
        ? 'Отримуємо спостереження…'
        : feed == null || feed!.status == 'unavailable'
        ? 'Спостереження недоступні'
        : feed!.fromDeviceCache
        ? 'Збережена копія на пристрої'
        : degraded
        ? 'Дані оновлено не повністю'
        : 'Спостереження отримано';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: degraded ? const Color(0xfffff5e6) : const Color(0xffedf5f8),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            degraded ? Icons.history : Icons.satellite_alt_outlined,
            size: 19,
            color: degraded ? MonitorColors.amber : MonitorColors.ink,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  feed?.fetchedAt == null
                      ? 'Відсутність даних не означає відсутність загрози.'
                      : 'Завантажено ${localTime(feed!.fetchedAt)} · час пристрою',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (degraded && feed?.fetchedAt != null)
                  const Text(
                    'Частина даних може бути застарілою.',
                    style: TextStyle(fontSize: 12),
                  ),
                if (feed?.monitor != null)
                  Text(
                    connectionLost || feed!.fromDeviceCache
                        ? 'Статус автомоніторингу зі збереженої копії'
                        : feed!.monitor!['running'] == true
                        ? 'Автомоніторинг працює у фоні'
                        : 'Автомоніторинг не запущено',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.only(left: 8),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
        ],
      ),
    );
  }
}

class ObservationRow extends StatelessWidget {
  const ObservationRow({super.key, required this.point, required this.onTap});
  final FireObservation point;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
    leading: Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: const Color(0xfffceee5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Icon(
        Icons.local_fire_department_outlined,
        color: MonitorColors.fire,
        size: 22,
      ),
    ),
    title: Text(
      'Термоточка · ${localTime(point.observedAt)}',
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
    subtitle: Text(
      '${point.point.latitude.toStringAsFixed(4)}, ${point.point.longitude.toStringAsFixed(4)}'
      '${point.sourceStale ? ' · кеш джерела' : ''}',
      style: const TextStyle(fontSize: 12),
    ),
    trailing: const Icon(Icons.chevron_right, size: 19),
    onTap: onTap,
  );
}

class ObservationDetails extends StatelessWidget {
  const ObservationDetails({
    super.key,
    required this.point,
    required this.sourceName,
    required this.onClose,
    required this.openSource,
    this.onPlanEvacuation,
  });
  final FireObservation point;
  final String sourceName;
  final VoidCallback onClose;
  final VoidCallback openSource;
  final VoidCallback? onPlanEvacuation;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(
              child: Text(
                'Супутникове спостереження',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              onPressed: onClose,
              tooltip: 'Повернутися до списку',
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'Центр пікселя з тепловою аномалією. Це не точна межа пожежі й не підтвердження її причини.',
        ),
        if (onPlanEvacuation != null)
          TextButton.icon(
            onPressed: onPlanEvacuation,
            icon: const Icon(Icons.route_outlined),
            label: const Text('Оцінити евакуацію від термоточки'),
          ),
        const SizedBox(height: 16),
        for (final (label, value) in [
          ('Джерело', sourceName),
          ('Час знімка', '${localTime(point.observedAt)} · час пристрою'),
          ('UTC', point.observedAt.toIso8601String()),
          (
            'Координати',
            '${point.point.latitude.toStringAsFixed(5)}, ${point.point.longitude.toStringAsFixed(5)}',
          ),
          ('Впевненість детекції', point.confidenceLabel),
          ('Інструмент', point.instrument),
          if (point.frp != null)
            ('Теплове випромінювання', '${point.frp!.toStringAsFixed(1)} МВт'),
        ]) ...[
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 3),
          SelectableText(
            value,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 14),
        ],
        const Text(
          'Впевненість детекції та потужність випромінювання не є оцінкою небезпеки для людей.',
          style: TextStyle(fontSize: 12, color: MonitorColors.muted),
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: openSource,
          icon: const Icon(Icons.open_in_new, size: 17),
          label: const Text('Відкрити NASA FIRMS'),
        ),
      ],
    ),
  );
}
