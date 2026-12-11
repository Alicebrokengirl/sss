import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/main.dart';
import 'package:last_bus/monitoring_data.dart';
import 'package:last_bus/research_app.dart' show evacuationRoute;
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

void main() {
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
    'community trips screen distinguishes a publication from its expiry or absence',
    (tester) async {
      final source = FakeMonitor();
      await mount(tester, source, size: const Size(390, 844));
      await tester.tap(find.byTooltip('Модель евакуації'));
      await tester.pumpAndSettle();
      expect(find.text('Рекомендована зупинка'), findsOneWidget);
      expect(find.text('35:10'), findsOneWidget);
      expect(
        find.text('Офіційне джерело рейсів ще не підключено.'),
        findsNothing,
      );
      final goToMap = find.text('До карти рейсів');
      await tester.ensureVisible(goToMap);
      await tester.tap(goToMap);
      await tester.pumpAndSettle();
      final play = find.byKey(const ValueKey('simulation-play'));
      await tester.ensureVisible(play);
      await tester.tap(play);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<Slider>(find.byType(Slider)).value, greaterThan(0));
      await tester.tap(play);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Рейси громади'));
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
      await tester.tap(find.text('До моделі евакуації'));
      await tester.pumpAndSettle();
      expect(find.text('Останній автобус'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('evacuation route opens directly with an offline plan', (
    tester,
  ) async {
    tester.platformDispatcher.defaultRouteNameTestValue = evacuationRoute;
    addTearDown(tester.platformDispatcher.clearDefaultRouteNameTestValue);
    final source = FakeMonitor()..broken = true;
    await mount(tester, source, size: const Size(390, 844));
    expect(find.text('Останній автобус'), findsOneWidget);
    expect(find.text('ДЕМОНСТРАЦІЙНІ ДАНІ'), findsOneWidget);
    expect(find.text('Рекомендована зупинка'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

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
