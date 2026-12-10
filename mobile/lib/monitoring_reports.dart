import 'package:flutter/material.dart';

import 'monitoring_widgets.dart';
import 'scenario_data.dart' show Json;

class MonitoringReportSheet extends StatefulWidget {
  const MonitoringReportSheet({
    super.key,
    required this.title,
    required this.loader,
    required this.kind,
  });
  final String title;
  final Future<Json?> Function() loader;
  final String kind;
  @override
  State<MonitoringReportSheet> createState() => _MonitoringReportSheetState();
}

class _MonitoringReportSheetState extends State<MonitoringReportSheet> {
  late Future<Json?> _report;
  @override
  void initState() {
    super.initState();
    _report = widget.loader();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.sizeOf(context).height * .85,
    child: FutureBuilder<Json?>(
      future: _report,
      builder: (context, snapshot) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.title,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  tooltip: 'Закрити звіт',
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (snapshot.connectionState != ConnectionState.done)
              const LinearProgressIndicator(),
            if (snapshot.hasError) ...[
              const Text('Звіт недоступний. Перевірте з’єднання й повторіть.'),
              TextButton(
                onPressed: () => setState(() => _report = widget.loader()),
                child: const Text('Повторити'),
              ),
            ],
            if (snapshot.connectionState == ConnectionState.done &&
                !snapshot.hasError)
              if (snapshot.data == null ||
                  snapshot.data!['status'] == 'not_available')
                const Text('Звіт ще не підготовлено.')
              else if (widget.kind == 'signals')
                ..._signals(snapshot.data!)
              else
                ..._validation(snapshot.data!),
          ],
        ),
      ),
    ),
  );

  List<Widget> _signals(Json data) {
    final monitor = data['monitor'] as Json;
    final meteosat = monitor['meteosat'] as Json?;
    final signals = (data['signals'] as List).cast<Json>();
    return [
      Text(
        monitor['running'] == true
            ? 'Фоновий збір працює без відкритої карти.'
            : 'Фоновий збір зараз не працює.',
      ),
      Text(
        'Остання перевірка: ${monitor['last_check_at'] == null ? 'ще не завершена' : localTime(DateTime.parse(monitor['last_check_at'] as String))}',
      ),
      if (meteosat != null) ...[
        const Divider(height: 28),
        Text(meteosat['name'] as String? ?? 'Meteosat'),
        Text(
          meteosat['status'] == 'ready'
              ? 'CAP-канал отримано та перевірено.'
              : meteosat['reason'] as String? ??
                    'Живі сигнали ще не підключено.',
        ),
        if (meteosat['latest_product_at'] != null)
          Text(
            'Останній продукт каталогу: ${localTime(DateTime.parse(meteosat['latest_product_at'] as String))}',
          ),
      ],
      const Divider(height: 28),
      const Text(
        'Це кореляція супутникових сигналів, не підтверджені пожежі. Час першого отримання — момент, '
        'коли сигнал побачив наш сервер; він залежить і від часу запуску сервера.',
      ),
      if (signals.isEmpty)
        const Padding(
          padding: EdgeInsets.only(top: 16),
          child: Text('У журналі ще немає сигналів за останні 48 годин.'),
        ),
      for (final signal in signals.take(30))
        Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Сигнал №${signal['id']} · ${(signal['sources'] as List).length} джерел',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(
                'Перший знімок: ${localTime(DateTime.parse(signal['first_observed_at'] as String))}',
              ),
              Text(
                'Перше отримання: ${localTime(DateTime.parse(signal['first_received_at'] as String))}',
              ),
              Text(
                'Останній знімок: ${localTime(DateTime.parse(signal['last_observed_at'] as String))}',
              ),
              SelectableText(
                '${signal['latitude']}, ${signal['longitude']} · ${(signal['sources'] as List).join(' / ')}',
              ),
            ],
          ),
        ),
      if (signals.length > 30)
        const Text(
          'Показано 30 останніх сигналів. Повний набір відповіді доступний через /api/signals.',
        ),
    ];
  }

  List<Widget> _validation(Json data) => [
    Text(
      data['case'] as String,
      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
    ),
    const SizedBox(height: 12),
    const Text(
      'Ретроспективне зіставлення з пізнішими контурами Copernicus. IoU — частка перетину площ у їх об’єднанні: '
      '1 означає збіг, 0 — відсутність перетину. Коефіцієнти на цих контурах не підбиралися.',
    ),
    for (final interval in (data['intervals'] as List).cast<Json>()) ...[
      const Divider(height: 30),
      Text(
        '${localTime(DateTime.parse(interval['start_at'] as String))} → ${localTime(DateTime.parse(interval['end_at'] as String))}',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      for (final (key, label) in [
        ('directional', 'Модель зі сталим вітром'),
        ('isotropic', 'Без напрямного ефекту'),
        ('persistence', 'Без нового поширення'),
      ])
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            '$label · IoU ${((interval[key] as Json)['iou'] as num?)?.toStringAsFixed(3) ?? '—'}',
          ),
        ),
    ],
    const Divider(height: 30),
    const Text(
      'На цьому випадку проста модель переоцінює площу. Це не валідований оперативний прогноз.',
      style: TextStyle(fontWeight: FontWeight.w700, color: MonitorColors.amber),
    ),
    for (final caveat in data['caveats'] as List)
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(caveat as String),
      ),
    const SizedBox(height: 16),
    const Text(
      'Контури: Copernicus EMSR435, © European Union, 2020. Повні метрики й SHA-256: archive_validation_result.json.',
      style: TextStyle(fontSize: 12, color: MonitorColors.muted),
    ),
  ];
}
