import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/models/band_alarm.dart';
import 'package:openstrap_edge/state/alarm_schedule.dart';

void main() {
  group('BandAlarm scheduling', () {
    test('supports multiple alarms in the same day and picks earliest upcoming', () {
      // Monday 2026-08-24 at 06:30
      final now = DateTime(2026, 8, 24, 6, 30);
      final alarms = [
        const BandAlarm(id: 'a1', hour: 7, minute: 0, weekdays: [0, 1, 2, 3, 4]),
        const BandAlarm(id: 'a2', hour: 7, minute: 15, weekdays: [0, 1, 2, 3, 4]),
        const BandAlarm(id: 'a3', hour: 14, minute: 30, weekdays: [0]),
      ];

      final first = nextBandAlarmOccurrence(alarms, now);
      expect(first?.alarm.id, 'a1');
      expect(first?.at, DateTime(2026, 8, 24, 7, 0));

      // Right after 07:00 fires, 07:15 on the SAME day becomes next
      final second = nextBandAlarmOccurrence(
        alarms,
        DateTime(2026, 8, 24, 7, 0, 1),
      );
      expect(second?.alarm.id, 'a2');
      expect(second?.at, DateTime(2026, 8, 24, 7, 15));

      // Right after 07:15 fires, 14:30 on the SAME day becomes next
      final third = nextBandAlarmOccurrence(
        alarms,
        DateTime(2026, 8, 24, 7, 15, 1),
      );
      expect(third?.alarm.id, 'a3');
      expect(third?.at, DateTime(2026, 8, 24, 14, 30));
    });

    test('repeating alarm on specific weekdays skips non-selected days', () {
      // Monday 2026-08-24 at 08:00 — only Wed (2) & Fri (4) at 06:45
      final now = DateTime(2026, 8, 24, 8, 0);
      const alarm = BandAlarm(
        id: 'mwf',
        hour: 6,
        minute: 45,
        weekdays: [2, 4],
      );
      final next = alarm.nextOccurrence(now);
      expect(next, DateTime(2026, 8, 26, 6, 45)); // Wednesday
    });

    test('one-shot alarm resolves today if ahead, tomorrow if past, and auto-deletes after firing', () {
      // 2026-08-24 22:00
      final createdAt = DateTime(2026, 8, 24, 22, 0);
      final morningOneShot = const BandAlarm(
        id: 'once_am',
        hour: 7,
        minute: 30,
        weekdays: [],
        deleteAfterFire: true,
      ).withResolvedOneShot(createdAt);

      // Should target tomorrow 07:30
      final expectedTomorrow = DateTime(2026, 8, 25, 7, 30);
      expect(morningOneShot.oneShotEpoch,
          expectedTomorrow.millisecondsSinceEpoch ~/ 1000);
      expect(morningOneShot.nextOccurrence(createdAt), expectedTomorrow);

      // Evening one-shot created at 22:00 for 22:45 targets TODAY
      final eveningOneShot = const BandAlarm(
        id: 'once_pm',
        hour: 22,
        minute: 45,
        weekdays: [],
        deleteAfterFire: true,
      ).withResolvedOneShot(createdAt);
      expect(
        eveningOneShot.nextOccurrence(createdAt),
        DateTime(2026, 8, 24, 22, 45),
      );

      // Keep a repeating alarm too
      const repeating = BandAlarm(
        id: 'rep',
        hour: 8,
        minute: 0,
        weekdays: [0, 1, 2, 3, 4],
      );

      // At 22:45:01, eveningOneShot is spent → auto-deleted; morningOneShot & repeating stay
      final pruned = pruneSpentOneShotAlarms(
        [eveningOneShot, morningOneShot, repeating],
        DateTime(2026, 8, 24, 22, 45, 1),
      );
      expect(pruned.changed, isTrue);
      expect(pruned.alarms.map((a) => a.id).toList(), ['once_am', 'rep']);
    });

    test('one-shot alarm with deleteAfterFire=false disables instead of deleting', () {
      final createdAt = DateTime(2026, 8, 24, 7, 0);
      final oneShot = const BandAlarm(
        id: 'keep_once',
        hour: 7,
        minute: 30,
        weekdays: [],
        deleteAfterFire: false,
      ).withResolvedOneShot(createdAt);

      final pruned = pruneSpentOneShotAlarms(
        [oneShot],
        DateTime(2026, 8, 24, 7, 30, 1),
      );
      expect(pruned.changed, isTrue);
      expect(pruned.alarms, hasLength(1));
      expect(pruned.alarms.first.enabled, isFalse);
      expect(pruned.alarms.first.oneShotEpoch, isNull);
    });

    test('migrateFromWeeklySchedule groups matching weekdays into one repeating alarm', () {
      final legacy = [
        for (var w = 0; w < 5; w++)
          AlarmScheduleEntry(
            weekday: w,
            hour: 7,
            minute: 0,
            enabled: true,
            smartWindowMinutes: 30,
          ),
        const AlarmScheduleEntry(
          weekday: 5,
          hour: 9,
          minute: 30,
          enabled: true,
        ),
        const AlarmScheduleEntry(
          weekday: 6,
          hour: 7,
          minute: 0,
          enabled: false,
        ),
      ];
      final migrated = migrateFromWeeklySchedule(legacy);
      expect(migrated, hasLength(2));
      expect(migrated[0].hour, 7);
      expect(migrated[0].weekdays, [0, 1, 2, 3, 4]);
      expect(migrated[0].smartWindowMinutes, 30);
      expect(migrated[1].hour, 9);
      expect(migrated[1].minute, 30);
      expect(migrated[1].weekdays, [5]);
    });

    test('JSON round-trip preserves all BandAlarm fields', () {
      const orig = BandAlarm(
        id: 'gym',
        hour: 6,
        minute: 15,
        label: 'Palestra',
        enabled: true,
        weekdays: [0, 2, 4],
        deleteAfterFire: false,
        smartWindowMinutes: 15,
      );
      final parsed = decodeBandAlarms(encodeBandAlarms([orig]));
      expect(parsed, [orig]);
    });
  });
}
