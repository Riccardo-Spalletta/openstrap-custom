import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/compute/body_battery.dart';
import 'package:openstrap_edge/ui2/screens/body_battery_card.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

void main() {
  group('computeBodyBattery', () {
    test('normal day with readiness, moderate strain, and wake timestamp', () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final now = DateTime(2026, 12, 15, 15, 0); // 8h awake
      final r = computeBodyBattery(
        readiness: 75,
        strain: 7.0,
        strainTarget: 14.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );

      expect(r.isEmpty, isFalse);
      expect(r.isEstimated, isFalse);
      expect(r.basis, BodyBatteryBasis.recovery);
      // 22 + 0.9 * 75 = 89.5 -> 90 morning charge
      expect(r.morningCharge, 90);
      // Banister TRIMP fraction(7)/fraction(14) ~= 0.2885 -> 42 * 0.2885 ~= 12.12
      expect(r.strainDrain, closeTo(12.12, 0.05));
      // 8h * 1.2 = 9.6 awake drain
      expect(r.hoursAwake, closeTo(8.0, 0.01));
      expect(r.awakeDrain, closeTo(9.6, 0.01));
      expect(r.napRecovery, 0.0);
      // 90 - 12.12 - 9.6 = 68.28 -> 68
      expect(r.score, 68);
      expect(r.zone, BodyBatteryZone.high);
      expect(r.strainTargetPersonalized, isTrue);
    });

    test('high recovery morning stays in high (green) zone', () {
      final wake = DateTime(2026, 12, 15, 7, 30);
      final now = DateTime(2026, 12, 15, 9, 30); // 2h awake
      final r = computeBodyBattery(
        readiness: 90,
        strain: 1.5,
        strainTarget: 15.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );

      expect(r.morningCharge, 100);
      expect(r.score, greaterThanOrEqualTo(80));
      expect(r.zone, BodyBatteryZone.high);
    });

    test('high strain pushes battery into low (crimson) reserve', () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final now = DateTime(2026, 12, 15, 19, 0); // 12h awake
      final r = computeBodyBattery(
        readiness: 65,
        strain: 17.5,
        strainTarget: 12.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );

      expect(r.morningCharge, 81);
      expect(r.strainDrain, greaterThan(50));
      expect(r.score, lessThan(30));
      expect(r.score, greaterThanOrEqualTo(kMinBodyBattery));
      expect(r.zone, BodyBatteryZone.low);
    });

    test('readiness absent falls back to sleep estimate and flags isEstimated', () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final now = DateTime(2026, 12, 15, 11, 0); // 4h awake
      final r = computeBodyBattery(
        readiness: null,
        sleepMin: 360, // 6h
        sleepNeedMin: 480, // 8h -> 0.75 ratio
        strain: 3.5,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );

      expect(r.isEmpty, isFalse);
      expect(r.isEstimated, isTrue);
      expect(r.basis, BodyBatteryBasis.sleepEstimate);
      // 15 + 80 * 0.75 = 75
      expect(r.morningCharge, 75);
      expect(r.strainTargetPersonalized, isFalse);
      expect(r.strainTargetValue, kDefaultStrainTarget);
      expect(r.score, inInclusiveRange(50, 65));
    });

    test('missing both readiness and sleep returns honest absent state', () {
      final r = computeBodyBattery(
        readiness: null,
        sleepMin: null,
        strain: 8.0,
        now: DateTime(2026, 12, 15, 16, 0),
      );

      expect(r.isEmpty, isTrue);
      expect(r.score, isNull);
      expect(r.morningCharge, isNull);
      expect(r.zone, isNull);
      expect(r.basis, BodyBatteryBasis.absent);
    });

    test('past day uses settled full waking day (16h) regardless of current clock', () {
      final rMorningCheck = computeBodyBattery(
        readiness: 80,
        strain: 10.0,
        now: DateTime(2026, 12, 15, 8, 0),
        isPastDay: true,
      );
      final rNightCheck = computeBodyBattery(
        readiness: 80,
        strain: 10.0,
        now: DateTime(2026, 12, 15, 23, 0),
        isPastDay: true,
      );

      expect(rMorningCheck.isPastDay, isTrue);
      expect(rMorningCheck.hoursAwake, kPastDayDefaultAwakeHours);
      expect(rMorningCheck.score, rNightCheck.score);
    });

    test('daytime nap adds bounded recovery points', () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final now = DateTime(2026, 12, 15, 16, 0);
      final withoutNap = computeBodyBattery(
        readiness: 60,
        strain: 6.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );
      final withNap = computeBodyBattery(
        readiness: 60,
        strain: 6.0,
        napMin: 40, // +10 pts
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );
      final hugeNap = computeBodyBattery(
        readiness: 60,
        strain: 6.0,
        napMin: 240, // capped at +15 pts
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );

      expect(withNap.napRecovery, closeTo(10.0, 0.01));
      expect(withNap.score, withoutNap.score! + 10);
      expect(hugeNap.napRecovery, kMaxNapRecovery);
    });

    test('clamps extreme low to 5 and extreme high to 100', () {
      final exhausted = computeBodyBattery(
        readiness: 0,
        strain: 21.0,
        strainTarget: 8.0,
        isPastDay: true,
      );
      expect(exhausted.score, kMinBodyBattery);
      expect(exhausted.zone, BodyBatteryZone.low);

      final fullyCharged = computeBodyBattery(
        readiness: 100,
        strain: 0.0,
        napMin: 120,
        wakeTs: DateTime(2026, 12, 15, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 15, 7, 5),
      );
      expect(fullyCharged.score, kMaxBodyBattery);
      expect(fullyCharged.zone, BodyBatteryZone.high);
    });

    test('extractSleepBatteryContext reads wake_ts and sums nap periods', () {
      final ctx = extractSleepBatteryContext({
        'wake_ts': 1797318000,
        'periods': [
          {'type': 'main', 'is_nap': false, 'duration_min': 420, 'wake_ts': 1797318000},
          {'type': 'nap', 'is_nap': true, 'duration_min': 25},
          {'type': 'nap', 'duration_min': 20},
        ],
      });

      expect(ctx.wakeTs, 1797318000);
      expect(ctx.napMin, 45);
    });

    test('past-midnight pre-sleep continues from yesterday carryOver', () {
      final yesterdayWake = DateTime(2026, 12, 15, 8, 0);
      final lateNightNow = DateTime(2026, 12, 16, 2, 0); // 18h awake
      final r = computeBodyBattery(
        readiness: null,
        sleepMin: null,
        strain: 0.3, // tiny post-midnight strain
        strainTarget: 14.0,
        now: lateNightNow,
        carryOver: BodyBatteryCarryOver(
          dayId: '2026-12-15',
          readiness: 70,
          strain: 8.7,
          wakeTs: yesterdayWake.millisecondsSinceEpoch ~/ 1000,
        ),
      );

      expect(r.isEmpty, isFalse);
      expect(r.isCarryOver, isTrue);
      expect(r.carryOverDay, '2026-12-15');
      expect(r.morningCharge, 85); // 22 + 0.9 * 70
      expect(r.hoursAwake, closeTo(18.0, 0.01));
      expect(r.strainValue, closeTo(9.0, 0.01)); // 8.7 + 0.3
      expect(r.score, inInclusiveRange(42, 48));
    });

    test('low readiness with good sleep blends to realistic morning charge (55..62)',
        () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final r = computeBodyBattery(
        readiness: 14,
        sleepMin: 433,
        sleepNeedMin: 480,
        strain: 0.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: wake,
      );

      expect(r.basis, BodyBatteryBasis.recovery);
      expect(r.morningCharge, inInclusiveRange(55, 62));
      expect(r.morningCharge, isNot(31));
    });

    test('normal readiness (50) with 450 min sleep gives morning charge 75..80', () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final r = computeBodyBattery(
        readiness: 50,
        sleepMin: 450,
        sleepNeedMin: 480,
        strain: 0.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: wake,
      );

      expect(r.morningCharge, inInclusiveRange(75, 80));
    });

    test('extreme exhaustion drops to 5..10', () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final now = DateTime(2026, 12, 15, 23, 0); // 16h awake
      final r = computeBodyBattery(
        readiness: 5,
        sleepMin: 180,
        sleepNeedMin: 480,
        strain: 18.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );

      expect(r.score, inInclusiveRange(5, 10));
      expect(r.zone, BodyBatteryZone.low);
    });

    test('soft floor cushions moderate low raw score (~6 -> ~13) while extreme exhaustion (<= -50) hits 5',
        () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      // morningCharge = 40; strain(10.5) on target 14 -> strainDrain ~= 23.3;
      // awakeDrain = 10.8 (9h) => rawScore ~= 5.9 -> soft floor ~= 13
      final moderateLow = computeBodyBattery(
        readiness: 20,
        strain: 10.5,
        strainTarget: 14.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 15, 16, 0),
      );
      expect(moderateLow.score, inInclusiveRange(10, 16));
      expect(moderateLow.score, greaterThan(kMinBodyBattery));

      // morningCharge = 22; strainDrain = 68; awakeDrain = 19.2 => rawScore = -65.2 <= -50
      final extreme = computeBodyBattery(
        readiness: 0,
        strain: 21.0,
        strainTarget: 8.0,
        isPastDay: true,
      );
      expect(extreme.score, kMinBodyBattery);
    });

    test('upper bound clamps to 100 and lower bound clamps to 5 with sleep present',
        () {
      final wake = DateTime(2026, 12, 15, 7, 0);
      final upper = computeBodyBattery(
        readiness: 100,
        sleepMin: 600,
        sleepNeedMin: 480,
        strain: 0.0,
        napMin: 120,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 15, 7, 5),
      );
      expect(upper.morningCharge, kMaxBodyBattery);
      expect(upper.score, kMaxBodyBattery);

      final lower = computeBodyBattery(
        readiness: 0,
        sleepMin: 60,
        sleepNeedMin: 480,
        strain: 21.0,
        strainTarget: 6.0,
        isPastDay: true,
      );
      expect(lower.score, kMinBodyBattery);
    });
  });

  group('BodyBatteryCard widget', () {
    Widget wrap(Widget child) => MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(body: Padding(padding: const EdgeInsets.all(S.x4), child: child)),
        );

    testWidgets('renders score, status badge, balance, and opens breakdown sheet',
        (tester) async {
      final reading = computeBodyBattery(
        readiness: 75,
        strain: 7.0,
        strainTarget: 14.0,
        wakeTs: DateTime(2026, 12, 15, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 15, 15, 0),
      );

      await tester.pumpWidget(wrap(BodyBatteryCard(reading: reading)));

      expect(find.text('BATTERIA'), findsOneWidget);
      expect(find.text('68'), findsOneWidget);
      expect(find.text('Carica alta'), findsOneWidget);
      expect(find.textContaining('Mattina 90 (Recovery 75)'), findsOneWidget);

      await tester.tap(find.byType(BodyBatteryCard));
      await tester.pumpAndSettle();

      expect(find.text('Bilancio Batteria'), findsOneWidget);
      expect(find.text('Ricarica notturna (partenza)'), findsOneWidget);
      expect(find.text('Consumo da Strain'), findsOneWidget);
      expect(find.text('Consumo di veglia'), findsOneWidget);
    });

    testWidgets('renders honest empty state when no data is present',
        (tester) async {
      const empty = BodyBatteryReading.absent();
      await tester.pumpWidget(wrap(const BodyBatteryCard(reading: empty)));

      expect(find.text('—'), findsOneWidget);
      expect(find.text('In attesa'), findsOneWidget);
    });

    testWidgets('badges estimated reading when readiness is absent',
        (tester) async {
      final estimated = computeBodyBattery(
        readiness: null,
        sleepMin: 360,
        sleepNeedMin: 480,
        strain: 3.0,
        wakeTs: DateTime(2026, 12, 15, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 15, 11, 0),
      );
      await tester.pumpWidget(wrap(BodyBatteryCard(reading: estimated)));

      expect(find.text('STIMA'), findsOneWidget);
      expect(find.textContaining('stima sonno'), findsOneWidget);
    });

    testWidgets('states Recovery + Sonno when both readiness and sleep are used',
        (tester) async {
      final reading = computeBodyBattery(
        readiness: 75,
        sleepMin: 450,
        sleepNeedMin: 480,
        strain: 4.0,
        wakeTs: DateTime(2026, 12, 15, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 15, 12, 0),
      );
      await tester.pumpWidget(wrap(BodyBatteryCard(reading: reading)));

      expect(find.textContaining('Recovery + Sonno'), findsOneWidget);

      await tester.tap(find.byType(BodyBatteryCard));
      await tester.pumpAndSettle();

      expect(find.textContaining('Recovery + Sonno'), findsWidgets);
    });
  });

  group('computeBodyBatteryCurve', () {
    test('returns empty list for absent reading', () {
      expect(
        computeBodyBatteryCurve(reading: const BodyBatteryReading.absent()),
        isEmpty,
      );
    });

    test('recharges during sleep, drops faster during workout, recovers in nap, ends at score',
        () {
      final reading = computeBodyBattery(
        readiness: 85,
        strain: 14.0,
        strainTarget: 14.0,
        napMin: 40,
        wakeTs: DateTime(2026, 12, 15, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 15, 20, 0),
      );
      final curve = computeBodyBatteryCurve(
        reading: reading,
        restingHr: 55,
        hrByMinute: {
          for (var m = 18 * 60; m <= 19 * 60; m++) m: 155,
        },
        periods: const [
          BodyBatteryPeriod(startMin: 30, endMin: 7 * 60, isSleep: true),
          BodyBatteryPeriod(startMin: 14 * 60, endMin: 14 * 60 + 40, isNap: true),
          BodyBatteryPeriod(startMin: 18 * 60, endMin: 19 * 60, isWorkout: true),
        ],
        maxMinute: 20 * 60,
      );

      expect(curve, hasLength(20 * 60 + 1));
      // Sleep increases battery up to morning charge at 07:00
      expect(curve[7 * 60].value, reading.morningCharge);
      expect(curve[7 * 60].value, greaterThan(curve[30].value));
      // Nap produces a positive recharge delta
      final napDelta = bodyBatterySpanDelta(curve, 14 * 60, 14 * 60 + 40);
      expect(napDelta, isNotNull);
      expect(napDelta!, greaterThan(0));
      // Workout drops steeper than a quiet hour
      final quietDrop = curve[10 * 60].value - curve[11 * 60].value;
      final workoutDrop = curve[18 * 60].value - curve[19 * 60].value;
      expect(workoutDrop, greaterThan(quietDrop));
      // Final point matches the day's score
      expect(curve.last.value, reading.score);
    });

    test('excludes after-midnight pre-sleep strain so waking up does not drop vertically',
        () {
      // Real scenario: awake 00:00–03:06 (accumulated 3.4 strain), slept 03:06–09:05,
      // woke up 8 min ago at 09:13 with total day strain 3.5 (only 0.1 post-wake!).
      final wakeDt = DateTime(2026, 12, 16, 9, 5);
      final wakeTs = wakeDt.millisecondsSinceEpoch ~/ 1000;
      final curvePayload = [
        {'t': DateTime(2026, 12, 16, 1, 0).millisecondsSinceEpoch ~/ 1000, 'v': 1.8},
        {'t': DateTime(2026, 12, 16, 3, 5).millisecondsSinceEpoch ~/ 1000, 'v': 3.4},
        {'t': DateTime(2026, 12, 16, 9, 12).millisecondsSinceEpoch ~/ 1000, 'v': 3.5},
      ];

      final preSleep = extractPreSleepStrain(
        strainCurve: curvePayload,
        wakeTs: wakeTs,
      );
      expect(preSleep, closeTo(3.4, 0.001));

      final reading = computeBodyBattery(
        readiness: null,
        sleepMin: 359, // ~6h -> morningCharge ~ 68
        sleepNeedMin: 480,
        strain: 3.5,
        preSleepStrain: preSleep,
        strainTarget: 6.0,
        wakeTs: wakeTs,
        now: DateTime(2026, 12, 16, 9, 13),
      );

      expect(reading.preSleepStrain, closeTo(3.4, 0.001));
      // Additive subtraction in net-TRIMP space: u(3.5) - u(3.4) reflects the
      // higher marginal TRIMP cost at 3.4..3.5 (~0.154 vs linear 0.1).
      expect(reading.strainValue, closeTo(0.1545, 0.005));
      expect(reading.strainValue!, greaterThan(0.1));
      // 8 minutes after waking with tiny post-wake strain: battery stays ~67..68!
      expect(reading.score, greaterThanOrEqualTo(reading.morningCharge! - 2));
    });

    test('sleep recharge reflects real hypnogram stages (deep > light, awake dips)',
        () {
      final reading = computeBodyBattery(
        readiness: 85,
        strain: 0.0,
        wakeTs: DateTime(2026, 12, 16, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 16, 7, 5),
      );

      // 01:00..03:00 Deep, 03:00..04:00 Awake interruption, 04:00..07:00 Light
      final stages = <int, BatterySleepStage>{
        for (var m = 60; m < 180; m++) m: BatterySleepStage.deep,
        for (var m = 180; m < 240; m++) m: BatterySleepStage.awake,
        for (var m = 240; m <= 420; m++) m: BatterySleepStage.light,
      };
      final curve = computeBodyBatteryCurve(
        reading: reading,
        restingHr: 55,
        sleepStageByMinute: stages,
        periods: const [
          BodyBatteryPeriod(startMin: 60, endMin: 420, isSleep: true),
        ],
        maxMinute: 425,
      );

      final deepGainPerHour = (curve[180].value - curve[60].value) / 2.0;
      final awakeDelta = curve[240].value - curve[180].value;
      final lightGainPerHour = (curve[420].value - curve[240].value) / 3.0;

      expect(deepGainPerHour, greaterThan(lightGainPerHour * 1.5));
      expect(awakeDelta, lessThanOrEqualTo(0));
      expect(curve[420].value, reading.morningCharge);
    });

    test('daytime drain concentrates on real strain/zone effort while quiet rest stays nearly flat',
        () {
      final reading = computeBodyBattery(
        readiness: 90,
        strain: 12.0,
        strainTarget: 14.0,
        wakeTs: DateTime(2026, 12, 16, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 16, 19, 0),
      );

      // Calm rest 08:00..11:00 (Z0, 60 bpm), intense run 12:00..13:00 (Z4, 165 bpm, strain 0->12),
      // calm rest 14:00..18:00 (Z0, 60 bpm).
      final hr = <int, int>{
        for (var m = 421; m <= 1140; m++) m: (m >= 720 && m <= 780) ? 165 : 60,
      };
      final zones = <int, int>{
        for (var m = 421; m <= 1140; m++) m: (m >= 720 && m <= 780) ? 4 : 0,
      };
      final strainCurve = <int, double>{
        for (var m = 421; m < 720; m++) m: 0.0,
        for (var m = 720; m <= 780; m++) m: 12.0 * ((m - 720) / 60.0),
        for (var m = 781; m <= 1140; m++) m: 12.0,
      };

      final curve = computeBodyBatteryCurve(
        reading: reading,
        restingHr: 58,
        hrByMinute: hr,
        zoneByMinute: zones,
        strainByMinute: strainCurve,
        periods: const [
          BodyBatteryPeriod(startMin: 60, endMin: 420, isSleep: true),
          BodyBatteryPeriod(startMin: 720, endMin: 780, isWorkout: true),
        ],
        maxMinute: 1140,
      );

      final restDropPerHour = (curve[480].value - curve[660].value) / 3.0;
      final workoutDrop = curve[720].value - curve[780].value;
      // The 1-hour intense run absorbs almost all strain drain while 3h quiet rest barely moves.
      expect(workoutDrop, greaterThan(restDropPerHour * 10));
      expect(restDropPerHour, lessThanOrEqualTo(2.0));
      expect(curve.last.value, reading.score);
    });

    test('soft floor prevents midday hard-floor jump at endMin in curve', () {
      final wake = DateTime(2026, 12, 16, 7, 0);
      final reading = computeBodyBattery(
        readiness: 20,
        strain: 8.5,
        strainTarget: 14.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 16, 15, 0),
      );
      expect(reading.score, inInclusiveRange(14, 20));

      final curve = computeBodyBatteryCurve(
        reading: reading,
        restingHr: 58,
        periods: const [
          BodyBatteryPeriod(startMin: 60, endMin: 420, isSleep: true),
          BodyBatteryPeriod(startMin: 600, endMin: 660, isWorkout: true),
        ],
        maxMinute: 15 * 60,
      );

      final last = curve.last.value;
      final prev = curve[curve.length - 2].value;
      expect(last, reading.score);
      expect((last - prev).abs(), lessThanOrEqualTo(1));
    });
  });

  group('scientific model upgrades', () {
    test('strainToNetTrimpFraction maps 0->0, 21->1 and is strictly convex', () {
      expect(strainToNetTrimpFraction(0.0), 0.0);
      expect(strainToNetTrimpFraction(-2.0), 0.0);
      expect(strainToNetTrimpFraction(double.nan), 0.0);
      expect(strainToNetTrimpFraction(21.0), closeTo(1.0, 1e-9));
      expect(strainToNetTrimpFraction(25.0), closeTo(1.0, 1e-9));

      final lowStep =
          strainToNetTrimpFraction(3.0) - strainToNetTrimpFraction(0.0);
      final highStep =
          strainToNetTrimpFraction(17.0) - strainToNetTrimpFraction(14.0);
      expect(highStep, greaterThan(lowStep * 4));
    });

    test('post-wake subtraction is linear in net-TRIMP space, not raw strain', () {
      final wake = DateTime(2026, 12, 16, 8, 0);
      // Case A: 10.0 pre-sleep + total 15.0 -> postWakeU = u(15) - u(10)
      final highPre = computeBodyBattery(
        readiness: 80,
        strain: 15.0,
        preSleepStrain: 10.0,
        strainTarget: 14.0,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: wake,
      );
      // Raw linear subtraction would be 15.0 - 10.0 = 5.0; in convex Banister
      // net-TRIMP space u(15) - u(10) inverts to a much larger post-wake strain
      // (~12.4) because each unit at 10..15 carries far more impulse than 0..5.
      expect(highPre.strainValue, greaterThan(11.0));
      expect(highPre.strainValue, lessThan(15.0));

      final expectedU =
          strainToNetTrimpFraction(15.0) - strainToNetTrimpFraction(10.0);
      final targetU = strainToNetTrimpFraction(14.0);
      expect(highPre.strainDrain, closeTo(42.0 * (expectedU / targetU), 0.05));
    });

    test('Baevsky stressScore modulates awakeDrain (stress 20 < stress 80)', () {
      final wake = DateTime(2026, 12, 16, 7, 0);
      final now = DateTime(2026, 12, 16, 19, 0); // 12h awake
      final lowStress = computeBodyBattery(
        readiness: 80,
        strain: 5.0,
        stressScore: 20,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );
      final midStress = computeBodyBattery(
        readiness: 80,
        strain: 5.0,
        stressScore: 50,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );
      final highStress = computeBodyBattery(
        readiness: 80,
        strain: 5.0,
        stressScore: 80,
        wakeTs: wake.millisecondsSinceEpoch ~/ 1000,
        now: now,
      );

      expect(lowStress.awakeDrain, closeTo(12 * kAwakeDrainPerHour * 0.85, 0.01));
      expect(midStress.awakeDrain, closeTo(12 * kAwakeDrainPerHour * 1.00, 0.01));
      expect(highStress.awakeDrain, greaterThan(midStress.awakeDrain));
      expect(lowStress.awakeDrain, lessThan(highStress.awakeDrain));
      expect(lowStress.score!, greaterThan(highStress.score!));
    });

    test('Borbély Process S: on uniform-stage 8h sleep, first 2h gain > last 2h gain',
        () {
      final reading = computeBodyBattery(
        readiness: 90,
        sleepMin: 480,
        sleepNeedMin: 480,
        strain: 0.0,
        wakeTs: DateTime(2026, 12, 16, 8, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 16, 8, 5),
      );
      // Uniform Light stage across all 8 hours (00:00..08:00 -> min 0..480)
      final stages = <int, BatterySleepStage>{
        for (var m = 0; m <= 480; m++) m: BatterySleepStage.light,
      };
      final curve = computeBodyBatteryCurve(
        reading: reading,
        restingHr: 55,
        sleepStageByMinute: stages,
        periods: const [
          BodyBatteryPeriod(startMin: 0, endMin: 480, isSleep: true),
        ],
        maxMinute: 485,
      );

      final first2hGain = curve[120].value - curve[0].value;
      final last2hGain = curve[480].value - curve[360].value;
      expect(first2hGain, greaterThan(last2hGain));
      expect(curve[480].value, reading.morningCharge);
    });

    test('parseDaytimeHrvByMinute parses 10-min bins and tolerates malformed input',
        () {
      final dayStart = DateTime(2026, 12, 16, 0, 0).millisecondsSinceEpoch ~/ 1000;
      final dayEnd = DateTime(2026, 12, 17, 0, 0).millisecondsSinceEpoch ~/ 1000;

      expect(parseDaytimeHrvByMinute(null, dayStartSec: dayStart, dayEndSec: dayEnd), isEmpty);
      expect(parseDaytimeHrvByMinute('bad', dayStartSec: dayStart, dayEndSec: dayEnd), isEmpty);
      expect(parseDaytimeHrvByMinute({'timeline': 'bad'}, dayStartSec: dayStart, dayEndSec: dayEnd), isEmpty);
      expect(
        parseDaytimeHrvByMinute(
          {
            'timeline': [
              {'t': dayStart + 10 * 60, 'rmssd': 0}, // invalid <= 0
              {'t': dayStart + 20 * 60, 'rmssd': double.nan}, // invalid NaN
              'not-a-map',
            ],
          },
          dayStartSec: dayStart,
          dayEndSec: dayEnd,
        ),
        isEmpty,
      );

      // Valid reading at minute 60 (10:00? 01:00) in unix seconds, plus one in ms
      final parsed = parseDaytimeHrvByMinute(
        {
          'timeline': [
            {'t': dayStart + 60 * 60, 'rmssd': 48.5},
            {'t': (dayStart + 120 * 60) * 1000, 'rmssd': 62.0},
            {'t': dayStart - 600, 'rmssd': 50.0}, // out of day window
          ],
        },
        dayStartSec: dayStart,
        dayEndSec: dayEnd,
      );

      // Minute 60 -> 55..64 inclusive
      for (var m = 55; m <= 64; m++) {
        expect(parsed[m], 48.5);
      }
      expect(parsed[54], isNull);
      expect(parsed[65], isNull);

      // Minute 120 (from ms timestamp) -> 115..124 inclusive
      for (var m = 115; m <= 124; m++) {
        expect(parsed[m], 62.0);
      }
    });

    test('daytime HRV + 20-min calm streak flattens quiet rest drain relative to stressed period',
        () {
      final reading = computeBodyBattery(
        readiness: 85,
        strain: 0.0,
        stressScore: 50,
        wakeTs: DateTime(2026, 12, 16, 7, 0).millisecondsSinceEpoch ~/ 1000,
        now: DateTime(2026, 12, 16, 15, 0),
      );
      // 08:00..10:00 (480..600): calm rest (bpm = rhr+2, high HRV >= nocturnal)
      // 11:00..13:00 (660..780): physiological stress (bpm = rhr+12, low HRV 0.45*nocturnal)
      final hr = <int, int>{
        for (var m = 421; m <= 900; m++) m: (m >= 660 && m <= 780) ? 70 : 57,
      };
      final hrv = <int, double>{
        for (var m = 480; m <= 600; m++) m: 60.0,
        for (var m = 660; m <= 780; m++) m: 25.0,
      };
      final curve = computeBodyBatteryCurve(
        reading: reading,
        restingHr: 55,
        hrByMinute: hr,
        daytimeHrvByMinute: hrv,
        nocturnalRmssd: 60.0,
        periods: const [
          BodyBatteryPeriod(startMin: 60, endMin: 420, isSleep: true),
        ],
        maxMinute: 900,
      );

      final calmDrop = curve[500].value - curve[600].value; // after 20-min calm warmup
      final stressedDrop = curve[660].value - curve[780].value;
      expect(calmDrop, lessThan(stressedDrop));
      expect(curve.last.value, reading.score);
    });
  });
}
