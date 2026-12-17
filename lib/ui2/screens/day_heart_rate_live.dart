import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui2.dart';

/// A single live heart-rate reading with its exact local arrival timestamp (ms).
typedef LiveHrSample = ({int atMs, int bpm});

/// Formats an epoch millisecond timestamp as local `HH:mm:ss`.
String formatClockSeconds(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final h = dt.hour.toString().padLeft(2, '0');
  final m = dt.minute.toString().padLeft(2, '0');
  final s = dt.second.toString().padLeft(2, '0');
  return '$h:$m:$s';
}

/// Interactive single-reading live heart-rate chart with tap/drag scrubbing.
class LiveHrScrubChart extends StatelessWidget {
  final List<LiveHrSample> samples;
  final int? selectedIndex;
  final ValueChanged<int> onSelectIndex;

  const LiveHrScrubChart({
    super.key,
    required this.samples,
    required this.selectedIndex,
    required this.onSelectIndex,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    const chartH = 220.0;
    final axis = liveHrSparkAxis(
      [for (final s in samples) s.bpm],
      minSpan: 16.0,
    );
    final yTicks = axis.tickValues;
    final denom = samples.length > 1 ? (samples.length - 1) : 1;
    final double? scrubFrac =
        selectedIndex != null ? (selectedIndex! / denom).clamp(0.0, 1.0) : null;

    final xTicks = <String>[
      formatClockSeconds(samples.first.atMs),
      if (samples.length >= 3)
        formatClockSeconds(samples[samples.length ~/ 2].atMs),
      formatClockSeconds(samples.last.atMs),
    ];

    return Column(
      children: [
        SizedBox(
          height: chartH,
          child: Row(
            children: [
              SizedBox(
                width: 30,
                height: chartH,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final v in yTicks)
                      Positioned(
                        right: 0,
                        top: ((1.0 - axis.t(v)) * chartH - 7.0)
                            .clamp(0.0, chartH - 14.0),
                        child: Text(
                          axis.format(v),
                          style: F.over.copyWith(color: p.ink3),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: S.x2),
              Expanded(
                child: Scrubber(
                  value: scrubFrac,
                  step: 1.0 / denom,
                  label: 'Grafico battiti singoli live',
                  describe: (frac) {
                    final idx = (frac * denom).round().clamp(0, samples.length - 1);
                    final s = samples[idx];
                    return '${formatClockSeconds(s.atMs)}, ${s.bpm} bpm';
                  },
                  onChanged: (frac) {
                    final idx = (frac * denom).round().clamp(0, samples.length - 1);
                    onSelectIndex(idx);
                  },
                  child: ClipRect(
                    child: CustomPaint(
                      painter: _LiveHrScrubPainter(
                        samples: samples,
                        axis: axis,
                        selectedIndex: selectedIndex,
                        lineColor: C.crimson,
                        gridColor: p.track,
                        cursorColor: p.ink2,
                        haloColor: p.card,
                      ),
                      size: Size.infinite,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: S.x2),
        Padding(
          padding: const EdgeInsets.only(left: 38),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final tick in xTicks)
                Text(tick, style: F.over.copyWith(color: p.ink3)),
            ],
          ),
        ),
      ],
    );
  }
}

class _LiveHrScrubPainter extends CustomPainter {
  final List<LiveHrSample> samples;
  final AxisSpec axis;
  final int? selectedIndex;
  final Color lineColor;
  final Color gridColor;
  final Color cursorColor;
  final Color haloColor;

  const _LiveHrScrubPainter({
    required this.samples,
    required this.axis,
    required this.selectedIndex,
    required this.lineColor,
    required this.gridColor,
    required this.cursorColor,
    required this.haloColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty || size.width <= 0 || size.height <= 0) return;
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1.0;

    for (final v in axis.tickValues) {
      final y = size.height - axis.t(v) * size.height;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final denom = samples.length > 1 ? (samples.length - 1).toDouble() : 1.0;
    const hPad = 4.0;
    final usableW = (size.width - hPad * 2).clamp(1.0, size.width);
    Offset pointAt(int i) {
      final x = hPad + (i / denom) * usableW;
      final y = size.height - axis.t(samples[i].bpm.toDouble()) * size.height;
      return Offset(x, y.clamp(4.0, size.height - 4.0));
    }

    final linePaint = Paint()
      ..style = PaintingStyle.stroke
      ..color = lineColor
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    final offsets = <Offset>[];
    for (var i = 0; i < samples.length; i++) {
      final pt = pointAt(i);
      offsets.add(pt);
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    if (offsets.length >= 2) {
      canvas.drawPath(path, linePaint);
    }

    final dotPaint = Paint()..color = lineColor;
    for (final pt in offsets) {
      canvas.drawCircle(pt, 2.4, dotPaint);
    }

    final sel = selectedIndex;
    if (sel != null && sel >= 0 && sel < offsets.length) {
      final pt = offsets[sel];
      canvas.drawLine(
        Offset(pt.dx, 0),
        Offset(pt.dx, size.height),
        Paint()
          ..color = cursorColor
          ..strokeWidth = 1.2,
      );
      canvas.drawCircle(pt, 6.0, Paint()..color = haloColor);
      canvas.drawCircle(pt, 4.0, Paint()..color = lineColor);
    }
  }

  @override
  bool shouldRepaint(covariant _LiveHrScrubPainter old) =>
      old.samples != samples ||
      old.selectedIndex != selectedIndex ||
      old.axis.min != axis.min ||
      old.axis.max != axis.max ||
      old.lineColor != lineColor ||
      old.gridColor != gridColor ||
      old.cursorColor != cursorColor ||
      old.haloColor != haloColor;
}

/// Step (`-1` / `+1`) and `Live` reset controls below [LiveHrScrubChart].
class LiveHrScrubControls extends StatelessWidget {
  final bool canStep;
  final bool isScrubbing;
  final ValueChanged<int> onStep;
  final VoidCallback onReset;

  const LiveHrScrubControls({
    super.key,
    required this.canStep,
    required this.isScrubbing,
    required this.onStep,
    required this.onReset,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Row(
      children: [
        Pressable(
          onTap: canStep ? () => onStep(-1) : null,
          semanticLabel: 'Lettura precedente',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
            decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.chevronLeft, size: 14, color: p.ink2),
                const SizedBox(width: S.x1),
                Text('-1', style: F.cap.copyWith(color: p.ink2)),
              ],
            ),
          ),
        ),
        const SizedBox(width: S.x2),
        Pressable(
          onTap: canStep ? () => onStep(1) : null,
          semanticLabel: 'Lettura successiva',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
            decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('+1', style: F.cap.copyWith(color: p.ink2)),
                const SizedBox(width: S.x1),
                Icon(LucideIcons.chevronRight, size: 14, color: p.ink2),
              ],
            ),
          ),
        ),
        const Spacer(),
        if (isScrubbing)
          Pressable(
            onTap: onReset,
            semanticLabel: 'Torna alla vista live',
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
              decoration: BoxDecoration(
                color: p.wash(C.crimson),
                borderRadius: R.rPill,
              ),
              child: Text(
                'Live',
                style: F.cap.copyWith(
                  color: p.on(C.crimson),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
