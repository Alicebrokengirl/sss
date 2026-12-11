import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/main.dart';
import 'package:last_bus/spread_data.dart';
import 'package:latlong2/latlong.dart';

import 'fire_map_test.dart' show FakeMonitor;
import 'spread_data_test.dart' show spreadFixture;

class FakeSpread extends SpreadSource {
  int calls = 0;
  List<Firebreak> lastFirebreaks = [];
  @override
  Future<List<SpreadSite>> sites() async => [
    SpreadSite.fromJson(spreadFixture()['site'] as Map<String, dynamic>),
  ];
  @override
  Future<SpreadAssessment> assess(
    SpreadSite site,
    LatLng seed,
    int minutes, {
    List<Firebreak> firebreaks = const [],
  }) async {
    calls++;
    lastFirebreaks = firebreaks;
    final data = spreadFixture();
    if (firebreaks.isNotEmpty) {
      data['comparison'] = {
        'note': 'Test comparison',
        'changes': [
          {
            'name': 'Ділянка 1',
            'baseline_threat_s': 1800,
            'with_firebreak_threat_s': 2400,
            'gain_s': 600,
            'gain_lower_bound_s': null,
          },
        ],
      };
    }
    return SpreadAssessment.fromJson(data);
  }
}

class CountrySpread extends FakeSpread {
  @override
  Future<List<SpreadSite>> sites() async => [
    SpreadSite.fromJson({
      'id': 'ukraine',
      'name': 'Будь-де в Україні',
      'center': [31, 49],
      'bounds': [22, 44, 40.3, 52.5],
      'geography_source': 'OSM test fixture',
      'on_demand': true,
    }),
  ];
}

class EvacuationSpread extends FakeSpread {
  @override
  Future<SpreadAssessment> assess(
    SpreadSite site,
    LatLng seed,
    int minutes, {
    List<Firebreak> firebreaks = const [],
  }) async {
    calls++;
    final canLeave = minutes == 90;
    final pickup = [35.476, 49.346];
    final refuge = [35.478, 49.347];
    return SpreadAssessment.fromJson({
      ...spreadFixture(),
      'evacuation': {
        'name': 'Наталине',
        'total': 6,
        'bus_seats': 6,
        'refuge_available': canLeave,
        'refuge': {'name': 'Пункт прийому', 'coordinates': refuge},
        'recommended': canLeave ? ['a'] : <String>[],
        'plans': [
          {
            'id': 'a',
            'pickup': {'name': 'Зупинка А', 'coordinates': pickup},
            'delivered': canLeave ? 6 : 0,
            'last_arrival_s': canLeave ? 300 : null,
            'margin_s': canLeave ? 120 : null,
            'unserved': [
              if (!canLeave) {'name': 'Група 1', 'people': 6, 'unreachable': 0},
            ],
            'trips': [
              if (canLeave)
                {
                  'people': 6,
                  'pickup_arrival_s': 75,
                  'departure_s': 180,
                  'arrival_s': 300,
                  'inbound': [refuge, pickup],
                  'outbound': [pickup, refuge],
                },
            ],
          },
        ],
      },
    });
  }
}

void main() {
  testWidgets(
    'map shows planned pickup and clears it when no trip is possible',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
      });
      rootBundle.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) {
            final path = String.fromCharCodes(message!.buffer.asUint8List());
            return SynchronousFuture(
              ByteData.sublistView(File(path).readAsBytesSync()),
            );
          });
      final spread = EvacuationSpread();
      await tester.pumpWidget(
        FireMapApp(
          source: FakeMonitor(),
          mapTiles: false,
          spreadSource: spread,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('План евакуації'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Наталине'));
      await tester.pumpAndSettle();
      final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
      final position =
          tester.getTopLeft(find.byType(FlutterMap)) +
          map.mapController!.camera.latLngToScreenOffset(
            const LatLng(49.3468, 35.4758),
          );
      await tester.tapAt(position);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final build = find.widgetWithText(FilledButton, 'Побудувати оцінку');
      expect(tester.widget<FilledButton>(build).onPressed, isNotNull);
      await tester.ensureVisible(build);
      await tester.tap(build);
      await tester.pumpAndSettle();

      expect(spread.calls, 1);
      expect(find.text('Усіх 6 можна вивезти за моделлю.'), findsOneWidget);
      expect(find.text('Найкраща посадка: Зупинка А'), findsOneWidget);
      expect(find.byTooltip('Посадка: Зупинка А'), findsOneWidget);
      expect(find.byTooltip('Пункт прийому'), findsOneWidget);
      final focus = find.widgetWithText(
        TextButton,
        'Показати маршрут на карті',
      );
      await tester.ensureVisible(focus);
      await tester.pumpAndSettle();
      await tester.tap(focus);
      await tester.pumpAndSettle();

      final shorter = find.widgetWithText(ChoiceChip, '60 хв');
      await tester.ensureVisible(shorter);
      await tester.pumpAndSettle();
      await tester.tap(shorter);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Посадка: Зупинка А'), findsNothing);
      await tester.ensureVisible(build);
      await tester.pumpAndSettle();
      await tester.tap(build);
      await tester.pumpAndSettle();
      expect(find.textContaining('Пункт прийому під загрозою'), findsOneWidget);
      expect(find.text('Група 1: 6'), findsOneWidget);
      expect(find.byTooltip('Посадка: Зупинка А'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'country mode accepts a seed outside the original pilot without a pilot picker',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
      });
      rootBundle.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) {
            final path = String.fromCharCodes(message!.buffer.asUint8List());
            return SynchronousFuture(
              ByteData.sublistView(File(path).readAsBytesSync()),
            );
          });
      await tester.pumpWidget(
        FireMapApp(
          source: FakeMonitor(),
          mapTiles: false,
          spreadSource: CountrySpread(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Оцінити поширення'));
      await tester.pumpAndSettle();
      expect(find.text('Будь-де в Україні · оцінка поширення'), findsOneWidget);
      final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
      const point = LatLng(49.8419, 24.0315);
      final position =
          tester.getTopLeft(find.byType(FlutterMap)) +
          map.mapController!.camera.latLngToScreenOffset(point);
      await tester.tapAt(position);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.textContaining('49.84190, 24.03150'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Побудувати оцінку'),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'pilot assessment needs an explicit seed and displays model results separately',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
      });
      rootBundle.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) {
            final path = String.fromCharCodes(message!.buffer.asUint8List());
            return SynchronousFuture(
              ByteData.sublistView(File(path).readAsBytesSync()),
            );
          });
      final spread = FakeSpread();
      await tester.pumpWidget(
        FireMapApp(
          source: FakeMonitor(),
          mapTiles: false,
          spreadSource: spread,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Оцінити поширення'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Наталине'));
      await tester.pumpAndSettle();
      final build = find.widgetWithText(FilledButton, 'Побудувати оцінку');
      expect(tester.widget<FilledButton>(build).onPressed, isNull);
      final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
      final center = SpreadSite.fromJson(
        spreadFixture()['site'] as Map<String, dynamic>,
      ).center;
      final location =
          tester.getTopLeft(find.byType(FlutterMap)) +
          map.mapController!.camera.latLngToScreenOffset(center);
      await tester.tapAt(location);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(build).onPressed, isNotNull);
      await tester.ensureVisible(build);
      await tester.tap(build);
      await tester.pumpAndSettle();
      expect(spread.calls, 1);
      expect(find.text('Час наближення вогню в моделі'), findsOneWidget);
      expect(find.text('Сценарна оцінка · час до вогню'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final add = find.widgetWithText(OutlinedButton, 'Додати захисну смугу');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      for (final point in [
        const LatLng(49.345, 35.477),
        const LatLng(49.349, 35.477),
      ]) {
        final position =
            tester.getTopLeft(find.byType(FlutterMap)) +
            map.mapController!.camera.latLngToScreenOffset(point);
        await tester.tapAt(position);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
      }
      final compare = find.widgetWithText(FilledButton, 'Порівняти зі смугою');
      await tester.ensureVisible(compare);
      await tester.tap(compare);
      await tester.pumpAndSettle();
      expect(spread.lastFirebreaks, hasLength(1));
      expect(spread.lastFirebreaks.single.width, 50);
      expect(find.text('Без смуги / зі смугою'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Закрити оцінку'));
      await tester.tap(find.byTooltip('Закрити оцінку'));
      await tester.pumpAndSettle();
      expect(find.text('Спостереження отримано'), findsOneWidget);
      expect(find.text('Сценарна оцінка · час до вогню'), findsNothing);
    },
  );
}
