import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import 'package:openstrap_edge/data/local_repository.dart';
import 'package:openstrap_edge/state/app_state.dart';
import 'package:openstrap_edge/ui2/onboarding/splash.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'package:openstrap_edge/ui2/screens/sleep_detail.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

class _PendingRepo extends LocalRepository {
  final Completer<Map<String, dynamic>> _never = Completer();

  @override
  Future<Map<String, dynamic>> getToday() => _never.future;

  @override
  Future<Map<String, dynamic>> getDaySleepV2(String date) => _never.future;

  @override
  Future<List<String>> availableDays() => Completer<List<String>>().future;
}

void main() {
  testWidgets(
      'BootSplash renders Poohw and spinner when not ready and clears when ready',
      (t) async {
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: const BootSplash(ready: false, child: Text('app')),
    ));
    await t.pump();

    expect(find.text('Poohw'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: const BootSplash(ready: true, child: Text('app')),
    ));
    // Advance past Motion.slow so AnimatedOpacity fires onEnd and latches _gone.
    await t.pump(Motion.slow);
    await t.pump(const Duration(milliseconds: 50));

    expect(find.text('app'), findsOneWidget);
    expect(find.text('Poohw'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets(
      'HomeScreen renders Poohw loading view without alarm while loading',
      (t) async {
    final app = AppState.forTesting();
    addTearDown(app.dispose);
    app.repo = _PendingRepo();

    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: ChangeNotifierProvider<AppState>.value(
        value: app,
        child: const Scaffold(body: HomeScreen(hour: 9)),
      ),
    ));
    await t.pump();

    expect(find.text('Poohw'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(LucideIcons.alarmClock), findsNothing);
  });

  testWidgets(
      'SleepDetail embedded renders Poohw loading view without alarm while loading',
      (t) async {
    final app = AppState.forTesting();
    addTearDown(app.dispose);
    app.repo = _PendingRepo();

    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: ChangeNotifierProvider<AppState>.value(
        value: app,
        child: const Scaffold(body: SleepDetail(embedded: true)),
      ),
    ));
    await t.pump();

    expect(find.text('Poohw'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(LucideIcons.alarmClock), findsNothing);
  });

  testWidgets('SleepDetail pushed route hides alarm button while loading',
      (t) async {
    final app = AppState.forTesting();
    addTearDown(app.dispose);
    app.repo = _PendingRepo();

    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: ChangeNotifierProvider<AppState>.value(
        value: app,
        child: const Scaffold(body: SleepDetail(embedded: false)),
      ),
    ));
    await t.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(LucideIcons.alarmClock), findsNothing);
  });
}
