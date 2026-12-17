import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/gestures/device_action.dart';
import 'package:openstrap_edge/gestures/gesture_dispatcher.dart';
import 'package:openstrap_edge/gestures/gesture_settings.dart';
import 'package:openstrap_edge/state/gesture_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late DateTime now;
  late DateTime Function() originalNow;

  setUp(() {
    now = DateTime(2026, 10, 5, 12);
    originalNow = GestureDispatcher.now;
    GestureDispatcher.now = () => now;
  });

  tearDown(() {
    GestureDispatcher.now = originalNow;
  });

  test('routes live events through one dispatcher bound to its settings', () {
    final settings = GestureSettings()..doubleTap = DeviceAction.markMoment;
    var momentCalls = 0;
    var workoutCalls = 0;
    var waterCalls = 0;
    final controller = GestureController(
      settings: settings,
      log: (_) {},
      onMarkMoment: () async {
        momentCalls++;
      },
      onWorkoutToggle: () async {
        workoutCalls++;
      },
      onLogWater: () async {
        waterCalls++;
      },
    );

    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'first');
    expect(momentCalls, 1);
    expect(workoutCalls, 0);
    expect(waterCalls, 0);

    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'duplicate');
    expect(momentCalls, 1);

    now = now.add(const Duration(seconds: 2));
    settings.doubleTap = DeviceAction.workoutToggle;
    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'second');
    expect(momentCalls, 1);
    expect(workoutCalls, 1);

    now = now.add(const Duration(seconds: 2));
    settings.doubleTap = DeviceAction.logWater;
    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'third');
    expect(waterCalls, 1);
  });

  test('onFeedback fires on live double-tap with action and with DeviceAction.none', () {
    final settings = GestureSettings()..doubleTap = DeviceAction.none;
    var feedbackCalls = 0;
    var momentCalls = 0;
    final controller = GestureController(
      settings: settings,
      log: (_) {},
      onMarkMoment: () async => momentCalls++,
      onWorkoutToggle: () async {},
      onLogWater: () async {},
      onFeedback: () async => feedbackCalls++,
    );

    // Default ON with DeviceAction.none still fires haptic feedback.
    expect(settings.doubleTapHaptic, isTrue);
    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'none');
    expect(feedbackCalls, 1);
    expect(momentCalls, 0);

    // With an action mapped, both feedback and action fire.
    now = now.add(const Duration(seconds: 2));
    settings.doubleTap = DeviceAction.markMoment;
    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'moment');
    expect(feedbackCalls, 2);
    expect(momentCalls, 1);
  });

  test('onFeedback does not fire when doubleTapHaptic is false, stale, or debounced', () {
    final settings = GestureSettings()..doubleTap = DeviceAction.markMoment;
    var feedbackCalls = 0;
    var momentCalls = 0;
    final controller = GestureController(
      settings: settings,
      log: (_) {},
      onMarkMoment: () async => momentCalls++,
      onWorkoutToggle: () async {},
      onLogWater: () async {},
      onFeedback: () async => feedbackCalls++,
    );

    // Stale (>6s) does not fire feedback or spend debounce.
    final staleTs = (now.millisecondsSinceEpoch ~/ 1000) - 7;
    controller.onEvent(14, staleTs, 'stale');
    expect(feedbackCalls, 0);
    expect(momentCalls, 0);

    // Live tap fires once; immediate duplicate (<2s) is debounced.
    final liveTs = now.millisecondsSinceEpoch ~/ 1000;
    controller.onEvent(14, liveTs, 'live');
    controller.onEvent(14, liveTs, 'dup');
    expect(feedbackCalls, 1);
    expect(momentCalls, 1);

    // Disabled doubleTapHaptic suppresses feedback even while action fires.
    now = now.add(const Duration(seconds: 2));
    settings.doubleTapHaptic = false;
    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'muted');
    expect(feedbackCalls, 1);
    expect(momentCalls, 2);

    // With DeviceAction.none and doubleTapHaptic false, nothing fires.
    now = now.add(const Duration(seconds: 2));
    settings.doubleTap = DeviceAction.none;
    controller.onEvent(14, now.millisecondsSinceEpoch ~/ 1000, 'off');
    expect(feedbackCalls, 1);
    expect(momentCalls, 2);
  });

  test('GestureSettings defaults doubleTapHaptic to true and persists changes', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});

    final first = GestureSettings();
    expect(first.doubleTapHaptic, isTrue);
    expect(first.hasActiveMapping, isFalse);

    await first.bootstrap();
    expect(first.doubleTapHaptic, isTrue);
    expect(first.hasActiveMapping, isFalse);

    await first.setDoubleTapHaptic(false);
    expect(first.doubleTapHaptic, isFalse);
    expect(first.hasActiveMapping, isFalse);

    final reloaded = GestureSettings();
    await reloaded.bootstrap();
    expect(reloaded.doubleTapHaptic, isFalse);

    await reloaded.setDoubleTapHaptic(true);
    final reloadedAgain = GestureSettings();
    await reloadedAgain.bootstrap();
    expect(reloadedAgain.doubleTapHaptic, isTrue);
  });
}
