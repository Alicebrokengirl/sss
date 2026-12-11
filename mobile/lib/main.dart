import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'design_system.dart';
import 'fire_map_screen.dart';
import 'monitoring_data.dart';
import 'monitoring_widgets.dart';
import 'research_app.dart';
import 'scenario_data.dart' show BundledScenarios;
import 'spread_data.dart';

void main() {
  const endpoint = String.fromEnvironment('API_BASE_URL');
  final base = endpoint.isNotEmpty
      ? Uri.parse(endpoint)
      : kIsWeb
      ? Uri.base.resolve('/')
      : Uri.parse('http://127.0.0.1:8000');
  runApp(
    FireMapApp(source: MonitoringApi(base), spreadSource: SpreadApi(base)),
  );
}

class FireMapApp extends StatelessWidget {
  const FireMapApp({
    super.key,
    required this.source,
    this.mapTiles = true,
    this.spreadSource,
  });
  final MonitoringSource source;
  final bool mapTiles;
  final SpreadSource? spreadSource;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Пожежі України · Останній автобус',
    locale: const Locale('uk'),
    supportedLocales: const [Locale('uk')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildMonitoringTheme(),
    routes: {
      evacuationRoute: (_) => Theme(
        data: buildAppTheme(),
        child: ResearchScreen(
          source: BundledScenarios(),
          loadCommunityTrips: source.transportBoard,
        ),
      ),
    },
    home: FireMapScreen(
      source: source,
      mapTiles: mapTiles,
      spreadSource: spreadSource,
    ),
  );
}
