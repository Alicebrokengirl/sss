import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'design_system.dart';
import 'observation_panel.dart';
import 'scenario_data.dart';
import 'threat_panel.dart';
import 'transport_data.dart';
import 'transport_screen.dart';
import 'ukraine_map.dart';
import 'village_map.dart';

const evacuationRoute = '/evacuation';

void runResearchApp() {
  const endpoint = String.fromEnvironment('API_BASE_URL');
  runApp(
    LastBusApp(
      source: endpoint.isEmpty
          ? BundledScenarios()
          : ApiScenarios(Uri.parse(endpoint)),
    ),
  );
}

class LastBusApp extends StatelessWidget {
  const LastBusApp({super.key, required this.source, this.initialScenario});

  final ScenarioSource source;
  final String? initialScenario;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Останній автобус',
    locale: const Locale('uk'),
    supportedLocales: const [Locale('uk')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildAppTheme(),
    home: ResearchScreen(source: source, initialScenario: initialScenario),
  );
}

class ResearchScreen extends StatefulWidget {
  const ResearchScreen({
    super.key,
    required this.source,
    this.initialScenario,
    this.loadCommunityTrips,
  });

  final ScenarioSource source;
  final String? initialScenario;
  final Future<TransportBoard> Function()? loadCommunityTrips;

  @override
  State<ResearchScreen> createState() => _ResearchScreenState();
}

class _ResearchScreenState extends State<ResearchScreen> {
  final _mapKey = GlobalKey();
  late ScenarioSource _source;
  ScenarioLibrary? _library;
  ScenarioResult? _result;
  ScenarioResult? _alternate;
  String? _selectedScenario;
  String? _comparisonScenario;
  String? _inspectedStop;
  String? _error;
  bool _busy = true;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _source = widget.source;
    _load();
  }

  @override
  void dispose() {
    _source.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final library = await _source.load();
      if (library.scenarios.isEmpty) throw StateError('No scenarios');
      if (!mounted) return;
      setState(() {
        _library = library;
        _selectedScenario =
            library.scenarios
                .where((scenario) => scenario.id == widget.initialScenario)
                .firstOrNull
                ?.id ??
            library.scenarios
                .where((scenario) => scenario.isObservationSeeded)
                .firstOrNull
                ?.id ??
            library.scenarios
                .where((scenario) => scenario.isFireModel)
                .firstOrNull
                ?.id ??
            library.scenarios.first.id;
      });
      await _calculate();
    } catch (_) {
      if (mounted) setState(() => _error = 'Не вдалося завантажити сценарії.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _calculate({bool comparison = false}) async {
    final id = comparison ? _comparisonScenario : _selectedScenario;
    if (id == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await _source.calculate(id);
      if (!mounted) return;
      setState(() {
        if (comparison) {
          _alternate = result;
        } else {
          _result = result;
          _alternate = null;
          _inspectedStop = result.recommended.firstOrNull;
          _comparisonScenario = _library!.scenarios
              .where(
                (option) =>
                    option.id != id && option.site == result.scenario.site,
              )
              .firstOrNull
              ?.id;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Не вдалося отримати розрахунок. Повторіть запит.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _useDemo() {
    _source.dispose();
    setState(() {
      _source = BundledScenarios();
      _library = null;
      _result = null;
      _alternate = null;
      _page = 0;
    });
    _load();
  }

  void _showRoute(String stop) {
    setState(() => _inspectedStop = stop);
    final map = _mapKey.currentContext;
    if (map != null) {
      Scrollable.ensureVisible(
        map,
        duration: const Duration(milliseconds: 280),
        alignment: .12,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final typography = Theme.of(context).textTheme;
    final library = _library;
    final result = _result;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Останній автобус'),
        leading: Navigator.of(context).canPop()
            ? const BackButton()
            : const Padding(
                padding: EdgeInsets.all(12),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.forest,
                    borderRadius: BorderRadius.all(Radius.circular(10)),
                  ),
                  child: Icon(
                    Icons.local_fire_department_outlined,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
              ),
        actions: [
          if (widget.loadCommunityTrips
              case final Future<TransportBoard> Function() load)
            IconButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(builder: (_) => TransportScreen(load: load)),
              ),
              tooltip: 'Рейси громади',
              icon: const Icon(Icons.list_alt_outlined),
            ),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _page,
        onDestinationSelected: _busy
            ? null
            : (page) => setState(() {
                _page = page;
                _error = null;
              }),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.map_outlined), label: 'План'),
          NavigationDestination(
            icon: Icon(Icons.compare_arrows),
            label: 'Порівняння',
          ),
          NavigationDestination(icon: Icon(Icons.public), label: 'Україна'),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SingleChildScrollView(
              key: PageStorageKey(_page),
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_page == 2)
                    UkraineMap(
                      openSite: _openSite,
                      availableSites: {
                        for (final option in library?.scenarios ?? <Scenario>[])
                          if (option.site case final String site) site,
                      },
                    )
                  else ...[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: StatusPill(
                        icon: Icons.science_outlined,
                        text: result?.observations != null
                            ? 'АРХІВНІ ДАНІ · СЦЕНАРНА МОДЕЛЬ'
                            : _source.isDemo
                            ? 'ДЕМОНСТРАЦІЙНІ ДАНІ'
                            : 'СЦЕНАРНА МОДЕЛЬ',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _page == 0
                          ? 'Пожежа та евакуація'
                          : 'Порівняння сценаріїв',
                      style: typography.headlineMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _page == 0
                          ? 'Куди піде вогонь без гасіння — і чи встигне останній автобус?'
                          : 'Перевірте, чи змінюється рекомендована зупинка за інших умов.',
                      style: typography.bodyLarge,
                    ),
                    const SizedBox(height: 20),
                    if (_page == 0 && library != null && result != null) ...[
                      _Recommendation(
                        village: result.village ?? library.village,
                        result: result,
                      ),
                      if (_inspectedStop case final String stop)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: OutlinedButton.icon(
                            onPressed: () => _showRoute(stop),
                            icon: const Icon(Icons.route_outlined),
                            label: const Text('До карти рейсів'),
                          ),
                        ),
                      const SizedBox(height: 20),
                    ],
                    if (_page == 0 && library != null) ...[
                      _scenarioPicker(library.scenarios, _selectedScenario, (
                        value,
                      ) {
                        setState(() => _selectedScenario = value);
                      }),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: _busy ? null : () => _calculate(),
                        icon: const Icon(Icons.calculate_outlined),
                        label: Text(
                          _busy ? 'Виконується розрахунок…' : 'Розрахувати',
                        ),
                      ),
                      if (_selectedScenario != result?.scenario.id)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'Для вибраного сценарію натисніть «Розрахувати».',
                          ),
                        ),
                    ],
                    if (_busy)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: LinearProgressIndicator(
                          semanticsLabel: 'Виконується розрахунок',
                        ),
                      ),
                    if (_error case final String error)
                      Card(
                        color: colors.errorContainer,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(error),
                              Wrap(
                                spacing: 8,
                                children: [
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () {
                                            if (library == null) {
                                              _load();
                                            } else {
                                              _calculate(
                                                comparison: _page == 1,
                                              );
                                            }
                                          },
                                    child: const Text('Повторити'),
                                  ),
                                  if (!_source.isDemo)
                                    TextButton(
                                      onPressed: _busy ? null : _useDemo,
                                      child: const Text('Відкрити демо'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (library != null && result != null) ...[
                      const SizedBox(height: 20),
                      if (_page == 0)
                        ..._planPage(library.village, result)
                      else
                        ..._comparePage(library, result),
                    ] else if (_page == 1 && !_busy && _error == null)
                      const Text('Спочатку розрахуйте план на вкладці «План».'),
                    const SizedBox(height: 20),
                    const Text(
                      'Для порівняння сценаріїв. Не є повідомленням про реальну небезпеку.',
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openSite(String site) {
    final options =
        _library?.scenarios.where((option) => option.site == site).toList() ??
        <Scenario>[];
    final scenario =
        options.where((option) => option.isObservationSeeded).firstOrNull ??
        options.where((option) => option.isFireModel).firstOrNull ??
        options.firstOrNull;
    if (scenario == null) return;
    setState(() {
      _selectedScenario = scenario.id;
      _page = 0;
    });
    _calculate();
  }

  Widget _scenarioPicker(
    List<Scenario> options,
    String? selected,
    ValueChanged<String?> onChange,
  ) {
    return InputDecorator(
      decoration: const InputDecoration(labelText: 'Сценарій'),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          isExpanded: true,
          itemHeight: null,
          value: selected,
          onChanged: _busy || options.isEmpty ? null : onChange,
          items: [
            for (final option in options)
              DropdownMenuItem(
                value: option.id,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(option.name),
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _planPage(Village village, ScenarioResult result) {
    village = result.village ?? village;
    final plan = result.plans
        .where((plan) => plan.stop == _inspectedStop)
        .firstOrNull;
    return [
      if (result.observations case final ObservationSnapshot snapshot) ...[
        ObservationPanel(
          snapshot: snapshot,
          appliedToModel: result.scenario.isObservationSeeded,
        ),
        const SizedBox(height: 16),
      ],
      ThreatPanel(village: village, result: result),
      const SizedBox(height: 20),
      const SectionHeading(
        'Перевірка плану на карті',
        number: '02 / СИМУЛЯЦІЯ',
        subtitle: 'Вогонь, перекриття й автобус на одній шкалі часу.',
      ),
      if (result.village != null)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
            'Зупинки, пункт прийому й перекриття — умовні. Геометрія вулиць: © OpenStreetMap contributors.',
          ),
        ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: VillageMap(
            key: _mapKey,
            village: village,
            result: result,
            plan: plan,
          ),
        ),
      ),
      const SizedBox(height: 28),
      const SectionHeading(
        'Зупинки й рейси',
        number: '03 / ВАРІАНТИ',
        subtitle: 'Відкрийте зупинку, щоб перевірити розклад і невивезених мешканців.',
      ),
      for (final option in result.plans) ...[
        _PlanCard(
          village: village,
          result: result,
          plan: option,
          showRoute: () => _showRoute(option.stop),
          isSelected: option.stop == _inspectedStop,
        ),
        const SizedBox(height: 8),
      ],
    ];
  }

  List<Widget> _comparePage(ScenarioLibrary library, ScenarioResult result) {
    final comparison = _alternate;
    final village = result.village ?? library.village;
    final options = library.scenarios
        .where(
          (option) =>
              option.id != result.scenario.id &&
              option.site == result.scenario.site,
        )
        .toList();
    return [
      _Recommendation(village: village, result: result),
      if (options.isNotEmpty) ...[
        const SizedBox(height: 16),
        _scenarioPicker(
          options,
          _comparisonScenario,
          (value) => setState(() {
            _comparisonScenario = value;
            _alternate = null;
          }),
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _busy || _comparisonScenario == null
              ? null
              : () => _calculate(comparison: true),
          icon: const Icon(Icons.compare_arrows),
          label: const Text('Порівняти'),
        ),
      ],
      if (comparison != null) ...[
        const SizedBox(height: 16),
        ThreatPanel(village: village, result: comparison),
        const SizedBox(height: 16),
        _Recommendation(village: village, result: comparison),
        const SizedBox(height: 16),
        _heading('Різниця за зупинками'),
        const SizedBox(height: 10),
        for (final before in result.plans)
          for (final after in comparison.plans.where(
            (plan) => plan.stop == before.stop,
          ))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        village.nameOf(before.stop),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        '${result.scenario.name}: ${before.delivered}/${before.total} · ${modelTime(before.lastArrival)}',
                      ),
                      Text(
                        '${comparison.scenario.name}: ${after.delivered}/${after.total} · ${modelTime(after.lastArrival)}',
                      ),
                      if (after.unserved.isNotEmpty)
                        Text(
                          'Не встигли: ${districtCounts(village, after.unserved)}',
                        ),
                    ],
                  ),
                ),
              ),
            ),
      ],
    ];
  }

  Widget _heading(String text) =>
      Text(text, style: Theme.of(context).textTheme.titleLarge);
}

String districtCounts(Village village, Map<String, int> counts) => counts
    .entries
    .map((entry) => '${village.nameOf(entry.key)} · ${entry.value}')
    .join(', ');

class _Recommendation extends StatelessWidget {
  const _Recommendation({required this.village, required this.result});

  final Village village;
  final ScenarioResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final best = result.plans
        .where((plan) => result.recommended.contains(plan.stop))
        .firstOrNull;
    final hasDemand = result.plans.any((plan) => plan.total > 0);
    final refugeCloses = result.stopClosures[village.refuge];
    final complete = best != null && best.delivered == best.total;
    final foreground = complete ? Colors.white : theme.colorScheme.onSurface;
    return Card(
      color: complete ? AppColors.forest : AppColors.paleAmber,
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: foreground),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    complete ? Icons.check_circle_outline : Icons.info_outline,
                    color: foreground,
                    size: 20,
                  ),
                  Text(
                    'РЕЗУЛЬТАТ РОЗРАХУНКУ',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: foreground,
                      letterSpacing: 1.4,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(result.scenario.name),
              const SizedBox(height: 16),
              if (best == null) ...[
                Text(
                  hasDemand
                      ? 'За цих умов жоден план не доставляє людей.'
                      : 'Автобус не потрібен.',
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: foreground,
                  ),
                ),
                if (hasDemand &&
                    refugeCloses != null &&
                    refugeCloses <= result.horizon)
                  Text(
                    'Умовний пункт прийому стає недоступним на ${modelTime(refugeCloses)} від оповіщення.',
                  ),
              ] else ...[
                Text(
                  result.recommended.length == 1
                      ? 'Рекомендована зупинка'
                      : 'Рівноцінні рекомендовані зупинки',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: foreground,
                  ),
                ),
                Text(
                  result.recommended.map(village.nameOf).join(' / '),
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: foreground,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '${best.delivered} із ${best.total}',
                  style: theme.textTheme.displaySmall?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -1.5,
                  ),
                ),
                const Text('мешканців у пункті прийому'),
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: best.total == 0 ? 0 : best.delivered / best.total,
                    minHeight: 5,
                    color: complete ? const Color(0xffc5e2aa) : AppColors.amber,
                    backgroundColor: foreground.withValues(alpha: .12),
                    semanticsLabel:
                        'Доставлено ${best.delivered} із ${best.total} мешканців',
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 14,
                  runSpacing: 10,
                  children: [
                    MetricTile(
                      modelTime(best.lastArrival),
                      'Останнє прибуття',
                      onDark: complete,
                    ),
                    if (result.recommended.length == 1)
                      MetricTile(
                        modelTime(best.margin),
                        'Запас на маршруті',
                        onDark: complete,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  best.delivered == best.total
                      ? 'Усі встигають. Серед планів із цим результатом обрано найраніше останнє прибуття.'
                      : 'Цей варіант доставляє найбільше людей. Не встигли: ${districtCounts(village, best.unserved)}.',
                ),
                const SizedBox(height: 4),
                Text(
                  'Час у форматі хв:с від оповіщення; запас — тривалість.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: foreground.withValues(alpha: .8),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.village,
    required this.result,
    required this.plan,
    required this.isSelected,
    required this.showRoute,
  });

  final Village village;
  final ScenarioResult result;
  final Plan plan;
  final bool isSelected;
  final VoidCallback showRoute;

  @override
  Widget build(BuildContext context) => Card(
    child: ExpansionTile(
      key: PageStorageKey('plan-${result.scenario.id}-${plan.stop}'),
      leading: Icon(
        result.recommended.contains(plan.stop)
            ? Icons.verified_outlined
            : Icons.location_on_outlined,
        color: AppColors.forest,
      ),
      title: Text(village.nameOf(plan.stop)),
      subtitle: Text(
        '${plan.delivered}/${plan.total} доставлено · ${modelTime(plan.lastArrival)}',
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (result.recommended.contains(plan.stop))
              const StatusPill(
                icon: Icons.check_circle_outline,
                text: 'Рекомендована',
              ),
            if (result.nearest.contains(plan.stop))
              const StatusPill(
                icon: Icons.directions_walk,
                text: 'Найближча пішки',
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text('Запас на маршруті: ${modelTime(plan.margin)}'),
        if (plan.unserved.isNotEmpty)
          Text('Не встигли: ${districtCounts(village, plan.unserved)}'),
        if (plan.unreachable.isNotEmpty)
          Text(
            'Без доступного пішого шляху: ${districtCounts(village, plan.unreachable)}',
          ),
        if (plan.longestWaitDistrict case final String district)
          Text(
            'Найдовше очікування: ${modelTime(plan.longestWait)} · ${village.nameOf(district)}',
          ),
        for (final (index, trip) in plan.trips.indexed)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _TripTimeline(trip: trip, number: index + 1),
          ),
        if (plan.trips.isNotEmpty)
          TextButton.icon(
            onPressed: isSelected ? null : showRoute,
            icon: const Icon(Icons.route),
            label: Text(
              isSelected ? 'Маршрут уже на карті' : 'Показати маршрут',
            ),
          ),
      ],
    ),
  );
}

class _TripTimeline extends StatelessWidget {
  const _TripTimeline({required this.trip, required this.number});
  final Trip trip;
  final int number;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.background,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Рейс $number · ${trip.passengers} пасажирів',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 10),
        for (final (icon, label, time) in [
          (Icons.directions_bus_outlined, 'Подача', trip.pickup),
          (Icons.arrow_outward, 'Виїзд', trip.departure),
          (Icons.check_circle_outline, 'Прибуття', trip.arrival),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 18, color: AppColors.forest),
                const SizedBox(width: 10),
                Expanded(child: Text(label)),
                const SizedBox(width: 12),
                Text(
                  modelTime(time),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ],
            ),
          ),
      ],
    ),
  );
}
