// notification_relay.dart — BuzzKill-style notification → strap vibration rule
// engine and Android NotificationListenerService bridge.
//
// ANDROID ONLY: rides Android's NotificationListenerService (`notification_listener_service`).
// iOS has no API to observe other apps' notifications, so on iOS this feature is inert.
//
// Flow:
//   1. User grants "Notification access" and configures priority-ordered rules
//      ("Quando ricevo una notifica da [App] che [condizioni] allora [pattern]").
//   2. Every non-ongoing notification is logged in a local in-RAM ring buffer
//      (last 40 entries, never persisted or uploaded) so the user can inspect
//      recent notifications and build a rule with 1 tap.
//   3. Rules are evaluated top-to-bottom; the first matching rule wins and fires
//      its WHOOP native haptic pattern (1×..5× or continuous loop).
//   4. Continuous loops stop on: band double-tap, dismissing the triggering
//      notification, tapping "Ferma" in the app, or a 60s safety timeout.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:notification_listener_service/notification_event.dart';
import 'package:notification_listener_service/notification_listener_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ble/android_background.dart';
import '../models/notification_rule.dart';
import 'notification_prefs.dart';

class NotificationRelay extends ChangeNotifier with WidgetsBindingObserver {
  NotificationRelay({
    required this.buzz,
    required this.isConnected,
    Future<bool> Function(int pattern)? buzzPattern,
    Future<bool> Function()? quietNow,
    Future<bool> Function()? isScreenOn,
    DateTime Function()? now,
    this.onVibrationTriggered,
  })  : _buzzPattern = buzzPattern,
        quietNow = quietNow ?? _appQuietNow,
        _isScreenOn = isScreenOn ?? AndroidBackground.isScreenOn,
        _now = now ?? DateTime.now;

  // The plugin's own MethodChannel. v1.0.0's Dart API doesn't expose the native
  // rebind/health handlers, so we invoke them directly to self-heal when Android
  // unbinds the NotificationListenerService.
  static const MethodChannel _pluginChannel =
      MethodChannel('x-slayer/notifications_channel');
  static const Duration _healEvery = Duration(seconds: 120);
  Timer? _healTimer;

  /// Fire the default strap haptic (legacy fallback for tests).
  final Future<void> Function() buzz;

  /// Fire a specific native WHOOP haptic pattern (0=normal, 1=alarm, 2=fast).
  final Future<bool> Function(int pattern)? _buzzPattern;

  /// Whether the band is currently connected (no point buzzing nothing).
  final bool Function() isConnected;

  /// Whether the app's quiet hours are in force right now.
  final Future<bool> Function() quietNow;

  /// Whether the phone display is currently interactive (screen on).
  final Future<bool> Function() _isScreenOn;

  /// Clock injection for deterministic tests.
  final DateTime Function() _now;

  /// Optional callback invoked once per logical vibration triggered on the strap.
  final void Function({
    required String title,
    required String detail,
    String? patternLabel,
    required bool isTest,
  })? onVibrationTriggered;

  static Future<bool> _appQuietNow() async {
    final prefs = await NotificationPrefs.load();
    final t = DateTime.now();
    return prefs.inQuietHours(t.hour * 60 + t.minute);
  }

  static const _kEnabled = 'notif_relay_enabled';
  static const _kPackages = 'notif_relay_packages';
  static const _kSeen = 'notif_relay_seen';
  static const _kRules = 'notif_relay_rules_v1';

  /// How many apps the "seen" list remembers.
  static const int maxSeen = 60;

  /// How many recent notifications the in-RAM History tab keeps.
  static const int maxHistory = 40;

  /// Safety cap for any continuous vibration loop.
  static const Duration loopSafetyTimeout = Duration(seconds: 60);

  /// Only Android can observe other apps' notifications.
  bool get supported => Platform.isAndroid;

  bool _enabled = false;
  bool get enabled => _enabled;

  bool _granted = false;
  bool get permissionGranted => _granted;

  // ── Seen & Installed Apps ──────────────────────────────────────────────────

  final List<String> _seen = [];
  final Map<String, Uint8List> _icons = {};
  final Map<String, String> _installedLabels = {};
  List<InstalledAppInfo> _installedApps = const [];
  bool _loadingApps = false;

  List<String> get seenPackages => List.unmodifiable(_seen);
  List<InstalledAppInfo> get installedApps => _installedApps;
  bool get loadingApps => _loadingApps;
  Uint8List? iconFor(String pkg) => _icons[pkg];

  /// Real installed app name if loaded, otherwise readable package fallback.
  String displayNameFor(String pkg) => _installedLabels[pkg] ?? appLabel(pkg);

  /// Load all launchable installed Android apps (with icons) once per session,
  /// or refresh if [force] is true.
  Future<void> loadInstalledApps({bool force = false}) async {
    if (!supported) return;
    if (_loadingApps) return;
    if (!force && _installedApps.isNotEmpty) return;
    _loadingApps = true;
    notifyListeners();
    try {
      final list = await AndroidBackground.listInstalledApps();
      _installedApps = List.unmodifiable(list);
      for (final app in list) {
        _installedLabels[app.packageName] = app.label;
        if (app.iconBytes != null && app.iconBytes!.isNotEmpty) {
          _icons[app.packageName] = app.iconBytes!;
        }
      }
    } finally {
      _loadingApps = false;
      notifyListeners();
    }
  }

  // ── Legacy allow-list (kept for backwards-compat & tests) ─────────────────

  final Set<String> _packages = {};
  Set<String> get packages => _packages;
  bool isAppEnabled(String pkg) => _packages.contains(pkg);
  int get appCount => _packages.length;

  // ── BuzzKill Rules ─────────────────────────────────────────────────────────

  List<NotificationRule> _rules = const [];
  List<NotificationRule> get rules => List.unmodifiable(_rules);
  int get enabledRuleCount => _rules.where((r) => r.enabled).length;

  /// True only when everything needed to actually buzz is in place.
  bool get active =>
      supported &&
      _enabled &&
      _granted &&
      (_rules.any((r) => r.enabled) || _packages.isNotEmpty);

  /// Whether the listener runs. Stays active even with 0 rules so the History
  /// tab and seen-apps list populate immediately.
  bool get _listening => supported && _enabled && _granted;

  // ── In-RAM Notification History (never persisted) ─────────────────────────

  final List<NotificationHistoryEntry> _history = [];
  List<NotificationHistoryEntry> get history => List.unmodifiable(_history);

  void clearHistory() {
    if (_history.isEmpty) return;
    _history.clear();
    notifyListeners();
  }

  // ── Active Loop State (stoppable via double-tap, dismiss, or UI button) ───

  int _playbackGeneration = 0;
  String? _activeLoopRuleId;
  String? _activeLoopSummary;
  String? _activeLoopPackage;
  int _historySeq = 0;

  bool get isLooping => _activeLoopRuleId != null;
  String? get activeLoopRuleId => _activeLoopRuleId;
  String? get activeLoopSummary => _activeLoopSummary;
  String? get activeLoopPackage => _activeLoopPackage;

  /// Immediately stop any running vibration loop or multi-repeat sequence.
  void stopActiveLoop() {
    _playbackGeneration++;
    if (_activeLoopRuleId != null) {
      _activeLoopRuleId = null;
      _activeLoopSummary = null;
      _activeLoopPackage = null;
      notifyListeners();
    }
  }

  // ── Cooldowns & Stream State ───────────────────────────────────────────────

  StreamSubscription<ServiceNotificationEvent>? _sub;
  final Map<String, int> _lastBuzzMs = {};
  final Map<String, int> _lastRuleFireMs = {};
  int _offGeneration = 0;
  int _lastAnyBuzzMs = 0;
  static const _perAppCooldownMs = 4000;
  static const _globalFloorMs = 800;

  /// Load saved state, refresh permission, and start listening if active.
  Future<void> bootstrap() async {
    if (!supported) return;
    WidgetsBinding.instance.addObserver(this);
    await reloadFromPrefs();
  }

  /// Adopt saved or imported relay settings without registering another observer.
  Future<void> reloadFromPrefs() async {
    if (!supported) return;
    _offGeneration++;
    stopActiveLoop();
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_kEnabled) ?? false;
    _packages
      ..clear()
      ..addAll(prefs.getStringList(_kPackages) ?? const []);
    _seen
      ..clear()
      ..addAll(prefs.getStringList(_kSeen) ?? const []);
    for (final p in _packages) {
      if (!_seen.contains(p)) _seen.add(p);
    }

    final rawRules = prefs.getString(_kRules);
    if (rawRules != null) {
      _rules = _decodeRules(rawRules);
    } else if (_packages.isNotEmpty) {
      // Seamless one-time migration from legacy app-list toggle to a BuzzKill rule.
      _rules = [
        NotificationRule(
          id: 'migrated_legacy_apps',
          enabled: true,
          appMode: AppMatchMode.include,
          packages: _packages.toList()..sort(),
          conditions: const [TextCondition()],
          vibration: NativeVibrationType.normal,
          repeatCount: 1,
          loop: false,
          cooldownSec: 4,
        ),
      ];
      _packages.clear();
      await prefs.setString(_kRules, _encodeRules(_rules));
      await prefs.setStringList(_kPackages, const []);
    } else {
      _rules = const [];
    }

    await refreshPermission();
    _resync();
    notifyListeners();
  }

  static List<NotificationRule> _decodeRules(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((m) => NotificationRule.fromJson(m.cast<String, dynamic>()))
            .toList(growable: false);
      }
    } catch (_) {}
    return const [];
  }

  static String _encodeRules(List<NotificationRule> rules) =>
      jsonEncode(rules.map((r) => r.toJson()).toList(growable: false));

  Future<void> _saveRules(List<NotificationRule> next) async {
    _rules = List.unmodifiable(next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kRules, _encodeRules(_rules));
    _resync();
    notifyListeners();
  }

  /// Add a new rule (appended to the end of the priority list).
  Future<void> addRule(NotificationRule rule) async {
    final next = [..._rules.where((r) => r.id != rule.id), rule];
    await _saveRules(next);
  }

  /// Replace an existing rule in-place (preserving its priority position).
  Future<void> updateRule(NotificationRule rule) async {
    final idx = _rules.indexWhere((r) => r.id == rule.id);
    if (idx < 0) {
      await addRule(rule);
      return;
    }
    final next = [..._rules];
    next[idx] = rule;
    await _saveRules(next);
  }

  /// Delete a rule by ID. Stops any active loop belonging to it.
  Future<void> deleteRule(String id) async {
    if (_activeLoopRuleId == id) stopActiveLoop();
    _lastRuleFireMs.remove(id);
    final next = _rules.where((r) => r.id != id).toList(growable: false);
    await _saveRules(next);
  }

  /// Enable or disable a single rule.
  Future<void> toggleRule(String id, bool enabled) async {
    if (!enabled && _activeLoopRuleId == id) stopActiveLoop();
    final next = [
      for (final r in _rules)
        if (r.id == id) r.copyWith(enabled: enabled) else r,
    ];
    await _saveRules(next);
  }

  /// Move a rule from [fromIndex] to [toIndex] to adjust evaluation priority.
  Future<void> moveRule(int fromIndex, int toIndex) async {
    if (fromIndex < 0 || fromIndex >= _rules.length) return;
    if (toIndex < 0 || toIndex >= _rules.length) return;
    if (fromIndex == toIndex) return;
    final next = [..._rules];
    final item = next.removeAt(fromIndex);
    next.insert(toIndex, item);
    await _saveRules(next);
  }

  /// Test a single WHOOP native pattern directly on the band.
  Future<bool> testNativePattern(NativeVibrationType type) async {
    if (!isConnected()) return false;
    stopActiveLoop();
    final ok = await _fireSinglePattern(type);
    if (ok) {
      onVibrationTriggered?.call(
        title: 'Test vibrazione',
        detail: 'Pattern manuale',
        patternLabel: type.label,
        isTest: true,
      );
    }
    return ok;
  }

  /// Preview a rule's exact vibration action (single, multi-repeat, or loop) on
  /// the connected band.
  Future<bool> testRule(NotificationRule rule) {
    if (!isConnected()) return Future.value(false);
    onVibrationTriggered?.call(
      title: 'Test regola',
      detail: rule.describeSentence(displayNameFor),
      patternLabel: rule.actionSummary,
      isTest: true,
    );
    return playRuleAction(rule);
  }

  /// Execute a rule's vibration action on the strap.
  /// Returns true if the band was connected and playback started.
  Future<bool> playRuleAction(
    NotificationRule rule, {
    String? triggerPackage,
  }) async {
    if (!isConnected()) return false;
    final gen = ++_playbackGeneration;
    if (rule.loop) {
      _activeLoopRuleId = rule.id;
      _activeLoopSummary = rule.describeSentence(displayNameFor);
      _activeLoopPackage = triggerPackage;
      notifyListeners();
      unawaited(_runLoop(gen, rule));
      return true;
    }

    if (_activeLoopRuleId != null) {
      _activeLoopRuleId = null;
      _activeLoopSummary = null;
      _activeLoopPackage = null;
      notifyListeners();
    }

    final count = rule.repeatCount.clamp(1, 5);
    if (count == 1) {
      return _fireSinglePattern(rule.vibration);
    }
    unawaited(_runRepeats(gen, rule, count));
    return true;
  }

  Future<bool> _fireSinglePattern(NativeVibrationType type) async {
    try {
      final bp = _buzzPattern;
      if (bp != null) {
        return await bp(type.patternCode);
      }
      await buzz();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _runRepeats(int gen, NotificationRule rule, int count) async {
    final pauseMs = rule.vibration.waveformMs + 450;
    for (var i = 0; i < count; i++) {
      if (_playbackGeneration != gen || !isConnected()) return;
      await _fireSinglePattern(rule.vibration);
      if (i + 1 < count) {
        await _interruptibleWait(gen, pauseMs);
      }
    }
  }

  Future<void> _runLoop(int gen, NotificationRule rule) async {
    final deadline = _now().add(loopSafetyTimeout);
    final cycleWaitMs = rule.vibration.waveformMs + 600;
    try {
      while (_playbackGeneration == gen &&
          isConnected() &&
          _now().isBefore(deadline)) {
        final ok = await _fireSinglePattern(rule.vibration);
        if (!ok || _playbackGeneration != gen) break;
        await _interruptibleWait(gen, cycleWaitMs);
      }
    } finally {
      if (_playbackGeneration == gen && _activeLoopRuleId != null) {
        _activeLoopRuleId = null;
        _activeLoopSummary = null;
        _activeLoopPackage = null;
        notifyListeners();
      }
    }
  }

  Future<void> _interruptibleWait(int gen, int totalMs) async {
    final chunks = (totalMs / 50).ceil();
    for (var c = 0; c < chunks; c++) {
      if (_playbackGeneration != gen || !isConnected()) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  // ── Lifecycle & Permissions ────────────────────────────────────────────────

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && supported) {
      refreshPermission().then((_) {
        _resync();
        _heal();
      });
    }
  }

  Future<bool> refreshPermission() async {
    if (!supported) return false;
    try {
      _granted = await NotificationListenerService.isPermissionGranted();
    } catch (_) {
      _granted = false;
    }
    notifyListeners();
    return _granted;
  }

  Future<bool> requestPermission() async {
    if (!supported) return false;
    try {
      await NotificationListenerService.requestPermission();
    } catch (_) {/* user may just back out */}
    final ok = await refreshPermission();
    _resync();
    return ok;
  }

  Future<void> setEnabled(bool on) async {
    if (!supported || on == _enabled) return;
    _enabled = on;
    if (!on) {
      _offGeneration++;
      stopActiveLoop();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kEnabled, on);
    _resync();
    notifyListeners();
  }

  Future<void> setAppEnabled(String pkg, bool on) async {
    if (!supported) return;
    if (on) {
      if (!_packages.add(pkg)) return;
    } else {
      if (!_packages.remove(pkg)) return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kPackages, _packages.toList());
    _resync();
    notifyListeners();
  }

  void _resync() {
    final shouldListen = _listening;
    if (shouldListen) {
      _startListening();
      _healTimer ??= Timer.periodic(_healEvery, (_) => _heal());
    } else {
      _sub?.cancel();
      _sub = null;
      _healTimer?.cancel();
      _healTimer = null;
    }
  }

  void _startListening() {
    if (_sub != null) return;
    try {
      _sub = NotificationListenerService.notificationsStream.listen(
        _onNotification,
        onError: (_) {
          _sub?.cancel();
          _sub = null;
        },
        onDone: () {
          _sub = null;
        },
        cancelOnError: true,
      );
    } catch (_) {/* stream unavailable — stay inert */}
  }

  Future<void> _heal() async {
    if (!_listening) return;
    _startListening();
    try {
      final connected =
          await _pluginChannel.invokeMethod<bool>('isServiceConnected') ?? true;
      if (!connected) {
        try {
          await _pluginChannel.invokeMethod('forceRequestRebind');
        } catch (_) {}
        try {
          await _pluginChannel.invokeMethod('reconnectService');
        } catch (_) {}
      }
    } catch (_) {/* handler absent on this plugin build — ignore */}
  }

  @visibleForTesting
  void noteSeen(String pkg, Uint8List? icon) {
    if (icon != null && icon.isNotEmpty) _icons[pkg] = icon;
    final known = _seen.remove(pkg);
    _seen.insert(0, pkg);
    if (_seen.length > maxSeen) {
      final referencedByRules = <String>{
        for (final r in _rules) ...r.packages,
      };
      for (var i = _seen.length - 1; i >= 0 && _seen.length > maxSeen; i--) {
        final candidate = _seen[i];
        if (!_packages.contains(candidate) &&
            !referencedByRules.contains(candidate)) {
          _seen.removeAt(i);
        }
      }
      _icons.removeWhere(
        (k, _) => !_seen.contains(k) && !_installedLabels.containsKey(k),
      );
    }
    if (!known) {
      SharedPreferences.getInstance()
          .then((p) => p.setStringList(_kSeen, _seen))
          .catchError((_) => false);
    }
    notifyListeners();
  }

  void _recordHistory(NotificationHistoryEntry entry) {
    _history.insert(0, entry);
    if (_history.length > maxHistory) {
      _history.removeRange(maxHistory, _history.length);
    }
    notifyListeners();
  }

  void _onNotification(ServiceNotificationEvent e) {
    // Dismissing the notification that started a vibration loop stops the loop.
    if (e.hasRemoved) {
      if (isLooping &&
          _activeLoopPackage != null &&
          e.packageName == _activeLoopPackage) {
        stopActiveLoop();
      }
      return;
    }
    if (e.onGoing) return;
    final pkg = e.packageName;
    if (pkg.isEmpty) return;

    noteSeen(pkg, e.appIcon);

    final incoming = IncomingNotification(
      packageName: pkg,
      title: e.title,
      body: e.content,
      receivedAt: _now(),
    );

    if (_rules.isNotEmpty) {
      unawaited(_handleWithRules(incoming, e.appIcon));
      return;
    }

    // No rules configured yet: still capture into RAM history so the user can
    // create their first rule from a real notification in 1 tap.
    _recordHistory(NotificationHistoryEntry(
      id: 'hist_${++_historySeq}',
      packageName: pkg,
      title: incoming.title,
      body: incoming.body,
      receivedAt: incoming.receivedAt,
      iconBytes: e.appIcon ?? _icons[pkg],
    ));

    // Legacy package allow-list path (preserves backwards-compat & unit tests).
    if (!_packages.contains(pkg)) return;
    if (!isConnected()) return;
    unawaited(_buzzUnlessQuiet(pkg));
  }

  Future<void> _handleWithRules(
    IncomingNotification incoming,
    Uint8List? eventIcon,
  ) async {
    final offGeneration = _offGeneration;
    bool quiet;
    try {
      quiet = await quietNow();
    } catch (_) {
      quiet = false;
    }

    var screenOn = false;
    if (_rules.any((r) => r.enabled && r.onlyScreenOff)) {
      try {
        screenOn = await _isScreenOn();
      } catch (_) {
        screenOn = false;
      }
    }

    if (offGeneration != _offGeneration) return;

    final matched = evaluateNotificationRules(
      rules: _rules,
      notification: incoming,
      isQuietHours: quiet,
      isScreenOn: screenOn,
      lastRuleFireMs: _lastRuleFireMs,
    );

    _recordHistory(NotificationHistoryEntry(
      id: 'hist_${++_historySeq}',
      packageName: incoming.packageName,
      title: incoming.title,
      body: incoming.body,
      receivedAt: incoming.receivedAt,
      matchedRuleId: matched?.id,
      matchedActionSummary: matched?.actionSummary,
      iconBytes: eventIcon ?? _icons[incoming.packageName],
    ));

    if (matched == null || !isConnected()) return;

    final nowMs = _now().millisecondsSinceEpoch;
    if (_lastAnyBuzzMs > 0 && nowMs - _lastAnyBuzzMs < _globalFloorMs) return;
    _lastRuleFireMs[matched.id] = nowMs;
    _lastAnyBuzzMs = nowMs;

    onVibrationTriggered?.call(
      title: displayNameFor(incoming.packageName),
      detail: 'Regola: ${matched.describeSentence(displayNameFor)}',
      patternLabel: matched.actionSummary,
      isTest: false,
    );

    unawaited(
      playRuleAction(matched, triggerPackage: incoming.packageName)
          .catchError((_) => false),
    );
  }

  @visibleForTesting
  void debugOnNotification(ServiceNotificationEvent e) => _onNotification(e);

  Future<void> _buzzUnlessQuiet(String pkg) async {
    final offGeneration = _offGeneration;
    bool quiet;
    try {
      quiet = await quietNow();
    } catch (_) {
      quiet = false;
    }
    if (quiet) return;
    if (offGeneration != _offGeneration ||
        !_packages.contains(pkg) ||
        !isConnected()) {
      return;
    }
    final now = _now().millisecondsSinceEpoch;
    final lastForPkg = _lastBuzzMs[pkg] ?? 0;
    if (now - lastForPkg < _perAppCooldownMs) return;
    if (now - _lastAnyBuzzMs < _globalFloorMs) return;
    _lastBuzzMs[pkg] = now;
    _lastAnyBuzzMs = now;
    onVibrationTriggered?.call(
      title: displayNameFor(pkg),
      detail: 'Notifica da app abilitata',
      patternLabel: 'Normale',
      isTest: false,
    );
    unawaited(buzz().catchError((_) {}));
  }

  @override
  void dispose() {
    stopActiveLoop();
    WidgetsBinding.instance.removeObserver(this);
    _healTimer?.cancel();
    _sub?.cancel();
    super.dispose();
  }
}

/// A readable name for [pkg], from the package name alone.
String appLabel(String pkg) {
  const generic = {
    'android', 'app', 'apps', 'client', 'mobile', 'main', 'ui',
    'free', 'pro', 'lite', 'beta', 'release',
  };
  final parts = [for (final p in pkg.split('.')) if (p.isNotEmpty) p];
  if (parts.isEmpty) return pkg;
  var i = parts.length - 1;
  while (i > 0 && generic.contains(parts[i].toLowerCase())) {
    i--;
  }
  final w = parts[i];
  return w[0].toUpperCase() + w.substring(1);
}
