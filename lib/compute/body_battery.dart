// Pure, deterministic Body Battery / BioCharge estimator (5..100).
//
// Derived strictly on read from metrics HomeData already holds — no SQLite
// schema changes, no stored rows, and no `kAlgoVersion` bump. Absence stays
// honest: when neither Recovery (readiness) nor Sleep is present for the day,
// [computeBodyBattery] returns an empty reading rather than fabricating a
// number.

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

/// Immutable snapshot of yesterday's inputs used only when today has no sleep
/// or readiness yet (e.g. still awake past midnight before going to bed).
class BodyBatteryCarryOver {
  final String dayId;
  final double? readiness;
  final double? sleepMin;
  final double? sleepNeedMin;
  final double? strain;
  final int? wakeTs;
  final int napMin;

  const BodyBatteryCarryOver({
    required this.dayId,
    this.readiness,
    this.sleepMin,
    this.sleepNeedMin,
    this.strain,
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
    napMin: napMin,
    wakeTs: wakeTs,
    now: now,
    isPastDay: isPastDay,
    isCarryOver: false,
    carryOverDay: null,
  );
}

BodyBatteryReading _computeCore({
  required double? readiness,
  required double? sleepMin,
  required double? sleepNeedMin,
  required double? strain,
  required double preSleepStrain,
  required double? strainTarget,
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
    // Maps Recovery 0..100 → morning charge 20..100 so a poor night still
    // starts with a realistic baseline reserve while 100% recovery hits 100.
    morningCharge = (20.0 + 0.80 * clampedReadiness).round().clamp(20, 100);
    effectiveNeed =
        (sleepNeedMin != null && sleepNeedMin.isFinite && sleepNeedMin > 0)
            ? sleepNeedMin
            : null;
  } else {
    basis = BodyBatteryBasis.sleepEstimate;
    clampedReadiness = null;
    effectiveNeed =
        (sleepNeedMin != null && sleepNeedMin.isFinite && sleepNeedMin > 0)
            ? sleepNeedMin
            : kDefaultSleepNeedMin;
    final ratio = (sleepMin! / effectiveNeed).clamp(0.0, 1.05);
    // Capped at 95 when estimated from sleep alone (without HRV/RHR recovery).
    morningCharge = (20.0 + 75.0 * ratio).round().clamp(20, 95);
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
  final clampedStrain = clampedTotalStrain == null
      ? null
      : (clampedTotalStrain - effectivePreSleep).clamp(0.0, 21.0);
  final double strainDrain;
  if (clampedStrain == null || clampedStrain <= 0) {
    strainDrain = 0.0;
  } else {
    final norm = (clampedStrain / effectiveTarget).clamp(0.0, 1.6);
    final rawDrain = norm <= 1.0 ? 45.0 * norm : 45.0 + 25.0 * (norm - 1.0);
    strainDrain = rawDrain.clamp(0.0, 65.0);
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

  final awakeDrain = hoursAwake * kAwakeDrainPerHour;
  final safeNapMin = napMin > 0 ? napMin : 0;
  final napRecovery =
      (safeNapMin * kNapRecoveryPerMin).clamp(0.0, kMaxNapRecovery);

  final rawScore = morningCharge - strainDrain - awakeDrain + napRecovery;
  final score = rawScore.round().clamp(kMinBodyBattery, kMaxBodyBattery);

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
    strainValue: clampedStrain,
    preSleepStrain: effectivePreSleep,
    strainTargetValue: effectiveTarget,
    strainTargetPersonalized: personalizedTarget,
    napMin: safeNapMin,
    isPastDay: isPastDay,
    isCarryOver: isCarryOver,
    carryOverDay: carryOverDay,
  );
}

/// A single minute-resolution Body Battery point within a calendar day (`0..1439`).
typedef MinuteBatteryPoint = ({int minuteOfDay, int value});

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

/// Builds a minute-by-minute Body Battery trajectory (`5..100`) across the day,
/// coherent with [reading]'s morning charge, total drain, nap recovery, and
/// final [BodyBatteryReading.score].
///
/// - Recharges smoothly during main sleep up to `reading.morningCharge`.
/// - Drains proportionally faster during logged workouts and elevated-HR
///   minutes (using [hrByMinute] vs [restingHr]).
/// - Recovers gently during daytime naps.
/// - Returns an empty list when [reading.isEmpty] is true (honest empty state).
List<MinuteBatteryPoint> computeBodyBatteryCurve({
  required BodyBatteryReading reading,
  Map<int, int> hrByMinute = const {},
  int? restingHr,
  List<BodyBatteryPeriod> periods = const [],
  int? maxMinute,
}) {
  if (reading.isEmpty) return const [];
  final endMin = (maxMinute ?? 1439).clamp(0, 1439);
  final morning = reading.morningCharge!.toDouble();
  final finalScore = reading.score!;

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
    // bed, or wake occurred before 00:00). Drain across [0..endMin] so the
    // curve lands directly on `finalScore`.
    final startVal = reading.isCarryOver
        ? (finalScore + (endMin / 60.0) * 2.2)
            .clamp(kMinBodyBattery.toDouble(), kMaxBodyBattery.toDouble())
        : morning;
    final totalDrop = (startVal - finalScore).clamp(0.0, 95.0);
    final weights = List<double>.filled(endMin + 1, 0.0);
    var wSum = 0.0;
    for (var m = 1; m <= endMin; m++) {
      var w = 1.0;
      if (inWorkout(m)) w += 2.6;
      final bpm = hrByMinute[m];
      if (bpm != null && bpm > rhr + 15) {
        w += ((bpm - rhr - 15) / 25.0).clamp(0.0, 3.5);
      }
      weights[m] = w;
      wSum += w;
    }
    var cur = startVal;
    values[0] = cur;
    for (var m = 1; m <= endMin; m++) {
      if (wSum > 0) cur -= totalDrop * (weights[m] / wSum);
      values[m] = cur.clamp(kMinBodyBattery.toDouble(), kMaxBodyBattery.toDouble());
    }
  } else {
    final sStart = mainSleepStart!;
    final sEnd = mainSleepEnd;

    // 1. Pre-sleep reserve & overnight recharge up to `morningCharge` at `sEnd`.
    final preSleepStart =
        (morning - 44.0).clamp(15.0, (morning - 10.0).clamp(15.0, 65.0));
    final preSleepEnd =
        (preSleepStart - (sStart / 60.0) * 1.4).clamp(10.0, preSleepStart);
    for (var m = 0; m < sStart; m++) {
      final t = sStart > 0 ? m / sStart : 0.0;
      values[m] = preSleepStart + (preSleepEnd - preSleepStart) * t;
    }
    final sleepLen = (sEnd - sStart).clamp(1, 1440);
    for (var m = sStart; m <= sEnd; m++) {
      final t = ((m - sStart) / sleepLen).clamp(0.0, 1.0);
      // Smooth ease-out recharge (faster early deep-sleep recharge, tapers near wake).
      final eased = 1.0 - (1.0 - t) * (1.0 - t);
      values[m] = preSleepEnd + (morning - preSleepEnd) * eased;
    }

    // 2. Waking day after `sEnd`: distribute drain (weighted by workouts + HR)
    // and nap recovery across [sEnd+1 .. endMin].
    final awakeWeights = <int, double>{};
    var awakeWeightSum = 0.0;
    var napMinutesCount = 0;
    for (var m = sEnd + 1; m <= endMin; m++) {
      if (inNap(m)) {
        napMinutesCount++;
      } else {
        var w = 1.0;
        if (inWorkout(m)) w += 2.6;
        final bpm = hrByMinute[m];
        if (bpm != null && bpm > rhr + 15) {
          w += ((bpm - rhr - 15) / 25.0).clamp(0.0, 3.5);
        }
        awakeWeights[m] = w;
        awakeWeightSum += w;
      }
    }

    final totalGrossDrain = reading.totalDrain;
    final totalNapGain = napMinutesCount > 0 ? reading.napRecovery : 0.0;
    var cur = morning;
    for (var m = sEnd + 1; m <= endMin; m++) {
      if (inNap(m) && napMinutesCount > 0) {
        cur += totalNapGain / napMinutesCount;
      } else if (awakeWeightSum > 0) {
        cur -= totalGrossDrain * ((awakeWeights[m] ?? 1.0) / awakeWeightSum);
      }
      cur = cur.clamp(kMinBodyBattery.toDouble(), kMaxBodyBattery.toDouble());
      values[m] = cur;
    }
  }

  // Anchor the very last point cleanly to `finalScore` when within small rounding drift.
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
