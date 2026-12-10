import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:last_bus/research_app.dart';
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

class _ObservationDemo extends BundledScenarios {
  @override
  Future<ScenarioResult> calculate(String id) async {
    final bundle =
        jsonDecode(File('assets/scenarios.json').readAsStringSync()) as Json;
    final result = (bundle['results'] as List).cast<Json>().firstWhere(
      (item) => (item['scenario'] as Json)['id'] == id,
    );
    result['observations'] = jsonDecode(
      File('../examples/natalyne-weather.json').readAsStringSync(),
    );
    return ScenarioResult(result);
  }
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
    await tester.pumpWidget(
      LastBusApp(source: BundledScenarios(), initialScenario: 'baseline'),
    );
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
    expect(find.text('Наталине · модель поширення вогню'), findsWidgets);
    expect(
      find.text('За цих умов жоден план не доставляє людей.'),
      findsOneWidget,
    );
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
    expect(find.text('Пожежа та евакуація'), findsOneWidget);
  });

  testWidgets('default scenario starts with inaccessible fire context', (
    tester,
  ) async {
    await tester.pumpWidget(LastBusApp(source: BundledScenarios()));
    await tester.pumpAndSettle();
    final map = tester.widget<VillageMap>(find.byType(VillageMap));
    expect(map.result.scenario.id, 'fire-east');
    expect(map.result.threat!.conditions, isNotNull);
    expect(find.text('Недоступний осередок → загроза дорогам'), findsOneWidget);
  });

  testWidgets('playback pauses, seeks to events and resets on a new plan', (
    tester,
  ) async {
    await tester.pumpWidget(
      LastBusApp(source: BundledScenarios(), initialScenario: 'baseline'),
    );
    await tester.pumpAndSettle();
    final play = find.byKey(const ValueKey('simulation-play'));
    await tester.ensureVisible(play);
    await tester.tap(play);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(tester.widget<Slider>(find.byType(Slider)).value, closeTo(120, 1));
    await tester.tap(play);
    await tester.pumpAndSettle();
    final paused = tester.widget<Slider>(find.byType(Slider)).value;
    await tester.pump(const Duration(seconds: 2));
    expect(tester.widget<Slider>(find.byType(Slider)).value, paused);
    final next = find.widgetWithText(TextButton, 'Наступна подія');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(
      tester.widget<Slider>(find.byType(Slider)).value,
      greaterThan(paused),
    );
    final reset = find.byTooltip('На початок');
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(find.byType(Slider)).value, 0);
    expect(find.textContaining('У пункті прийому: 0 із 24'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'zero-trip scenario still plays the threat without inventing arrivals',
    (tester) async {
      await tester.pumpWidget(
        LastBusApp(
          source: BundledScenarios(),
          initialScenario: 'natalyne-fire',
        ),
      );
      await tester.pumpAndSettle();
      final play = find.byKey(const ValueKey('simulation-play'));
      await tester.ensureVisible(play);
      await tester.tap(play);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<Slider>(find.byType(Slider)).value, greaterThan(0));
      expect(find.byKey(const ValueKey('simulation-delivered')), findsNothing);
      await tester.tap(play);
      await tester.pumpAndSettle();
      expect(find.textContaining('Немає запланованих рейсів.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'real weather is labelled as reanalysis and does not silently replace model wind',
    (tester) async {
      await tester.pumpWidget(
        LastBusApp(
          source: _ObservationDemo(),
          initialScenario: 'natalyne-fire',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('АРХІВНІ ДАНІ · СЦЕНАРНА МОДЕЛЬ'), findsOneWidget);
      expect(find.text('25.8 °C'), findsOneWidget);
      final map = tester.widget<VillageMap>(find.byType(VillageMap));
      expect(map.result.observations!.weather!['wind_toward_deg'], 144);
      expect(map.result.threat!.conditions!.windToward, 55);
      expect(
        find.textContaining('Спостереження показано для контексту.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reduced motion uses event stepping instead of automatic playback',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(LastBusApp(source: BundledScenarios()));
      await tester.pumpAndSettle();
      final step = find.byKey(const ValueKey('simulation-play'));
      await tester.ensureVisible(step);
      expect(find.text('Наступний крок'), findsOneWidget);
      await tester.tap(step);
      await tester.pumpAndSettle();
      final time = tester.widget<Slider>(find.byType(Slider)).value;
      expect(time, greaterThan(0));
      await tester.pump(const Duration(seconds: 2));
      expect(tester.widget<Slider>(find.byType(Slider)).value, time);
    },
  );
}
