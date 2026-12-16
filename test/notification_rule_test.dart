import 'package:flutter_test/flutter_test.dart';
import 'package:notification_listener_service/notification_event.dart';
import 'package:openstrap_edge/models/notification_rule.dart';
import 'package:openstrap_edge/notify/notification_relay.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('TextCondition', () {
    test('contains and notContains support comma-separated terms case-insensitively', () {
      const contains = TextCondition(
        scope: TextMatchScope.both,
        operator: TextMatchOperator.contains,
        query: 'mamma, urgente',
      );
      expect(contains.matches('Mamma', 'Chiamami'), isTrue);
      expect(contains.matches('Luca', 'È URGENTE rispondi'), isTrue);
      expect(contains.matches('Luca', 'Ciao come va'), isFalse);

      const exclude = TextCondition(
        scope: TextMatchScope.both,
        operator: TextMatchOperator.notContains,
        query: 'gruppo, promo',
      );
      expect(exclude.matches('Gruppo Calcetto', 'Stasera alle 20'), isFalse);
      expect(exclude.matches('Marco', 'Offerta promo!'), isFalse);
      expect(exclude.matches('Marco', 'Ci vediamo alle 20'), isTrue);
    });

    test('exactPhrase respects word boundaries and scope separates title vs body', () {
      const phrase = TextCondition(
        scope: TextMatchScope.body,
        operator: TextMatchOperator.exactPhrase,
        query: 'casa',
      );
      expect(phrase.matches('Casa', 'Sono arrivato'), isFalse); // scope=body
      expect(phrase.matches('Luca', 'Sono a casa ora'), isTrue);
      expect(phrase.matches('Luca', 'Compro un casale'), isFalse);

      const exact = TextCondition(
        scope: TextMatchScope.title,
        operator: TextMatchOperator.exactMatch,
        query: 'Mamma',
        caseSensitive: true,
      );
      expect(exact.matches('Mamma', 'Ciao'), isTrue);
      expect(exact.matches('mamma', 'Ciao'), isFalse);
      expect(exact.matches('Mamma mia', 'Ciao'), isFalse);
    });
  });

  group('RuleSchedule', () {
    test('handles both daytime and overnight schedules with weekday filtering', () {
      const daytime = RuleSchedule(
        enabled: true,
        startMin: 9 * 60,
        endMin: 18 * 60,
        weekdays: [1, 2, 3, 4, 5],
      );
      // 2026-12-16 is Wednesday (weekday 3)
      expect(daytime.isActiveAt(DateTime(2026, 12, 16, 12, 0)), isTrue);
      expect(daytime.isActiveAt(DateTime(2026, 12, 16, 20, 0)), isFalse);
      // 2026-12-19 is Saturday (weekday 6)
      expect(daytime.isActiveAt(DateTime(2026, 12, 19, 12, 0)), isFalse);

      const overnight = RuleSchedule(
        enabled: true,
        startMin: 22 * 60,
        endMin: 7 * 60,
        weekdays: [1, 2, 3, 4, 5],
      );
      expect(overnight.isActiveAt(DateTime(2026, 12, 16, 23, 30)), isTrue);
      expect(overnight.isActiveAt(DateTime(2026, 12, 17, 2, 0)), isTrue);
      expect(overnight.isActiveAt(DateTime(2026, 12, 16, 14, 0)), isFalse);
    });
  });

  group('evaluateNotificationRules', () {
    test('priority order lets specific rule above override generic rule below', () {
      const specific = NotificationRule(
        id: 'vip',
        appMode: AppMatchMode.include,
        packages: ['com.whatsapp'],
        conditions: [
          TextCondition(
            operator: TextMatchOperator.contains,
            query: 'Mamma',
          ),
        ],
        vibration: NativeVibrationType.alarm,
        loop: true,
        ignoreQuietHours: true,
      );
      const generic = NotificationRule(
        id: 'wa-all',
        appMode: AppMatchMode.include,
        packages: ['com.whatsapp'],
        conditions: [TextCondition(operator: TextMatchOperator.any)],
        vibration: NativeVibrationType.normal,
        repeatCount: 1,
      );

      final vipMsg = IncomingNotification(
        packageName: 'com.whatsapp',
        title: 'Mamma',
        body: 'Dove sei?',
        receivedAt: DateTime(2026, 12, 16, 2, 0),
      );
      // Even during quiet hours, VIP rule fires because ignoreQuietHours=true.
      final matchedVip = evaluateNotificationRules(
        rules: const [specific, generic],
        notification: vipMsg,
        isQuietHours: true,
        isScreenOn: false,
      );
      expect(matchedVip?.id, 'vip');
      expect(matchedVip?.loop, isTrue);

      final normalMsg = IncomingNotification(
        packageName: 'com.whatsapp',
        title: 'Marco',
        body: 'Ok',
        receivedAt: DateTime(2026, 12, 16, 15, 0),
      );
      final matchedNormal = evaluateNotificationRules(
        rules: const [specific, generic],
        notification: normalMsg,
        isQuietHours: false,
        isScreenOn: false,
      );
      expect(matchedNormal?.id, 'wa-all');
    });

    test('enforces AND/OR combinators, exclude apps, onlyScreenOff, and cooldown', () {
      const rule = NotificationRule(
        id: 'filtered',
        appMode: AppMatchMode.exclude,
        packages: ['com.spam.app'],
        combinator: ConditionCombinator.and,
        conditions: [
          TextCondition(operator: TextMatchOperator.contains, query: 'codice'),
          TextCondition(operator: TextMatchOperator.notContains, query: 'sconto'),
        ],
        vibration: NativeVibrationType.fast,
        repeatCount: 2,
        cooldownSec: 30,
        onlyScreenOff: true,
      );

      final t0 = DateTime(2026, 12, 16, 10, 0, 0);
      final valid = IncomingNotification(
        packageName: 'com.google.android.apps.messaging',
        title: 'Banca',
        body: 'Il tuo codice OTP è 123456',
        receivedAt: t0,
      );

      // Blocked when screen is on
      expect(
        evaluateNotificationRules(
          rules: const [rule],
          notification: valid,
          isQuietHours: false,
          isScreenOn: true,
        ),
        isNull,
      );

      // Fires when screen is off
      expect(
        evaluateNotificationRules(
          rules: const [rule],
          notification: valid,
          isQuietHours: false,
          isScreenOn: false,
        )?.id,
        'filtered',
      );

      // Blocked during 30s cooldown
      final withinCooldown = IncomingNotification(
        packageName: valid.packageName,
        title: valid.title,
        body: valid.body,
        receivedAt: t0.add(const Duration(seconds: 10)),
      );
      expect(
        evaluateNotificationRules(
          rules: const [rule],
          notification: withinCooldown,
          isQuietHours: false,
          isScreenOn: false,
          lastRuleFireMs: {'filtered': t0.millisecondsSinceEpoch},
        ),
        isNull,
      );

      // Excluded app never matches
      final fromSpam = IncomingNotification(
        packageName: 'com.spam.app',
        title: 'Promo',
        body: 'Il tuo codice',
        receivedAt: t0,
      );
      expect(
        evaluateNotificationRules(
          rules: const [rule],
          notification: fromSpam,
          isQuietHours: false,
          isScreenOn: false,
        ),
        isNull,
      );
    });

    test('JSON round-trip preserves all BuzzKill fields', () {
      const original = NotificationRule(
        id: 'r1',
        enabled: true,
        appMode: AppMatchMode.include,
        packages: ['com.whatsapp', 'org.telegram.messenger'],
        combinator: ConditionCombinator.or,
        conditions: [
          TextCondition(
            scope: TextMatchScope.title,
            operator: TextMatchOperator.contains,
            query: 'Mamma',
          ),
          TextCondition(
            scope: TextMatchScope.body,
            operator: TextMatchOperator.exactPhrase,
            query: 'urgente',
            caseSensitive: true,
          ),
        ],
        vibration: NativeVibrationType.alarm,
        repeatCount: 3,
        loop: true,
        cooldownSec: 60,
        ignoreQuietHours: true,
        onlyScreenOff: true,
        schedule: RuleSchedule(
          enabled: true,
          startMin: 21 * 60,
          endMin: 8 * 60,
          weekdays: [1, 2, 3, 4, 5],
        ),
      );

      final roundTripped = NotificationRule.fromJson(original.toJson());
      expect(roundTripped.id, original.id);
      expect(roundTripped.appMode, original.appMode);
      expect(roundTripped.packages, original.packages);
      expect(roundTripped.combinator, original.combinator);
      expect(roundTripped.conditions, hasLength(2));
      expect(roundTripped.conditions[1].caseSensitive, isTrue);
      expect(roundTripped.vibration, NativeVibrationType.alarm);
      expect(roundTripped.repeatCount, 3);
      expect(roundTripped.loop, isTrue);
      expect(roundTripped.cooldownSec, 60);
      expect(roundTripped.ignoreQuietHours, isTrue);
      expect(roundTripped.onlyScreenOff, isTrue);
      expect(roundTripped.schedule.enabled, isTrue);
      expect(roundTripped.schedule.startMin, 21 * 60);
      expect(roundTripped.schedule.endMin, 8 * 60);
    });
  });

  group('NotificationRelay BuzzKill integration', () {
    ServiceNotificationEvent makeEvent({
      required String pkg,
      String title = '',
      String body = '',
      bool removed = false,
    }) =>
        ServiceNotificationEvent(
          id: 1,
          title: title,
          canReply: false,
          haveExtraPicture: false,
          hasRemoved: removed,
          packageName: pkg,
          content: body,
          onGoing: false,
          timestamp: 0,
          appIcon: null,
          extrasPicture: null,
          largeIcon: null,
        );

    test('matches rule, fires exact native pattern, and records RAM history',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(const {});
      final firedPatterns = <int>[];
      final relay = NotificationRelay(
        buzz: () async {},
        buzzPattern: (p) async {
          firedPatterns.add(p);
          return true;
        },
        isConnected: () => true,
        quietNow: () async => false,
        isScreenOn: () async => false,
      );

      await relay.addRule(const NotificationRule(
        id: 'urgent_wa',
        appMode: AppMatchMode.include,
        packages: ['com.whatsapp'],
        conditions: [
          TextCondition(
            operator: TextMatchOperator.contains,
            query: 'urgente',
          ),
        ],
        vibration: NativeVibrationType.fast,
        repeatCount: 1,
      ));

      relay.debugOnNotification(makeEvent(
        pkg: 'com.whatsapp',
        title: 'Mamma',
        body: 'Chiamami subito, urgente!',
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(firedPatterns, [NativeVibrationType.fast.patternCode]);
      expect(relay.history, hasLength(1));
      expect(relay.history.first.matchedRuleId, 'urgent_wa');
      expect(relay.history.first.title, 'Mamma');
    });

    test('loop rule stops immediately on band double-tap or dismiss', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(const {});
      final firedPatterns = <int>[];
      final relay = NotificationRelay(
        buzz: () async {},
        buzzPattern: (p) async {
          firedPatterns.add(p);
          return true;
        },
        isConnected: () => true,
        quietNow: () async => false,
        isScreenOn: () async => false,
      );

      await relay.addRule(const NotificationRule(
        id: 'loop_alarm',
        appMode: AppMatchMode.include,
        packages: ['com.whatsapp'],
        conditions: [TextCondition(operator: TextMatchOperator.any)],
        vibration: NativeVibrationType.alarm,
        loop: true,
        cooldownSec: 0,
      ));

      relay.debugOnNotification(makeEvent(
        pkg: 'com.whatsapp',
        title: 'Allarme',
        body: 'Sveglia!',
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(relay.isLooping, isTrue);
      expect(relay.activeLoopRuleId, 'loop_alarm');
      expect(firedPatterns, [NativeVibrationType.alarm.patternCode]);

      // Dismissing the triggering notification stops the loop
      relay.debugOnNotification(makeEvent(pkg: 'com.whatsapp', removed: true));
      expect(relay.isLooping, isFalse);

      // Starting loop directly and stopping via band double-tap handler
      await relay.testRule(relay.rules.first);
      expect(relay.isLooping, isTrue);
      relay.stopActiveLoop();
      expect(relay.isLooping, isFalse);
    });

    test('moveRule changes priority order and deleteRule removes rule',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(const {});
      final relay = NotificationRelay(
        buzz: () async {},
        isConnected: () => false,
      );

      await relay.addRule(const NotificationRule(id: 'first'));
      await relay.addRule(const NotificationRule(id: 'second'));
      expect(relay.rules.map((r) => r.id).toList(), ['first', 'second']);

      await relay.moveRule(1, 0);
      expect(relay.rules.map((r) => r.id).toList(), ['second', 'first']);

      await relay.deleteRule('second');
      expect(relay.rules.map((r) => r.id).toList(), ['first']);
    });
  });
}
