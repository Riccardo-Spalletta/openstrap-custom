import 'package:flutter_test/flutter_test.dart';
import 'package:notification_listener_service/notification_event.dart';
import 'package:openstrap_edge/models/notification_rule.dart';
import 'package:openstrap_edge/models/vibration_log.dart';
import 'package:openstrap_edge/notify/notification_relay.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VibrationLogStore', () {
    test('records newest first and truncates at maxEntries (200)', () async {
      SharedPreferences.setMockInitialValues(const {});
      var tick = 1000;
      final store = VibrationLogStore(
        now: () => DateTime.fromMillisecondsSinceEpoch(tick++),
      );

      for (var i = 0; i < VibrationLogStore.maxEntries + 25; i++) {
        store.record(
          source: VibrationSource.workout,
          title: 'Event $i',
          detail: 'Detail $i',
          patternLabel: i.isEven ? 'Normale' : null,
        );
      }

      expect(store.entries.length, VibrationLogStore.maxEntries);
      expect(store.entries.first.title, 'Event ${VibrationLogStore.maxEntries + 24}');
      expect(store.entries.last.title, 'Event 25');
      expect(
        store.entries.first.timestampMs,
        greaterThan(store.entries.last.timestampMs),
      );
    });

    test('persists and reloads round-trip via SharedPreferences', () async {
      SharedPreferences.setMockInitialValues(const {});
      final store = VibrationLogStore(
        now: () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );

      store.record(
        source: VibrationSource.alarm,
        title: 'Sveglia',
        detail: 'Scattata sul cinturino',
        patternLabel: 'Sveglia',
        delivered: true,
      );
      store.record(
        source: VibrationSource.smartWake,
        title: 'Sveglia smart',
        detail: 'Sonno leggero nella finestra',
        delivered: false,
      );

      // Allow the unawaited SharedPreferences write to flush.
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final reloaded = VibrationLogStore();
      await reloaded.load();

      expect(reloaded.entries, hasLength(2));
      expect(reloaded.entries[0].source, VibrationSource.smartWake);
      expect(reloaded.entries[0].title, 'Sveglia smart');
      expect(reloaded.entries[0].delivered, isFalse);
      expect(reloaded.entries[0].patternLabel, isNull);

      expect(reloaded.entries[1].source, VibrationSource.alarm);
      expect(reloaded.entries[1].title, 'Sveglia');
      expect(reloaded.entries[1].detail, 'Scattata sul cinturino');
      expect(reloaded.entries[1].patternLabel, 'Sveglia');
      expect(reloaded.entries[1].delivered, isTrue);
      expect(reloaded.entries[1].timestampMs, 1700000000000);
    });

    test('tolerates corrupt JSON and unknown source without throwing', () async {
      SharedPreferences.setMockInitialValues({
        VibrationLogStore.prefsKey: '{not valid json[[',
      });
      final corruptStore = VibrationLogStore();
      await corruptStore.load();
      expect(corruptStore.entries, isEmpty);

      final fallback = VibrationLogEntry.fromJson({
        'id': 'x1',
        'timestampMs': 123456,
        'source': 'future_unknown_source',
        'title': 'Titolo',
        'detail': 'Dettaglio',
      });
      expect(fallback.source, VibrationSource.other);
      expect(fallback.delivered, isTrue);
    });

    test('clear empties entries and removes persisted key', () async {
      SharedPreferences.setMockInitialValues(const {});
      final store = VibrationLogStore();
      store.record(source: VibrationSource.water, title: 'Acqua');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(store.entries, hasLength(1));

      await store.clear();
      expect(store.entries, isEmpty);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(VibrationLogStore.prefsKey), isFalse);

      final reloaded = VibrationLogStore();
      await reloaded.load();
      expect(reloaded.entries, isEmpty);
    });
  });

  group('NotificationRelay vibration log callback', () {
    ServiceNotificationEvent makeEvent({
      required String pkg,
      required String title,
      required String body,
    }) =>
        ServiceNotificationEvent(
          id: 1,
          title: title,
          canReply: false,
          haveExtraPicture: false,
          hasRemoved: false,
          packageName: pkg,
          content: body,
          onGoing: false,
          timestamp: 0,
          appIcon: null,
          extrasPicture: null,
          largeIcon: null,
        );

    test(
      'fires onVibrationTriggered once for repeatCount: 3 and omits secret body',
      () async {
        SharedPreferences.setMockInitialValues(const {});
        final logged = <({
          String title,
          String detail,
          String? patternLabel,
          bool isTest,
        })>[];
        var pulses = 0;

        final relay = NotificationRelay(
          buzz: () async {},
          buzzPattern: (_) async {
            pulses++;
            return true;
          },
          isConnected: () => true,
          quietNow: () async => false,
          isScreenOn: () async => false,
          onVibrationTriggered: ({
            required String title,
            required String detail,
            String? patternLabel,
            required bool isTest,
          }) {
            logged.add((
              title: title,
              detail: detail,
              patternLabel: patternLabel,
              isTest: isTest,
            ));
          },
        );

        await relay.addRule(const NotificationRule(
          id: 'wa_3x',
          appMode: AppMatchMode.include,
          packages: ['com.whatsapp'],
          conditions: [
            TextCondition(
              operator: TextMatchOperator.contains,
              query: 'urgente',
            ),
          ],
          vibration: NativeVibrationType.fast,
          repeatCount: 3,
          cooldownSec: 0,
        ));

        const secretBody = 'Codice segreto OTP 987654 urgente!';
        relay.debugOnNotification(makeEvent(
          pkg: 'com.whatsapp',
          title: 'Contatto Privato',
          body: secretBody,
        ));

        // Wait for rule evaluation + all 3 repeat pulses (waveform 950 + 450 ms each).
        await Future<void>.delayed(const Duration(milliseconds: 3500));

        expect(pulses, 3);
        expect(logged, hasLength(1));
        expect(logged.first.isTest, isFalse);
        expect(logged.first.patternLabel, 'Veloce · 3×');
        expect(logged.first.title, isNot(contains(secretBody)));
        expect(logged.first.detail, isNot(contains(secretBody)));
        expect(logged.first.title, isNot(contains('987654')));
        expect(logged.first.detail, isNot(contains('987654')));
        expect(logged.first.title, isNot(contains('Contatto Privato')));
        expect(logged.first.detail, isNot(contains('Contatto Privato')));
      },
    );

    test('testNativePattern and testRule log once with isTest: true', () async {
      SharedPreferences.setMockInitialValues(const {});
      final logged = <({
        String title,
        String detail,
        String? patternLabel,
        bool isTest,
      })>[];

      final relay = NotificationRelay(
        buzz: () async {},
        buzzPattern: (_) async => true,
        isConnected: () => true,
        onVibrationTriggered: ({
          required String title,
          required String detail,
          String? patternLabel,
          required bool isTest,
        }) {
          logged.add((
            title: title,
            detail: detail,
            patternLabel: patternLabel,
            isTest: isTest,
          ));
        },
      );

      final nativeOk = await relay.testNativePattern(NativeVibrationType.alarm);
      expect(nativeOk, isTrue);

      const rule = NotificationRule(
        id: 'test_r',
        appMode: AppMatchMode.any,
        vibration: NativeVibrationType.fast,
        repeatCount: 1,
      );
      final ruleOk = await relay.testRule(rule);
      expect(ruleOk, isTrue);

      expect(logged, hasLength(2));
      expect(logged[0].isTest, isTrue);
      expect(logged[0].title, 'Test vibrazione');
      expect(logged[0].patternLabel, NativeVibrationType.alarm.label);

      expect(logged[1].isTest, isTrue);
      expect(logged[1].title, 'Test regola');
      expect(logged[1].patternLabel, rule.actionSummary);
    });
  });
}
