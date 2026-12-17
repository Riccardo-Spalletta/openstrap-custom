// Pure, immutable phone-clock-style multi-alarm model & occurrence scheduler.
//
// Supports:
//  • Repeating alarms on any subset of weekdays (0=Mon..6=Sun)
//  • Multiple alarms on the same day (e.g. 07:00, 07:15, 14:30)
//  • One-shot alarms (weekdays empty) that fire once and auto-delete (or auto-disable)
//  • Optional label & per-alarm Smart Wake Window (0 / 15 / 30 / 45 min)
//
// Persisted in SharedPreferences as JSON (`band_alarms_v1`) so the SQLite
// schema and `kAlgoVersion` remain completely untouched.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../state/alarm_schedule.dart';

const String kBandAlarmsPrefsKey = 'band_alarms_v1';

/// Seconds after the target alarm minute at which the strap's autonomous
/// fallback alarm is armed when a custom phone-driven vibration is selected.
const int kCustomAlarmFallbackOffsetSec = 45;

/// Per-alarm haptic pattern played when the alarm fires.
enum AlarmVibrationType {
  strapDefault('Predefinita band', 'Autonoma ~24s · anche offline', null),
  normal('Normale', 'Impulso singolo', 0),
  fast('Veloce', 'Doppio rapido', 2),
  alarm('Lunga', 'Vibrazione sveglia', 1);

  const AlarmVibrationType(this.label, this.subtitle, this.patternCode);

  final String label;
  final String subtitle;
  final int? patternCode;

  bool get isCustom => this != strapDefault;

  static AlarmVibrationType fromName(String? raw) =>
      AlarmVibrationType.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => AlarmVibrationType.strapDefault,
      );
}

/// Exact instant armed on the strap's RTC for [alarm] at [occurrence].
/// Custom vibration alarms arm +45s later as a hardware safety fallback in case
/// the phone is disconnected at wake time.
DateTime strapArmInstantFor(BandAlarm alarm, DateTime occurrence) =>
    alarm.vibration.isCustom
        ? occurrence.add(const Duration(seconds: kCustomAlarmFallbackOffsetSec))
        : occurrence;

class BandAlarm {
  final String id;
  final int hour;
  final int minute;
  final String label;
  final bool enabled;

  /// Active weekdays (`0` = Monday .. `6` = Sunday).
  /// Empty means a one-shot alarm.
  final List<int> weekdays;

  /// When [isOneShot] is true: if true, the alarm is removed from the list once
  /// it fires (or passes); if false, it is simply toggled off.
  final bool deleteAfterFire;

  /// Exact target unix timestamp (seconds) for an active one-shot alarm.
  /// Stored when the alarm is created or switched on so a spent one-shot alarm
  /// can never silently roll over to the next day after firing or while offline.
  final int? oneShotEpoch;

  /// Smart Wake Window in minutes (`0` = off, or `15` / `30` / `45`).
  final int smartWindowMinutes;

  /// Selected vibration style when this alarm fires.
  final AlarmVibrationType vibration;

  /// Number of pulses (`1..5`) when [vibration] is custom and [vibrationLoop]
  /// is false.
  final int vibrationRepeatCount;

  /// Whether a custom [vibration] repeats in a continuous loop until stopped.
  final bool vibrationLoop;

  const BandAlarm({
    required this.id,
    required this.hour,
    required this.minute,
    this.label = '',
    this.enabled = true,
    this.weekdays = const [],
    this.deleteAfterFire = true,
    this.oneShotEpoch,
    this.smartWindowMinutes = 0,
    this.vibration = AlarmVibrationType.strapDefault,
    this.vibrationRepeatCount = 3,
    this.vibrationLoop = true,
  });

  bool get isOneShot => weekdays.isEmpty;

  String get vibrationSummary {
    if (!vibration.isCustom) return 'Predefinita band';
    if (vibrationLoop) return '${vibration.label} · Loop';
    if (vibrationRepeatCount == 1) return vibration.label;
    return '${vibration.label} · $vibrationRepeatCount×';
  }

  BandAlarm copyWith({
    String? id,
    int? hour,
    int? minute,
    String? label,
    bool? enabled,
    List<int>? weekdays,
    bool? deleteAfterFire,
    int? oneShotEpoch,
    bool clearOneShotEpoch = false,
    int? smartWindowMinutes,
    AlarmVibrationType? vibration,
    int? vibrationRepeatCount,
    bool? vibrationLoop,
  }) =>
      BandAlarm(
        id: id ?? this.id,
        hour: (hour ?? this.hour).clamp(0, 23),
        minute: (minute ?? this.minute).clamp(0, 59),
        label: label ?? this.label,
        enabled: enabled ?? this.enabled,
        weekdays: _normalizeWeekdays(weekdays ?? this.weekdays),
        deleteAfterFire: deleteAfterFire ?? this.deleteAfterFire,
        oneShotEpoch:
            clearOneShotEpoch ? null : (oneShotEpoch ?? this.oneShotEpoch),
        smartWindowMinutes:
            (smartWindowMinutes ?? this.smartWindowMinutes).clamp(0, 60),
        vibration: vibration ?? this.vibration,
        vibrationRepeatCount:
            (vibrationRepeatCount ?? this.vibrationRepeatCount).clamp(1, 5),
        vibrationLoop: vibrationLoop ?? this.vibrationLoop,
      );

  static List<int> _normalizeWeekdays(List<int> raw) {
    final s = {for (final d in raw) if (d >= 0 && d <= 6) d}.toList()..sort();
    return List.unmodifiable(s);
  }

  /// Compute the next calendar instant for [hour]:[minute] strictly after [now].
  static DateTime nextOneShotInstant(int hour, int minute, DateTime now) {
    var candidate = DateTime(now.year, now.month, now.day, hour, minute);
    if (!candidate.isAfter(now)) {
      candidate = DateTime(now.year, now.month, now.day + 1, hour, minute);
    }
    return candidate;
  }

  /// Return a copy whose [oneShotEpoch] is armed strictly after [now] when
  /// this is an enabled one-shot alarm (or cleared when repeating / disabled).
  BandAlarm withResolvedOneShot(DateTime now) {
    if (!isOneShot || !enabled) {
      return copyWith(clearOneShotEpoch: true);
    }
    final next = nextOneShotInstant(hour, minute, now);
    return copyWith(oneShotEpoch: next.millisecondsSinceEpoch ~/ 1000);
  }

  /// Next occurrence strictly after [now], or null if disabled / already spent.
  DateTime? nextOccurrence(DateTime now) {
    if (!enabled) return null;
    if (isOneShot) {
      if (oneShotEpoch != null) {
        final target =
            DateTime.fromMillisecondsSinceEpoch(oneShotEpoch! * 1000);
        return target.isAfter(now) ? target : null;
      }
      return nextOneShotInstant(hour, minute, now);
    }

    DateTime? best;
    for (final w in weekdays) {
      final entryDow = w + 1; // DateTime.monday (1) .. sunday (7)
      var daysAhead = (entryDow - now.weekday) % 7;
      if (daysAhead < 0) daysAhead += 7;
      var candidate =
          DateTime(now.year, now.month, now.day + daysAhead, hour, minute);
      if (!candidate.isAfter(now)) {
        candidate = DateTime(
            now.year, now.month, now.day + daysAhead + 7, hour, minute);
      }
      if (best == null || candidate.isBefore(best)) best = candidate;
    }
    return best;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'hour': hour,
        'minute': minute,
        'label': label,
        'enabled': enabled,
        'weekdays': weekdays,
        'deleteAfterFire': deleteAfterFire,
        'oneShotEpoch': oneShotEpoch,
        'smartWindowMinutes': smartWindowMinutes,
        'vibration': vibration.name,
        'vibrationRepeatCount': vibrationRepeatCount,
        'vibrationLoop': vibrationLoop,
      };

  factory BandAlarm.fromJson(Map<String, dynamic> json) {
    final rawDays = (json['weekdays'] as List?)
            ?.whereType<num>()
            .map((e) => e.toInt())
            .toList() ??
        const <int>[];
    return BandAlarm(
      id: json['id']?.toString() ??
          'alarm_${DateTime.now().microsecondsSinceEpoch}',
      hour: ((json['hour'] as num?)?.toInt() ?? 7).clamp(0, 23),
      minute: ((json['minute'] as num?)?.toInt() ?? 0).clamp(0, 59),
      label: json['label']?.toString() ?? '',
      enabled: json['enabled'] != false,
      weekdays: _normalizeWeekdays(rawDays),
      deleteAfterFire: json['deleteAfterFire'] != false,
      oneShotEpoch: (json['oneShotEpoch'] as num?)?.toInt(),
      smartWindowMinutes:
          ((json['smartWindowMinutes'] as num?)?.toInt() ?? 0).clamp(0, 60),
      vibration: AlarmVibrationType.fromName(json['vibration']?.toString()),
      vibrationRepeatCount:
          ((json['vibrationRepeatCount'] as num?)?.toInt() ?? 3).clamp(1, 5),
      vibrationLoop: json['vibrationLoop'] != false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BandAlarm &&
      other.id == id &&
      other.hour == hour &&
      other.minute == minute &&
      other.label == label &&
      other.enabled == enabled &&
      other.deleteAfterFire == deleteAfterFire &&
      other.oneShotEpoch == oneShotEpoch &&
      other.smartWindowMinutes == smartWindowMinutes &&
      other.vibration == vibration &&
      other.vibrationRepeatCount == vibrationRepeatCount &&
      other.vibrationLoop == vibrationLoop &&
      _listEq(other.weekdays, weekdays);

  static bool _listEq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        id,
        hour,
        minute,
        label,
        enabled,
        Object.hashAll(weekdays),
        deleteAfterFire,
        oneShotEpoch,
        smartWindowMinutes,
        vibration,
        vibrationRepeatCount,
        vibrationLoop,
      );
}

/// Earliest upcoming occurrence across all enabled [alarms] strictly after [now].
/// Supports multiple alarms on the same day, repeating alarms, and one-shots.
({DateTime at, BandAlarm alarm})? nextBandAlarmOccurrence(
  List<BandAlarm> alarms,
  DateTime now,
) {
  DateTime? bestAt;
  BandAlarm? bestAlarm;
  for (final alarm in alarms) {
    final candidate = alarm.nextOccurrence(now);
    if (candidate == null) continue;
    if (bestAt == null || candidate.isBefore(bestAt)) {
      bestAt = candidate;
      bestAlarm = alarm;
    }
  }
  if (bestAt == null || bestAlarm == null) return null;
  return (at: bestAt, alarm: bestAlarm);
}

/// Remove (if [BandAlarm.deleteAfterFire]) or disable any active one-shot alarm
/// whose [BandAlarm.oneShotEpoch] is at or before [referenceNow].
({List<BandAlarm> alarms, bool changed}) pruneSpentOneShotAlarms(
  List<BandAlarm> alarms,
  DateTime referenceNow,
) {
  final nowSec = referenceNow.millisecondsSinceEpoch ~/ 1000;
  var changed = false;
  final out = <BandAlarm>[];
  for (final a in alarms) {
    if (a.isOneShot && a.enabled && a.oneShotEpoch != null) {
      final spentEpoch = a.vibration.isCustom
          ? a.oneShotEpoch! + kCustomAlarmFallbackOffsetSec
          : a.oneShotEpoch!;
      if (spentEpoch <= nowSec) {
        changed = true;
        if (a.deleteAfterFire) {
          continue; // auto-delete spent one-shot alarm
        }
        out.add(a.copyWith(enabled: false, clearOneShotEpoch: true));
        continue;
      }
    }
    out.add(a);
  }
  return (alarms: List.unmodifiable(out), changed: changed);
}

/// Find the Smart Wake-enabled [BandAlarm] that owns [epoch] on the strap.
BandAlarm? armedSmartWakeBandAlarm({
  required int? epoch,
  required List<BandAlarm> alarms,
}) {
  if (epoch == null) return null;
  final windowEnd = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
  final weekday0 = windowEnd.weekday - 1;
  BandAlarm? best;
  for (final a in alarms) {
    if (!a.enabled || a.smartWindowMinutes <= 0) continue;
    final matchesOneShot = a.isOneShot &&
        a.oneShotEpoch != null &&
        (epoch == a.oneShotEpoch ||
            epoch == a.oneShotEpoch! + kCustomAlarmFallbackOffsetSec);
    final matchesRepeating = !a.isOneShot &&
        a.weekdays.contains(weekday0) &&
        a.hour == windowEnd.hour &&
        a.minute == windowEnd.minute;
    if (matchesOneShot || matchesRepeating) {
      if (best == null || a.smartWindowMinutes > best.smartWindowMinutes) {
        best = a;
      }
    }
  }
  return best;
}

/// Find the Smart Wake Window of whichever [BandAlarm] owns the currently
/// armed [epoch] on the strap.
({DateTime windowEnd, int minutes})? armedBandAlarmSmartWakeWindow({
  required int? epoch,
  required List<BandAlarm> alarms,
}) {
  final match = armedSmartWakeBandAlarm(epoch: epoch, alarms: alarms);
  if (match == null) return null;
  final windowEnd = DateTime.fromMillisecondsSinceEpoch(epoch! * 1000);
  return (windowEnd: windowEnd, minutes: match.smartWindowMinutes);
}

/// Whether the user's alarm list expects a wake alarm during tonight's window.
bool bandAlarmsExpectAlarmTonight(List<BandAlarm> alarms, DateTime now) {
  final noon = DateTime(now.year, now.month, now.day, 12);
  final from = now.isBefore(noon) ? noon : now;
  final next = nextBandAlarmOccurrence(alarms, from);
  if (next == null) return false;
  return alarmArmsTonight(next.at.millisecondsSinceEpoch ~/ 1000, now);
}

/// Sort alarms naturally by time of day (earliest first), then label/id.
List<BandAlarm> sortBandAlarms(List<BandAlarm> alarms) {
  final copy = [...alarms];
  copy.sort((a, b) {
    final t = (a.hour * 60 + a.minute).compareTo(b.hour * 60 + b.minute);
    if (t != 0) return t;
    final l = a.label.toLowerCase().compareTo(b.label.toLowerCase());
    if (l != 0) return l;
    return a.id.compareTo(b.id);
  });
  return List.unmodifiable(copy);
}

/// One-time migration from the legacy 7-weekday `alarm_schedule` table into
/// grouped [BandAlarm] objects (merging weekdays that shared the same time &
/// smart window into one clean repeating alarm).
List<BandAlarm> migrateFromWeeklySchedule(List<AlarmScheduleEntry> schedule) {
  final grouped = <(int, int, int), List<int>>{};
  for (final e in schedule) {
    if (!e.enabled) continue;
    final key = (e.hour, e.minute, e.smartWindowMinutes);
    grouped.putIfAbsent(key, () => <int>[]).add(e.weekday);
  }
  final out = <BandAlarm>[];
  var idx = 0;
  for (final entry in grouped.entries) {
    final (hour, minute, smart) = entry.key;
    final days = [...entry.value]..sort();
    out.add(BandAlarm(
      id: 'migrated_${idx++}_${hour}_$minute',
      hour: hour,
      minute: minute,
      enabled: true,
      weekdays: days,
      deleteAfterFire: false,
      smartWindowMinutes: smart,
    ));
  }
  return sortBandAlarms(out);
}

String encodeBandAlarms(List<BandAlarm> alarms) =>
    jsonEncode(alarms.map((a) => a.toJson()).toList(growable: false));

List<BandAlarm> decodeBandAlarms(String raw) {
  if (raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return sortBandAlarms([
        for (final m in decoded.whereType<Map>())
          BandAlarm.fromJson(m.cast<String, dynamic>()),
      ]);
    }
  } catch (_) {}
  return const [];
}

/// Load [BandAlarm]s from SharedPreferences, migrating once from [legacySchedule]
/// when `band_alarms_v1` has not been created yet.
Future<List<BandAlarm>> loadBandAlarms(
  SharedPreferences prefs, {
  List<AlarmScheduleEntry>? legacySchedule,
}) async {
  final raw = prefs.getString(kBandAlarmsPrefsKey);
  if (raw != null) {
    return decodeBandAlarms(raw);
  }
  if (legacySchedule != null) {
    final migrated = migrateFromWeeklySchedule(legacySchedule);
    await saveBandAlarms(prefs, migrated);
    return migrated;
  }
  return const [];
}

Future<void> saveBandAlarms(
  SharedPreferences prefs,
  List<BandAlarm> alarms,
) async {
  await prefs.setString(kBandAlarmsPrefsKey, encodeBandAlarms(sortBandAlarms(alarms)));
}
