import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/models/metric.dart';
import 'package:openstrap_edge/state/app_state.dart';
import 'package:openstrap_edge/state/locale_controller.dart';
import 'package:openstrap_edge/ui2/screens/screens.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'package:provider/provider.dart';

Future<void> _loadAppFonts() async {
  final files = Directory('assets/fonts/Manrope')
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.ttf'));
  for (final family in const ['Manrope', '.SF Pro Text']) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(
        f.readAsBytes().then((b) => ByteData.sublistView(Uint8List.fromList(b))),
      );
    }
    await loader.load();
  }
}

Widget _app(AppState app, HomeData data, {Locale? locale}) =>
    ChangeNotifierProvider<AppState>.value(
      value: app,
      child: MaterialApp(
        locale: locale,
        theme: buildTheme(Brightness.light),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeScreen(data: data),
      ),
    );

Metric _m(num v) => Metric(value: v, confidence: .8, tier: MetricTier.high);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadAppFonts();
  });

  testWidgets('HomeScreen shows daily strain target aim in English', (t) async {
    t.view.physicalSize = const Size(390 * 3, 1400 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);

    final app = AppState.forTesting();
    addTearDown(app.dispose);
    final c = LocaleController.seed('en')..useForPresentation();
    addTearDown(c.dispose);

    await t.pumpWidget(
      _app(
        app,
        HomeData(
          dayId: '2026-10-04',
          strain: _m(0.4),
          strainTarget: const {'value': 2.5, 'low': 0.0, 'high': 5.0},
        ),
        locale: const Locale('en'),
      ),
    );
    await t.pumpAndSettle();

    expect(find.text('of 21 · aim 2.5'), findsOneWidget);
    expect(find.textContaining('aim 2.5'), findsOneWidget);
  });

  testWidgets('HomeScreen shows daily strain target ob. in Italian', (t) async {
    t.view.physicalSize = const Size(390 * 3, 1400 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);

    final app = AppState.forTesting();
    addTearDown(app.dispose);
    final c = LocaleController.seed('it')..useForPresentation();
    addTearDown(c.dispose);

    await t.pumpWidget(
      _app(
        app,
        HomeData(
          dayId: '2026-10-04',
          strain: _m(0.4),
          strainTarget: const {'value': 2.5, 'low': 0.0, 'high': 5.0},
        ),
        locale: const Locale('it'),
      ),
    );
    await t.pumpAndSettle();

    expect(find.textContaining('ob. 2,5'), findsOneWidget);
  });

  testWidgets('HomeScreen keeps "of 21" when strainTarget is null', (t) async {
    t.view.physicalSize = const Size(390 * 3, 1400 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);

    final app = AppState.forTesting();
    addTearDown(app.dispose);
    final c = LocaleController.seed('en')..useForPresentation();
    addTearDown(c.dispose);

    await t.pumpWidget(
      _app(
        app,
        HomeData(
          dayId: '2026-10-04',
          strain: _m(0.4),
          strainTarget: null,
        ),
        locale: const Locale('en'),
      ),
    );
    await t.pumpAndSettle();

    expect(find.text('of 21'), findsOneWidget);
    expect(find.textContaining('aim'), findsNothing);
  });
}
