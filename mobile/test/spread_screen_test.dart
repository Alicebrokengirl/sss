import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/main.dart';
import 'package:last_bus/monitoring_data.dart';
import 'package:last_bus/spread_data.dart';
import 'package:latlong2/latlong.dart';

import 'fire_map_test.dart' show FakeMonitor;
import 'spread_data_test.dart' show spreadFixture;

class SceneMonitor extends FakeMonitor {
  String? run;
  bool offline = false;
  bool standalone = false;
  int reads = 0;

  @override
  Future<FeedSnapshot> loadFeed() {
    reads++;
    return super.loadFeed();
  }

  @override
  Future<Map<String, dynamic>> trainingState() async {
    if (offline) throw StateError('offline');
    return {
      'enabled': true,
      'mode': standalone ? 'standalone' : 'overlay',
      'status': run == null ? 'waiting' : 'signal',
      if (run != null)
        'event': {
          'id': run,
          'site': 'maiaky',
          'observed_at': '2026-12-11T09:00:00Z',
          'latitude': 46.4238,
          'longitude': 30.2633,
          'horizon_minutes': 90,
        },
    };
  }
}

class SceneSpread extends SpreadSource {
  final runs = <String>[];
  int manualRequests = 0;
  final site = {
    'id': 'maiaky',
    'name': 'Маяки',
    'center': [30.275, 46.417],
    'bounds': [30.262, 46.408, 30.288, 46.425],
    'geography_source': 'Test fixture',
  };

  @override
  Future<List<SpreadSite>> sites() async {
    manualRequests++;
    return [];
  }

  @override
  Future<SpreadAssessment> assess(
    SpreadSite site,
    LatLng seed,
    int minutes, {
    List<Firebreak> firebreaks = const [],
  }) async {
    manualRequests++;
    throw StateError('Manual calculation requested');
  }

  @override
  Future<List<SpreadSite>> trainingSites() async => [SpreadSite.fromJson(site)];

  @override
  Future<SpreadAssessment> assessTraining(
    SpreadSite scene,
    LatLng seed,
    int minutes,
    String id,
  ) async {
    runs.add(id);
    return SpreadAssessment.fromJson({
      ...spreadFixture(),
      'site': site,
      'training': true,
      'targets': [],
      'arrival_cells': [
        [0, 2500, 30.263, 46.424, 30.264, 46.423],
        [900, 2500, 30.264, 46.424, 30.265, 46.423],
      ],
      'evacuation': {
        'name': 'Маяки',
        'total': 6,
        'bus_seats': 6,
        'refuge_available': true,
        'refuge': {
          'name': 'Пункт прийому',
          'coordinates': [30.28, 46.42],
        },
        'recommended': ['a'],
        'plans': [
          {
            'id': 'a',
            'pickup': {
              'name': 'Зупинка А',
              'coordinates': [30.275, 46.417],
            },
            'delivered': 6,
            'last_arrival_s': 300,
            'margin_s': 120,
            'unserved': [],
            'trips': [
              {
                'people': 6,
                'pickup_arrival_s': 75,
                'departure_s': 180,
                'arrival_s': 300,
                'inbound': [
                  [30.28, 46.42],
                  [30.275, 46.417],
                ],
                'outbound': [
                  [30.275, 46.417],
                  [30.28, 46.42],
                ],
              },
            ],
          },
        ],
      },
    });
  }
}

void main() {
  late SceneMonitor source;
  late SceneSpread spread;
  setUp(() {
    source = SceneMonitor();
    spread = SceneSpread();
    rootBundle.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) {
          final path = String.fromCharCodes(message!.buffer.asUint8List());
          return SynchronousFuture(
            ByteData.sublistView(File(path).readAsBytesSync()),
          );
        });
  });
  Future<void> mount(WidgetTester tester, {bool compact = false}) async {
    tester.view.physicalSize = compact
        ? const Size(360, 700)
        : const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      FireMapApp(source: source, spreadSource: spread, mapTiles: false),
    );
    await tester.pumpAndSettle();
  }

  Future<void> poll(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }

  for (final compact in [false, true]) {
    testWidgets('live map taps cannot start a simulation (compact: $compact)', (
      tester,
    ) async {
      await mount(tester, compact: compact);
      expect(find.byTooltip('Оцінити поширення'), findsNothing);
      expect(find.byTooltip('План евакуації'), findsNothing);
      await tester.tap(find.byType(FlutterMap));
      await poll(tester);
      expect(find.byType(Slider), findsNothing);
      expect(spread.manualRequests, 0);
      expect(spread.runs, isEmpty);
      expect(find.byTooltip('Оновити спостереження'), findsOneWidget);
    });
  }
  testWidgets('FIRMS details expose the source without starting a model', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.textContaining('Термоточка ·').first);
    await tester.pumpAndSettle();
    expect(find.text('Супутникове спостереження'), findsOneWidget);
    expect(find.text('Оцінити евакуацію від термоточки'), findsNothing);
    await tester.tap(find.text('EN'));
    await tester.pumpAndSettle();
    expect(find.text('Satellite observation'), findsOneWidget);
    expect(find.text('Model spread and evacuation'), findsNothing);
    expect(find.byTooltip('Estimate spread'), findsNothing);
    expect(spread.manualRequests, 0);
    expect(spread.runs, isEmpty);
  });
  testWidgets(
    'only the active scene runs once, survives an outage and clears on reset',
    (tester) async {
      await mount(tester);
      final map = tester
          .widget<FlutterMap>(find.byType(FlutterMap))
          .mapController!;
      final before = map.camera;
      source.run = 'one';
      await poll(tester);
      await tester.tap(find.byTooltip('Пауза'));
      await tester.pumpAndSettle();
      expect(find.byType(FlutterMap), findsNWidgets(2));
      expect(map.camera.center, before.center);
      expect(map.camera.zoom, before.zoom);
      expect(find.text('Пожежі України'), findsOneWidget);
      final marker = find.byKey(const ValueKey('training-fire-marker'));
      await tester.tap(marker);
      await tester.pumpAndSettle();
      expect(find.text('Сценарна пожежа · Маяки'), findsOneWidget);
      expect(
        find.text('Автобусна евакуація за моделлю: 6 із 6 осіб.'),
        findsOneWidget,
      );
      source.offline = true;
      await poll(tester);
      expect(find.textContaining('Навчальний канал недоступний'), findsWidgets);
      source.offline = false;
      source.run = null;
      await poll(tester);
      expect(find.text('Сценарну пожежу завершено'), findsOneWidget);
      await tester.tap(find.text('Закрити'));
      await tester.pumpAndSettle();
      expect(marker, findsNothing);
      expect(find.byType(Slider), findsNothing);
      expect(find.byKey(const ValueKey('training-fire-summary')), findsNothing);
      expect(map.camera.center, before.center);
      expect(map.camera.zoom, before.zoom);
      source.run = 'two';
      await poll(tester);
      await poll(tester);
      expect(spread.runs, ['one', 'two']);
      expect(spread.manualRequests, 0);
      expect(source.reads, 1);
      await tester.tap(find.text('Показати на карті'));
      await tester.pumpAndSettle();
      expect(map.camera.zoom, greaterThan(before.zoom));
    },
  );
  testWidgets('mobile scene counts passengers only on arrival and rewinds', (
    tester,
  ) async {
    source.run = 'mobile';
    await mount(tester, compact: true);
    expect(find.byType(FlutterMap), findsOneWidget);
    expect(find.text('0,25 га'), findsWidgets);
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(900);
    await tester.pump();
    expect(find.text('0,50 га'), findsWidgets);
    expect(find.text('Прибули: 6 із 6 осіб'), findsOneWidget);
    slider.onChanged!(299);
    await tester.pump();
    expect(find.text('Прибули: 0 із 6 осіб'), findsOneWidget);
  });
  testWidgets('standalone mode accepts only the same external scene', (
    tester,
  ) async {
    source.standalone = true;
    await mount(tester);
    source.run = 'standalone';
    await poll(tester);
    expect(find.text('Усіх 6 можна вивезти за моделлю.'), findsOneWidget);
    expect(find.text('Додати захисну смугу'), findsNothing);
    expect(source.reads, 0);
    expect(spread.runs, ['standalone']);
    source.run = null;
    await poll(tester);
    expect(find.textContaining('Очікуємо сигнал від сцени'), findsOneWidget);
    expect(find.text('Усіх 6 можна вивезти за моделлю.'), findsNothing);
  });
}
