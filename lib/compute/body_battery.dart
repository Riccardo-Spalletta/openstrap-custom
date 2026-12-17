// Pure, deterministic Body Battery / BioCharge estimator (5..100).
//
// Derived strictly on read from metrics HomeData already holds — no SQLite
// schema changes, no stored rows, and no `kAlgoVersion` bump. Absence stays
// honest: when neither Recovery (readiness) nor Sleep is present for the day,
// [computeBodyBattery] returns an empty reading rather than fabricating a
// number.

import 'dart:math' as math;

/// Where the morning starting charge came from.
enum BodyBatteryBasis {
  /// Anchored on the day's Recovery (readiness 0..100) score.
  recovery,

  /// Readiness was absent; starting charge was estimated from sleep duration
  /// relative to sleep need and must be badged as partial/estimated.
  sleepEstimate,

  /// Neither readiness nor sleep duration is available for this day.
  absent,
}

/// Colour / status bucket for a present Body Battery score.
enum BodyBatteryZone {
  /// 65..100 — high charge (green).
  high,

  /// 30..64 — moderate / declining charge (amber).
  medium,

  /// 5..29 — low reserve (crimson).
  low,
}

/// Immutable Body Battery computation result + transparent breakdown.
class BodyBatteryReading {
  /// Clamped 5..100 score, or null when [basis] is [BodyBatteryBasis.absent].
  final int? score;

  final BodyBatteryBasis basis;
  final BodyBatteryZone? zone;

  /// Starting morning charge at wake (20..100), or null when absent.
  final int? morningCharge;

  /// Points consumed by accumulated cardiovascular strain (>= 0).
  final double strainDrain;

  /// Points consumed by basal hours awake (>= 0).
  final double awakeDrain;

  /// Points recovered by daytime naps (>= 0).
  final double napRecovery;

  /// Hours awake factored into [awakeDrain] (0..18).
  final double hoursAwake;

  /// Input recovery (0..100) when [basis] == [BodyBatteryBasis.recovery].
  final double? readinessValue;

  /// Input sleep minutes when available.
  final double? sleepMin;

  /// Effective sleep need (minutes) used for sleep-based estimation.
  final double? sleepNeedMin;

  /// Input daily strain (0..21) accumulated AFTER waking up (excludes any
  /// after-midnight pre-sleep strain already spent before going to bed).
  final double? strainValue;

  /// Pre-sleep strain (0..21) accumulated after midnight before going to bed
  /// (excluded from post-wake [strainDrain] so morning battery does not drop
  /// immediately upon waking).
  final double preSleepStrain;

  /// Strain target used to normalize [strainValue].
  final double strainTargetValue;

  /// True when [strainTargetValue] came from the user's personalized coach
  /// target rather than the neutral fallback.
  final bool strainTargetPersonalized;

  /// Baevsky Stress Index derived daily stress score (0..100), if available.
  final double? stressScore;

  /// Total daytime nap minutes credited into [napRecovery].
  final int napMin;

  /// True when viewing a historical day rather than today.
  final bool isPastDay;

  /// True when today has not yet had a sleep cycle (e.g. past midnight while
  /// still awake from yesterday) and the battery is continuing from yesterday's
  /// waking day until sleep arrives.
  final bool isCarryOver;

  /// Calendar date label (`YYYY-MM-DD`) of the carried-over day when
  /// [isCarryOver] is true.
  final String? carryOverDay;

  const BodyBatteryReading({
    required this.score,
    required this.basis,
    required this.zone,
    required this.morningCharge,
    required this.strainDrain,
    required this.awakeDrain,
    required this.napRecovery,
    required this.hoursAwake,
    this.readinessValue,
    this.sleepMin,
    this.sleepNeedMin,
    this.strainValue,
    this.preSleepStrain = 0.0,
    this.strainTargetValue = kDefaultStrainTarget,
    this.strainTargetPersonalized = false,
    this.stressScore,
    this.napMin = 0,
    this.isPastDay = false,
    this.isCarryOver = false,
    this.carryOverDay,
  });

  const BodyBatteryReading.absent({this.isPastDay = false})
      : score = null,
        basis = BodyBatteryBasis.absent,
        zone = null,
        morningCharge = null,
        strainDrain = 0,
        awakeDrain = 0,
        napRecovery = 0,
        hoursAwake = 0,
        readinessValue = null,
        sleepMin = null,
        sleepNeedMin = null,
        strainValue = null,
        preSleepStrain = 0.0,
        strainTargetValue = kDefaultStrainTarget,
        strainTargetPersonalized = false,
        stressScore = null,
        napMin = 0,
        isCarryOver = false,
        carryOverDay = null;

  bool get isEmpty => score == null;
  bool get isEstimated => basis == BodyBatteryBasis.sleepEstimate;

  /// Gross daytime consumption before nap recovery.
  double get totalDrain => strainDrain + awakeDrain;

  /// Net daytime consumption (drain minus nap recovery), rounded for display.
  int get netDrainRounded => (totalDrain - napRecovery).round();
}

/// Fallback daily strain target when `strainTarget` is unavailable (e.g. on
/// historical days or before the coach baseline settles).
const double kDefaultStrainTarget = 14.0;

/// Fallback sleep need (8h = 480 min) used only when estimating morning charge
/// from sleep without a personalized sleep need.
const double kDefaultSleepNeedMin = 480.0;

/// Minimum realistic Body Battery floor (never 0 or negative).
const int kMinBodyBattery = 5;

/// Maximum Body Battery ceiling.
const int kMaxBodyBattery = 100;

/// Default full waking-day duration applied to historical (settled) days when
/// exact wake time is unavailable.
const double kPastDayDefaultAwakeHours = 16.0;

/// Basal daytime consumption rate in battery points per waking hour.
const double kAwakeDrainPerHour = 1.2;

/// Maximum waking hours counted toward basal drain on a normal day.
const double kMaxAwakeHours = 18.0;

/// Extended waking-hour ceiling when still awake past midnight before sleep.
const double kMaxCarryOverAwakeHours = 22.0;

/// Banister net-TRIMP curvature matching `openstrap_analytics` (`strainCurvature`).
const double kStrainCurvature = 15.0;

/// Converts a `0..21` logarithmic strain score back into its normalized
/// `[0..1]` Banister net-TRIMP fraction.
double strainToNetTrimpFraction(double strain) {
  if (!strain.isFinite || strain <= 0) return 0.0;
  final s = strain.clamp(0.0, 21.0);
  return ((math.pow(kStrainCurvature, s / 21.0).toDouble()) - 1.0) /
      (kStrainCurvature - 1.0);
}

/// Immutable snapshot of yesterday's inputs used only when today has no sleep
/// or readiness yet (e.g. still awake past midnight before going to bed).
class BodyBatteryCarryOver {
  final String dayId;
  final double? readiness;
  final double? sleepMin;
  final double? sleepNeedMin;
  final double? strain;
  final double? stressScore;
  final int? wakeTs;
  final int napMin;

  const BodyBatteryCarryOver({
    required this.dayId,
    this.readiness,
    this.sleepMin,
    this.sleepNeedMin,
    this.strain,
    this.stressScore,
    this.wakeTs,
    this.napMin = 0,
  });
}

/// Battery points recovered per minute of daytime nap, capped at
/// [kMaxNapRecovery].
const double kNapRecoveryPerMin = 0.25;
const double kMaxNapRecovery = 15.0;

/// Extracts `(wakeTs, napMin)` from a `getDaySleepV2` payload without touching
/// the database. Returns `(null, 0)` on empty/unrecognized maps.
({int? wakeTs, int napMin}) extractSleepBatteryContext(
  Map<String, dynamic>? sleepV2,
) {
  if (sleepV2 == null || sleepV2.isEmpty) {
    return (wakeTs: null, napMin: 0);
  }
  final topWake = (sleepV2['wake_ts'] as num?)?.toInt();
  int? mainWake = topWake;
  var napTotal = 0;

  final periods = sleepV2['periods'];
  if (periods is List) {
    for (final item in periods) {
      if (item is! Map) continue;
      final isNap = item['is_nap'] == true ||
          item['type']?.toString().toLowerCase() == 'nap';
      if (isNap) {
        final dur = (item['duration_min'] as num?)?.round();
        if (dur != null && dur > 0) {
          napTotal += dur;
        }
      } else {
        mainWake ??= (item['wake_ts'] as num?)?.toInt();
      }
    }
  }

  return (wakeTs: mainWake, napMin: napTotal);
}

/// Extracts the cumulative strain already accumulated BEFORE waking up
/// (e.g. while still awake from `00:00` until going to bed at `03:06`) from
/// `getDayStrain(date)['curve']` (`[{t, v}]`).
///
/// Returns `0.0` when [wakeTs] is absent or no pre-sleep strain points exist.
double extractPreSleepStrain({
  required Object? strainCurve,
  required int? wakeTs,
}) {
  if (wakeTs == null || wakeTs <= 0 || strainCurve is! List) return 0.0;
  var preMax = 0.0;
  for (final item in strainCurve) {
    if (item is! Map) continue;
    final t = item['t'];
    final v = item['v'];
    if (t is! num || v is! num) continue;
    final ts = t.toInt();
    // Points up to wake time belong to before-bed / overnight rather than the
    // new waking day that begins at [wakeTs].
    if (ts <= wakeTs) {
      final val = v.toDouble();
      if (val.isFinite && val > preMax) {
        preMax = val;
      }
    }
  }
  return preMax.clamp(0.0, 21.0);
}

/// Computes the Body Battery score (5..100) and breakdown from already-loaded
/// daily metrics.
///
/// - [readiness]: Recovery score 0..100 (null if absent).
/// - [sleepMin]: Main night sleep duration in minutes (fallback when readiness
///   is absent).
/// - [sleepNeedMin]: Personal sleep need in minutes (optional).
/// - [strain]: Accumulated daily strain 0..21 (null treated as 0 drain).
/// - [strainTarget]: Personalized daily strain target midpoint (optional).
/// - [napMin]: Daytime nap duration in minutes (>= 0).
/// - [wakeTs]: Main sleep wake timestamp in Unix epoch seconds (optional).
/// - [now]: Current wall-clock time (injectable for deterministic tests).
/// - [isPastDay]: True when rendering a past day from the day switcher.
BodyBatteryReading computeBodyBattery({
  double? readiness,
  double? sleepMin,
  double? sleepNeedMin,
  double? strain,
  double preSleepStrain = 0.0,
  double? strainTarget,
  double? stressScore,
  int napMin = 0,
  int? wakeTs,
  DateTime? now,
  bool isPastDay = false,
  BodyBatteryCarryOver? carryOver,
}) {
  final hasTodayReadiness = readiness != null && readiness.isFinite;
  final hasTodaySleep = sleepMin != null && sleepMin.isFinite && sleepMin > 0;

  // Past-midnight continuation: if today has not yet had a sleep cycle and
  // yesterday's immediately preceding waking day is available, keep draining
  // from yesterday rather than resetting to an empty state at 00:00.
  if (!isPastDay && !hasTodayReadiness && !hasTodaySleep && carryOver != null) {
    final prevStrain =
        (carryOver.strain != null && carryOver.strain!.isFinite)
            ? carryOver.strain!.clamp(0.0, 21.0)
            : 0.0;
    final postMidnightStrain =
        (strain != null && strain.isFinite && strain > 0)
            ? strain.clamp(0.0, 21.0)
            : 0.0;
    final combinedStrain = (prevStrain + postMidnightStrain).clamp(0.0, 21.0);
    return _computeCore(
      readiness: carryOver.readiness,
      sleepMin: carryOver.sleepMin,
      sleepNeedMin: carryOver.sleepNeedMin ?? sleepNeedMin,
      strain: combinedStrain > 0 ? combinedStrain : null,
      preSleepStrain: 0.0,
      strainTarget: strainTarget,
      stressScore: carryOver.stressScore ?? stressScore,
      napMin: carryOver.napMin + (napMin > 0 ? napMin : 0),
      wakeTs: carryOver.wakeTs,
      now: now,
      isPastDay: false,
      isCarryOver: true,
      carryOverDay: carryOver.dayId,
    );
  }

  return _computeCore(
    readiness: readiness,
    sleepMin: sleepMin,
    sleepNeedMin: sleepNeedMin,
    strain: strain,
    preSleepStrain: preSleepStrain,
    strainTarget: strainTarget,
    stressScore: stressScore,
    napMin: napMin,
    wakeTs: wakeTs,
    now: now,
    isPastDay: isPastDay,
    isCarryOver: false,
    carryOverDay: null,
  );
}

/// Maps OpenStrap's 50-centered Recovery score (26 = 5th pct, 50 = median,
/// 61 = 75th pct) onto a realistic 22..100 morning reserve component.
double _recoveryToCharge(double clampedReadiness) =>
    (22.0 + 0.90 * clampedReadiness).clamp(22.0, 100.0);

/// Maps sleep duration relative to sleep need onto a 15..99 morning recharge
/// component.
double _sleepToCharge(double sleepMin, double needMin) {
  final ratio = (sleepMin / needMin).clamp(0.0, 1.05);
  return (15.0 + 80.0 * ratio).clamp(15.0, 99.0);
}

/// Soft asymptotic floor below 25 so a single low-recovery day does not slam
/// linearly into the hard floor (5) by midday — 5 is reserved for genuine
/// extreme exhaustion.
double _applySoftFloor(double raw) {
  if (raw >= 25.0) {
    return raw.clamp(kMinBodyBattery.toDouble(), kMaxBodyBattery.toDouble());
  }
  final below = 25.0 - raw;
  return (kMinBodyBattery + 20.0 * math.exp(-below / 20.0))
      .clamp(kMinBodyBattery.toDouble(), 25.0);
}

BodyBatteryReading _computeCore({
  required double? readiness,
  required double? sleepMin,
  required double? sleepNeedMin,
  required double? strain,
  required double preSleepStrain,
  required double? strainTarget,
  required double? stressScore,
  required int napMin,
  required int? wakeTs,
  required DateTime? now,
  required bool isPastDay,
  required bool isCarryOver,
  required String? carryOverDay,
}) {
  final hasReadiness = readiness != null && readiness.isFinite;
  final hasSleep = sleepMin != null && sleepMin.isFinite && sleepMin > 0;

  if (!hasReadiness && !hasSleep) {
    return BodyBatteryReading.absent(isPastDay: isPastDay);
  }

  final BodyBatteryBasis basis;
  final int morningCharge;
  final double? clampedReadiness;
  final double? effectiveNeed;

  if (hasReadiness) {
    basis = BodyBatteryBasis.recovery;
    clampedReadiness = readiness.clamp(0.0, 100.0);
    final recCharge = _recoveryToCharge(clampedReadiness);
    if (hasSleep) {
      effectiveNeed =
          (sleepNeedMin != null && sleepNeedMin.isFinite && sleepNeedMin > 0)
              ? sleepNeedMin
              : kDefaultSleepNeedMin;
      final slpCharge = _sleepToCharge(sleepMin, effectiveNeed);
      morningCharge =
          (0.55 * recCharge + 0.45 * slpCharge).round().clamp(25, 100);
    } else {
      effectiveNeed =
          (sleepNeedMin != null && sleepNeedMin.isFinite && sleepNeedMin > 0)
              ? sleepNeedMin
              : null;
      morningCharge = recCharge.round().clamp(22, 100);
    }
  } else {
    basis = BodyBatteryBasis.sleepEstimate;
    clampedReadiness = null;
    effectiveNeed =
        (sleepNeedMin != null && sleepNeedMin.isFinite && sleepNeedMin > 0)
            ? sleepNeedMin
            : kDefaultSleepNeedMin;
    morningCharge =
        _sleepToCharge(sleepMin!, effectiveNeed).round().clamp(20, 95);
  }

  final personalizedTarget =
      strainTarget != null && strainTarget.isFinite && strainTarget > 0;
  final effectiveTarget = personalizedTarget
      ? strainTarget.clamp(6.0, 20.5)
      : kDefaultStrainTarget;

  final clampedTotalStrain =
      (strain != null && strain.isFinite) ? strain.clamp(0.0, 21.0) : null;
  final clampedPreSleep =
      preSleepStrain.isFinite && preSleepStrain > 0
          ? preSleepStrain.clamp(0.0, 21.0)
          : 0.0;
  final effectivePreSleep = clampedTotalStrain != null
      ? clampedPreSleep.clamp(0.0, clampedTotalStrain)
      : 0.0;
  final totalU = clampedTotalStrain == null
      ? 0.0
      : strainToNetTrimpFraction(clampedTotalStrain);
  final preU = strainToNetTrimpFraction(effectivePreSleep);
  final postWakeU = (totalU - preU).clamp(0.0, 1.0);
  final targetU = strainToNetTrimpFraction(effectiveTarget).clamp(0.05, 1.0);
  final double? postWakeStrain = clampedTotalStrain == null
      ? null
      : (postWakeU <= 0
          ? 0.0
          : (21.0 *
                  math.log(1.0 + postWakeU * (kStrainCurvature - 1.0)) /
                  math.log(kStrainCurvature))
              .clamp(0.0, 21.0));
  final double strainDrain;
  if (postWakeU <= 0) {
    strainDrain = 0.0;
  } else {
    final norm = (postWakeU / targetU).clamp(0.0, 2.0);
    final rawDrain = norm <= 1.0 ? 42.0 * norm : 42.0 + 26.0 * (norm - 1.0);
    strainDrain = rawDrain.clamp(0.0, 68.0);
  }

  final double hoursAwake;
  if (isPastDay) {
    hoursAwake = kPastDayDefaultAwakeHours;
  } else {
    final clockNow = now ?? DateTime.now();
    final DateTime wakeTime;
    if (wakeTs != null && wakeTs > 0) {
      wakeTime = DateTime.fromMillisecondsSinceEpoch(wakeTs * 1000);
    } else if (isCarryOver) {
      final yesterday = clockNow.subtract(const Duration(days: 1));
      wakeTime = DateTime(yesterday.year, yesterday.month, yesterday.day, 7, 0);
    } else {
      wakeTime = DateTime(clockNow.year, clockNow.month, clockNow.day, 7, 0);
    }
    final elapsedHours = clockNow.difference(wakeTime).inMinutes / 60.0;
    final ceiling = isCarryOver ? kMaxCarryOverAwakeHours : kMaxAwakeHours;
    hoursAwake = elapsedHours.clamp(0.0, ceiling);
  }

  final double? clampedStress;
  final double stressFactor;
  if (stressScore == null || !stressScore.isFinite) {
    clampedStress = null;
    stressFactor = 1.0;
  } else {
    final s = stressScore.clamp(0.0, 100.0);
    clampedStress = s;
    if (s <= 35.0) {
      stressFactor = 0.85;
    } else if (s <= 65.0) {
      stressFactor = 0.85 + 0.30 * ((s - 35.0) / 30.0);
    } else {
      stressFactor = 1.15 + 0.10 * ((s - 65.0) / 35.0);
    }
  }
  final awakeDrain = hoursAwake * kAwakeDrainPerHour * stressFactor;
  final safeNapMin = napMin > 0 ? napMin : 0;
  final napRecovery =
      (safeNapMin * kNapRecoveryPerMin).clamp(0.0, kMaxNapRecovery);

  final rawScore = morningCharge - strainDrain - awakeDrain + napRecovery;
  final score =
      _applySoftFloor(rawScore).round().clamp(kMinBodyBattery, kMaxBodyBattery);

  final BodyBatteryZone zone;
  if (score >= 65) {
    zone = BodyBatteryZone.high;
  } else if (score >= 30) {
    zone = BodyBatteryZone.medium;
  } else {
    zone = BodyBatteryZone.low;
  }

  return BodyBatteryReading(
    score: score,
    basis: basis,
    zone: zone,
    morningCharge: morningCharge,
    strainDrain: strainDrain,
    awakeDrain: awakeDrain,
    napRecovery: napRecovery,
    hoursAwake: hoursAwake,
    readinessValue: clampedReadiness,
    sleepMin: hasSleep ? sleepMin : null,
    sleepNeedMin: effectiveNeed,
    strainValue: postWakeStrain,
    preSleepStrain: effectivePreSleep,
    strainTargetValue: effectiveTarget,
    strainTargetPersonalized: personalizedTarget,
    stressScore: clampedStress,
    napMin: safeNapMin,
    isPastDay: isPastDay,
    isCarryOver: isCarryOver,
    carryOverDay: carryOverDay,
  );
}

/// A single minute-resolution Body Battery point within a calendar day (`0..1439`).
typedef MinuteBatteryPoint = ({int minuteOfDay, int value});

/// Normalized sleep stage at a given minute of the night, used to modulate
/// overnight Body Battery recharge speed.
enum BatterySleepStage {
  deep,
  rem,
  light,
  awake,
}

/// Activity / sleep / nap period projected onto `[0, 1440]` minutes for curve synthesis.
class BodyBatteryPeriod {
  final int startMin;
  final int endMin;
  final bool isSleep;
  final bool isNap;
  final bool isWorkout;

  const BodyBatteryPeriod({
    required this.startMin,
    required this.endMin,
    this.isSleep = false,
    this.isNap = false,
    this.isWorkout = false,
  });

  bool contains(int minute) => minute >= startMin && minute <= endMin;
}

/// Parses `getDaySleepV2(day)['hypnogram']` (`[{t, stage}]` segment boundaries)
/// into a per-minute map (`0..1439`) clipped to `[dayStartSec, dayEndSec)`.
Map<int, BatterySleepStage> parseSleepStagesByMinute(
  Object? rawHypnogram, {
  required int dayStartSec,
  required int dayEndSec,
}) {
  if (rawHypnogram is! List || rawHypnogram.isEmpty || dayEndSec <= dayStartSec) {
    return const {};
  }
  final pts = <({int ts, BatterySleepStage stage})>[];
  for (final item in rawHypnogram) {
    if (item is! Map) continue;
    final t = item['t'];
    final rawStage = item['stage']?.toString().toLowerCase().trim();
    if (t is! num || rawStage == null) continue;
    final stage = switch (rawStage) {
      'deep' => BatterySleepStage.deep,
      'rem' => BatterySleepStage.rem,
      'light' || 'nrem' => BatterySleepStage.light,
      'wake' || 'awake' => BatterySleepStage.awake,
      _ => null,
    };
    if (stage != null) pts.add((ts: t.toInt(), stage: stage));
  }
  if (pts.isEmpty) return const {};
  pts.sort((a, b) => a.ts.compareTo(b.ts));

  final out = <int, BatterySleepStage>{};
  for (var i = 0; i < pts.length; i++) {
    final startTs = pts[i].ts;
    final endTs = i + 1 < pts.length ? pts[i + 1].ts : startTs + 60;
    if (endTs <= dayStartSec || startTs >= dayEndSec || endTs <= startTs) {
      continue;
    }
    final sMin = ((startTs - dayStartSec) / 60).floor().clamp(0, 1439);
    final eMin = ((endTs - dayStartSec) / 60).ceil().clamp(0, 1440);
    for (var m = sMin; m < eMin && m <= 1439; m++) {
      out[m] = pts[i].stage;
    }
  }
  return out;
}

/// Parses `getDayStrain(day)['curve']` (`[{t, v}]`) into a per-minute map of
/// cumulative daily strain (`0..21`) within `[dayStartSec, dayEndSec)`.
Map<int, double> parseStrainCurveByMinute(
  Object? rawCurve, {
  required int dayStartSec,
  required int dayEndSec,
}) {
  if (rawCurve is! List || rawCurve.isEmpty || dayEndSec <= dayStartSec) {
    return const {};
  }
  final out = <int, double>{};
  for (final item in rawCurve) {
    if (item is! Map) continue;
    final t = item['t'];
    final v = item['v'];
    if (t is! num || v is! num) continue;
    final ts = t.toInt();
    if (ts < dayStartSec || ts >= dayEndSec) continue;
    final mod = ((ts - dayStartSec) ~/ 60).clamp(0, 1439);
    final val = v.toDouble();
    if (val.isFinite) out[mod] = val.clamp(0.0, 21.0);
  }
  return out;
}

/// Parses `getDayStrain(day)['zone_timeline']` (`[{t, z}]`) into a per-minute
/// map of HR zone (`0..5`) within `[dayStartSec, dayEndSec)`.
Map<int, int> parseZoneTimelineByMinute(
  Object? rawZones, {
  required int dayStartSec,
  required int dayEndSec,
}) {
  if (rawZones is! List || rawZones.isEmpty || dayEndSec <= dayStartSec) {
    return const {};
  }
  final out = <int, int>{};
  for (final item in rawZones) {
    if (item is! Map) continue;
    final t = item['t'];
    final z = item['z'];
    if (t is! num || z is! num) continue;
    final ts = t.toInt();
    if (ts < dayStartSec || ts >= dayEndSec) continue;
    final mod = ((ts - dayStartSec) ~/ 60).clamp(0, 1439);
    out[mod] = z.toInt().clamp(0, 5);
  }
  return out;
}

/// Parses `getDayStress(day)['daytime_hrv']` (`{timeline: [{t, rmssd}]}` or a
/// raw `List` of `{t, rmssd}`) into a per-minute RMSSD map (`0..1439`) clipped
/// to `[dayStartSec, dayEndSec)`. Each valid reading covers its 10-minute bin
/// (`minute - 5 .. minute + 4`, clamped to `0..1439`).
Map<int, double> parseDaytimeHrvByMinute(
  dynamic rawDaytimeHrv, {
  required int dayStartSec,
  required int dayEndSec,
}) {
  if (rawDaytimeHrv == null || dayEndSec <= dayStartSec) return const {};
  final Object? rawList;
  if (rawDaytimeHrv is List) {
    rawList = rawDaytimeHrv;
  } else if (rawDaytimeHrv is Map) {
    rawList = rawDaytimeHrv['timeline'];
  } else {
    return const {};
  }
  if (rawList is! List || rawList.isEmpty) return const {};

  final out = <int, double>{};
  for (final item in rawList) {
    if (item is! Map) continue;
    final rawT = item['t'];
    final rawRmssd = item['rmssd'];
    if (rawT is! num || rawRmssd is! num) continue;
    final rmssd = rawRmssd.toDouble();
    if (!rmssd.isFinite || rmssd <= 0) continue;
    final tNum = rawT.toDouble();
    if (!tNum.isFinite) continue;
    final ts = tNum > 1e12 ? (tNum ~/ 1000) : tNum.toInt();
    if (ts < dayStartSec || ts >= dayEndSec) continue;
    final minute = ((ts - dayStartSec) ~/ 60).clamp(0, 1439);
    final startM = (minute - 5).clamp(0, 1439);
    final endM = (minute + 4).clamp(0, 1439);
    for (var m = startM; m <= endM; m++) {
      out[m] = rmssd;
    }
  }
  return out;
}

double _sleepMinuteScore({
  required BatterySleepStage? stage,
  required int? bpm,
  required double rhr,
  required double progress,
}) {
  // 1. Base restoration rate by real sleep stage (hypnogram).
  var rate = switch (stage) {
    BatterySleepStage.deep => 2.20,
    BatterySleepStage.rem => 1.50,
    BatterySleepStage.light => 0.85,
    BatterySleepStage.awake => -0.25,
    null => 1.15 - 0.35 * progress, // mild front-load when stages are unavailable
  };

  // 2. Modulate by real nocturnal heart rate vs personal resting HR:
  //    low nocturnal HR amplifies parasympathetic recovery; elevated HR
  //    (restlessness, digestion, stress, alcohol) dampens recovery.
  if (bpm != null) {
    final delta = bpm - rhr;
    if (rate > 0) {
      if (delta <= 2) {
        rate *= 1.25;
      } else if (delta <= 8) {
        rate *= 1.05;
      } else if (delta <= 14) {
        rate *= 0.80;
      } else if (delta <= 22) {
        rate *= 0.45;
      } else {
        // Very elevated HR during sleep behaves like restless/awake time.
        rate = -0.10;
      }
    } else if (delta > 16) {
      rate -= 0.15;
    }
  }
  return rate;
}

double _basalAwakeWeight({
  required int? bpm,
  required double rhr,
  double? rmssd,
  double? nocturnalRmssd,
}) {
  var w = 0.90;
  if (bpm != null) {
    final delta = bpm - rhr;
    if (delta <= 8) {
      w = 0.35; // genuine quiet rest / sofa
    } else if (delta <= 16) {
      w = 0.85; // normal light sitting/standing
    } else if (delta <= 26) {
      w = 1.45; // active moving / mild physiological stress
    } else {
      w = (1.45 + (delta - 26) / 18.0).clamp(1.45, 2.80);
    }
  }
  if (rmssd != null &&
      rmssd.isFinite &&
      rmssd > 0 &&
      nocturnalRmssd != null &&
      nocturnalRmssd.isFinite &&
      nocturnalRmssd > 0) {
    final ratio = rmssd / nocturnalRmssd;
    final double hrvMult;
    if (ratio >= 0.90) {
      hrvMult = 0.65;
    } else if (ratio <= 0.55) {
      hrvMult = 1.45;
    } else {
      final t = (ratio - 0.55) / (0.90 - 0.55);
      hrvMult = 1.45 + (0.65 - 1.45) * t;
    }
    w *= hrvMult;
  }
  return w;
}

({double weight, int calmStreak}) _stepWakingBasal({
  required int? bpm,
  required double rhr,
  required double? rmssd,
  required double? nocturnalRmssd,
  required int? zone,
  required bool isWorkout,
  required int prevCalmStreak,
}) {
  final isCalm = !isWorkout &&
      (zone ?? 0) == 0 &&
      bpm != null &&
      bpm <= rhr + 6 &&
      (rmssd == null ||
          nocturnalRmssd == null ||
          nocturnalRmssd <= 0 ||
          rmssd >= nocturnalRmssd * 0.85);
  final calmStreak = isCalm ? prevCalmStreak + 1 : 0;
  var bw = _basalAwakeWeight(
    bpm: bpm,
    rhr: rhr,
    rmssd: rmssd,
    nocturnalRmssd: nocturnalRmssd,
  );
  if (calmStreak >= 20) bw *= 0.20;
  return (weight: bw, calmStreak: calmStreak);
}

double _effortStrainWeight({
  required double deltaTrimpU,
  required int? zone,
  required int? bpm,
  required double rhr,
  required bool isWorkout,
}) {
  var w = 0.0;
  // Direct measured Banister net-TRIMP increment at this exact minute.
  if (deltaTrimpU > 0) {
    w += deltaTrimpU * 140.0;
  }
  // Real HR zone expenditure (Z1..Z5).
  const zoneWeights = [0.0, 1.2, 2.8, 5.0, 7.8, 11.0];
  if (zone != null && zone >= 1 && zone <= 5) {
    w += zoneWeights[zone];
  }
  // Elevated HR above resting baseline (catches stress/stairs/brisk walking).
  if (bpm != null && bpm > rhr + 15) {
    w += ((bpm - rhr - 15) / 18.0).clamp(0.0, 4.5);
  }
  // Confirmed workout band ensures clear drop even across brief HR gaps.
  if (isWorkout) {
    w = w < 2.4 ? 2.4 : w + 1.4;
  }
  return w;
}

/// Builds a physiological minute-by-minute Body Battery trajectory (`5..100`)
/// coherent with [reading]'s morning charge, post-wake strain drain, awake
/// drain, nap recovery, and final [BodyBatteryReading.score].
///
/// - **Sleep:** rises according to real sleep quality — Deep (+2.2×) and REM
///   (+1.5×) recharge fastest, Light (+0.85×) steady, Awake dips/plateaus
///   (-0.25×), all modulated by nocturnal HR vs [restingHr].
/// - **Daytime:** separates basal awake/stress drain from cardiovascular
///   effort drain using real [strainByMinute] deltas, [zoneByMinute] (Z1–Z5),
///   confirmed workouts, and elevated HR vs [restingHr], so calm rest stays
///   nearly flat while workouts and high-effort periods drop visibly right
///   where they happen.
/// - **Naps:** recover [BodyBatteryReading.napRecovery] smoothly across nap
///   minutes, amplified by low resting HR.
/// - Returns an empty list when [reading.isEmpty] is true (honest empty state).
List<MinuteBatteryPoint> computeBodyBatteryCurve({
  required BodyBatteryReading reading,
  Map<int, int> hrByMinute = const {},
  int? restingHr,
  List<BodyBatteryPeriod> periods = const [],
  Map<int, BatterySleepStage> sleepStageByMinute = const {},
  Map<int, double> strainByMinute = const {},
  Map<int, int> zoneByMinute = const {},
  Map<int, double> daytimeHrvByMinute = const {},
  double? nocturnalRmssd,
  int? maxMinute,
}) {
  if (reading.isEmpty) return const [];
  final endMin = (maxMinute ?? 1439).clamp(0, 1439);
  final morning = reading.morningCharge!.toDouble();
  final finalScore = reading.score!;

  // Precompute per-minute positive Banister net-TRIMP increments from the
  // cumulative 0..21 strain curve.
  final deltaTrimpUByMin = List<double>.filled(endMin + 1, 0.0);
  if (strainByMinute.isNotEmpty) {
    double? lastS;
    for (var m = 0; m <= endMin; m++) {
      final s = strainByMinute[m];
      if (s != null) {
        if (lastS != null && s > lastS) {
          final deltaU = math.max(
            0.0,
            strainToNetTrimpFraction(s) - strainToNetTrimpFraction(lastS),
          );
          deltaTrimpUByMin[m] = deltaU.clamp(0.0, 1.0);
        }
        lastS = s;
      }
    }
  }

  // Identify main sleep span inside today's [0..endMin], if present.
  int? mainSleepStart;
  int? mainSleepEnd;
  for (final p in periods) {
    if (!p.isSleep || p.isNap) continue;
    final s = p.startMin.clamp(0, endMin);
    final e = p.endMin.clamp(0, endMin);
    if (e <= s) continue;
    if (mainSleepEnd == null || e > mainSleepEnd) {
      mainSleepStart = s;
      mainSleepEnd = e;
    }
  }

  final naps = [for (final p in periods) if (p.isNap) p];
  final workouts = [for (final p in periods) if (p.isWorkout) p];

  bool inNap(int m) => naps.any((p) => p.contains(m));
  bool inWorkout(int m) => workouts.any((p) => p.contains(m));

  final rhr = (restingHr != null && restingHr >= 35 && restingHr <= 110)
      ? restingHr.toDouble()
      : 60.0;

  final values = List<double>.filled(endMin + 1, morning);

  if (reading.isCarryOver || mainSleepEnd == null) {
    // No main sleep span inside today (e.g. still awake past midnight before
    // bed, or wake occurred before 00:00). Drain across [0..endMin] weighted
    // by real effort + basal HR so the curve lands directly on `finalScore`.
    final startVal = reading.isCarryOver
        ? (finalScore + (endMin / 60.0) * 2.2)
            .clamp(kMinBodyBattery.toDouble(), kMaxBodyBattery.toDouble())
        : morning;
    final rawTarget = reading.isCarryOver
        ? finalScore.toDouble()
        : (morning -
            reading.strainDrain -
            reading.awakeDrain +
            reading.napRecovery);
    final totalDrop = (startVal - rawTarget).clamp(0.0, 200.0);
    final weights = List<double>.filled(endMin + 1, 0.0);
    var wSum = 0.0;
    var calmStreak = 0;
    for (var m = 1; m <= endMin; m++) {
      final bpm = hrByMinute[m];
      final zone = zoneByMinute[m];
      final workout = inWorkout(m);
      final basal = _stepWakingBasal(
        bpm: bpm,
        rhr: rhr,
        rmssd: daytimeHrvByMinute[m],
        nocturnalRmssd: nocturnalRmssd,
        zone: zone,
        isWorkout: workout,
        prevCalmStreak: calmStreak,
      );
      calmStreak = basal.calmStreak;
      final w = basal.weight +
          _effortStrainWeight(
            deltaTrimpU: deltaTrimpUByMin[m],
            zone: zone,
            bpm: bpm,
            rhr: rhr,
            isWorkout: workout,
          );
      weights[m] = w;
      wSum += w;
    }
    var cur = startVal;
    values[0] = reading.isCarryOver ? cur : _applySoftFloor(cur);
    for (var m = 1; m <= endMin; m++) {
      if (wSum > 0) cur -= totalDrop * (weights[m] / wSum);
      if (cur > kMaxBodyBattery) cur = kMaxBodyBattery.toDouble();
      values[m] = reading.isCarryOver
          ? cur.clamp(kMinBodyBattery.toDouble(), kMaxBodyBattery.toDouble())
          : _applySoftFloor(cur);
    }
  } else {
    final sStart = mainSleepStart!;
    final sEnd = mainSleepEnd;

    // 1. Pre-sleep segment (00:00 -> sStart), weighted by real late-night effort.
    final preDropEstimate = ((sStart / 60.0) * 1.4 +
            (reading.preSleepStrain / reading.strainTargetValue) * 18.0)
        .clamp(0.0, 22.0);
    final preSleepEnd =
        (morning - 46.0).clamp(12.0, (morning - 10.0).clamp(12.0, 58.0));
    final preSleepStart =
        (preSleepEnd + preDropEstimate).clamp(preSleepEnd, 85.0);
    final effectivePreSleepEnd = _applySoftFloor(preSleepEnd);

    if (sStart > 0) {
      final preW = List<double>.filled(sStart, 0.0);
      var preSum = 0.0;
      var calmStreak = 0;
      for (var m = 0; m < sStart; m++) {
        final bpm = hrByMinute[m];
        final zone = zoneByMinute[m];
        final workout = inWorkout(m);
        final basal = _stepWakingBasal(
          bpm: bpm,
          rhr: rhr,
          rmssd: daytimeHrvByMinute[m],
          nocturnalRmssd: nocturnalRmssd,
          zone: zone,
          isWorkout: workout,
          prevCalmStreak: calmStreak,
        );
        calmStreak = basal.calmStreak;
        final w = basal.weight +
            _effortStrainWeight(
              deltaTrimpU: deltaTrimpUByMin[m],
              zone: zone,
              bpm: bpm,
              rhr: rhr,
              isWorkout: workout,
            );
        preW[m] = w;
        preSum += w;
      }
      var cur = preSleepStart;
      values[0] = _applySoftFloor(cur);
      for (var m = 1; m < sStart; m++) {
        if (preSum > 0) cur -= preDropEstimate * (preW[m] / preSum);
        if (cur > kMaxBodyBattery) cur = kMaxBodyBattery.toDouble();
        values[m] = _applySoftFloor(cur);
      }
    }

    // 2. Overnight sleep recharge (sStart -> sEnd), driven by real sleep stages
    //    (Deep / REM / Light / Awake) + nocturnal HR vs resting HR, modulated by
    //    Borbély (1982) Process S exponential dissipation (τ_d = 4.2 h).
    final sleepLen = (sEnd - sStart).clamp(1, 1440);
    final rawSteps = List<double>.filled(sleepLen, 0.0);
    var posSum = 0.0;
    var negSum = 0.0;
    for (var i = 0; i < sleepLen; i++) {
      final m = sStart + i + 1;
      var score = _sleepMinuteScore(
        stage: sleepStageByMinute[m] ?? sleepStageByMinute[m - 1],
        bpm: hrByMinute[m],
        rhr: rhr,
        progress: i / sleepLen,
      );
      if (score > 0) {
        score *= math.exp(-((m - sStart) / 60.0) / 4.2);
      }
      rawSteps[i] = score;
      if (score >= 0) {
        posSum += score;
      } else {
        negSum += score.abs();
      }
    }

    final netTargetGain = (morning - effectivePreSleepEnd).clamp(0.0, 95.0);
    // Awake dips subtract a modest realistic amount (at most 18% of total gain)
    // and positive sleep stages scale so net gain lands right on `morning` at sEnd.
    final awakeDropBudget =
        (negSum * 0.14).clamp(0.0, netTargetGain * 0.18);
    final grossPosGain = netTargetGain + awakeDropBudget;

    var cur = effectivePreSleepEnd;
    values[sStart] = cur;
    for (var i = 0; i < sleepLen; i++) {
      final step = rawSteps[i];
      if (step >= 0 && posSum > 0) {
        cur += grossPosGain * (step / posSum);
      } else if (step < 0 && negSum > 0) {
        cur -= awakeDropBudget * (step.abs() / negSum);
      }
      cur = cur.clamp(kMinBodyBattery.toDouble(), kMaxBodyBattery.toDouble());
      values[sStart + i + 1] = cur;
    }
    values[sEnd] = morning;

    // 3. Daytime waking curve (sEnd+1 -> endMin):
    //    - `awakeDrain` distributed gently by basal/stress HR
    //    - `strainDrain` concentrated on real active effort (Δstrain, Z1-Z5, workouts, high HR)
    //    - `napRecovery` distributed smoothly across daytime nap minutes
    final basalWeights = <int, double>{};
    final effortWeights = <int, double>{};
    final napWeights = <int, double>{};
    var basalSum = 0.0;
    var effortSum = 0.0;
    var napSum = 0.0;

    var calmStreak = 0;
    for (var m = sEnd + 1; m <= endMin; m++) {
      final bpm = hrByMinute[m];
      if (inNap(m)) {
        calmStreak = 0;
        // Deeper HR relaxation during a nap recovers faster.
        final nw = (bpm != null && bpm <= rhr + 4) ? 1.25 : 0.90;
        napWeights[m] = nw;
        napSum += nw;
      } else {
        final zone = zoneByMinute[m];
        final workout = inWorkout(m);
        final basal = _stepWakingBasal(
          bpm: bpm,
          rhr: rhr,
          rmssd: daytimeHrvByMinute[m],
          nocturnalRmssd: nocturnalRmssd,
          zone: zone,
          isWorkout: workout,
          prevCalmStreak: calmStreak,
        );
        calmStreak = basal.calmStreak;
        final ew = _effortStrainWeight(
          deltaTrimpU: deltaTrimpUByMin[m],
          zone: zone,
          bpm: bpm,
          rhr: rhr,
          isWorkout: workout,
        );
        basalWeights[m] = basal.weight;
        effortWeights[m] = ew;
        basalSum += basal.weight;
        effortSum += ew;
      }
    }

    final totalNapGain = napSum > 0 ? reading.napRecovery : 0.0;
    // If no active effort minutes were detected in HR/strain/zones at all,
    // gracefully fall back to basal weights for any remaining strainDrain.
    final useEffortSplit = effortSum > 0.001;

    cur = morning;
    for (var m = sEnd + 1; m <= endMin; m++) {
      if (napWeights.containsKey(m) && napSum > 0) {
        cur += totalNapGain * (napWeights[m]! / napSum);
      } else {
        final bw = basalWeights[m] ?? 0.0;
        final ew = effortWeights[m] ?? 0.0;
        if (basalSum > 0) {
          cur -= reading.awakeDrain * (bw / basalSum);
        }
        if (reading.strainDrain > 0) {
          if (useEffortSplit) {
            cur -= reading.strainDrain * (ew / effortSum);
          } else if (basalSum > 0) {
            cur -= reading.strainDrain * (bw / basalSum);
          }
        }
      }
      if (cur > kMaxBodyBattery) cur = kMaxBodyBattery.toDouble();
      values[m] = _applySoftFloor(cur);
    }
  }

  // Anchor the very last point cleanly to `finalScore`.
  values[endMin] = finalScore.toDouble();

  return [
    for (var m = 0; m <= endMin; m++)
      (
        minuteOfDay: m,
        value: values[m].round().clamp(kMinBodyBattery, kMaxBodyBattery),
      ),
  ];
}

/// Computes the signed battery point change across a `[startMin, endMin]` span.
int? bodyBatterySpanDelta(
  List<MinuteBatteryPoint> curve,
  int startMin,
  int endMin,
) {
  if (curve.isEmpty) return null;
  final s = startMin.clamp(0, curve.last.minuteOfDay);
  final e = endMin.clamp(0, curve.last.minuteOfDay);
  if (e <= s) return null;
  return curve[e].value - curve[s].value;
}
