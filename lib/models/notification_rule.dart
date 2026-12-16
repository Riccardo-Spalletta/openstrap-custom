// Pure, immutable BuzzKill-style notification vibration rule engine.
//
// Evaluates incoming Android notifications strictly on-device against user
// rules in priority order, driving only the strap's real native haptic
// waveforms (normal / fast double / alarm) with repetitions or an
// interruptible loop.

import 'dart:typed_data';

/// The 3 native firmware haptic waveforms supported by the WHOOP strap.
enum NativeVibrationType {
  /// Pattern 0 — single short pulse (~450 ms).
  normal(0, 450, 'Normale', 'Impulso singolo'),

  /// Pattern 2 — quick double pulse (~950 ms).
  fast(2, 950, 'Veloce', 'Doppio rapido'),

  /// Pattern 1 — long/repeated alarm waveform (~2000 ms).
  alarm(1, 2000, 'Sveglia', 'Lunga / ripetuta');

  const NativeVibrationType(
    this.patternCode,
    this.waveformMs,
    this.label,
    this.subtitle,
  );

  final int patternCode;
  final int waveformMs;
  final String label;
  final String subtitle;

  static NativeVibrationType fromName(String? raw) =>
      NativeVibrationType.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => NativeVibrationType.normal,
      );
}

/// Which apps a rule applies to.
enum AppMatchMode {
  /// Matches notifications from any app.
  any('qualsiasi app'),

  /// Matches only notifications from [NotificationRule.packages].
  include('app selezionate'),

  /// Matches notifications from any app EXCEPT [NotificationRule.packages].
  exclude('tutte tranne');

  const AppMatchMode(this.label);
  final String label;

  static AppMatchMode fromName(String? raw) =>
      AppMatchMode.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => AppMatchMode.include,
      );
}

/// Which text fields of the notification a [TextCondition] inspects.
enum TextMatchScope {
  both('Titolo o Testo'),
  title('solo Titolo'),
  body('solo Testo');

  const TextMatchScope(this.label);
  final String label;

  static TextMatchScope fromName(String? raw) =>
      TextMatchScope.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => TextMatchScope.both,
      );
}

/// How a [TextCondition] matches against the notification content.
enum TextMatchOperator {
  any('qualsiasi contenuto'),
  contains('contiene'),
  notContains('non contiene'),
  exactPhrase('contiene frase esatta'),
  exactMatch('è esattamente');

  const TextMatchOperator(this.label);
  final String label;

  static TextMatchOperator fromName(String? raw) =>
      TextMatchOperator.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => TextMatchOperator.contains,
      );
}

/// How multiple [TextCondition]s inside one rule are combined.
enum ConditionCombinator {
  and('E'),
  or('O');

  const ConditionCombinator(this.label);
  final String label;

  static ConditionCombinator fromName(String? raw) =>
      ConditionCombinator.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => ConditionCombinator.and,
      );
}

/// A single content filter clause inside a [NotificationRule].
class TextCondition {
  final TextMatchScope scope;
  final TextMatchOperator operator;
  final String query;
  final bool caseSensitive;

  const TextCondition({
    this.scope = TextMatchScope.both,
    this.operator = TextMatchOperator.any,
    this.query = '',
    this.caseSensitive = false,
  });

  TextCondition copyWith({
    TextMatchScope? scope,
    TextMatchOperator? operator,
    String? query,
    bool? caseSensitive,
  }) =>
      TextCondition(
        scope: scope ?? this.scope,
        operator: operator ?? this.operator,
        query: query ?? this.query,
        caseSensitive: caseSensitive ?? this.caseSensitive,
      );

  List<String> get _terms => [
        for (final part in query.split(','))
          if (part.trim().isNotEmpty) part.trim(),
      ];

  String _extract(String title, String body) => switch (scope) {
        TextMatchScope.title => title,
        TextMatchScope.body => body,
        TextMatchScope.both =>
          [title, body].where((s) => s.trim().isNotEmpty).join('\n'),
      };

  bool matches(String title, String body) {
    if (operator == TextMatchOperator.any) return true;
    final terms = _terms;
    if (terms.isEmpty) {
      // Empty query behaves neutrally: contains matches nothing? No — BuzzKill
      // treats an empty filter clause as unconstrained so incomplete clauses
      // never silently swallow or fail unpredictably.
      return true;
    }

    final rawHaystack = _extract(title, body);
    final haystack = caseSensitive ? rawHaystack : rawHaystack.toLowerCase();

    bool phrasePresent(String term) {
      final needle = caseSensitive ? term : term.toLowerCase();
      final pattern = RegExp(
        r'(?<![\p{L}\p{N}_])' + RegExp.escape(needle) + r'(?![\p{L}\p{N}_])',
        unicode: true,
        caseSensitive: caseSensitive,
      );
      return pattern.hasMatch(rawHaystack);
    }

    return switch (operator) {
      TextMatchOperator.any => true,
      TextMatchOperator.contains => terms.any(
          (t) => haystack.contains(caseSensitive ? t : t.toLowerCase()),
        ),
      TextMatchOperator.notContains => terms.every(
          (t) => !haystack.contains(caseSensitive ? t : t.toLowerCase()),
        ),
      TextMatchOperator.exactPhrase => terms.any(phrasePresent),
      TextMatchOperator.exactMatch => terms.any((t) {
          final needle = caseSensitive ? t : t.toLowerCase();
          if (scope == TextMatchScope.both) {
            final tNorm = (caseSensitive ? title : title.toLowerCase()).trim();
            final bNorm = (caseSensitive ? body : body.toLowerCase()).trim();
            return tNorm == needle || bNorm == needle || haystack.trim() == needle;
          }
          return haystack.trim() == needle;
        }),
    };
  }

  Map<String, dynamic> toJson() => {
        'scope': scope.name,
        'operator': operator.name,
        'query': query,
        'caseSensitive': caseSensitive,
      };

  factory TextCondition.fromJson(Map<String, dynamic> json) => TextCondition(
        scope: TextMatchScope.fromName(json['scope']?.toString()),
        operator: TextMatchOperator.fromName(json['operator']?.toString()),
        query: json['query']?.toString() ?? '',
        caseSensitive: json['caseSensitive'] == true,
      );
}

/// Optional time-of-day and weekday window during which a rule is active.
class RuleSchedule {
  final bool enabled;

  /// Minutes since local midnight (`0..1439`).
  final int startMin;

  /// Minutes since local midnight (`0..1439`). May be `< startMin` for
  /// overnight windows (e.g. `22:00..07:00`).
  final int endMin;

  /// Active ISO weekdays (`1` = Monday .. `7` = Sunday).
  final List<int> weekdays;

  const RuleSchedule({
    this.enabled = false,
    this.startMin = 8 * 60,
    this.endMin = 22 * 60,
    this.weekdays = const [1, 2, 3, 4, 5, 6, 7],
  });

  RuleSchedule copyWith({
    bool? enabled,
    int? startMin,
    int? endMin,
    List<int>? weekdays,
  }) =>
      RuleSchedule(
        enabled: enabled ?? this.enabled,
        startMin: startMin ?? this.startMin,
        endMin: endMin ?? this.endMin,
        weekdays: weekdays ?? this.weekdays,
      );

  bool isActiveAt(DateTime now) {
    if (!enabled) return true;
    final days = weekdays.isEmpty ? const [1, 2, 3, 4, 5, 6, 7] : weekdays;
    final minute = now.hour * 60 + now.minute;
    if (startMin == endMin) {
      return days.contains(now.weekday);
    }
    if (startMin < endMin) {
      return days.contains(now.weekday) && minute >= startMin && minute < endMin;
    }
    // Overnight window (e.g. 22:00..07:00): after start belongs to today's
    // weekday; before end belongs to yesterday's weekday.
    if (minute >= startMin) {
      return days.contains(now.weekday);
    }
    if (minute < endMin) {
      final prevDay = now.weekday == 1 ? 7 : now.weekday - 1;
      return days.contains(prevDay);
    }
    return false;
  }

  String formatClock(int min) {
    final c = min.clamp(0, 1439);
    final h = (c ~/ 60).toString().padLeft(2, '0');
    final m = (c % 60).toString().padLeft(2, '0');
    return '$h:$m';
  }

  String get summary =>
      !enabled ? 'Sempre attiva' : '${formatClock(startMin)}–${formatClock(endMin)}';

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'startMin': startMin,
        'endMin': endMin,
        'weekdays': weekdays,
      };

  factory RuleSchedule.fromJson(Map<String, dynamic> json) => RuleSchedule(
        enabled: json['enabled'] == true,
        startMin: (json['startMin'] as num?)?.toInt() ?? 8 * 60,
        endMin: (json['endMin'] as num?)?.toInt() ?? 22 * 60,
        weekdays: (json['weekdays'] as List?)
                ?.whereType<num>()
                .map((e) => e.toInt())
                .where((d) => d >= 1 && d <= 7)
                .toList() ??
            const [1, 2, 3, 4, 5, 6, 7],
      );
}

/// A complete BuzzKill-style notification → strap vibration rule.
class NotificationRule {
  final String id;
  final bool enabled;
  final AppMatchMode appMode;
  final List<String> packages;
  final ConditionCombinator combinator;
  final List<TextCondition> conditions;
  final NativeVibrationType vibration;

  /// Number of repetitions when [loop] is false (`1..5`).
  final int repeatCount;

  /// If true, repeats [vibration] until stopped by band double-tap,
  /// notification removal, manual stop, or [loopMaxSec] safety cap.
  final bool loop;

  /// Per-rule cooldown in seconds (`0` = no extra cooldown beyond global floor).
  final int cooldownSec;

  /// If true, fires even during Poohw quiet hours.
  final bool ignoreQuietHours;

  /// If true, fires only when the phone screen is off.
  final bool onlyScreenOff;

  /// Optional active time/weekday window.
  final RuleSchedule schedule;

  const NotificationRule({
    required this.id,
    this.enabled = true,
    this.appMode = AppMatchMode.any,
    this.packages = const [],
    this.combinator = ConditionCombinator.and,
    this.conditions = const [TextCondition()],
    this.vibration = NativeVibrationType.normal,
    this.repeatCount = 1,
    this.loop = false,
    this.cooldownSec = 4,
    this.ignoreQuietHours = false,
    this.onlyScreenOff = false,
    this.schedule = const RuleSchedule(),
  });

  NotificationRule copyWith({
    String? id,
    bool? enabled,
    AppMatchMode? appMode,
    List<String>? packages,
    ConditionCombinator? combinator,
    List<TextCondition>? conditions,
    NativeVibrationType? vibration,
    int? repeatCount,
    bool? loop,
    int? cooldownSec,
    bool? ignoreQuietHours,
    bool? onlyScreenOff,
    RuleSchedule? schedule,
  }) =>
      NotificationRule(
        id: id ?? this.id,
        enabled: enabled ?? this.enabled,
        appMode: appMode ?? this.appMode,
        packages: packages ?? this.packages,
        combinator: combinator ?? this.combinator,
        conditions: conditions ?? this.conditions,
        vibration: vibration ?? this.vibration,
        repeatCount: (repeatCount ?? this.repeatCount).clamp(1, 5),
        loop: loop ?? this.loop,
        cooldownSec: (cooldownSec ?? this.cooldownSec).clamp(0, 3600),
        ignoreQuietHours: ignoreQuietHours ?? this.ignoreQuietHours,
        onlyScreenOff: onlyScreenOff ?? this.onlyScreenOff,
        schedule: schedule ?? this.schedule,
      );

  bool matchesApp(String packageName) {
    final pkg = packageName.trim();
    if (pkg.isEmpty) return false;
    return switch (appMode) {
      AppMatchMode.any => true,
      AppMatchMode.include => packages.contains(pkg),
      AppMatchMode.exclude => !packages.contains(pkg),
    };
  }

  bool matchesContent(String title, String body) {
    if (conditions.isEmpty) return true;
    return switch (combinator) {
      ConditionCombinator.and => conditions.every((c) => c.matches(title, body)),
      ConditionCombinator.or => conditions.any((c) => c.matches(title, body)),
    };
  }

  String get actionSummary =>
      loop ? '${vibration.label} · Loop' : '${vibration.label} · $repeatCount×';

  /// Human-readable BuzzKill sentence for rule list cards.
  String describeSentence(String Function(String pkg) labelOf) {
    final appPart = switch (appMode) {
      AppMatchMode.any => 'qualsiasi app',
      AppMatchMode.include => packages.isEmpty
          ? 'nessuna app'
          : packages.length == 1
              ? labelOf(packages.first)
              : '${labelOf(packages.first)} +${packages.length - 1}',
      AppMatchMode.exclude => packages.isEmpty
          ? 'qualsiasi app'
          : 'tutte tranne ${packages.map(labelOf).take(2).join(', ')}${packages.length > 2 ? ' +${packages.length - 2}' : ''}',
    };

    final activeConds = [
      for (final c in conditions)
        if (c.operator != TextMatchOperator.any && c.query.trim().isNotEmpty) c,
    ];
    final condPart = activeConds.isEmpty
        ? 'qualsiasi contenuto'
        : activeConds
            .map((c) => '${c.operator.label} "${c.query.trim()}"')
            .join(' ${combinator.label.toLowerCase()} ');

    return 'Da $appPart · $condPart → $actionSummary';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'enabled': enabled,
        'appMode': appMode.name,
        'packages': packages,
        'combinator': combinator.name,
        'conditions': [for (final c in conditions) c.toJson()],
        'vibration': vibration.name,
        'repeatCount': repeatCount,
        'loop': loop,
        'cooldownSec': cooldownSec,
        'ignoreQuietHours': ignoreQuietHours,
        'onlyScreenOff': onlyScreenOff,
        'schedule': schedule.toJson(),
      };

  factory NotificationRule.fromJson(Map<String, dynamic> json) {
    final rawConds = json['conditions'];
    final conds = <TextCondition>[
      if (rawConds is List)
        for (final c in rawConds.whereType<Map>())
          TextCondition.fromJson(c.cast<String, dynamic>()),
    ];
    return NotificationRule(
      id: json['id']?.toString() ??
          'rule_${DateTime.now().microsecondsSinceEpoch}',
      enabled: json['enabled'] != false,
      appMode: AppMatchMode.fromName(json['appMode']?.toString()),
      packages: (json['packages'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const [],
      combinator: ConditionCombinator.fromName(json['combinator']?.toString()),
      conditions: conds.isEmpty ? const [TextCondition()] : conds,
      vibration: NativeVibrationType.fromName(json['vibration']?.toString()),
      repeatCount: ((json['repeatCount'] as num?)?.toInt() ?? 1).clamp(1, 5),
      loop: json['loop'] == true,
      cooldownSec: ((json['cooldownSec'] as num?)?.toInt() ?? 4).clamp(0, 3600),
      ignoreQuietHours: json['ignoreQuietHours'] == true,
      onlyScreenOff: json['onlyScreenOff'] == true,
      schedule: json['schedule'] is Map
          ? RuleSchedule.fromJson(
              (json['schedule'] as Map).cast<String, dynamic>(),
            )
          : const RuleSchedule(),
    );
  }
}

/// Incoming notification payload evaluated locally in RAM.
class IncomingNotification {
  final String packageName;
  final String title;
  final String body;
  final DateTime receivedAt;

  const IncomingNotification({
    required this.packageName,
    required this.title,
    required this.body,
    required this.receivedAt,
  });
}

/// In-memory-only notification history entry (never uploaded or persisted to
/// disk) powering the BuzzKill-style History tab & 1-tap rule creation.
class NotificationHistoryEntry {
  final String id;
  final String packageName;
  final String title;
  final String body;
  final DateTime receivedAt;
  final String? matchedRuleId;
  final String? matchedActionSummary;
  final Uint8List? iconBytes;

  const NotificationHistoryEntry({
    required this.id,
    required this.packageName,
    required this.title,
    required this.body,
    required this.receivedAt,
    this.matchedRuleId,
    this.matchedActionSummary,
    this.iconBytes,
  });
}

/// Evaluates [rules] in priority order and returns the first enabled rule that
/// satisfies app, content, schedule, quiet-hours, screen-state, and cooldown
/// constraints — or null when no rule should fire.
NotificationRule? evaluateNotificationRules({
  required List<NotificationRule> rules,
  required IncomingNotification notification,
  required bool isQuietHours,
  required bool isScreenOn,
  Map<String, int> lastRuleFireMs = const {},
}) {
  final nowMs = notification.receivedAt.millisecondsSinceEpoch;
  for (final rule in rules) {
    if (!rule.enabled) continue;
    if (!rule.matchesApp(notification.packageName)) continue;
    if (!rule.matchesContent(notification.title, notification.body)) continue;
    if (!rule.schedule.isActiveAt(notification.receivedAt)) continue;
    if (isQuietHours && !rule.ignoreQuietHours) continue;
    if (rule.onlyScreenOff && isScreenOn) continue;
    if (rule.cooldownSec > 0) {
      final lastMs = lastRuleFireMs[rule.id] ?? 0;
      if (lastMs > 0 && nowMs - lastMs < rule.cooldownSec * 1000) continue;
    }
    return rule;
  }
  return null;
}
