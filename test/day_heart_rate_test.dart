import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/models/activity_suggestion.dart';
import 'package:openstrap_edge/ui2/screens/day_heart_rate.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

void main() {
  group('DayHeartRate helpers', () {
    test('parseMinuteHrCurve deduplicates per minute and sorts chronologically', () {
      final t1 = DateTime(2026, 12, 15, 8, 15).millisecondsSinceEpoch ~/ 1000;
      final t2 = DateTime(2026, 12, 15, 8, 16).millisecondsSinceEpoch ~/ 1000;
      final t0 = DateTime(2026, 12, 15, 7, 30).millisecondsSinceEpoch ~/ 1000;

      final pts = parseMinuteHrCurve([
        {'t': t2, 'v': 74},
        {'t': t0, 'v': 58},
        {'t': t1, 'v': 66},
        {'t': t1, 'v': 68}, // overwrites same minute
        {'t': t2, 'v': 0}, // invalid bpm ignored
      ]);

      expect(pts, hasLength(3));
      expect(pts[0].minuteOfDay, 7 * 60 + 30);
      expect(pts[0].bpm, 58);
      expect(pts[1].minuteOfDay, 8 * 60 + 15);
      expect(pts[1].bpm, 68);
      expect(pts[2].minuteOfDay, 8 * 60 + 16);
      expect(pts[2].bpm, 74);
    });

    test('nearestMinuteHr returns exact minute and null across large gaps', () {
      final pts = <MinuteHrPoint>[
        (tsSec: 1, minuteOfDay: 480, bpm: 60),
        (tsSec: 2, minuteOfDay: 481, bpm: 62),
        (tsSec: 3, minuteOfDay: 600, bpm: 88),
      ];

      expect(nearestMinuteHr(pts, 481)?.bpm, 62);
      expect(nearestMinuteHr(pts, 482, maxDistanceMin: 2)?.bpm, 62);
      expect(nearestMinuteHr(pts, 540, maxDistanceMin: 2), isNull);
    });

    test('bandAtMinute prioritizes suggested activities over broader sleep bands', () {
      final sug = ActivitySuggestion(
        id: 'w-1',
        kind: ActivityKind.workout,
        startTs: 1000,
        endTs: 4600,
        status: ActivityReviewStatus.pending,
        revision: 0,
        details: const {'sport': 'Running'},
      );
      final bands = [
        const DayHrBand(
          kind: DayHrBandKind.sleep,
          startMin: 0,
          endMin: 420,
          label: 'Sonno',
        ),
        DayHrBand(
          kind: DayHrBandKind.suggestedWorkout,
          startMin: 1080,
          endMin: 1140,
          label: 'Running (da confermare)',
          suggestion: sug,
        ),
      ];

      expect(bandAtMinute(bands, 120)?.kind, DayHrBandKind.sleep);
      expect(bandAtMinute(bands, 1100)?.suggestion?.id, 'w-1');
      expect(bandAtMinute(bands, 600), isNull);
    });

    test('computeZoomWindow and panZoomWindow stay clamped inside [0, 1440]', () {
      final w1 = computeZoomWindow(spanMin: 180, centerMin: 60);
      expect(w1.startMin, 0);
      expect(w1.endMin, 180);

      final w2 = computeZoomWindow(spanMin: 180, centerMin: 1400);
      expect(w2.startMin, 1260);
      expect(w2.endMin, 1440);

      final pannedRight = panZoomWindow(
        startMin: w1.startMin,
        endMin: w1.endMin,
        deltaMin: 90,
      );
      expect(pannedRight.startMin, 90);
      expect(pannedRight.endMin, 270);

      final pannedPastStart = panZoomWindow(
        startMin: pannedRight.startMin,
        endMin: pannedRight.endMin,
        deltaMin: -500,
      );
      expect(pannedPastStart.startMin, 0);
      expect(pannedPastStart.endMin, 180);
    });
  });

  testWidgets('DayHeartRateScreen renders bands, pending proposal card, and steps minute-by-minute',
      (tester) async {
    final sugStart = DateTime(2026, 12, 15, 18, 0).millisecondsSinceEpoch ~/ 1000;
    final sugEnd = DateTime(2026, 12, 15, 18, 45).millisecondsSinceEpoch ~/ 1000;
    final suggestion = ActivitySuggestion(
      id: 'workout:1',
      kind: ActivityKind.workout,
      startTs: sugStart,
      endTs: sugEnd,
      status: ActivityReviewStatus.pending,
      revision: 0,
      details: const {'sport': 'Running', 'duration_min': 45, 'strain': 11.2},
    );

    final pts = <MinuteHrPoint>[
      (tsSec: 1000, minuteOfDay: 480, bpm: 58), // 08:00
      (tsSec: 1060, minuteOfDay: 481, bpm: 64), // 08:01
      (tsSec: 1120, minuteOfDay: 482, bpm: 79), // 08:02
    ];
    final data = DayHrData(
      day: '2026-12-15',
      days: const ['2026-12-15'],
      points: pts,
      restingHr: 54,
      avgHr: 67,
      minPoint: pts.first,
      maxPoint: pts.last,
      bands: [
        const DayHrBand(
          kind: DayHrBandKind.sleep,
          startMin: 0,
          endMin: 420,
          label: 'Sonno',
        ),
        DayHrBand(
          kind: DayHrBandKind.suggestedWorkout,
          startMin: 18 * 60,
          endMin: 18 * 60 + 45,
          label: 'Running (da confermare)',
          suggestion: suggestion,
        ),
      ],
      suggestions: [suggestion],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: DayHeartRateScreen(data: data),
      ),
    );

    expect(find.text('Battito del giorno'), findsOneWidget);
    expect(find.text('79'), findsWidgets);
    expect(find.textContaining('Sonno · 00:00–07:00'), findsOneWidget);
    expect(find.textContaining('Running (da confermare)'), findsOneWidget);

    // Step backward 1 minute from last sample (08:02 -> 08:01 -> 64 bpm).
    await tester.tap(find.text('-1m'));
    await tester.pump();
    expect(find.text('08:01'), findsOneWidget);
    expect(find.text('64'), findsOneWidget);

    // Scroll down to verify inline proposal review controls and summary stats.
    await tester.scrollUntilVisible(find.text('Confirm'), 200);
    expect(find.text('Confirm'), findsOneWidget);
    expect(find.text('Change sport'), findsOneWidget);
    expect(find.text('Not a workout'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('58'), 200);
    expect(find.text('58'), findsOneWidget);
    expect(find.text('67'), findsOneWidget);
  });

  test('liveHrSparkAxis enforces minimum 16 bpm span and expands when needed', () {
    final tight = liveHrSparkAxis([62, 63, 64]);
    expect(tight.max - tight.min, closeTo(16.0, 1e-6));
    expect(tight.min, lessThanOrEqualTo(62));
    expect(tight.max, greaterThanOrEqualTo(64));

    final wide = liveHrSparkAxis([55, 95]);
    expect(wide.max - wide.min, closeTo(44.0, 1e-6));
    expect(wide.min, lessThanOrEqualTo(55));
    expect(wide.max, greaterThanOrEqualTo(95));
  });

  testWidgets('Live (singoli) tab inspects individual readings and resets to Live',
      (tester) async {
    final t0 = DateTime(2026, 12, 17, 14, 10, 0).millisecondsSinceEpoch;
    final t1 = DateTime(2026, 12, 17, 14, 10, 1).millisecondsSinceEpoch;
    final t2 = DateTime(2026, 12, 17, 14, 10, 2).millisecondsSinceEpoch;

    final live = <LiveHrSample>[
      (atMs: t0, bpm: 61),
      (atMs: t1, bpm: 66),
      (atMs: t2, bpm: 73),
    ];

    const data = DayHrData(
      day: '2026-12-17',
      days: ['2026-12-17'],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: DayHeartRateScreen(data: data, liveSamples: live),
      ),
    );

    expect(find.text('Live (singoli)'), findsOneWidget);
    await tester.tap(find.text('Live (singoli)'));
    await tester.pump();

    expect(find.text('73'), findsOneWidget);
    expect(find.text('LIVE'), findsOneWidget);

    await tester.tap(find.text('-1'));
    await tester.pump();
    expect(find.text('66'), findsOneWidget);
    expect(find.text('14:10:01'), findsWidgets);
    expect(find.text('Lettura 2 di 3'), findsOneWidget);

    await tester.tap(find.text('-1'));
    await tester.pump();
    expect(find.text('61'), findsOneWidget);
    expect(find.text('14:10:00'), findsWidgets);
    expect(find.text('Lettura 1 di 3'), findsOneWidget);

    await tester.tap(find.text('Live'));
    await tester.pump();
    expect(find.text('73'), findsOneWidget);
    expect(find.text('LIVE'), findsOneWidget);
  });
}
