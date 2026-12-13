import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'transport_data.dart';
import 'transport_screen.dart';
import 'transport_summary.dart';
import 'transport_updates.dart';

import 'monitoring_data.dart';
import 'monitoring_widgets.dart';
import 'scenario_data.dart' show Json, loadJsonAsset;
import 'spread_data.dart';
import 'spread_panel.dart';
import 'spread_layers.dart';
import 'fire_playback.dart';
import 'fire_weather.dart';
import 'language.dart';
import 'monitoring_reports.dart';

class FireMapScreen extends StatefulWidget {
  const FireMapScreen({
    super.key,
    required this.source,
    this.mapTiles = true,
    this.spreadSource,
    this.toggleLanguage,
  });
  final VoidCallback? toggleLanguage;
  final MonitoringSource source;
  final bool mapTiles;
  final SpreadSource? spreadSource;

  @override
  State<FireMapScreen> createState() => _FireMapScreenState();
}

class _FireMapScreenState extends State<FireMapScreen>
    with WidgetsBindingObserver {
  final _map = MapController();
  final _weatherScroll = ScrollController();
  WeatherForecast? _forecast;
  bool _weatherOpen = false;
  bool _weatherFailed = false;
  double? _priorSheetSize;
  int _weatherRequest = 0;
  Timer? _weatherRefresh;

  void _closeWeather() {
    _weatherRefresh?.cancel();
    ++_weatherRequest;
    if (_sheet.isAttached && _priorSheetSize != null) {
      _sheet.jumpTo(_priorSheetSize!);
    }
    _priorSheetSize = null;
    setState(() => _weatherOpen = false);
  }

  Future<void> _loadWeather() async {
    if (!_weatherOpen && _sheet.isAttached) {
      _priorSheetSize = _sheet.size;
      _sheet.jumpTo(.26);
    }
    final request = ++_weatherRequest;
    final selected = _forecast?.selected.name;
    final previousTime = _forecast?.times[_forecast!.hour];
    _weatherRefresh?.cancel();
    setState(() {
      _weatherOpen = true;
      _weatherFailed = false;
      _forecast = null;
    });
    try {
      final forecast = WeatherForecast(await widget.source.fireWeather());
      if (!mounted || request != _weatherRequest) return;
      forecast.selected =
          forecast.points.where((p) => p.name == selected).firstOrNull ??
          forecast.selected;
      if (previousTime != null) {
        forecast.hour = math.max(0, forecast.times.indexOf(previousTime));
      }
      setState(() => _forecast = forecast);
      final delay = forecast.times[1].difference(DateTime.now());
      if (delay.isNegative) throw StateError('Expired weather');
      _weatherRefresh = Timer(delay + const Duration(seconds: 2), _loadWeather);
    } catch (_) {
      if (mounted && request == _weatherRequest) {
        setState(() {
          _forecast = null;
          _weatherFailed = true;
        });
      }
    }
  }

  void _selectWeather(WeatherPoint point) {
    setState(() => _forecast!.selected = point);
    final scroll = _sheet.isAttached ? null : _weatherScroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    if (_sheet.isAttached) {
      _sheet.jumpTo(.55);
      _weatherSheetScroll?.jumpTo(0);
      _map.move(
        point.location,
        _map.camera.zoom,
        offset: Offset(0, -_map.camera.nonRotatedSize.height * .26),
      );
    } else if (!_map.camera.visibleBounds.contains(point.location)) {
      _map.move(point.location, _map.camera.zoom);
    }
  }

  ScrollController? _weatherSheetScroll;
  final _sheet = DraggableScrollableController();
  final _query = TextEditingController();
  final _searchFocus = FocusNode();
  late final Future<List<Polygon>> _boundaries;
  late final TransportUpdates _transport;
  FeedSnapshot? _feed;
  List<PlaceResult>? _places;
  FireObservation? _selected;
  PlaceResult? _selectedPlace;
  LatLng? _location;
  Timer? _debounce;
  Timer? _poll;
  Timer? _feedRetry;
  Timer? _trainingPoll;
  bool _training = false;
  bool _trainingEnabled = true;
  bool _checkingTraining = false;
  String? _trainingRun;
  DateTime? _trainingObserved;
  String? _trainingError;
  final _overlayUpdates = ValueNotifier<int>(0);
  Json? _overlayEvent;
  LatLng? _overlaySeed;
  SpreadAssessment? _overlayAssessment;
  EvacuationPlan? _overlayPlan;
  String? _overlayError;
  String? get _translatedOverlayError => _overlayError == null
      ? null
      : context.tr(
          _overlayError!,
          _overlayError == 'Навчальний канал недоступний.'
              ? 'Simulation channel unavailable.'
              : 'Unable to calculate the simulation.',
        );
  bool _overlayAssessing = false;
  int _overlayRequest = 0;
  final _player = FirePlayback();
  bool get _playingScenario => _overlayAssessment?.cells.isNotEmpty == true;
  bool _manualPlayback = false;

  void _toggleManualPlayback() {
    if (_overlayEvent != null || _assessment == null) return;
    setState(() => _manualPlayback = !_manualPlayback);
    _player.reset(
      _manualPlayback ? _assessment!.horizon : 0,
      autoplay: _manualPlayback && !MediaQuery.disableAnimationsOf(context),
    );
    if (_manualPlayback && _sheet.isAttached) _sheet.jumpTo(.24);
  }

  void _clearAssessment() {
    if (_manualPlayback) _player.reset(0);
    _manualPlayback = false;
    _assessment = null;
  }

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
  bool _showPickups = true;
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
    _transport = TransportUpdates(widget.source.transportBoard);
    unawaited(_initializeMode());
  }

  Future<void> _initializeMode() async {
    Json? state;
    try {
      state = await widget.source.trainingState();
    } catch (_) {
      // The production feed has its own unavailable state.
    }
    if (!mounted) return;
    _trainingEnabled = state?['enabled'] != false;
    setState(
      () =>
          _training = state?['enabled'] == true && state?['mode'] != 'overlay',
    );
    if (!_training) {
      _transport.setActive(true);
      _startPolling();
      unawaited(_refresh());
    }
    if (_trainingEnabled) {
      _startTrainingPolling();
      await _checkTraining(state);
    }
  }

  void _startTrainingPolling() {
    _trainingPoll?.cancel();
    _trainingPoll = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _checkTraining(),
    );
  }

  Future<void> _checkTraining([Json? initial]) async {
    if (_checkingTraining) return;
    _checkingTraining = true;
    try {
      final state = initial ?? await widget.source.trainingState();
      if (!mounted) return;
      if (!_training) {
        _updateTrainingOverlay(state);
        return;
      }
      if (state['enabled'] != true || state['status'] == 'unavailable') {
        throw StateError('Training signal unavailable');
      }
      if (_trainingError != null) setState(() => _trainingError = null);
      final event = state['event'] as Json?;
      if (event == null) {
        if (_trainingRun != null) {
          setState(() {
            _trainingRun = null;
            _trainingObserved = null;
            _cancelSpreadState();
          });
        }
        return;
      }
      final id = event['id'] as String;
      if (_trainingRun == id) return;
      final sites = await widget.spreadSource?.trainingSites();
      if (!mounted) return;
      final site = sites?.where((item) => item.id == event['site']).firstOrNull;
      if (site == null) throw StateError('Training site unavailable');
      final seed = LatLng(
        (event['latitude'] as num).toDouble(),
        (event['longitude'] as num).toDouble(),
      );
      _activatePilot(site);
      _chooseSeed(seed);
      setState(() {
        _trainingRun = id;
        _trainingObserved = DateTime.parse(event['observed_at'] as String);
        _horizonMinutes = event['horizon_minutes'] as int;
      });
      unawaited(_assessSpread());
    } catch (_) {
      if (mounted && !_training) {
        if (_overlayEvent != null && _overlayError == null) {
          setState(() => _overlayError = 'Навчальний канал недоступний.');
          _overlayUpdates.value++;
        }
        return;
      }
      if (mounted && _training && _trainingError == null) {
        setState(() {
          _trainingError =
              'Навчальний канал недоступний. Очікуємо повторного підключення.';
        });
      }
    } finally {
      _checkingTraining = false;
    }
  }

  void _updateTrainingOverlay(Json state) {
    if (state['enabled'] != true || state['status'] == 'unavailable') {
      if (_overlayEvent != null && _overlayError == null) {
        setState(() => _overlayError = 'Навчальний канал недоступний.');
        _overlayUpdates.value++;
      }
      return;
    }
    final event = state['event'] as Json?;
    if (event == null) {
      if (_overlayEvent != null) {
        ++_overlayRequest;
        _player.reset(0);
        setState(() {
          _overlayEvent = null;
          _overlaySeed = null;
          _overlayAssessment = null;
          _overlayPlan = null;
          _overlayError = null;
          _overlayAssessing = false;
        });
        _overlayUpdates.value++;
      }
      return;
    }
    if (event['id'] == _overlayEvent?['id']) {
      if (_overlayError == 'Навчальний канал недоступний.') {
        setState(() => _overlayError = null);
        _overlayUpdates.value++;
      }
      return;
    }
    final seed = LatLng(
      (event['latitude'] as num).toDouble(),
      (event['longitude'] as num).toDouble(),
    );
    final request = ++_overlayRequest;
    if (_weatherOpen) _closeWeather();
    _manualPlayback = false;
    _player.reset(0);
    setState(() {
      _overlayEvent = event;
      _overlaySeed = seed;
      _overlayAssessment = null;
      _overlayPlan = null;
      _overlayError = null;
      _overlayAssessing = true;
    });
    _overlayUpdates.value++;
    unawaited(_assessTrainingOverlay(event, seed, request));
  }

  Future<void> _assessTrainingOverlay(
    Json event,
    LatLng seed,
    int request,
  ) async {
    try {
      final source = widget.spreadSource;
      if (source == null) throw StateError('Training assessment unavailable');
      final sites = await source.trainingSites();
      if (!mounted || request != _overlayRequest) return;
      final site = sites.where((item) => item.id == event['site']).firstOrNull;
      if (site == null) throw StateError('Training site unavailable');
      final result = await source.assessTraining(
        site,
        seed,
        event['horizon_minutes'] as int,
        event['id'] as String,
      );
      if (!mounted || request != _overlayRequest) return;
      _player.reset(
        result.horizon,
        autoplay:
            result.cells.isNotEmpty && !MediaQuery.disableAnimationsOf(context),
      );
      setState(() {
        _overlayAssessment = result;
        _overlayPlan = result.evacuation?.best;
        _overlayError = null;
        _overlayAssessing = false;
      });
    } catch (_) {
      if (!mounted || request != _overlayRequest) return;
      setState(() {
        _overlayError = 'Не вдалося розрахувати навчальну пожежу.';
        _overlayAssessing = false;
      });
    }
    _overlayUpdates.value++;
  }

  void _showTrainingOverlayDetails() {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: _overlayUpdates,
        builder: (context, _, _) {
          final event = _overlayEvent;
          final result = _overlayAssessment;
          final evacuation = result?.evacuation;
          final plan = _overlayPlan;
          return SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event == null
                        ? context.tr(
                            'Сценарну пожежу завершено',
                            'Simulation ended',
                          )
                        : context.tr(
                            'Сценарна пожежа · Маяки',
                            'Fire simulation · Maiaky',
                          ),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    context.tr(
                      'Осередок задано командою. Це не супутникове спостереження NASA FIRMS чи підтверджене попередження.',
                      'Simulated ignition. This is not a NASA FIRMS detection or confirmed alert.',
                    ),
                  ),
                  if (event != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      '${context.tr('Осередок', 'Origin')}: ${_overlaySeed!.latitude.toStringAsFixed(5)}, ${_overlaySeed!.longitude.toStringAsFixed(5)}',
                    ),
                    if (_overlayAssessing) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(),
                      Text(
                        context.tr(
                          'Розраховуємо поширення та евакуацію…',
                          'Calculating spread and evacuation…',
                        ),
                      ),
                    ],
                    if (_overlayError != null) ...[
                      const SizedBox(height: 12),
                      Text(_translatedOverlayError!),
                      if (!_overlayAssessing)
                        TextButton(
                          onPressed: () {
                            final request = ++_overlayRequest;
                            setState(() {
                              _overlayError = null;
                              _overlayAssessing = true;
                            });
                            _overlayUpdates.value++;
                            unawaited(
                              _assessTrainingOverlay(
                                event,
                                _overlaySeed!,
                                request,
                              ),
                            );
                          },
                          child: Text(
                            context.tr(
                              'Повторити розрахунок',
                              'Retry calculation',
                            ),
                          ),
                        ),
                    ],
                    if (result != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        context.tr(
                          'Горизонт: ${result.horizon ~/ 60} хв · крок сітки: ${result.parameters['cell_m']} м',
                          'Horizon: ${result.horizon ~/ 60} min · grid: ${result.parameters['cell_m']} m',
                        ),
                      ),
                      Text(
                        context.tr(
                          'Площа — сума клітинок, яких досяг вогонь. Час загрози не підтверджує безпечність дороги. Рейси умовні.',
                          'Area includes all cells reached. Modelled arrival times cannot establish road safety. All trips are simulated.',
                        ),
                      ),
                      if (evacuation != null)
                        Text(
                          plan == null
                              ? (evacuation.message ??
                                    'Рейсів за цією моделлю немає.')
                              : context.tr(
                                  'Автобусна евакуація за моделлю: ${plan.delivered} із ${evacuation.total ?? 0} осіб.',
                                  'Simulated evacuation: ${plan.delivered} of ${evacuation.total} people.',
                                ),
                        ),
                    ],
                  ],
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(context.tr('Закрити', 'Close')),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _focusTrainingOverlay() {
    final result = _overlayAssessment;
    if (result == null) return;
    final compact = MediaQuery.sizeOf(context).width < 950;
    if (compact && _sheet.isAttached) _sheet.jumpTo(.22);
    _map.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(result.site.frame),
        padding: EdgeInsets.fromLTRB(
          36,
          compact ? 110 : 55,
          72,
          compact ? MediaQuery.sizeOf(context).height * .22 + 122 : 135,
        ),
        maxZoom: 16,
      ),
    );
  }

  Widget _trainingOverlayCard() {
    final result = _overlayAssessment;
    if (result != null && result.cells.isNotEmpty) {
      return FireStudio(
        key: const ValueKey('training-fire-summary'),
        data: result,
        player: _player,
        seed: _overlaySeed!,
        focus: _focusTrainingOverlay,
        plan: _overlayPlan,
        select: (option) {
          if (_player.playing) _player.toggle();
          setState(() => _overlayPlan = option);
          _overlayUpdates.value++;
        },
        details: _showTrainingOverlayDetails,
        tiles: widget.mapTiles,
        error: _translatedOverlayError,
      );
    }
    final evacuation = result?.evacuation;
    final plan = evacuation?.best ?? evacuation?.plans.firstOrNull;
    return Card(
      key: const ValueKey('training-fire-summary'),
      color: const Color(0xfffff5e8),
      elevation: 5,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr(
                'Пожежа в Маяках · сценарій',
                'Maiaky · fire simulation',
              ),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            Text(
              context.tr(
                'Осередок задано командою, не супутником.',
                'Simulated ignition · separate from satellite detections.',
              ),
              style: const TextStyle(fontSize: 11),
            ),
            if (_overlayAssessing) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              Text(
                context.tr(
                  'Розраховуємо поширення й автобус…',
                  'Calculating spread and bus routes…',
                ),
              ),
            ],
            if (_overlayError != null) ...[
              const SizedBox(height: 8),
              Text(_translatedOverlayError!),
            ],
            if (result != null) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  height: 136,
                  child: IgnorePointer(
                    child: FlutterMap(
                      options: MapOptions(
                        initialCameraFit: CameraFit.bounds(
                          bounds: LatLngBounds.fromPoints(result.site.frame),
                          padding: const EdgeInsets.all(12),
                        ),
                        interactionOptions: const InteractionOptions(
                          flags: InteractiveFlag.none,
                        ),
                      ),
                      children: [
                        if (widget.mapTiles)
                          TileLayer(
                            urlTemplate: const String.fromEnvironment(
                              'MAP_TILE_URL',
                              defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            ),
                            userAgentPackageName: 'org.lastbus.firemonitor',
                          ),
                        ...spreadLayers(
                          result: result,
                          evacuation: plan,
                          training: true,
                        ),
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: _overlaySeed!,
                              width: 25,
                              height: 25,
                              child: const Icon(
                                Icons.local_fire_department,
                                color: Color(0xffa52f29),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                context.tr(
                  'Час до вогню за моделлю:',
                  'Modelled fire arrival:',
                ),
                style: const TextStyle(fontSize: 11),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 2,
                children: [
                  for (var end = 1800; end <= result.horizon; end += 1800)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          color: spreadColor(end),
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '${(end - 1800) ~/ 60}–${end ~/ 60} ${context.tr('хв', 'min')}',
                          style: const TextStyle(fontSize: 10),
                        ),
                      ],
                    ),
                ],
              ),
              Text(
                context.tr(
                  'Зони поширення: ${result.patches.length} · горизонт ${result.horizon ~/ 60} хв',
                  'Spread polygons: ${result.patches.length} · ${result.horizon ~/ 60} min',
                ),
              ),
              if (evacuation != null)
                Text(
                  plan == null
                      ? (evacuation.message ??
                            'За моделлю здійсненних рейсів немає.')
                      : context.tr(
                          'Автобус: ${plan.delivered} із ${evacuation.total ?? 0} осіб за моделлю.',
                          'Simulated bus: ${plan.delivered} of ${evacuation.total} people.',
                        ),
                ),
            ],
            Wrap(
              spacing: 4,
              children: [
                if (result != null)
                  TextButton(
                    onPressed: _focusTrainingOverlay,
                    child: Text(context.tr('Показати на карті', 'Show on map')),
                  ),
                TextButton(
                  onPressed: _showTrainingOverlayDetails,
                  child: Text(context.tr('Деталі', 'Details')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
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
    // A visible web map can lose keyboard focus to the local signal launcher.
    if (state == AppLifecycleState.inactive) return;
    if (state != AppLifecycleState.resumed && _player.playing) _player.toggle();
    if (_trainingEnabled && state == AppLifecycleState.resumed) {
      _startTrainingPolling();
      unawaited(_checkTraining());
    } else {
      _trainingPoll?.cancel();
    }
    if (_training) return;
    _transport.setActive(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      _startPolling();
      _refresh();
    } else {
      _poll?.cancel();
      _feedRetry?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _feedRetry?.cancel();
    _trainingPoll?.cancel();
    _debounce?.cancel();
    _query.dispose();
    _searchFocus.dispose();
    _map.dispose();
    _sheet.dispose();
    _transport.dispose();
    _overlayUpdates.dispose();
    _weatherRefresh?.cancel();
    _weatherScroll.dispose();
    _player.dispose();
    widget.source.dispose();
    widget.spreadSource?.dispose();
    super.dispose();
  }

  void _openCommunityTrips({String? selectedTripId}) {
    final navigator = Navigator.of(context);
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => TransportScreen.onMap(
          updates: _transport,
          selectedTripId: selectedTripId,
          onShowPickup: (trip) {
            final latest = _transport.activePickups
                .where((item) => item.id == trip.id)
                .firstOrNull;
            if (latest == null || !mounted) return;
            navigator.pop();
            setState(() => _showPickups = true);
            _map.move(latest.pickupPoint!, 15);
          },
        ),
      ),
    );
  }

  Widget _pickupLayer() => ListenableBuilder(
    listenable: _transport,
    builder: (context, _) {
      final pickups = <LatLng, List<PublishedTrip>>{};
      for (final trip in _transport.activePickups) {
        pickups.putIfAbsent(trip.pickupPoint!, () => []).add(trip);
      }
      final demo = _transport.board?.isDemo == true;
      return MarkerLayer(
        markers: [
          for (final entry in pickups.entries)
            Marker(
              point: entry.key,
              width: 60,
              height: 48,
              child: Tooltip(
                message:
                    '${demo ? 'Навчальна посадка' : 'Посадка громади'}: ${entry.value.first.pickupName}',
                child: IconButton.filled(
                  key: ValueKey('community-pickup-${entry.value.first.id}'),
                  onPressed: () =>
                      _openCommunityTrips(selectedTripId: entry.value.first.id),
                  style: IconButton.styleFrom(
                    backgroundColor: demo
                        ? const Color(0xff85531e)
                        : const Color(0xff514785),
                  ),
                  icon: demo
                      ? const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'ТЕСТ',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        )
                      : const Icon(Icons.directions_bus),
                ),
              ),
            ),
        ],
      );
    },
  );

  Future<void> _refresh() async {
    if (_loading) return;
    _feedRetry?.cancel();
    setState(() => _loading = true);
    try {
      final feed = await widget.source.loadFeed();
      if (!mounted) return;
      if (feed.refreshing && _poll?.isActive == true) {
        _feedRetry = Timer(const Duration(seconds: 3), _refresh);
      }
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
              context.english
                  ? 'Location unavailable. Check location permissions or use search.'
                  : error is StateError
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
          SnackBar(
            content: Text(
              context.tr(
                'Не вдалося відкрити джерело.',
                'Could not open the source.',
              ),
            ),
          ),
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
    _clearAssessment();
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
      if (country != null) {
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
          SnackBar(
            content: Text(
              context.tr(
                'Смуга має бути всередині завантаженої ділянки.',
                'Select a point inside the loaded area.',
              ),
            ),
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
          _clearAssessment();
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
                ? context.tr(
                    'Оберіть точку в межах України.',
                    'Choose a point in Ukraine.',
                  )
                : context.tr(
                    'Оберіть осередок усередині синьої рамки.',
                    'Choose an ignition point within the blue frame.',
                  ),
          ),
        ),
      );
      return;
    }
    setState(() {
      _seed = point;
      _clearAssessment();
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
      _clearAssessment();
      _evacuationPlan = null;
      _assessmentError = null;
    });
    try {
      final result = _training && _trainingRun != null
          ? await source.assessTraining(
              site,
              seed,
              _horizonMinutes,
              _trainingRun!,
            )
          : await source.assess(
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
      title: context.tr(
        'Історія супутникових сигналів',
        'Satellite detection history',
      ),
      loader: widget.source.signalHistory,
      kind: 'signals',
    ),
  );

  void _showValidation() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => MonitoringReportSheet(
      title: context.tr('Перевірка моделі на архіві', 'Model validation'),
      loader: widget.source.validationReport,
      kind: 'validation',
    ),
  );

  List<FireObservation> get _visible {
    if (_training) return <FireObservation>[];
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
      backgroundColor: _training
          ? const Color(0xffffedcc)
          : const Color(0xff102e32),
      foregroundColor: _training ? MonitorColors.ink : Colors.white,
      actionsIconTheme: const IconThemeData(color: Colors.white),
      leading: TextButton(
        onPressed: widget.toggleLanguage,
        style: TextButton.styleFrom(
          foregroundColor: _training
              ? MonitorColors.ink
              : const Color(0xffffbc93),
        ),
        child: Tooltip(
          message: context.tr('English', 'Українська'),
          child: Text(context.tr('EN', 'UA')),
        ),
      ),
      title: Text(
        _training
            ? context.tr('Навчання · Маяки', 'Maiaky · Simulation')
            : context.tr('Пожежі України', 'Ukraine Fires'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          color: _training ? MonitorColors.ink : Colors.white,
        ),
      ),
      actions: [
        if (!_training) ...[
          if (_pilot == null &&
              _overlayEvent == null &&
              MediaQuery.sizeOf(context).width >= 950)
            TextButton.icon(
              onPressed: _weatherOpen ? _closeWeather : _loadWeather,
              style: TextButton.styleFrom(
                foregroundColor: _weatherOpen
                    ? const Color(0xffffbf84)
                    : Colors.white,
              ),
              icon: const Icon(Icons.air),
              label: Text(
                _weatherOpen
                    ? context.tr('До спостережень', 'Observations')
                    : context.tr('Пожежна погода', 'Fire weather'),
              ),
            ),
          if (MediaQuery.sizeOf(context).width >= 950) ...[
            TextButton.icon(
              onPressed: _showValidation,
              icon: const Icon(Icons.insights_outlined),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              label: Text(context.tr('Перевірка моделі', 'Validation')),
            ),
            const VerticalDivider(
              indent: 17,
              endIndent: 17,
              width: 28,
              color: Colors.white30,
            ),
          ],
          if (!_weatherOpen && widget.spreadSource != null)
            IconButton(
              onPressed: _pilot != null
                  ? () => setState(_cancelSpreadState)
                  : _loadingSites
                  ? null
                  : _choosePilot,
              tooltip: _pilot != null
                  ? context.tr('Закрити оцінку', 'Close assessment')
                  : context.tr('Оцінити поширення', 'Estimate spread'),
              icon: Icon(
                _pilot != null ? Icons.close : Icons.analytics_outlined,
              ),
            ),
          if (!_weatherOpen && widget.spreadSource != null && _pilot == null)
            IconButton(
              onPressed: _loadingSites
                  ? null
                  : () => _choosePilot(forEvacuation: true),
              tooltip: context.tr('План евакуації', 'Evacuation plan'),
              icon: const Icon(Icons.route_outlined),
            ),
          IconButton(
            onPressed: _weatherOpen
                ? _loadWeather
                : _loading
                ? null
                : _refresh,
            tooltip: _weatherOpen
                ? context.tr('Оновити прогноз', 'Refresh forecast')
                : context.tr('Оновити спостереження', 'Refresh observations'),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            onPressed: _showAbout,
            tooltip: context.tr(
              'Джерела та можливості',
              'Sources and features',
            ),
            icon: const Icon(Icons.info_outline),
          ),
        ],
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
                  width: 374,
                  child: Column(
                    children: [
                      if (!_training && !_weatherOpen)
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
              if (!_training && !_weatherOpen)
                Positioned(top: 14, left: 14, right: 14, child: _searchBox()),
              if (!_training &&
                  _pilot == null &&
                  _overlayEvent == null &&
                  _places == null)
                Positioned(
                  left: 14,
                  top: _weatherOpen ? 12 : 82,
                  child: FilledButton.icon(
                    onPressed: _weatherOpen ? _closeWeather : _loadWeather,
                    icon: const Icon(Icons.air),
                    label: Text(
                      _weatherOpen
                          ? context.tr('До спостережень', 'Observations')
                          : context.tr('Пожежна погода', 'Fire weather'),
                    ),
                  ),
                ),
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
            labelText: context.tr(
              'Знайти місто або село',
              'Find a city or village',
            ),
            hintText: context.tr('Наприклад, Наталине…', 'For example, Lviv…'),
            prefixIcon: const Icon(Icons.search),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            filled: true,
            fillColor: Colors.white,
            suffixIcon: _query.text.isEmpty
                ? null
                : IconButton(
                    tooltip: context.tr('Очистити пошук', 'Clear search'),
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
          LinearProgressIndicator(
            minHeight: 2,
            semanticsLabel: context.tr('Шукаємо населений пункт', 'Searching…'),
          ),
        if (_searchError != null)
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                Text(
                  context.tr(_searchError!, 'Search unavailable. Try again.'),
                ),
                TextButton(
                  onPressed: () => _search(_query.text, ++_request),
                  child: Text(context.tr('Повторити пошук', 'Retry search')),
                ),
              ],
            ),
          ),
        if (_places != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 270),
            child: _places!.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      context.tr(
                        'Нічого не знайдено. Уточніть назву.',
                        'No results. Try a different spelling.',
                      ),
                    ),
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
                          '${context.tr('Пошук', 'Search')}: ${_places!.map((place) => place.source).toSet().join(' · ')}',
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
                  onTap: _training ? null : (_, point) => _chooseSeed(point),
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
                    playback: _manualPlayback,
                    coverage: _coverageSite,
                    firebreaks: _firebreaks,
                    draft: _breakDraft,
                    evacuation: _assessment == null ? null : _evacuationPlan,
                  ),
                  if (_manualPlayback)
                    FireProgressLayer(
                      _assessment!,
                      _player,
                      plan: _evacuationPlan,
                    ),
                  if (_overlayAssessment != null)
                    ...spreadLayers(
                      result: _overlayAssessment,
                      playback: _playingScenario,
                      evacuation: _overlayPlan,
                      training: true,
                    ),
                  if (_playingScenario)
                    FireProgressLayer(
                      _overlayAssessment!,
                      _player,
                      plan: _overlayPlan,
                    ),
                  MarkerLayer(
                    markers: [
                      if (_seed != null)
                        Marker(
                          point: _seed!,
                          width: 42,
                          height: 42,
                          child: Tooltip(
                            message: context.tr(
                              'Початкова точка поширення',
                              'Ignition point',
                            ),
                            child: const Icon(
                              Icons.add_location_alt,
                              color: Color(0xffa52f29),
                              size: 38,
                            ),
                          ),
                        ),
                      if (!_weatherOpen && _showObservations)
                        for (final cluster in clusters)
                          Marker(
                            point: cluster.center,
                            width: cluster.points.length > 1 ? 48 : 44,
                            height: 48,
                            child: Tooltip(
                              message: cluster.points.length > 1
                                  ? context.tr(
                                      '${observationCount(cluster.points.length)}; збільшити',
                                      '${cluster.points.length} observations · zoom in',
                                    )
                                  : '${context.tr('Термоточка', 'Hotspot')} · ${localTime(cluster.points.first.observedAt)}',
                              child: Semantics(
                                button: true,
                                label: cluster.points.length > 1
                                    ? context.tr(
                                        '${cluster.points.length} супутникових спостережень',
                                        '${cluster.points.length} satellite observations',
                                      )
                                    : context.tr(
                                        'Відкрити термоточку',
                                        'Open hotspot',
                                      ),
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
                          child: Tooltip(
                            message: context.tr('Ваше місце', 'Your location'),
                            child: const Icon(
                              Icons.my_location,
                              color: Color(0xff265d9d),
                            ),
                          ),
                        ),
                      if (_overlaySeed != null)
                        Marker(
                          point: _overlaySeed!,
                          width: 48,
                          height: 48,
                          child: Tooltip(
                            message: context.tr(
                              'Сценарна пожежа · Маяки · відкрити розрахунок',
                              'Maiaky · open fire simulation',
                            ),
                            child: Semantics(
                              label: context.tr(
                                'Сценарна пожежа в Маяках',
                                'Simulated fire in Maiaky',
                              ),
                              button: true,
                              child: InkResponse(
                                key: const ValueKey('training-fire-marker'),
                                onTap: _showTrainingOverlayDetails,
                                child: Container(
                                  width: 42,
                                  height: 42,
                                  decoration: BoxDecoration(
                                    color: const Color(0xffdc6e27),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 3,
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.local_fire_department,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (!_weatherOpen &&
                      !_training &&
                      _showPickups &&
                      _pilot == null)
                    _pickupLayer(),
                  if (_weatherOpen && _forecast != null)
                    WeatherMarkers(_forecast!, _selectWeather),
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
                    tooltip: context.tr('Збільшити карту', 'Zoom in'),
                    icon: const Icon(Icons.add),
                  ),
                  IconButton(
                    onPressed: () => _map.move(
                      _map.camera.center,
                      math.max(_map.camera.zoom - 1, 4),
                    ),
                    tooltip: context.tr('Зменшити карту', 'Zoom out'),
                    icon: const Icon(Icons.remove),
                  ),
                  const SizedBox(width: 28, child: Divider(height: 1)),
                  IconButton(
                    onPressed: _locating ? null : _locate,
                    tooltip: context.tr('Моє місце', 'My location'),
                    icon: const Icon(Icons.my_location),
                  ),
                  IconButton(
                    onPressed: _fitUkraine,
                    tooltip: context.tr(
                      'Показати всю Україну',
                      'Show all of Ukraine',
                    ),
                    icon: const Icon(Icons.fit_screen_outlined),
                  ),
                  if (_playingScenario || _manualPlayback)
                    ListenableBuilder(
                      listenable: _player,
                      builder: (context, _) => IconButton(
                        tooltip: context.tr(
                          'Перенос диму · умовна схема, без оцінки концентрації',
                          'Smoke drift · illustrative only, no concentrations',
                        ),
                        onPressed: _player.toggleSmoke,
                        isSelected: _player.smoke,
                        selectedIcon: const Icon(
                          Icons.cloud,
                          color: Color(0xff68469b),
                        ),
                        icon: const Icon(Icons.cloud_outlined),
                      ),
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
                      Text(
                        context.tr(
                          'Підкладка карти недоступна',
                          'Base map unavailable',
                        ),
                        style: const TextStyle(fontSize: 12),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          _tileError = false;
                          _tileGeneration++;
                        }),
                        child: Text(context.tr('Повторити', 'Retry')),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (!_manualPlayback && !_playingScenario && _assessment != null)
            Positioned(
              left: 12,
              right: 75,
              bottom: wide ? 65 : constraints.maxHeight * _sheetExtent + 64,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: SpreadLegend(result: _assessment!),
              ),
            ),
          if (_playingScenario || _manualPlayback)
            Positioned(
              left: 12,
              right: 12,
              bottom: wide ? 57 : constraints.maxHeight * _sheetExtent + 55,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 650),
                  child: FireTimeline(
                    _player,
                    _manualPlayback ? _assessment! : _overlayAssessment!,
                    _manualPlayback ? _evacuationPlan : _overlayPlan,
                  ),
                ),
              ),
            ),
          if (_overlayEvent != null && !_playingScenario)
            Positioned(
              left: 10,
              right: wide ? null : 10,
              bottom:
                  (wide ? 60.0 : constraints.maxHeight * _sheetExtent + 60) +
                  (_assessment == null ? 0 : 90),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 330,
                  maxHeight: math.max(
                    160.0,
                    constraints.maxHeight -
                        (wide
                            ? 60.0
                            : constraints.maxHeight * _sheetExtent + 60) -
                        (_assessment == null ? 90 : 180),
                  ),
                ),
                child: SingleChildScrollView(child: _trainingOverlayCard()),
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
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      child: Text(
                        '© OpenStreetMap contributors\n${context.tr('Межі: OCHA / Картографія', 'Boundaries: OCHA / Kartographia')}',
                        style: const TextStyle(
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
    if (_weatherOpen) {
      _weatherSheetScroll = controller;
      return WeatherPanel(
        forecast: _forecast,
        controller: controller ?? _weatherScroll,
        failed: _weatherFailed,
        close: _closeWeather,
        retry: _loadWeather,
        onSelect: _selectWeather,
        onHour: (hour) => setState(() => _forecast!.hour = hour),
        source: () => _openLink(Uri.parse('https://open-meteo.com/en/docs')),
      );
    }
    if (_training && _pilot == null) {
      return ListView(
        controller: controller,
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            context.tr('Навчальна пожежа в Маяках', 'Maiaky fire simulation'),
            style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Text(
            _trainingError ??
                context.tr(
                  'Очікуємо сигнал від сцени. Коли він надійде, карта автоматично покаже осередок і запустить розрахунок.',
                  'Waiting for the simulation signal. The assessment will start automatically.',
                ),
          ),
        ],
      );
    }
    if (_pilot case final SpreadSite site) {
      return CustomScrollView(
        key: ValueKey('spread-${site.id}'),
        controller: controller,
        slivers: [
          if (_playingScenario)
            SliverToBoxAdapter(child: _trainingOverlayCard()),
          if (_training && _trainingError != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _trainingError!,
                  style: const TextStyle(color: Colors.red),
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: SpreadPanel(
              training: _training,
              signalAt: _trainingObserved,
              site: _assessment?.site ?? _coverageSite ?? site,
              seed: _seed,
              minutes: _horizonMinutes,
              busy: _assessing,
              result: _assessment,
              playback: _manualPlayback,
              onTogglePlayback: _overlayEvent == null
                  ? _toggleManualPlayback
                  : null,
              error: _assessmentError,
              onCalculate: _assessSpread,
              onClose: () => setState(_cancelSpreadState),
              onMinutes: (value) => setState(() {
                _horizonMinutes = value;
                _clearAssessment();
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
              canAddFirebreak:
                  !_training && _coverageSite != null && _seed != null,
              onAddFirebreak: _toggleFirebreak,
              onRemoveFirebreak: (index) => setState(() {
                _firebreaks.removeAt(index);
                _clearAssessment();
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
        if (_playingScenario) SliverToBoxAdapter(child: _trainingOverlayCard()),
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
                      ? context.tr('Вся Україна', 'All of Ukraine')
                      : '${_selectedPlace!.name} · 50 ${context.tr('км', 'km')}',
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr(
                    'Супутникові спостереження за $_hours год',
                    'Satellite observations · last $_hours hours',
                  ),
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
                const SizedBox(height: 10),
                TransportSummary(
                  updates: _transport,
                  onOpen: _openCommunityTrips,
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    context.tr(
                      _error!,
                      'Update failed. Check your connection.',
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _loading ? null : _refresh,
                    icon: const Icon(Icons.refresh),
                    label: Text(context.tr('Спробувати знову', 'Try again')),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final hours in [3, 6, 24])
                      ChoiceChip(
                        label: Text(context.tr('$hours год', '$hours h')),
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
                  title: Text(
                    context.tr('Шари та фільтри', 'Layers and filters'),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        context.tr('Термоточки FIRMS', 'FIRMS hotspots'),
                      ),
                      value: _showObservations,
                      onChanged: (value) =>
                          setState(() => _showObservations = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        context.tr('Межі областей', 'Regional boundaries'),
                      ),
                      value: _showBoundaries,
                      onChanged: (value) =>
                          setState(() => _showBoundaries = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        context.tr(
                          'Посадки автобусів громади',
                          'Community bus stops',
                        ),
                      ),
                      value: _showPickups,
                      onChanged: (value) =>
                          setState(() => _showPickups = value),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        context.tr(
                          'Приховати низьку впевненість',
                          'Hide low confidence detections',
                        ),
                      ),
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
                    context.tr(
                      '${observationCount(points.length)} ${_selectedPlace == null ? 'у межах України' : 'у радіусі 50 км'}',
                      '${points.length} detections ${_selectedPlace == null ? 'in Ukraine' : 'within 50 km'}',
                    ),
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
                    ? context.tr(
                        'Після відновлення джерел тут з’являться спостереження.',
                        'Detections will appear when sources reconnect.',
                      )
                    : context.tr(
                        'За вибраними фільтрами термоточок немає. Це не означає відсутність пожежі.',
                        'No hotspots match the filters. This does not rule out a fire.',
                      ),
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
                Text(
                  context.tr(
                    'Час знімка відрізняється від часу завантаження. Спостереження не є підтвердженими пожежами чи перекриттями.',
                    'Satellite acquisition time differs from retrieval time. Detections do not confirm fires or road closures.',
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    color: MonitorColors.muted,
                  ),
                ),
                TextButton(
                  onPressed: _showAbout,
                  child: Text(
                    context.tr('Про дані й наступні етапи', 'About the data'),
                  ),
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
              Expanded(
                child: Text(
                  context.tr('Дані та можливості', 'Data and features'),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                tooltip: context.tr('Закрити', 'Close'),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            context.tr(
              'Карта реальних спостережень і сценарна оцінка навколо вибраної точки України. Доступність осередку '
                  'та підтверджені евакуаційні рейси не визначаються автоматично з термоточки.',
              'Satellite observations and experimental spread estimates across Ukraine. Hotspots do not establish access to the site or confirm evacuation services.',
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.tr(
              'Дані FIRMS надходять після прольоту супутника й обробки. Хмари, дим і час між прольотами '
                  'можуть приховати пожежу. На карті показано центр пікселя, а не точну межу.',
              'FIRMS data arrives after satellite overpass and processing. Clouds, smoke and revisit intervals can hide fires. Markers show pixel centres.',
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _showSignals();
            },
            icon: const Icon(Icons.history),
            label: Text(
              context.tr('Історія перших сигналів', 'Detection history'),
            ),
          ),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _showValidation();
            },
            icon: const Icon(Icons.fact_check_outlined),
            label: Text(
              context.tr(
                'Перевірка моделі на реальній пожежі',
                'Model validation and ML',
              ),
            ),
          ),
          const SizedBox(height: 12),
          for (final source in _feed?.sources ?? <FeedSourceInfo>[])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(source.name),
              subtitle: Text(
                '${source.status == 'ready'
                    ? context.tr('Отримано', 'Received')
                    : source.status == 'stale'
                    ? context.tr('Збережені дані', 'Cached')
                    : context.tr('Недоступно', 'Unavailable')} · ${localTime(source.fetchedAt)}',
              ),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () => _openLink(source.url),
            ),
          const SizedBox(height: 8),
          Text(
            context.tr(
              'Межі: Картографія / OCHA, CC BY 3.0 IGO. Карта: © OpenStreetMap contributors, ODbL. '
                  'Пошук: Open-Meteo / GeoNames.',
              'Boundaries: Kartographia / OCHA, CC BY 3.0 IGO. Map: © OpenStreetMap contributors, ODbL. Search: Open-Meteo / GeoNames.',
            ),
            style: const TextStyle(fontSize: 12, color: MonitorColors.muted),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => _openLink(
              Uri.parse('https://www.earthdata.nasa.gov/data/tools/firms/faq'),
            ),
            icon: const Icon(Icons.open_in_new, size: 17),
            label: Text(
              context.tr(
                'Як читати спостереження FIRMS',
                'Understanding FIRMS detections',
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
