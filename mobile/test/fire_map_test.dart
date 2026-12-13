import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/main.dart';
import 'package:last_bus/monitoring_data.dart';
import 'package:last_bus/monitoring_reports.dart';
import 'package:last_bus/transport_data.dart';

import 'monitoring_data_test.dart' show feedFixture;

class FakeMonitor extends MonitoringSource {
  bool broken = false;
  TransportBoard? board;
  final requests = <String, Completer<List<PlaceResult>>>{};
  @override
  Future<FeedSnapshot> loadFeed() async {
    if (broken) throw StateError('offline');
    return FeedSnapshot.fromJson(feedFixture());
  }

  @override
  Future<List<PlaceResult>> search(String query) =>
      (requests[query] = Completer<List<PlaceResult>>()).future;

  @override
  Future<TransportBoard> transportBoard() async =>
      board ?? const TransportBoard.unconfigured();
}

class WeatherMonitor extends FakeMonitor {
  @override
  Future<Map<String, dynamic>> fireWeather() async {
    if (broken) throw StateError('offline');
    final now = DateTime.now().toUtc();
    return {
      'fetched_at': now.toIso8601String(),
      'total': 2,
      'times': List.generate(
        25,
        (h) => now.millisecondsSinceEpoch ~/ 1000 + h * 3600,
      ),
      'points': [
        for (final city in ['Київ', 'Львів'])
          {
            'name': city,
            'latitude': 50.45,
            'longitude': city == 'Київ' ? 30.52 : 24.03,
            'series': List.generate(
              25,
              (h) => {
                'temperature': 20,
                'humidity': 50,
                'wind': 3,
                'index': city == 'Київ' ? 24 - h : h,
              },
            ),
          },
      ],
    };
  }
}

void main() {
  testWidgets('held-out transition errors update with the score threshold', (
    tester,
  ) async {
    final data = jsonDecode(
      File('../risk_experiment_result.json').readAsStringSync(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MonitoringReportSheet(
            kind: 'validation',
            title: 'Test',
            loader: () async => {
              'case': 'Test',
              'intervals': [],
              'caveats': [],
              'experiment': data,
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('ML · next day'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Only after fire-free days'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Detected 0 of 8'), findsOneWidget);
    tester.widget<Slider>(find.byType(Slider)).onChanged!(25);
    await tester.pumpAndSettle();
    expect(find.textContaining('Detected 7 of 8'), findsOneWidget);
    expect(find.textContaining('False alarms: 12'), findsOneWidget);
    expect(find.textContaining('Same as previous day · 28/36'), findsOneWidget);
  });
  setUp(() {
    rootBundle.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) {
          final path = String.fromCharCodes(message!.buffer.asUint8List());
          return SynchronousFuture(
            ByteData.sublistView(File(path).readAsBytesSync()),
          );
        });
  });

  Future<void> mount(
    WidgetTester tester,
    FakeMonitor source, {
    Size size = const Size(1200, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(FireMapApp(source: source, mapTiles: false));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'changing language preserves forecast selection and map position',
    (tester) async {
      await mount(tester, WeatherMonitor());
      final controller = tester
          .widget<FlutterMap>(find.byType(FlutterMap))
          .mapController!;
      final center = controller.camera.center;
      await tester.tap(find.text('EN'));
      await tester.pumpAndSettle();
      expect(find.text('Observations received'), findsOneWidget);
      await tester.tap(find.text('Fire weather'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('+12'));
      await tester.pumpAndSettle();
      expect(find.text('FFWI  12.0'), findsOneWidget);
      await tester.tap(find.text('UA'));
      await tester.pumpAndSettle();
      expect(find.text('FFWI  12,0'), findsOneWidget);
      expect(controller.camera.center, center);
    },
  );

  testWidgets(
    'weather layer recovers from outage and follows the selected city across hours',
    (tester) async {
      final source = WeatherMonitor();
      await mount(tester, source);
      source.broken = true;
      await tester.tap(find.text('Пожежна погода'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Прогноз недоступний'), findsOneWidget);
      source.broken = false;
      await tester.tap(find.text('Повторити запит'));
      await tester.pumpAndSettle();
      expect(find.text('FFWI  24,0'), findsOneWidget);
      await tester.tap(find.text('+24'));
      await tester.pumpAndSettle();
      expect(find.text('FFWI  0,0'), findsOneWidget);
      await tester.tap(find.byTooltip('Львів · FFWI 24,0'));
      await tester.pumpAndSettle();
      expect(find.text('FFWI  24,0'), findsOneWidget);
      await tester.tap(find.byTooltip('До спостережень'));
      await tester.pumpAndSettle();
      expect(find.text('Спостереження отримано'), findsOneWidget);
    },
  );

  testWidgets(
    'community trips screen distinguishes a publication from its expiry or absence',
    (tester) async {
      final source = FakeMonitor();
      await mount(tester, source);
      await tester.tap(find.text('Рейси громади'));
      await tester.pumpAndSettle();
      expect(
        find.text('Офіційне джерело рейсів ще не підключено.'),
        findsOneWidget,
      );

      final now = DateTime.now().toUtc();
      const hour = Duration(hours: 1);
      final published = {
        'status': 'current',
        'source': {
          'name': 'Тестовий видавець',
          'url': 'https://publisher.example/evacuation',
        },
        'published_at': now.subtract(hour).toIso8601String(),
        'valid_until': now.add(hour).toIso8601String(),
        'trips': [
          {
            'id': 'published-1',
            'locality': 'Умовне село',
            'destination': 'Умовний пункт прийому',
            'boarding': {'name': 'Зупинка Б', 'address': 'Приклад 1'},
            'departure_at': now.add(hour).toIso8601String(),
            'estimated_departure_at': null,
            'status': 'cancelled',
          },
        ],
      };
      source.board = TransportBoard.fromJson(published);
      await tester.tap(find.byTooltip('Оновити рейси'));
      await tester.pumpAndSettle();
      expect(find.text('Джерело: Тестовий видавець'), findsOneWidget);
      expect(find.text('Скасовано'), findsOneWidget);
      expect(find.text('Приклад 1'), findsOneWidget);

      source.board = TransportBoard.fromJson({
        ...published,
        'valid_until': now
            .subtract(const Duration(minutes: 1))
            .toIso8601String(),
      });
      await tester.tap(find.byTooltip('Оновити рейси'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Термін дії публікації минув'),
        findsOneWidget,
      );
      expect(find.text('Приклад 1'), findsNothing);
      await tester.tap(find.text('До карти пожеж'));
      await tester.pumpAndSettle();
      expect(find.text('Пожежі України'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the working map does not expose an old demo route', (
    tester,
  ) async {
    tester.platformDispatcher.defaultRouteNameTestValue = '/evacuation';
    addTearDown(tester.platformDispatcher.clearDefaultRouteNameTestValue);
    final source = FakeMonitor()..broken = true;
    await mount(tester, source, size: const Size(390, 844));
    expect(find.text('Пожежі України'), findsOneWidget);
    expect(find.text('ДЕМОНСТРАЦІЙНІ ДАНІ'), findsNothing);
    expect(find.text('Рекомендована зупинка'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'community boarding moves, then vanishes on cancellation without manual refresh',
    (tester) async {
      final now = DateTime.now().toUtc();
      TransportBoard board(
        String pickup,
        double longitude,
        String status, {
        bool expired = false,
      }) => TransportBoard.fromJson({
        'status': 'current',
        'is_demo': true,
        'source': {
          'name': 'Навчальний видавець',
          'url': 'https://lastbus-pilot.invalid/evacuation',
        },
        'published_at': now
            .subtract(const Duration(hours: 2))
            .toIso8601String(),
        'valid_until': now
            .add(Duration(hours: expired ? -1 : 1))
            .toIso8601String(),
        'trips': [
          {
            'id': 'bus-1',
            'locality': 'Маяки',
            'destination': 'Умовний пункт прийому',
            'boarding': {
              'name': pickup,
              'address': 'Умовна адреса $pickup',
              'latitude': 46.418,
              'longitude': longitude,
            },
            'departure_at': now
                .add(const Duration(minutes: 25))
                .toIso8601String(),
            'estimated_departure_at': status == 'delayed'
                ? now.add(const Duration(minutes: 40)).toIso8601String()
                : null,
            'status': status,
          },
        ],
      });
      final source = FakeMonitor()
        ..board = board('Місце А', 30.278, 'scheduled');
      await mount(tester, source);
      const firstTip = 'Навчальна посадка: Місце А';
      const secondTip = 'Навчальна посадка: Місце Б';
      expect(find.byTooltip(firstTip), findsOneWidget);
      await tester.tap(find.byTooltip(firstTip));
      await tester.pumpAndSettle();
      expect(find.text('Навчальний пілот · умовні рейси'), findsOneWidget);
      expect(find.text('Посадка: Місце А'), findsOneWidget);
      Future<void> poll() async {
        await tester.pump(const Duration(seconds: 30));
        await tester.pumpAndSettle();
      }

      source.board = board('Місце Б', 30.282, 'delayed');
      await poll();
      expect(find.text('Посадка: Місце А'), findsNothing);
      expect(find.text('Посадка: Місце Б'), findsOneWidget);
      final showPickup = find.text('Показати посадку на карті');
      await tester.ensureVisible(showPickup);
      await tester.tap(showPickup);
      await tester.pumpAndSettle();
      expect(find.byTooltip(firstTip), findsNothing);
      expect(find.byTooltip(secondTip), findsOneWidget);
      final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
      expect(
        map.mapController!.camera.center.longitude,
        closeTo(30.282, 0.000001),
      );

      await tester.tap(find.byTooltip(secondTip));
      await tester.pumpAndSettle();
      source.board = board('Місце Б', 30.282, 'cancelled');
      await poll();
      expect(find.text('Скасовано'), findsOneWidget);
      expect(find.text('Показати посадку на карті'), findsNothing);
      Navigator.of(tester.element(find.text('Скасовано'))).pop();
      await tester.pumpAndSettle();
      expect(find.byTooltip(secondTip), findsNothing);

      source.board = board('Місце Б', 30.282, 'scheduled', expired: true);
      await poll();
      expect(find.byTooltip(secondTip), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'opens a geographic map and real-data status, without a simulation dashboard',
    (tester) async {
      await mount(tester, FakeMonitor());
      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.text('Пожежі України'), findsOneWidget);
      expect(find.text('Спостереження отримано'), findsOneWidget);
      expect(find.text('2 спостереження у межах України'), findsOneWidget);
      expect(find.text('Запустити симуляцію'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'out-of-order search responses cannot overwrite the current query',
    (tester) async {
      final source = FakeMonitor();
      await mount(tester, source);
      final search = find.byKey(const ValueKey('place-search'));
      await tester.enterText(search, 'Ки');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(search, 'Київ');
      await tester.pump(const Duration(milliseconds: 500));
      source.requests['Київ']!.complete([
        PlaceResult.fromJson({
          'id': 1,
          'name': 'Київ',
          'region': 'Місто Київ',
          'district': '',
          'latitude': 50.45,
          'longitude': 30.52,
        }),
      ]);
      await tester.pumpAndSettle();
      source.requests['Ки']!.complete([
        PlaceResult.fromJson({
          'id': 2,
          'name': 'Застаріла відповідь',
          'region': '',
          'district': '',
          'latitude': 50.4,
          'longitude': 30.5,
        }),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Застаріла відповідь'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'Київ'));
      await tester.pumpAndSettle();
      expect(find.text('Київ · 50 км'), findsOneWidget);
      expect(find.text('2 спостереження у радіусі 50 км'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed refresh retains observations and marks the connection issue',
    (tester) async {
      final source = FakeMonitor();
      await mount(tester, source);
      source.broken = true;
      await tester.tap(find.byTooltip('Оновити спостереження'));
      await tester.pumpAndSettle();
      expect(find.text('Дані оновлено не повністю'), findsOneWidget);
      expect(find.text('2 спостереження у межах України'), findsOneWidget);
      expect(find.textContaining('Не вдалося оновити дані.'), findsOneWidget);
    },
  );

  testWidgets('compact viewport with doubled type keeps map controls usable', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester, FakeMonitor(), size: const Size(320, 690));
    expect(find.byType(FlutterMap), findsOneWidget);
    expect(find.byTooltip('Показати всю Україну'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Показати всю Україну'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
