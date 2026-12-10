import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'scenario_data.dart';
import 'ukraine_map.dart';
import 'village_map.dart';

void main() {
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
  const LastBusApp({super.key, required this.source});

  final ScenarioSource source;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Останній автобус',
    locale: const Locale('uk'),
    supportedLocales: const [Locale('uk')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: routeColor,
        surface: const Color(0xfff8f7f2),
        primaryContainer: const Color(0xffdeeee5),
      ),
      scaffoldBackgroundColor: const Color(0xfff8f7f2),
      useMaterial3: true,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
      ),
      cardTheme: const CardThemeData(margin: EdgeInsets.zero, elevation: 0),
    ),
    home: _Home(source: source),
  );
}

class _Home extends StatefulWidget {
  const _Home({required this.source});

  final ScenarioSource source;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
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
        _selectedScenario = library.scenarios.first.id;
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
        leading: const Icon(
          Icons.directions_bus_filled_outlined,
          color: routeColor,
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
                      child: _Tag(
                        icon: Icons.science_outlined,
                        text: _source.isDemo
                            ? 'ДЕМОНСТРАЦІЙНІ ДАНІ'
                            : 'СЦЕНАРНА МОДЕЛЬ',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _page == 0 ? 'План евакуації' : 'Порівняння сценаріїв',
                      style: typography.headlineMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _page == 0
                          ? 'Чи встигне останній рейс до закриття дороги?'
                          : 'Перевірте, чи змінюється рекомендована зупинка за інших умов.',
                      style: typography.bodyLarge,
                    ),
                    const SizedBox(height: 20),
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
                        label: const Text('Розрахувати'),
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
    final scenario = _library?.scenarios
        .where((option) => option.site == site)
        .firstOrNull;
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
      decoration: const InputDecoration(
        labelText: 'Сценарій',
        border: OutlineInputBorder(),
      ),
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
      _Recommendation(village: village, result: result),
      const SizedBox(height: 20),
      _heading('Карта евакуації'),
      const SizedBox(height: 8),
      if (result.village != null)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
            'Зупинки, пункт прийому й перекриття — умовні. Геометрія вулиць: © OpenStreetMap contributors.',
          ),
        ),
      VillageMap(key: _mapKey, village: village, result: result, plan: plan),
      const SizedBox(height: 16),
      _heading('Зупинки й рейси'),
      const SizedBox(height: 8),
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
          (value) => setState(() => _comparisonScenario = value),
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
    return Card(
      color: best?.delivered == best?.total && best != null
          ? theme.colorScheme.primaryContainer
          : theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(result.scenario.name, style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            if (best == null) ...[
              Text(
                hasDemand
                    ? 'За цих умов жоден план не доставляє людей.'
                    : 'Автобус не потрібен.',
                style: theme.textTheme.titleLarge,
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
                style: theme.textTheme.titleSmall,
              ),
              Text(
                result.recommended.map(village.nameOf).join(' / '),
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 14,
                runSpacing: 10,
                children: [
                  _Metric('${best.delivered} із ${best.total}', 'Доставлено'),
                  _Metric(modelTime(best.lastArrival), 'Останнє прибуття'),
                  if (result.recommended.length == 1)
                    _Metric(modelTime(best.margin), 'Запас на маршруті'),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                best.delivered == best.total
                    ? 'Усі встигають. Серед планів із цим результатом обрано найраніше останнє прибуття.'
                    : 'Цей варіант доставляє найбільше людей. Не встигли: ${districtCounts(village, best.unserved)}.',
              ),
              const SizedBox(height: 4),
              const Text(
                'Час у форматі хв:с від оповіщення; запас — тривалість.',
              ),
            ],
          ],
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
              const _Tag(
                icon: Icons.check_circle_outline,
                text: 'Рекомендована',
              ),
            if (result.nearest.contains(plan.stop))
              const _Tag(icon: Icons.directions_walk, text: 'Найближча пішки'),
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
            child: Text(
              'Рейс ${index + 1} · ${trip.passengers} пас.\n'
              'Подача ${modelTime(trip.pickup)} · виїзд ${modelTime(trip.departure)} · прибуття ${modelTime(trip.arrival)}',
            ),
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

class _Metric extends StatelessWidget {
  const _Metric(this.value, this.label);

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        value,
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(fontWeight: FontWeight.w700),
      ),
      Text(label, style: Theme.of(context).textTheme.labelMedium),
    ],
  );
}

class _Tag extends StatelessWidget {
  const _Tag({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.secondaryContainer,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 5,
        children: [
          Icon(icon, size: 15),
          Text(text, style: Theme.of(context).textTheme.labelMedium),
        ],
      ),
    ),
  );
}
