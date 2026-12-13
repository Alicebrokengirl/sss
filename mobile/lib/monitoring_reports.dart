import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'monitoring_widgets.dart';
import 'scenario_data.dart' show Json;
import 'language.dart';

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
  bool _ml = false;
  bool _newLabels = false;
  int _threshold = 50;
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
                  tooltip: context.tr('Закрити звіт', 'Close report'),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (snapshot.connectionState != ConnectionState.done)
              const LinearProgressIndicator(),
            if (snapshot.hasError) ...[
              Text(
                context.tr(
                  'Звіт недоступний. Перевірте з’єднання й повторіть.',
                  'Report unavailable. Check your connection and retry.',
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _report = widget.loader()),
                child: Text(context.tr('Повторити', 'Retry')),
              ),
            ],
            if (snapshot.connectionState == ConnectionState.done &&
                !snapshot.hasError)
              if (snapshot.data == null ||
                  snapshot.data!['status'] == 'not_available')
                Text(
                  context.tr(
                    'Звіт ще не підготовлено.',
                    'Report not available yet.',
                  ),
                )
              else if (widget.kind == 'signals')
                ..._signals(snapshot.data!)
              else ...[
                if (snapshot.data!['experiment'] != null) ...[
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(
                        value: false,
                        label: Text(context.tr('Поширення', 'Spread')),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text(
                          context.tr('ML · наступний день', 'ML · next day'),
                        ),
                      ),
                    ],
                    selected: {_ml},
                    onSelectionChanged: (s) => setState(() => _ml = s.first),
                  ),
                  const SizedBox(height: 20),
                ],
                if (_ml)
                  ..._experiment(snapshot.data!['experiment'] as Json)
                else
                  ..._validation(snapshot.data!),
              ],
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
            ? context.tr(
                'Фоновий збір працює без відкритої карти.',
                'Background collection is active even when the map is closed.',
              )
            : context.tr(
                'Фоновий збір зараз не працює.',
                'Background collection is inactive.',
              ),
      ),
      Text(
        '${context.tr('Остання перевірка', 'Last check')}: ${monitor['last_check_at'] == null ? context.tr('ще не завершена', 'pending') : localTime(DateTime.parse(monitor['last_check_at'] as String))}',
      ),
      if (meteosat != null) ...[
        const Divider(height: 28),
        Text(meteosat['name'] as String? ?? 'Meteosat'),
        Text(
          meteosat['status'] == 'ready'
              ? context.tr(
                  'CAP-канал отримано та перевірено.',
                  'CAP feed received and checked.',
                )
              : context.tr(
                  meteosat['reason'] as String? ??
                      'Живі сигнали ще не підключено.',
                  'Live CAP data unavailable.',
                ),
        ),
        if (meteosat['latest_product_at'] != null)
          Text(
            '${context.tr('Останній продукт каталогу', 'Latest catalogue product')}: ${localTime(DateTime.parse(meteosat['latest_product_at'] as String))}',
          ),
      ],
      const Divider(height: 28),
      Text(
        context.tr(
          'Це кореляція супутникових сигналів, не підтверджені пожежі. Час першого отримання — момент, '
              'коли сигнал побачив наш сервер; він залежить і від часу запуску сервера.',
          'These are correlated satellite detections. First receipt depends on when the server started and does not indicate ignition time.',
        ),
      ),
      if (signals.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(
            context.tr(
              'У журналі ще немає сигналів за останні 48 годин.',
              'No signals logged in the past 48 hours.',
            ),
          ),
        ),
      for (final signal in signals.take(30))
        Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${context.tr('Сигнал №', 'Detection #')}${signal['id']} · ${(signal['sources'] as List).length} ${context.tr('джерел', 'sources')}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(
                '${context.tr('Перший знімок', 'First acquisition')}: ${localTime(DateTime.parse(signal['first_observed_at'] as String))}',
              ),
              Text(
                '${context.tr('Перше отримання', 'First receipt')}: ${localTime(DateTime.parse(signal['first_received_at'] as String))}',
              ),
              Text(
                '${context.tr('Останній знімок', 'Last acquisition')}: ${localTime(DateTime.parse(signal['last_observed_at'] as String))}',
              ),
              SelectableText(
                '${signal['latitude']}, ${signal['longitude']} · ${(signal['sources'] as List).join(' / ')}',
              ),
            ],
          ),
        ),
      if (signals.length > 30)
        Text(
          context.tr(
            'Показано 30 останніх сигналів. Повний набір відповіді доступний через /api/signals.',
            'Showing last 30 detections. Full results: /api/signals.',
          ),
        ),
    ];
  }

  List<Widget> _experiment(Json experiment) {
    final report = Json.of(
      _newLabels ? experiment['transitions'] as Json : experiment,
    );
    final total = report['test'] as int;
    final positives = report['positives'] as int;
    final incorrect = (report['cases'] as List).cast<Json>().where((c) {
      final forecast = _threshold == 50
          ? c['predicted'] == 1
          : (c['score'] as num) >= _threshold / 100;
      return forecast != (c['observed'] == 1);
    }).toList();
    final missed = incorrect.where((c) => c['observed'] == 1).length;
    final falseAlarms = incorrect.length - missed;
    report['logistic'] = {
      'correct': total - incorrect.length,
      'accuracy': (total - incorrect.length) / total,
      'balanced_accuracy':
          1 - (missed / positives + falseAlarms / (total - positives)) / 2,
      'missed': missed,
      'false_alarms': falseAlarms,
    };
    return [
      Text(
        context.tr('Алжир · два регіони, 2012', 'Algeria · two regions, 2012'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      if (experiment.containsKey('transitions'))
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _newLabels,
          onChanged: (value) => setState(() {
            _newLabels = value;
            _threshold = 50;
          }),
          title: Text(
            context.tr(
              'Лише після днів без пожежі',
              'Only after fire-free days',
            ),
          ),
          subtitle: Text(
            context.tr(
              'Окрема модель для переходів від «немає» до «є».',
              'Separate model for changes from absent to present.',
            ),
          ),
        ),
      const SizedBox(height: 10),
      Text(
        context.tr(
          'Чи буде позначка «пожежа» завтра? Модель використовує сьогоднішні температуру, вологість, вітер та опади. Навчання: червень–серпень (${report['train']} прикладів). Тест: вересень, ${report['positives']} днів із позначкою пожежі з $total спостережень.',
          'Will tomorrow be labelled “fire”? Inputs: today’s temperature, humidity, wind and rainfall. Training: June–August (${report['train']} examples). Test: September, ${report['positives']} fire labels in $total region-days.',
        ),
      ),
      const SizedBox(height: 12),
      if (report['august_threshold'] case final num threshold)
        OutlinedButton.icon(
          onPressed: () =>
              setState(() => _threshold = (threshold * 100).round()),
          icon: const Icon(Icons.science_outlined),
          label: Text(
            context.tr(
              'Поріг за серпнем: $threshold',
              'August-selected threshold: $threshold',
            ),
          ),
        ),
      Row(
        children: [
          Expanded(
            child: Text(
              '${context.tr('Поріг моделі', 'Decision threshold')}: ${(_threshold / 100).toStringAsFixed(2)}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          TextButton(
            onPressed: _threshold == 50
                ? null
                : () => setState(() => _threshold = 50),
            child: Text(context.tr('Скинути', 'Reset')),
          ),
        ],
      ),
      Semantics(
        label: context.tr('Поріг моделі', 'Decision threshold'),
        child: Slider(
          value: _threshold.toDouble(),
          min: 5,
          max: 95,
          divisions: 18,
          semanticFormatterCallback: (v) => (v / 100).toStringAsFixed(2),
          onChanged: (v) => setState(() => _threshold = v.round()),
        ),
      ),
      Text(
        context.tr(
          'Нижчий поріг дає більше сповіщень. Зміни на тестових даних — лише ілюстрація, початковий поріг 0,50.',
          'Lower thresholds flag more days. Changes on test data are exploratory. Original threshold: 0.50.',
        ),
        style: Theme.of(context).textTheme.bodySmall,
      ),
      for (final (key, title) in [
        ('logistic', context.tr('Логістична регресія', 'Logistic regression')),
        (
          'persistence',
          context.tr('Як і попереднього дня', 'Same as previous day'),
        ),
      ]) ...[
        const Divider(height: 30),
        Text(
          '$title · ${report[key]['correct']}/$total',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: (report[key]['accuracy'] as num).toDouble(),
          minHeight: 10,
          color: key == 'logistic'
              ? MonitorColors.fire
              : const Color(0xff126858),
          semanticsLabel: title,
        ),
        const SizedBox(height: 8),
        Text(
          '${context.tr('Пропуски', 'Misses')}: ${report[key]['missed']} · ${context.tr('Хибні тривоги', 'False alarms')}: ${report[key]['false_alarms']}',
        ),
        Text(
          '${context.tr('Збалансована точність', 'Balanced accuracy')}: ${((report[key]['balanced_accuracy'] as num) * 100).toStringAsFixed(1)}%',
        ),
      ],
      const Divider(height: 30),
      if (_newLabels)
        Text(
          context.tr(
            'Виявлено ${report['positives'] - report['logistic']['missed']} із ${report['positives']} переходів. Загальна частка правильних відповідей приховує пропуски.',
            'Detected ${report['positives'] - report['logistic']['missed']} of ${report['positives']} transitions. Overall accuracy can mask missed events.',
          ),
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            color: MonitorColors.fire,
          ),
        ),
      Text(
        context.tr(
          'При порозі 0,50 модель поступилася простому правилу. Дані описують наявність пожежі, а не початок нового займання. Перенесення оцінок на Україну не перевірено.',
          'At 0.50 the model trailed the baseline. Labels represent fire presence, not new ignitions. Transfer to Ukraine has not been tested.',
        ),
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      ExpansionTile(
        title: Text(context.tr('Помилки моделі', 'Misclassified cases')),
        children: [
          for (final c in incorrect)
            ListTile(
              dense: true,
              title: Text('${c['day']} · ${c['region']}'),
              subtitle: Text(
                c['observed'] == 1
                    ? context.tr('Пропуск', 'Miss')
                    : context.tr('Хибна тривога', 'False alarm'),
              ),
            ),
        ],
      ),
      SelectableText(
        'F. Abid · UCI Algerian Forest Fires · CC BY 4.0\n${report['source']}',
      ),
    ];
  }

  Widget _score(Json score, String label, bool baseline) {
    final iou = score['iou'] as num?;
    final area = score['predicted_ha'] as num?;
    final observed = score['observed_ha'] as num?;
    final format = NumberFormat.decimalPattern(context.tr('uk', 'en'));
    final value = iou == null
        ? '—'
        : NumberFormat('0.000', context.tr('uk', 'en')).format(iou);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(label)),
              Text(
                'IoU $value',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (iou != null)
            LinearProgressIndicator(
              value: iou.toDouble(),
              minHeight: 9,
              semanticsLabel: label,
              semanticsValue: 'IoU $value',
              color: baseline ? const Color(0xff126858) : MonitorColors.fire,
              backgroundColor: MonitorColors.border,
              borderRadius: BorderRadius.circular(6),
            ),
          if (area != null && observed != null)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                context.tr(
                  'Оцінка: ${format.format(area)} га · контур: ${format.format(observed)} га',
                  'Predicted: ${format.format(area)} ha · observed: ${format.format(observed)} ha',
                ),
                style: const TextStyle(fontSize: 12, color: MonitorColors.ink),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _validation(Json data) => [
    Text(
      context.tr(data['case'] as String, 'EMSR435 · Chornobyl, April 2020'),
      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
    ),
    const SizedBox(height: 12),
    Text(
      context.tr(
        'Зіставлення з пізнішими контурами Copernicus. IoU — частка перетину площ у їх об’єднанні: 1 означає збіг, 0 — відсутність перетину. Архівний тест виконано без нової поправки на схил.',
        'Comparison against later Copernicus perimeters. Intersection over union (IoU) ranges from 0 for no overlap to 1 for a perfect match. This benchmark predates the slope correction.',
      ),
    ),
    for (final interval in (data['intervals'] as List).cast<Json>()) ...[
      const Divider(height: 30),
      Text(
        '${localTime(DateTime.parse(interval['start_at'] as String))} → ${localTime(DateTime.parse(interval['end_at'] as String))}',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      for (final (key, label) in [
        ('directional', context.tr('Модель зі сталим вітром', 'Fixed wind')),
        (
          'isotropic',
          context.tr('Без напрямного ефекту', 'No wind direction effect'),
        ),
        (
          'persistence',
          context.tr('Без нового поширення', 'Unchanged perimeter'),
        ),
      ])
        _score(interval[key] as Json, label, key == 'persistence'),
      if (interval['growth_limited'] case final Json limited) ...[
        _score(
          limited,
          context.tr(
            'За попереднім темпом приросту',
            'Prior growth rate limit',
          ),
          false,
        ),
        Text(
          context.tr(
            'Лише нові клітинки: IoU ${interval['growth_only']['iou']?.toStringAsFixed(3) ?? '—'}. Близька загальна площа не означає правильний напрямок поширення.',
            'New cells only: IoU ${interval['growth_only']['iou']?.toStringAsFixed(3) ?? '—'}. A close total area does not imply an accurate spread direction.',
          ),
        ),
      ],
    ],
    const Divider(height: 30),
    Text(
      context.tr(
        'На цьому випадку проста модель переоцінює площу. Це не валідований оперативний прогноз.',
        'The model overestimated area in this case. It is not validated for operational decisions.',
      ),
      style: const TextStyle(
        fontWeight: FontWeight.w700,
        color: MonitorColors.amber,
      ),
    ),
    for (final caveat
        in context.english
            ? [
                'One event, ${data['intervals'].length} intervals. Perimeters are not road closure times.',
              ]
            : data['caveats'] as List)
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(caveat as String),
      ),
    const SizedBox(height: 16),
    const Text(
      'Copernicus EMSR435, © European Union, 2020. SHA-256: archive_validation_result.json.',
      style: TextStyle(fontSize: 12, color: MonitorColors.muted),
    ),
  ];
}
