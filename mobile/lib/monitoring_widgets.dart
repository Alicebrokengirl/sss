import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'design_system.dart';
import 'monitoring_data.dart';
import 'language.dart';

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
    final waitingForFirstFeed =
        feed?.refreshing == true && feed?.fetchedAt == null;
    final title = (loading && feed == null) || waitingForFirstFeed
        ? context.tr('Отримуємо спостереження…', 'Loading observations…')
        : feed == null || feed!.status == 'unavailable'
        ? context.tr('Спостереження недоступні', 'Observations unavailable')
        : feed!.fromDeviceCache
        ? context.tr('Збережена копія на пристрої', 'Cached on device')
        : degraded
        ? context.tr('Дані оновлено не повністю', 'Partial update')
        : context.tr('Спостереження отримано', 'Observations received');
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
                      ? context.tr(
                          'Відсутність даних не означає відсутність загрози.',
                          'Missing data does not rule out a fire.',
                        )
                      : context.tr(
                          'Завантажено ${localTime(feed!.fetchedAt)} · час пристрою',
                          'Retrieved ${localTime(feed!.fetchedAt)} · local time',
                        ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (degraded && feed?.fetchedAt != null)
                  Text(
                    context.tr(
                      'Частина даних може бути застарілою.',
                      'Some observations may be outdated.',
                    ),
                    style: const TextStyle(fontSize: 12),
                  ),
                if (feed?.monitor != null)
                  Text(
                    connectionLost || feed!.fromDeviceCache
                        ? context.tr(
                            'Статус автомоніторингу зі збереженої копії',
                            'Cached monitoring status',
                          )
                        : feed!.monitor!['running'] == true
                        ? context.tr(
                            'Автомоніторинг працює у фоні',
                            'Background monitoring active',
                          )
                        : context.tr(
                            'Автомоніторинг не запущено',
                            'Monitoring inactive',
                          ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          if (loading || waitingForFirstFeed)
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
      '${context.tr('Термоточка', 'Hotspot')} · ${localTime(point.observedAt)}',
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
    subtitle: Text(
      '${point.point.latitude.toStringAsFixed(4)}, ${point.point.longitude.toStringAsFixed(4)}'
      '${point.sourceStale ? context.tr(' · кеш джерела', ' · cached') : ''}',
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
            Expanded(
              child: Text(
                context.tr(
                  'Супутникове спостереження',
                  'Satellite observation',
                ),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              onPressed: onClose,
              tooltip: context.tr('Повернутися до списку', 'Back to list'),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            'Центр пікселя з тепловою аномалією. Це не точна межа пожежі й не підтвердження її причини.',
            'A thermal anomaly at the pixel centre does not establish a fire perimeter or cause.',
          ),
        ),
        if (onPlanEvacuation != null)
          TextButton.icon(
            onPressed: onPlanEvacuation,
            icon: const Icon(Icons.route_outlined),
            label: Text(
              context.tr(
                'Оцінити евакуацію від термоточки',
                'Model spread and evacuation',
              ),
            ),
          ),
        const SizedBox(height: 16),
        for (final (label, value) in [
          (context.tr('Джерело', 'Source'), sourceName),
          (
            context.tr('Час знімка', 'Acquired'),
            '${localTime(point.observedAt)} · ${context.tr('час пристрою', 'local time')}',
          ),
          ('UTC', point.observedAt.toIso8601String()),
          (
            context.tr('Координати', 'Coordinates'),
            '${point.point.latitude.toStringAsFixed(5)}, ${point.point.longitude.toStringAsFixed(5)}',
          ),
          (
            context.tr('Впевненість детекції', 'Detection confidence'),
            context.tr(point.confidenceLabel, switch (point.confidence) {
              'l' => 'Low',
              'n' => 'Nominal',
              'h' => 'High',
              _ => point.confidence,
            }),
          ),
          (context.tr('Інструмент', 'Instrument'), point.instrument),
          if (point.frp != null)
            (
              context.tr('Теплове випромінювання', 'Fire radiative power'),
              '${point.frp!.toStringAsFixed(1)} ${context.tr('МВт', 'MW')}',
            ),
        ]) ...[
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 3),
          SelectableText(
            value,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 14),
        ],
        Text(
          context.tr(
            'Впевненість детекції та потужність випромінювання не є оцінкою небезпеки для людей.',
            'Detection confidence and radiative power do not measure risk to people.',
          ),
          style: const TextStyle(fontSize: 12, color: MonitorColors.muted),
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: openSource,
          icon: const Icon(Icons.open_in_new, size: 17),
          label: Text(context.tr('Відкрити NASA FIRMS', 'Open NASA FIRMS')),
        ),
      ],
    ),
  );
}
