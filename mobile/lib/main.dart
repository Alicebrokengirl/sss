import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'fire_map_screen.dart';
import 'monitoring_data.dart';
import 'monitoring_widgets.dart';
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

class FireMapApp extends StatefulWidget {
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
  State<FireMapApp> createState() => _FireMapAppState();
}

class _FireMapAppState extends State<FireMapApp> {
  late bool english = Uri.base.queryParameters['lang'] == 'en';

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: english
        ? 'Wildfires in Ukraine · The Last Bus'
        : 'Пожежі України · Останній автобус',
    locale: Locale(english ? 'en' : 'uk'),
    supportedLocales: const [Locale('uk'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildMonitoringTheme(),
    onGenerateRoute: (settings) => settings.name == '/'
        ? MaterialPageRoute<void>(settings: settings, builder: _mapScreen)
        : null,
    onGenerateInitialRoutes: (_) => [
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/'),
        builder: _mapScreen,
      ),
    ],
  );

  Widget _mapScreen(BuildContext context) => FireMapScreen(
    source: widget.source,
    mapTiles: widget.mapTiles,
    spreadSource: widget.spreadSource,
    toggleLanguage: () => setState(() => english = !english),
  );
}
