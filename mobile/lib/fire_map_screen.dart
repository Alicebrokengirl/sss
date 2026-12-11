import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'monitoring_data.dart';
import 'monitoring_widgets.dart';
import 'research_app.dart' show evacuationRoute;
import 'scenario_data.dart' show Json, loadJsonAsset;
import 'spread_data.dart';
import 'spread_panel.dart';
import 'spread_layers.dart';
import 'monitoring_reports.dart';

class FireMapScreen extends StatefulWidget {
  const FireMapScreen({
    super.key,
    required this.source,
    this.mapTiles = true,
    this.spreadSource,
  });
  final MonitoringSource source;
  final bool mapTiles;
  final SpreadSource? spreadSource;

  @override
  State<FireMapScreen> createState() => _FireMapScreenState();
}

class _FireMapScreenState extends State<FireMapScreen>
    with WidgetsBindingObserver {
  final _map = MapController();
  final _sheet = DraggableScrollableController();
  final _query = TextEditingController();
  final _searchFocus = FocusNode();
  late final Future<List<Polygon>> _boundaries;
  FeedSnapshot? _feed;
  List<PlaceResult>? _places;
  FireObservation? _selected;
  PlaceResult? _selectedPlace;
  LatLng? _location;
  Timer? _debounce;
  Timer? _poll;
  int _request = 0;
  int _hours = 24;
  int _tileGeneration = 0;
  double _zoom = 5;
  double _sheetExtent = .26;
  bool _loading = false;
  bool _searching = false;
  bool _locating = false;
  bool _hideLow = false;
  bool _showObservations = true;
  bool _showBoundaries = true;
  bool _tileError = false;
  bool _connectionLost = false;
  String? _error;
  String? _searchError;
  SpreadSite? _pilot;
  LatLng? _seed;
  SpreadAssessment? _assessment;
  EvacuationPlan? _evacuationPlan;
  String? _assessmentError;
  bool _assessing = false;
  bool _loadingSites = false;
  int _assessmentRequest = 0;
  int _horizonMinutes = 90;
  SpreadSite? _coverageSite;
  final _firebreaks = <Firebreak>[];
  final _breakDraft = <LatLng>[];
  bool _drawingFirebreak = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _boundaries = _loadBoundaries();
    _refresh();
    _startPolling();
  }

  Future<List<Polygon>> _loadBoundaries() async {
    final data = await loadJsonAsset('assets/ukraine.json');
    final polygons = <Polygon>[];
    List<LatLng> ring(List<dynamic> values) => values.map((value) {
      final point = value as List;
      return LatLng((point[1] as num) / 1000, (point[0] as num) / 1000);
    }).toList();
    for (final area in (data['areas'] as List).cast<Json>()) {
      for (final shape in area['polygons'] as List) {
        final rings = shape as List;
        polygons.add(
          Polygon(
            points: ring(rings.first as List),
            holePointsList: [
              for (final hole in rings.skip(1)) ring(hole as List),
            ],
            color: const Color(0x09203f50),
            borderColor: const Color(0xff668493),
            borderStrokeWidth: 1,
          ),
        );
      }
    }
    return polygons;
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(minutes: 1), (_) => _refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPolling();
      _refresh();
    } else {
      _poll?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _debounce?.cancel();
    _query.dispose();
    _searchFocus.dispose();
    _map.dispose();
    _sheet.dispose();
    widget.source.dispose();
    widget.spreadSource?.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final feed = await widget.source.loadFeed();
      if (!mounted) return;
      setState(() {
        _feed = feed;
        _error = null;
        _connectionLost = false;
        if (_selected != null) {
          _selected = feed.observations
              .where((point) => point.id == _selected!.id)
              .firstOrNull;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _connectionLost = true;
          _error = 'Не вдалося оновити дані. Перевірте з’єднання та повторіть.';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _searchChanged(String query) {
    _debounce?.cancel();
    final request = ++_request;
    setState(() {
      _places = null;
      _searchError = null;
      _searching = query.trim().length >= 2;
    });
    if (query.trim().length < 2) return;
    _debounce = Timer(
      const Duration(milliseconds: 450),
      () => _search(query, request),
    );
  }

  Future<void> _search(String query, int request) async {
    if (!mounted || request != _request) return;
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final places = await widget.source.search(query);
      if (!mounted || request != _request) return;
      setState(() {
        _places = places;
        _searchError = null;
      });
    } catch (_) {
      if (mounted && request == _request) {
        setState(
          () => _searchError = 'Пошук тимчасово недоступний. Повторіть запит.',
        );
      }
    } finally {
      if (mounted && request == _request) setState(() => _searching = false);
    }
  }

  void _choosePlace(PlaceResult place) {
    _debounce?.cancel();
    ++_request;
    _searchFocus.unfocus();
    setState(() {
      if (_pilot != null) {
        final mode = _pilot!;
        _cancelSpreadState();
        _pilot = mode;
        _coverageSite = mode.onDemand ? null : mode;
      }
      _places = null;
      _searchError = null;
      _searching = false;
      _selectedPlace = place;
      _selected = null;
    });
    _map.move(place.point, 11);
  }

  void _select(FireObservation point) {
    if (_pilot != null) {
      _chooseSeed(point.point);
      return;
    }
    _searchFocus.unfocus();
    setState(() {
      _selected = point;
      _places = null;
    });
    _map.move(point.point, math.max(_zoom, 11));
    if (_sheet.isAttached) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _sheet.jumpTo(.56);
      } else {
        _sheet.animateTo(
          .56,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    }
  }

  Future<void> _locate() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError('Увімкніть геолокацію на пристрої.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        throw StateError(
          'Доступ до геолокації не надано. Можна знайти місце через пошук.',
        );
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      if (!mounted) return;
      setState(() => _location = LatLng(position.latitude, position.longitude));
      _map.move(_location!, 11);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is StateError
                  ? error.message.toString()
                  : 'Не вдалося визначити місце. Скористайтеся пошуком.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  void _openCluster(ObservationCluster cluster) {
    if (cluster.points.length == 1) {
      _select(cluster.points.first);
    } else if (_zoom < 17) {
      _map.move(cluster.center, math.min(_zoom + 2, 18));
    } else {
      showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        builder: (context) => ListView.builder(
          itemCount: cluster.points.length,
          itemBuilder: (context, index) => ObservationRow(
            point: cluster.points[index],
            onTap: () {
              Navigator.pop(context);
              _select(cluster.points[index]);
            },
          ),
        ),
      );
    }
  }

  Future<void> _openLink(Uri url) async {
    try {
      if (url.scheme != 'https' ||
          !await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw StateError('Link unavailable');
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не вдалося відкрити джерело.')),
        );
      }
    }
  }

  void _fitUkraine() {
    _query.clear();
    _searchChanged('');
    setState(() {
      _selectedPlace = null;
      _selected = null;
      _cancelSpreadState();
    });
    _map.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds(const LatLng(44, 22), const LatLng(52.5, 40.3)),
        padding: const EdgeInsets.fromLTRB(28, 100, 28, 190),
      ),
    );
  }

  void _cancelSpreadState() {
    ++_assessmentRequest;
    _pilot = null;
    _seed = null;
    _assessment = null;
    _evacuationPlan = null;
    _assessmentError = null;
    _assessing = false;
    _coverageSite = null;
    _firebreaks.clear();
    _breakDraft.clear();
    _drawingFirebreak = false;
  }

  Future<void> _choosePilot({
    bool forEvacuation = false,
    FireObservation? observation,
  }) async {
    final source = widget.spreadSource;
    if (source == null || _loadingSites) return;
    setState(() => _loadingSites = true);
    try {
      final sites = await source.sites();
      if (!mounted) return;
      final country = sites.where((site) => site.onDemand).firstOrNull;
      if (country != null && (!forEvacuation || observation != null)) {
        _activatePilot(country);
        if (observation != null) {
          _chooseSeed(observation.point);
          await _assessSpread();
        }
        return;
      }
      await showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        builder: (context) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    forEvacuation
                        ? 'План евакуації'
                        : 'Пілотна оцінка поширення',
                    style: const TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    forEvacuation
                        ? 'Оберіть ділянку й задайте осередок на карті. '
                              'Точки посадки та рейси розраховуються там, де є підготовлений граф.'
                        : 'Оберіть місцевість із підготовленою географією. '
                              'Осередок задається на карті; погода завантажується під час розрахунку.',
                  ),
                ),
                if (sites.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('Немає доступних пілотних місцевостей.'),
                  ),
                for (final site in sites)
                  ListTile(
                    title: Text(site.name),
                    subtitle: Text(site.source),
                    leading: const Icon(Icons.forest_outlined),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.pop(context);
                      _activatePilot(site);
                    },
                  ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не вдалося отримати пілотні ділянки. Повторіть пізніше.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingSites = false);
    }
  }

  void _activatePilot(SpreadSite site) {
    _searchFocus.unfocus();
    _query.clear();
    _searchChanged('');
    setState(() {
      _cancelSpreadState();
      _pilot = site;
      _coverageSite = site.onDemand ? null : site;
      _selectedPlace = null;
      _selected = null;
    });
    if (!site.onDemand) {
      _map.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(site.frame),
          padding: const EdgeInsets.fromLTRB(25, 100, 60, 300),
        ),
      );
    }
    if (_sheet.isAttached) _sheet.jumpTo(.42);
  }

  void _chooseSeed(LatLng point) {
    if (_pilot == null || _assessing) return;
    if (_drawingFirebreak) {
      if (_coverageSite == null || !_coverageSite!.contains(point)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Смуга має бути всередині завантаженої ділянки.'),
          ),
        );
        return;
      }
      if (_breakDraft.isEmpty) {
        setState(() => _breakDraft.add(point));
      } else {
        if (const Distance().as(LengthUnit.Meter, _breakDraft.first, point) <
            10) {
          return;
        }
        setState(() {
          _firebreaks.add(Firebreak(_breakDraft.first, point));
          _breakDraft.clear();
          _drawingFirebreak = false;
          _assessment = null;
          _assessmentError = null;
        });
      }
      return;
    }
    if (!_pilot!.contains(point)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _pilot!.onDemand
                ? 'Оберіть точку в межах України.'
                : 'Оберіть осередок усередині синьої рамки.',
          ),
        ),
      );
      return;
    }
    setState(() {
      _seed = point;
      _assessment = null;
      _assessmentError = null;
      ++_assessmentRequest;
      _coverageSite = _pilot!.onDemand ? null : _pilot;
      _firebreaks.clear();
      _breakDraft.clear();
    });
  }

  Future<void> _assessSpread() async {
    final site = _pilot;
    final seed = _seed;
    final source = widget.spreadSource;
    if (site == null || seed == null || source == null || _assessing) return;
    final request = ++_assessmentRequest;
    final fitCoverage = site.onDemand && _coverageSite == null;
    setState(() {
      _assessing = true;
      _assessment = null;
      _evacuationPlan = null;
      _assessmentError = null;
    });
    try {
      final result = await source.assess(
        site,
        seed,
        _horizonMinutes,
        firebreaks: List.unmodifiable(_firebreaks),
      );
      if (!mounted || request != _assessmentRequest) return;
      setState(() {
        _assessment = result;
        _evacuationPlan =
            result.evacuation?.best ?? result.evacuation?.plans.firstOrNull;
        _coverageSite = result.site;
      });
      if (fitCoverage) {
        _map.fitCamera(
          CameraFit.bounds(
            bounds: LatLngBounds.fromPoints(result.site.frame),
            padding: const EdgeInsets.fromLTRB(25, 100, 60, 300),
            maxZoom: 16,
          ),
        );
      }
    } catch (error) {
      if (mounted && request == _assessmentRequest) {
        setState(
          () => _assessmentError = error is AssessmentFailure
              ? error.message
              : 'Не вдалося побудувати оцінку. Перевірте мережу та повторіть.',
        );
      }
    } finally {
      if (mounted && request == _assessmentRequest) {
        setState(() => _assessing = false);
      }
    }
  }

  void _focusTarget(SpreadTarget target) {
    if (target.points.length == 1) {
      _map.move(target.points.single, 15);
    } else {
      _map.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(target.points),
          padding: const EdgeInsets.fromLTRB(50, 100, 60, 280),
          maxZoom: 16,
        ),
      );
    }
  }

  void _focusEvacuation(EvacuationPlan plan) {
    final points = [
      plan.pickup.point,
      for (final trip in plan.trips) ...trip.inbound,
      for (final trip in plan.trips) ...trip.outbound,
    ];
    if (points.length < 2) return;
    if (_sheet.isAttached) _sheet.jumpTo(.26);
    _map.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(points),
        padding: EdgeInsets.fromLTRB(36, 105, 80, _sheet.isAttached ? 250 : 75),
        maxZoom: 16,
      ),
    );
  }

  void _toggleFirebreak() {
    if (_coverageSite == null || _assessing) return;
    setState(() {
      _drawingFirebreak = !_drawingFirebreak;
      _breakDraft.clear();
    });
    if (_drawingFirebreak && _sheet.isAttached) _sheet.jumpTo(.25);
  }

  void _showSignals() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => MonitoringReportSheet(
      title: 'Історія супутникових сигналів',
      loader: widget.source.signalHistory,
      kind: 'signals',
    ),
  );

  void _showValidation() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => MonitoringReportSheet(
      title: 'Перевірка моделі на архіві',
      loader: widget.source.validationReport,
      kind: 'validation',
    ),
  );

  List<FireObservation> get _visible {
    final points =
        _feed?.filtered(
          now: DateTime.now().toUtc(),
          hours: _hours,
          hideLowConfidence: _hideLow,
        ) ??
        <FireObservation>[];
    final center = _selectedPlace?.point;
    if (center == null) return points;
    const distance = Distance();
    return points
        .where(
          (point) =>
              distance.as(LengthUnit.Kilometer, center, point.point) <= 50,
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    appBar: AppBar(
      backgroundColor: Colors.white,
      leading: const Icon(
        Icons.local_fire_department_outlined,
        color: MonitorColors.fire,
      ),
      title: const Text(
        'Пожежі України',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
      ),
      actions: [
        IconButton(
          onPressed: () =>
              Navigator.of(context).pushNamed<void>(evacuationRoute),
          tooltip: 'Модель евакуації',
          icon: const Icon(Icons.directions_bus_outlined),
        ),
        if (widget.spreadSource != null)
          IconButton(
            onPressed: _pilot != null
                ? () => setState(_cancelSpreadState)
                : _loadingSites
                ? null
                : _choosePilot,
            tooltip: _pilot != null ? 'Закрити оцінку' : 'Оцінити поширення',
            icon: Icon(_pilot != null ? Icons.close : Icons.analytics_outlined),
          ),
        if (widget.spreadSource != null && _pilot == null)
          IconButton(
            onPressed: _loadingSites
                ? null
                : () => _choosePilot(forEvacuation: true),
            tooltip: 'План евакуації',
            icon: const Icon(Icons.route_outlined),
          ),
        IconButton(
          onPressed: _loading ? null : _refresh,
          tooltip: 'Оновити спостереження',
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          onPressed: _showAbout,
          tooltip: 'Джерела та можливості',
          icon: const Icon(Icons.info_outline),
        ),
      ],
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1),
      ),
    ),
    body: SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 950;
          if (wide) {
            return Row(
              children: [
                SizedBox(
                  width: 360,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: _searchBox(),
                      ),
                      Expanded(child: _panel(null)),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(child: _mapCanvas(wide: true)),
              ],
            );
          }
          return Stack(
            children: [
              Positioned.fill(child: _mapCanvas(wide: false)),
              Positioned(top: 14, left: 14, right: 14, child: _searchBox()),
              NotificationListener<DraggableScrollableNotification>(
                onNotification: (notification) {
                  if ((_sheetExtent - notification.extent).abs() > .01) {
                    setState(() => _sheetExtent = notification.extent);
                  }
                  return false;
                },
                child: DraggableScrollableSheet(
                  controller: _sheet,
                  initialChildSize: .26,
                  minChildSize: .16,
                  maxChildSize: .80,
                  builder: (context, controller) => Material(
                    elevation: 8,
                    color: Colors.white,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(22),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: _panel(controller),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _searchBox() => Material(
    elevation: 3,
    shadowColor: Colors.black26,
    borderRadius: BorderRadius.circular(14),
    clipBehavior: Clip.antiAlias,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const ValueKey('place-search'),
          controller: _query,
          focusNode: _searchFocus,
          onChanged: _searchChanged,
          textInputAction: TextInputAction.search,
          onSubmitted: (value) {
            _debounce?.cancel();
            if (value.trim().length >= 2) _search(value, ++_request);
          },
          decoration: InputDecoration(
            labelText: 'Знайти місто або село',
            hintText: 'Наприклад, Наталине',
            prefixIcon: const Icon(Icons.search),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            filled: true,
            fillColor: Colors.white,
            suffixIcon: _query.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистити пошук',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      _query.clear();
                      _searchChanged('');
                      setState(() {
                        _selectedPlace = null;
                        _selected = null;
                      });
                    },
                  ),
          ),
        ),
        if (_searching)
          const LinearProgressIndicator(
            minHeight: 2,
            semanticsLabel: 'Шукаємо населений пункт',
          ),
        if (_searchError != null)
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                Text(_searchError!),
                TextButton(
                  onPressed: () => _search(_query.text, ++_request),
                  child: const Text('Повторити пошук'),
                ),
              ],
            ),
          ),
        if (_places != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 270),
            child: _places!.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Нічого не знайдено. Уточніть назву.'),
                  )
                : ListView(
                    shrinkWrap: true,
                    children: [
                      for (final place in _places!)
                        ListTile(
                          title: Text(place.name),
                          subtitle: Text(place.subtitle),
                          leading: const Icon(Icons.location_on_outlined),
                          onTap: () => _choosePlace(place),
                        ),
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(
                          'Пошук: ${_places!.map((place) => place.source).toSet().join(' · ')}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
          ),
      ],
    ),
  );

  Widget _mapCanvas({required bool wide}) => LayoutBuilder(
    builder: (context, constraints) {
      final points = _visible;
      final clusters = clusterObservations(points, _zoom);
      return Stack(
        children: [
          Positioned.fill(
            child: FutureBuilder<List<Polygon>>(
              future: _boundaries,
              builder: (context, snapshot) => FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: const LatLng(48.7, 31.2),
                  initialZoom: 5,
                  initialCameraFit: CameraFit.bounds(
                    bounds: LatLngBounds(
                      const LatLng(44, 22),
                      const LatLng(52.5, 40.3),
                    ),
                    padding: EdgeInsets.fromLTRB(
                      24,
                      wide ? 24 : 100,
                      24,
                      wide ? 24 : 180,
                    ),
                  ),
                  minZoom: 4,
                  maxZoom: 18,
                  backgroundColor: const Color(0xffe8eef1),
                  onTap: (_, point) => _chooseSeed(point),
                  onPositionChanged: (camera, _) {
                    if ((camera.zoom - _zoom).abs() >= .2) {
                      setState(() => _zoom = camera.zoom);
                    }
                  },
                ),
                children: [
                  if (widget.mapTiles)
                    TileLayer(
                      key: ValueKey(_tileGeneration),
                      urlTemplate: const String.fromEnvironment(
                        'MAP_TILE_URL',
                        defaultValue:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      ),
                      userAgentPackageName: 'org.lastbus.firemonitor',
                      maxNativeZoom: 19,
                      errorTileCallback: (_, _, _) {
                        if (!_tileError) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) setState(() => _tileError = true);
                          });
                        }
                      },
                    ),
                  if (_showBoundaries && snapshot.hasData)
                    PolygonLayer(polygons: snapshot.data!),
                  ...spreadLayers(
                    result: _assessment,
                    coverage: _coverageSite,
                    firebreaks: _firebreaks,
                    draft: _breakDraft,
                    evacuation: _assessment == null ? null : _evacuationPlan,
                  ),
                  MarkerLayer(
                    markers: [
                      if (_seed != null)
                        Marker(
                          point: _seed!,
                          width: 42,
                          height: 42,
                          child: const Tooltip(
                            message: 'Осередок задано користувачем',
                            child: Icon(
                              Icons.add_location_alt,
                              color: Color(0xffa52f29),
                              size: 38,
                            ),
                          ),
                        ),
                      if (_showObservations)
                        for (final cluster in clusters)
                          Marker(
                            point: cluster.center,
                            width: cluster.points.length > 1 ? 48 : 44,
                            height: 48,
                            child: Tooltip(
                              message: cluster.points.length > 1
                                  ? '${observationCount(cluster.points.length)}; збільшити'
                                  : 'Термоточка · ${localTime(cluster.points.first.observedAt)}',
                              child: Semantics(
                                button: true,
                                label: cluster.points.length > 1
                                    ? '${cluster.points.length} супутникових спостережень'
                                    : 'Відкрити термоточку',
                                child: InkResponse(
                                  onTap: () => _openCluster(cluster),
                                  child: Center(
                                    child: Container(
                                      width: cluster.points.length > 1
                                          ? 40
                                          : 30,
                                      height: cluster.points.length > 1
                                          ? 40
                                          : 30,
                                      decoration: BoxDecoration(
                                        color:
                                            _selected?.id ==
                                                cluster.points.first.id
                                            ? MonitorColors.ink
                                            : MonitorColors.fire,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Colors.white,
                                          width: 2.5,
                                        ),
                                        boxShadow: const [
                                          BoxShadow(
                                            color: Color(0x33000000),
                                            blurRadius: 6,
                                            offset: Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      child: Center(
                                        child: cluster.points.length > 1
                                            ? Text(
                                                '${cluster.points.length}',
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              )
                                            : const Icon(
                                                Icons.local_fire_department,
                                                color: Colors.white,
                                                size: 18,
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      if (_selectedPlace != null)
                        Marker(
                          point: _selectedPlace!.point,
                          width: 40,
                          height: 44,
                          child: Tooltip(
                            message: _selectedPlace!.name,
                            child: const Icon(
                              Icons.location_pin,
                              color: Color(0xff265d9d),
                              size: 38,
                            ),
                          ),
                        ),
                      if (_location != null)
                        Marker(
                          point: _location!,
                          width: 28,
                          height: 28,
                          child: const Tooltip(
                            message: 'Ваше місце',
                            child: Icon(
                              Icons.my_location,
                              color: Color(0xff265d9d),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            right: 14,
            top: wide ? 16 : 100,
            child: Material(
              elevation: 3,
              borderRadius: BorderRadius.circular(12),
              color: Colors.white,
              child: Column(
                children: [
                  IconButton(
                    onPressed: () => _map.move(
                      _map.camera.center,
                      math.min(_map.camera.zoom + 1, 18),
                    ),
                    tooltip: 'Збільшити карту',
                    icon: const Icon(Icons.add),
                  ),
                  IconButton(
                    onPressed: () => _map.move(
                      _map.camera.center,
                      math.max(_map.camera.zoom - 1, 4),
                    ),
                    tooltip: 'Зменшити карту',
                    icon: const Icon(Icons.remove),
                  ),
                  const SizedBox(width: 28, child: Divider(height: 1)),
                  IconButton(
                    onPressed: _locating ? null : _locate,
                    tooltip: 'Моє місце',
                    icon: const Icon(Icons.my_location),
                  ),
                  IconButton(
                    onPressed: _fitUkraine,
                    tooltip: 'Показати всю Україну',
                    icon: const Icon(Icons.fit_screen_outlined),
                  ),
                ],
              ),
            ),
          ),
          if (_tileError)
            Positioned(
              top: wide ? 16 : 100,
              left: 12,
              right: 76,
              child: Material(
                color: const Color(0xfffff5e6),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text(
                        'Підкладка карти недоступна',
                        style: TextStyle(fontSize: 12),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          _tileError = false;
                          _tileGeneration++;
                        }),
                        child: const Text('Повторити'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_assessment case final SpreadAssessment result)
            Positioned(
              left: 12,
              right: 75,
              bottom: wide ? 65 : constraints.maxHeight * _sheetExtent + 64,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: SpreadLegend(result: result),
              ),
            ),
          Positioned(
            left: 8,
            right: 8,
            bottom: wide ? 8 : constraints.maxHeight * _sheetExtent + 8,
            child: Wrap(
              alignment: WrapAlignment.end,
              children: [
                Material(
                  color: Colors.white.withValues(alpha: .94),
                  borderRadius: BorderRadius.circular(5),
                  child: InkWell(
                    onTap: () => _openLink(
                      Uri.parse('https://www.openstreetmap.org/copyright'),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      child: Text(
                        '© OpenStreetMap contributors\nМежі: OCHA / Картографія',
                        style: TextStyle(
                          fontSize: 10,
                          color: MonitorColors.ink,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _panel(ScrollController? controller) {
    if (_pilot case final SpreadSite site) {
      return CustomScrollView(
        key: ValueKey('spread-${site.id}'),
        controller: controller,
        slivers: [
          SliverToBoxAdapter(
            child: SpreadPanel(
              site: _assessment?.site ?? _coverageSite ?? site,
              seed: _seed,
              minutes: _horizonMinutes,
              busy: _assessing,
              result: _assessment,
              error: _assessmentError,
              onCalculate: _assessSpread,
              onClose: () => setState(_cancelSpreadState),
              onMinutes: (value) => setState(() {
                _horizonMinutes = value;
                _assessment = null;
                _assessmentError = null;
              }),
              onTarget: _focusTarget,
              openLink: _openLink,
              evacuationPlan: _assessment == null ? null : _evacuationPlan,
              onEvacuationPlan: (plan) =>
                  setState(() => _evacuationPlan = plan),
              onFocusEvacuation: _focusEvacuation,
              firebreaks: _firebreaks,
              drawingFirebreak: _drawingFirebreak,
              draftPoints: _breakDraft.length,
              canAddFirebreak: _coverageSite != null && _seed != null,
              onAddFirebreak: _toggleFirebreak,
              onRemoveFirebreak: (index) => setState(() {
                _firebreaks.removeAt(index);
                _assessment = null;
                _breakDraft.clear();
                _drawingFirebreak = false;
              }),
            ),
          ),
        ],
      );
    }
    final points = _visible;
    return CustomScrollView(
      controller: controller,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (controller != null)
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: MonitorColors.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                Text(
                  _selectedPlace == null
                      ? 'Вся Україна'
                      : '${_selectedPlace!.name} · 50 км',
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Супутникові спостереження за $_hours год',
                  style: const TextStyle(
                    color: MonitorColors.muted,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 14),
                FeedStatusBanner(
                  feed: _feed,
                  loading: _loading,
                  connectionLost: _connectionLost,
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!),
                  TextButton.icon(
                    onPressed: _loading ? null : _refresh,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Спробувати знову'),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final hours in [3, 6, 24])
                      ChoiceChip(
                        label: Text('$hours год'),
                        selected: _hours == hours,
                        onSelected: (_) => setState(() {
                          _hours = hours;
                          _selected = null;
                        }),
                      ),
                  ],
                ),
                ExpansionTile(
                  key: const PageStorageKey('map-layers'),
                  tilePadding: EdgeInsets.zero,
                  title: const Text(
                    'Шари та фільтри',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Термоточки FIRMS'),
                      value: _showObservations,
                      onChanged: (value) =>
                          setState(() => _showObservations = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Межі областей'),
                      value: _showBoundaries,
                      onChanged: (value) =>
                          setState(() => _showBoundaries = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Приховати низьку впевненість'),
                      value: _hideLow,
                      onChanged: (value) => setState(() {
                        _hideLow = value;
                        _selected = null;
                      }),
                    ),
                  ],
                ),
                const Divider(height: 16),
                if (_selected == null)
                  Text(
                    '${observationCount(points.length)} ${_selectedPlace == null ? 'у межах України' : 'у радіусі 50 км'}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
              ],
            ),
          ),
        ),
        if (_selected != null)
          SliverToBoxAdapter(
            child: ObservationDetails(
              point: _selected!,
              sourceName:
                  _feed?.sources
                      .where((source) => source.id == _selected!.sourceId)
                      .firstOrNull
                      ?.name ??
                  _selected!.sourceId,
              onClose: () => setState(() => _selected = null),
              onPlanEvacuation: widget.spreadSource == null || _loadingSites
                  ? null
                  : () => _choosePilot(
                      forEvacuation: true,
                      observation: _selected,
                    ),
              openSource: () => _openLink(
                Uri.parse('https://firms.modaps.eosdis.nasa.gov/map/'),
              ),
            ),
          )
        else if (points.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: Text(
                _feed == null || _feed!.status == 'unavailable'
                    ? 'Після відновлення джерел тут з’являться спостереження.'
                    : 'За вибраними фільтрами термоточок немає. Це не означає відсутність пожежі.',
              ),
            ),
          )
        else
          SliverList.builder(
            itemCount: points.length,
            itemBuilder: (context, index) => ObservationRow(
              point: points[index],
              onTap: () => _select(points[index]),
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Divider(),
                const SizedBox(height: 8),
                const Text(
                  'NASA FIRMS · NOAA-20 / NOAA-21',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Час знімка відрізняється від часу завантаження. Спостереження не є підтвердженими пожежами чи перекриттями.',
                  style: TextStyle(fontSize: 12, color: MonitorColors.muted),
                ),
                TextButton(
                  onPressed: _showAbout,
                  child: const Text('Про дані й наступні етапи'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _showAbout() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Дані та можливості',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                tooltip: 'Закрити',
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'Карта реальних спостережень і сценарна оцінка навколо вибраної точки України. Доступність осередку '
            'та підтверджені евакуаційні рейси не визначаються автоматично з термоточки.',
          ),
          const SizedBox(height: 12),
          const Text(
            'Дані FIRMS надходять після прольоту супутника й обробки. Хмари, дим і час між прольотами '
            'можуть приховати пожежу. На карті показано центр пікселя, а не точну межу.',
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _showSignals();
            },
            icon: const Icon(Icons.history),
            label: const Text('Історія перших сигналів'),
          ),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _showValidation();
            },
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('Перевірка моделі на реальній пожежі'),
          ),
          const SizedBox(height: 12),
          for (final source in _feed?.sources ?? <FeedSourceInfo>[])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(source.name),
              subtitle: Text(
                '${source.status == 'ready'
                    ? 'Отримано'
                    : source.status == 'stale'
                    ? 'Збережені дані'
                    : 'Недоступно'} · ${localTime(source.fetchedAt)}',
              ),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () => _openLink(source.url),
            ),
          const SizedBox(height: 8),
          const Text(
            'Межі: Картографія / OCHA, CC BY 3.0 IGO. Карта: © OpenStreetMap contributors, ODbL. '
            'Пошук: Open-Meteo / GeoNames.',
            style: TextStyle(fontSize: 12, color: MonitorColors.muted),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => _openLink(
              Uri.parse('https://www.earthdata.nasa.gov/data/tools/firms/faq'),
            ),
            icon: const Icon(Icons.open_in_new, size: 17),
            label: const Text('Як читати спостереження FIRMS'),
          ),
        ],
      ),
    ),
  );
}
