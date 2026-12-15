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

  /// Input daily strain (0..21) when available.
  final double? strainValue;

  /// Strain target used to normalize [strainValue].
  final double strainTargetValue;

  /// True when [strainTargetValue] came from the user's personalized coach
  /// target rather than the neutral fallback.
  final bool strainTargetPersonalized;

  /// Total daytime nap minutes credited into [napRecovery].
  final int napMin;

  /// True when viewing a historical day rather than today.
  final bool isPastDay;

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
    this.strainTargetValue = kDefaultStrainTarget,
    this.strainTargetPersonalized = false,
    this.napMin = 0,
    this.isPastDay = false,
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
        strainTargetValue = kDefaultStrainTarget,
        strainTargetPersonalized = false,
        napMin = 0;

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

/// Maximum waking hours counted toward basal drain.
const double kMaxAwakeHours = 18.0;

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
  double? strainTarget,
  int napMin = 0,
  int? wakeTs,
  DateTime? now,
  bool isPastDay = false,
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

  final clampedStrain =
      (strain != null && strain.isFinite) ? strain.clamp(0.0, 21.0) : null;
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
    final wakeTime = wakeTs != null && wakeTs > 0
        ? DateTime.fromMillisecondsSinceEpoch(wakeTs * 1000)
        : DateTime(clockNow.year, clockNow.month, clockNow.day, 7, 0);
    final elapsedHours = clockNow.difference(wakeTime).inMinutes / 60.0;
    hoursAwake = elapsedHours.clamp(0.0, kMaxAwakeHours);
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
    strainTargetValue: effectiveTarget,
    strainTargetPersonalized: personalizedTarget,
    napMin: safeNapMin,
    isPastDay: isPastDay,
  );
}
