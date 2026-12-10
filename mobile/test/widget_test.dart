import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/main.dart';
import 'package:last_bus/scenario_data.dart';
import 'package:last_bus/village_map.dart';

class _FailingApi extends ScenarioSource {
  @override
  bool get isDemo => false;

  @override
  Future<ScenarioLibrary> load() async => throw StateError('Offline');

  @override
  Future<ScenarioResult> calculate(String id) async =>
      throw StateError('Offline');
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

  testWidgets('shows real bundled recommendation and compares scenarios', (
    tester,
  ) async {
    await tester.pumpWidget(LastBusApp(source: BundledScenarios()));
    await tester.pumpAndSettle();
    expect(find.text('Рекомендована зупинка'), findsOneWidget);
    expect(find.text('35:10'), findsOneWidget);
    expect(find.byType(VillageMap), findsOneWidget);

    await tester.tap(find.text('Порівняння'));
    await tester.pumpAndSettle();
    final compare = find.widgetWithText(FilledButton, 'Порівняти');
    await tester.ensureVisible(compare);
    await tester.tap(compare);
    await tester.pumpAndSettle();

    expect(find.text('Різниця за зупинками'), findsOneWidget);
    expect(find.text('Не встигли: Північ · 6, Околиця · 6'), findsOneWidget);
    expect(find.text('42:07'), findsOneWidget);
  });

  testWidgets('API error offers explicit offline demo', (tester) async {
    await tester.pumpWidget(LastBusApp(source: _FailingApi()));
    await tester.pumpAndSettle();
    expect(find.text('Не вдалося завантажити сценарії.'), findsOneWidget);
    await tester.tap(find.text('Відкрити демо'));
    await tester.pumpAndSettle();
    expect(find.text('ДЕМОНСТРАЦІЙНІ ДАНІ'), findsOneWidget);
    expect(find.text('35:10'), findsOneWidget);
  });

  testWidgets('Ukraine map opens a pilot on the real regional street layer', (
    tester,
  ) async {
    await tester.pumpWidget(LastBusApp(source: BundledScenarios()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Україна'));
    await tester.pumpAndSettle();
    expect(find.text('Карта України'), findsOneWidget);

    await tester.tap(find.text('Схід'));
    await tester.pumpAndSettle();
    expect(find.text('Маяки'), findsNothing);
    final natalyne = find.text('Наталине');
    await tester.ensureVisible(natalyne);
    await tester.tap(natalyne);
    await tester.pumpAndSettle();
    expect(find.text('Наталине · базовий'), findsWidgets);
    expect(
      tester.widget<VillageMap>(find.byType(VillageMap)).village.contextRoads,
      isNotEmpty,
    );
  });

  testWidgets('renders with a small viewport and larger type', (tester) async {
    tester.view.physicalSize = const Size(320, 690);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(LastBusApp(source: BundledScenarios()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('План евакуації'), findsOneWidget);
  });
}
