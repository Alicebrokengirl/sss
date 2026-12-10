import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/main.dart';
import 'package:last_bus/monitoring_data.dart';

import 'monitoring_data_test.dart' show feedFixture;

class FakeMonitor extends MonitoringSource {
  bool broken = false;
  final requests = <String, Completer<List<PlaceResult>>>{};
  @override
  Future<FeedSnapshot> loadFeed() async {
    if (broken) throw StateError('offline');
    return FeedSnapshot.fromJson(feedFixture());
  }

  @override
  Future<List<PlaceResult>> search(String query) =>
      (requests[query] = Completer<List<PlaceResult>>()).future;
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
