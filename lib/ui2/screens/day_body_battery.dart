// Interactive 24h Body Battery / BioCharge timeline screen.
//
// Shows in the foreground:
//  • Hero minute-by-minute Body Battery chart (5..100) with zone-coloured curve,
//    coloured background bands for sleep, naps, workouts, and semi-transparent
//    dashed bands for unconfirmed suggestions.
//  • Minute-by-minute scrubbing, zoom (24h / 12h / 6h / 3h / 1h), and 24h
//    minimap pan bar.
//  • Inline Confirm / Edit / Discard controls when unconfirmed suggestions exist.
//  • Activity & Sleep impact list (with battery delta per period; tap to jump).
//  • Transparent morning-vs-drain Body Battery breakdown.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../compute/body_battery.dart';
import '../../compute/manual_session.dart'
    show ManualWindowErrorMessage, ManualWindowException;
import '../../data/day_label.dart' show todayLabel;
import '../../data/local_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/activity_suggestion.dart';
import '../../state/app_state.dart';
import '../activity/catalogue.dart' show activityByName;
import '../ui2.dart';
import 'day_heart_rate.dart'
    show
        DayHrBand,
        DayHrBandKind,
        DayHrData,
        bandAtMinute,
        computeZoomWindow,
        formatMinuteClock,
        kHrZoomSpansMin,
        panZoomWindow;
import 'detected_activities.dart'
    show ActivityProposalCard, NapProposalEditor, themedActivityRoute;
import 'home_screen.dart' show HomeData, prettyDay, repoOf;
import 'log_workout.dart' show LogWorkout, bumpInsights;
import 'metric_detail.dart' show dayNavRow, detailScaffold;

class DayBodyBatteryData {
  final String? day;
  final List<String> days;
  final bool isToday;
  final BodyBatteryReading reading;
  final List<MinuteBatteryPoint> curve;
  final List<DayHrBand> bands;
  final List<ActivitySuggestion> suggestions;
  final Map<int, BatterySleepStage> sleepStageByMinute;
  final Map<int, int> hrByMinute;
  final Map<int, int> zoneByMinute;
  final int? restingHr;
  final MinuteBatteryPoint? minPoint;
  final MinuteBatteryPoint? maxPoint;

  const DayBodyBatteryData({
    this.day,
    this.days = const [],
    this.isToday = true,
    this.reading = const BodyBatteryReading.absent(),
    this.curve = const [],
    this.bands = const [],
    this.suggestions = const [],
    this.sleepStageByMinute = const {},
    this.hrByMinute = const {},
    this.zoneByMinute = const {},
    this.restingHr,
    this.minPoint,
    this.maxPoint,
  });

  static Future<DayBodyBatteryData> load(
    LocalRepository repo, {
    String? want,
    AppLocalizations? l,
  }) async {
    final hrData = await DayHrData.load(repo, want: want);
    final day = hrData.day;
    final today = todayLabel();
    final isToday = day == null || day == today;

    final home = isToday
        ? await HomeData.load(repo, l)
        : await HomeData.loadForDay(repo, day, l);

    final dayDt = day == null ? null : DateTime.tryParse(day);
    final dayStartSec = dayDt != null
        ? DateTime(dayDt.year, dayDt.month, dayDt.day).millisecondsSinceEpoch ~/
            1000
        : 0;
    final dayEndSec = dayDt != null
        ? DateTime(dayDt.year, dayDt.month, dayDt.day + 1)
                .millisecondsSinceEpoch ~/
            1000
        : 0;

    Map<int, BatterySleepStage> sleepStageByMinute = const {};
    Map<int, double> strainByMinute = const {};
    Map<int, int> zoneByMinute = const {};
    Map<int, double> daytimeHrvByMinute = const {};
    double? stressScore;
    double? nocturnalRmssd;

    if (day != null && dayEndSec > dayStartSec) {
      await repo.sharingDayReads(() async {
        try {
          final sleepV2 = await repo.getDaySleepV2(day);
          sleepStageByMinute = parseSleepStagesByMinute(
            sleepV2['hypnogram'],
            dayStartSec: dayStartSec,
            dayEndSec: dayEndSec,
          );
        } catch (_) {}
        try {
          final strainData = await repo.getDayStrain(day);
          strainByMinute = parseStrainCurveByMinute(
            strainData['curve'],
            dayStartSec: dayStartSec,
            dayEndSec: dayEndSec,
          );
          zoneByMinute = parseZoneTimelineByMinute(
            strainData['zone_timeline'],
            dayStartSec: dayStartSec,
            dayEndSec: dayEndSec,
          );
        } catch (_) {}
        try {
          final stressData = await repo.getDayStress(day);
          final stressBlk = stressData['stress'];
          if (stressBlk is Map) {
            stressScore = (stressBlk['score'] as num?)?.toDouble();
            nocturnalRmssd = (stressBlk['rmssd'] as num?)?.toDouble();
          }
          daytimeHrvByMinute = parseDaytimeHrvByMinute(
            stressData['daytime_hrv'],
            dayStartSec: dayStartSec,
            dayEndSec: dayEndSec,
          );
        } catch (_) {}
      });
    }

    final now = DateTime.now();
    final reading = computeBodyBattery(
      readiness: home.readiness.value?.toDouble(),
      sleepMin: home.sleepMin.value?.toDouble(),
      sleepNeedMin: home.sleepNeedMin.value?.toDouble(),
      strain: home.strain.value?.toDouble(),
      preSleepStrain: home.preSleepStrain,
      strainTarget: (home.strainTarget?['value'] as num?)?.toDouble(),
      stressScore: stressScore ?? home.stressScore,
      napMin: home.napMin,
      wakeTs: home.wakeTs,
      now: now,
      isPastDay: !isToday,
      carryOver: isToday ? home.batteryCarryOver : null,
    );

    final hrByMinute = <int, int>{
      for (final pt in hrData.points) pt.minuteOfDay: pt.bpm,
    };
    final periods = <BodyBatteryPeriod>[
      for (final b in hrData.bands)
        if (!b.isSuggested)
          BodyBatteryPeriod(
            startMin: b.startMin,
            endMin: b.endMin,
            isSleep: b.kind == DayHrBandKind.sleep,
            isNap: b.kind == DayHrBandKind.nap,
            isWorkout: b.kind == DayHrBandKind.workout,
          ),
    ];

    final maxMinute = isToday ? (now.hour * 60 + now.minute) : 1439;
    final curve = computeBodyBatteryCurve(
      reading: reading,
      hrByMinute: hrByMinute,
      restingHr: hrData.restingHr,
      periods: periods,
      sleepStageByMinute: sleepStageByMinute,
      strainByMinute: strainByMinute,
      zoneByMinute: zoneByMinute,
      daytimeHrvByMinute: daytimeHrvByMinute,
      nocturnalRmssd: nocturnalRmssd,
      maxMinute: maxMinute,
    );

    MinuteBatteryPoint? minP;
    MinuteBatteryPoint? maxP;
    for (final pt in curve) {
      if (minP == null || pt.value < minP.value) minP = pt;
      // Tie-break `>=` so the wake-up peak (end of sleep) is reported instead
      // of the first minute that rounded to the morning charge.
      if (maxP == null || pt.value >= maxP.value) maxP = pt;
    }

    return DayBodyBatteryData(
      day: day,
      days: hrData.days,
      isToday: isToday,
      reading: reading,
      curve: curve,
      bands: hrData.bands,
      suggestions: hrData.suggestions,
      sleepStageByMinute: sleepStageByMinute,
      hrByMinute: hrByMinute,
      zoneByMinute: zoneByMinute,
      restingHr: hrData.restingHr,
      minPoint: minP,
      maxPoint: maxP,
    );
  }
}

class DayBodyBatteryScreen extends StatefulWidget {
  final String? day;
  const DayBodyBatteryScreen({super.key, this.day});

  @override
  State<DayBodyBatteryScreen> createState() => _DayBodyBatteryScreenState();
}

class _DayBodyBatteryScreenState extends State<DayBodyBatteryScreen>
    with RevisionReload {
  String? _want;
  DayBodyBatteryData? _data;
  int? _selectedMin;
  double _viewStartMin = 0.0;
  double _viewEndMin = 1440.0;
  bool _busy = false;
  String? _actionError;

  double get _viewSpanMin => (_viewEndMin - _viewStartMin).clamp(60.0, 1440.0);
  bool get _isZoomed => _viewSpanMin < 1439.5;

  @override
  void initState() {
    super.initState();
    _want = widget.day;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void reload() {
    if (!_busy) _load();
  }

  Future<void> _load() async {
    final repo = repoOf(context);
    if (repo == null) return;
    final l = AppLocalizations.of(context);
    final d = await DayBodyBatteryData.load(repo, want: _want, l: l);
    if (!mounted) return;
    setState(() {
      _data = d;
      if (_selectedMin == null && d.curve.isNotEmpty) {
        _selectedMin = d.curve.last.minuteOfDay;
      } else if (d.curve.isNotEmpty &&
          _selectedMin != null &&
          _selectedMin! > d.curve.last.minuteOfDay) {
        _selectedMin = d.curve.last.minuteOfDay;
      }
    });
  }

  void _pickDay(String? day) {
    setState(() {
      _want = day;
      _selectedMin = null;
      _viewStartMin = 0.0;
      _viewEndMin = 1440.0;
      _actionError = null;
    });
    _load();
  }

  void _setZoomSpan(double spanMin, List<MinuteBatteryPoint> curve) {
    final anchor = _selectedMin?.toDouble() ??
        (curve.isNotEmpty ? curve.last.minuteOfDay.toDouble() : 720.0);
    final win = computeZoomWindow(spanMin: spanMin, centerMin: anchor);
    setState(() {
      _viewStartMin = win.startMin;
      _viewEndMin = win.endMin;
    });
  }

  void _stepZoom(int direction, List<MinuteBatteryPoint> curve) {
    var idx = 0;
    var bestDiff = double.infinity;
    for (var i = 0; i < kHrZoomSpansMin.length; i++) {
      final diff = (kHrZoomSpansMin[i] - _viewSpanMin).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        idx = i;
      }
    }
    final nextIdx = (idx + direction).clamp(0, kHrZoomSpansMin.length - 1);
    _setZoomSpan(kHrZoomSpansMin[nextIdx], curve);
  }

  void _panByFraction(double fraction) {
    if (!_isZoomed) return;
    final win = panZoomWindow(
      startMin: _viewStartMin,
      endMin: _viewEndMin,
      deltaMin: _viewSpanMin * fraction,
    );
    setState(() {
      _viewStartMin = win.startMin;
      _viewEndMin = win.endMin;
    });
  }

  void _panToCenter(double centerMin) {
    if (!_isZoomed) return;
    final win = computeZoomWindow(spanMin: _viewSpanMin, centerMin: centerMin);
    setState(() {
      _viewStartMin = win.startMin;
      _viewEndMin = win.endMin;
    });
  }

  void _jumpToBand(DayHrBand band) {
    final mid = ((band.startMin + band.endMin) ~/ 2).clamp(0, 1439);
    setState(() {
      _selectedMin = mid;
      if (_isZoomed) {
        final win = computeZoomWindow(
          spanMin: _viewSpanMin,
          centerMin: mid.toDouble(),
        );
        _viewStartMin = win.startMin;
        _viewEndMin = win.endMin;
      }
    });
  }

  Future<void> _actSuggestion(
    ActivitySuggestion s, {
    bool discard = false,
    int? start,
    int? end,
  }) async {
    if (_busy) return;
    final repo = repoOf(context);
    if (repo == null) return;
    final l = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _actionError = null;
    });
    String? error;
    try {
      if (discard) {
        await repo.discardActivity(s);
      } else {
        await repo.confirmActivity(
          s,
          startTs: start,
          endTs: end,
          workoutType: activityByName(s.sport)?.typeKey ?? 'other',
        );
      }
    } on ActivityReviewException catch (e) {
      error = e.message;
    } on ManualWindowException catch (e) {
      error = e.error.message;
    } catch (_) {
      error = l?.logWorkoutCouldNotSave ?? 'Could not save that — try again.';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    bumpInsights(context);
    await _load();
    if (mounted && error != null) setState(() => _actionError = error);
  }

  Future<void> _editSuggestion(ActivitySuggestion s) async {
    final l = AppLocalizations.of(context);
    if (s.kind == ActivityKind.workout) {
      await Navigator.of(context).push<bool>(
        themedActivityRoute(
          LogWorkout(
            suggestion: s,
            start: DateTime.fromMillisecondsSinceEpoch(s.startTs * 1000),
            end: DateTime.fromMillisecondsSinceEpoch(s.endTs * 1000),
            activity: activityByName(s.sport),
            title: l?.activityEditWorkout ?? 'Edit workout',
          ),
        ),
      );
      if (mounted) {
        bumpInsights(context);
        await _load();
      }
    } else {
      final result = await Navigator.of(context).push<(int, int)>(
        themedActivityRoute(NapProposalEditor(suggestion: s)),
      );
      if (result != null && mounted) {
        await _actSuggestion(s, start: result.$1, end: result.$2);
      }
    }
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final d = _data;
    final app = c.watch<AppState>();
    final title = 'Batteria';

    if (d == null) {
      return detailScaffold(
        c,
        title,
        const [
          SizedBox(height: 200, child: Center(child: CircularProgressIndicator())),
        ],
        sub: 'ANDAMENTO NELLA GIORNATA',
      );
    }

    final reading = d.reading;
    final curve = d.curve;
    final selMin = (_selectedMin ?? (curve.isNotEmpty ? curve.last.minuteOfDay : 0))
        .clamp(0, 1439);
    final selectedPoint = curve.isNotEmpty && selMin < curve.length
        ? curve[selMin]
        : (curve.isNotEmpty ? curve.last : null);
    final activeBand = bandAtMinute(d.bands, selMin);

    final shownVal = selectedPoint?.value ?? reading.score;
    final shownZone = shownVal == null ? null : _zoneOf(shownVal);
    final accent = shownZone != null ? _accentFor(shownZone) : C.green;

    final confirmedPeriods = [
      for (final b in d.bands)
        if (!b.isSuggested) b,
    ];

    return detailScaffold(
      c,
      title,
      [
        // ── Day Switcher (< Oggi >) ──
        if (d.days.length >= 2) ...dayNavRow(d.day, d.days, _pickDay),

        // ── HERO CHART CARD IN PRIMO PIANO ──
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(LucideIcons.zap, size: 15, color: p.on(accent)),
                            const SizedBox(width: S.x1),
                            Text(
                              'BATTERIA NEL TEMPO',
                              style: F.over.copyWith(color: p.ink3),
                            ),
                            if (reading.isCarryOver) ...[
                              const SizedBox(width: S.x2),
                              const Pill('PRE-SONNO', C.indigo),
                            ],
                          ],
                        ),
                        const SizedBox(height: S.x1),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              shownVal != null ? '$shownVal' : '—',
                              style: F.n48.copyWith(color: p.ink),
                            ),
                            const SizedBox(width: S.x2),
                            Text('/ 100', style: F.body.copyWith(color: p.ink3)),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (shownZone != null)
                        Pill(
                          _statusLabel(shownZone),
                          accent,
                          icon: _statusIcon(shownZone),
                        ),
                      if (selectedPoint != null) ...[
                        const SizedBox(height: S.x2),
                        Text(
                          'alle ${formatMinuteClock(selectedPoint.minuteOfDay)}',
                          style: F.cap.copyWith(
                            color: p.ink2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),

              const SizedBox(height: S.x2),
              SizedBox(
                height: 32,
                width: double.infinity,
                child: Builder(builder: (c) {
                  final ctx = _minuteContextPill(
                    stage: d.sleepStageByMinute[selMin],
                    bpm: d.hrByMinute[selMin],
                    zone: d.zoneByMinute[selMin],
                    rhr: d.restingHr,
                    isSleep: activeBand?.kind == DayHrBandKind.sleep,
                  );
                  if (activeBand == null && ctx == null) {
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Trascina sul grafico per esplorare ogni minuto',
                        style: F.cap.copyWith(color: p.ink3),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  }
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        if (activeBand != null) ...[
                          Pill(
                            '${activeBand.isSuggested ? 'Suggerito: ' : ''}${activeBand.label} · '
                            '${formatMinuteClock(activeBand.startMin)}–${formatMinuteClock(activeBand.endMin)}',
                            _bandColor(activeBand.kind),
                            icon: _bandIcon(activeBand.kind),
                          ),
                          if (ctx != null) const SizedBox(width: S.x2),
                        ],
                        if (ctx != null)
                          Pill(ctx.label, ctx.color, icon: ctx.icon),
                      ],
                    ),
                  );
                }),
              ),

              const SizedBox(height: S.x3),

              if (curve.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(S.x4),
                  decoration: BoxDecoration(
                    color: p.card2,
                    borderRadius: R.rMd,
                  ),
                  child: Text(
                    d.isToday
                        ? 'Sincronizza la band per vedere il grafico della batteria di oggi.'
                        : 'Nessun dato di Recovery o sonno per questa giornata.',
                    style: F.body.copyWith(color: p.ink2),
                  ),
                )
              else ...[
                // ── Interactive Scrubbable 24h Body Battery Chart ──
                _BatteryChartBox(
                  curve: curve,
                  bands: d.bands,
                  selectedMin: selMin,
                  viewStartMin: _viewStartMin,
                  viewEndMin: _viewEndMin,
                  onScrubMinute: (m) => setState(() => _selectedMin = m),
                ),
                const SizedBox(height: S.x3),

                // ── Zoom Controls (24h / 12h / 6h / 3h / 1h + -/+) ──
                _BatteryZoomBar(
                  viewSpanMin: _viewSpanMin,
                  isZoomed: _isZoomed,
                  onSelectSpan: (s) => _setZoomSpan(s, curve),
                  onZoomOut: () => _stepZoom(-1, curve),
                  onZoomIn: () => _stepZoom(1, curve),
                  onPanLeft: () => _panByFraction(-0.45),
                  onPanRight: () => _panByFraction(0.45),
                ),

                // ── 24h Minimap Pan Bar when zoomed ──
                if (_isZoomed) ...[
                  const SizedBox(height: S.x2),
                  _BatteryMinimapBar(
                    viewStartMin: _viewStartMin,
                    viewEndMin: _viewEndMin,
                    bands: d.bands,
                    onPanCenter: _panToCenter,
                  ),
                ],

                const SizedBox(height: S.x3),
                _BatteryLegendRow(hasSuggestions: d.suggestions.isNotEmpty),
              ],
            ],
          ),
        ),

        // ── Action error banner if suggestion review failed ──
        if (_actionError != null) ...[
          const SizedBox(height: S.x3),
          StatusCard(
            'Impossibile completare',
            _actionError!,
            icon: LucideIcons.circleAlert,
          ),
        ],

        // ── Pending unconfirmed suggestions directly reviewable from chart ──
        if (d.suggestions.isNotEmpty) ...[
          const SizedBox(height: S.x3),
          for (var i = 0; i < d.suggestions.length; i++) ...[
            if (i > 0) const SizedBox(height: S.x3),
            ActivityProposalCard(
              suggestion: d.suggestions[i],
              highlighted: activeBand?.suggestion?.id == d.suggestions[i].id,
              onConfirm: _busy ? null : () => _actSuggestion(d.suggestions[i]),
              onEdit: _busy ? null : () => _editSuggestion(d.suggestions[i]),
              onDiscard: _busy
                  ? null
                  : () => _actSuggestion(d.suggestions[i], discard: true),
            ),
          ],
        ],

        // ── Summary Stats: Partenza / Picco / Minimo ──
        if (!reading.isEmpty && curve.isNotEmpty) ...[
          const SizedBox(height: S.x3),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  d.day != null ? prettyDay(d.day, null) : 'Riepilogo giornata',
                  style: F.over.copyWith(color: p.ink3),
                ),
                const SizedBox(height: S.x3),
                Row(
                  children: [
                    Expanded(
                      child: _MiniStatTile(
                        label: 'PARTENZA',
                        value: '${reading.morningCharge}',
                        sub: reading.isEstimated
                            ? 'stima sonno'
                            : (reading.sleepMin != null
                                ? 'Recovery + Sonno'
                                : 'Recovery'),
                        accent: C.green,
                      ),
                    ),
                    const SizedBox(width: S.x2),
                    Expanded(
                      child: _MiniStatTile(
                        label: 'PICCO',
                        value: d.maxPoint != null ? '${d.maxPoint!.value}' : '—',
                        sub: d.maxPoint != null
                            ? 'alle ${formatMinuteClock(d.maxPoint!.minuteOfDay)}'
                            : '',
                        accent: C.blue,
                      ),
                    ),
                    const SizedBox(width: S.x2),
                    Expanded(
                      child: _MiniStatTile(
                        label: 'MINIMO',
                        value: d.minPoint != null ? '${d.minPoint!.value}' : '—',
                        sub: d.minPoint != null
                            ? 'alle ${formatMinuteClock(d.minPoint!.minuteOfDay)}'
                            : '',
                        accent: C.crimson,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],

        // ── Confirmed Activities & Sleep Impact List ──
        if (confirmedPeriods.isNotEmpty && curve.isNotEmpty) ...[
          const SizedBox(height: S.x3),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ATTIVITÀ E SONNO DELLA GIORNATA',
                  style: F.over.copyWith(color: p.ink3),
                ),
                const SizedBox(height: S.x2),
                for (var i = 0; i < confirmedPeriods.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: p.line),
                  _PeriodImpactRow(
                    band: confirmedPeriods[i],
                    delta: bodyBatterySpanDelta(
                      curve,
                      confirmedPeriods[i].startMin,
                      confirmedPeriods[i].endMin,
                    ),
                    onTap: () => _jumpToBand(confirmedPeriods[i]),
                  ),
                ],
              ],
            ),
          ),
        ],

        // ── Transparent Bilancio Batteria Breakdown Card ──
        if (!reading.isEmpty) ...[
          const SizedBox(height: S.x3),
          _BreakdownCard(reading: reading),
        ],

        if (!app.isConnected && d.isToday) ...[
          const SizedBox(height: S.x3),
          const StatusCard(
            'Band disconnessa',
            'Il grafico si aggiorna automaticamente a ogni sincronizzazione con la band.',
            icon: LucideIcons.bluetoothOff,
          ),
        ],
      ],
      sub: d.day != null ? prettyDay(d.day, null) : 'ANDAMENTO NELLA GIORNATA',
    );
  }
}

// ── Interactive Chart Box + CustomPainter ────────────────────────────────────

class _BatteryChartBox extends StatelessWidget {
  const _BatteryChartBox({
    required this.curve,
    required this.bands,
    required this.selectedMin,
    required this.viewStartMin,
    required this.viewEndMin,
    required this.onScrubMinute,
  });

  final List<MinuteBatteryPoint> curve;
  final List<DayHrBand> bands;
  final int selectedMin;
  final double viewStartMin;
  final double viewEndMin;
  final ValueChanged<int> onScrubMinute;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final span = (viewEndMin - viewStartMin).clamp(60.0, 1440.0);
    final normVal = ((selectedMin - viewStartMin) / span).clamp(0.0, 1.0);
    final pt = selectedMin < curve.length ? curve[selectedMin] : null;
    return Scrubber(
      value: normVal,
      label: 'Grafico batteria nelle 24 ore',
      describe: (v) {
        final m = (viewStartMin + v * span).round().clamp(0, 1439);
        final val = m < curve.length ? '${curve[m].value}/100' : '—';
        return '${formatMinuteClock(m)}: $val';
      },
      onChanged: (v) {
        final m = (viewStartMin + v * span).round().clamp(0, 1439);
        onScrubMinute(m);
      },
      child: SizedBox(
        height: 220,
        width: double.infinity,
        child: CustomPaint(
          painter: _BatteryTimelinePainter(
            curve: curve,
            bands: bands,
            selectedMin: pt?.minuteOfDay ?? selectedMin,
            viewStartMin: viewStartMin,
            viewEndMin: viewEndMin,
            p: p,
          ),
        ),
      ),
    );
  }
}

class _BatteryTimelinePainter extends CustomPainter {
  final List<MinuteBatteryPoint> curve;
  final List<DayHrBand> bands;
  final int selectedMin;
  final double viewStartMin;
  final double viewEndMin;
  final P p;

  const _BatteryTimelinePainter({
    required this.curve,
    required this.bands,
    required this.selectedMin,
    required this.viewStartMin,
    required this.viewEndMin,
    required this.p,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 32.0;
    const rightPad = 8.0;
    const topPad = 12.0;
    const bottomPad = 24.0;

    final plotLeft = leftPad;
    final plotRight = size.width - rightPad;
    final plotTop = topPad;
    final plotBottom = size.height - bottomPad;
    final plotW = math.max(1.0, plotRight - plotLeft);
    final plotH = math.max(1.0, plotBottom - plotTop);
    final span = (viewEndMin - viewStartMin).clamp(60.0, 1440.0);

    double xOf(double minute) => plotLeft + ((minute - viewStartMin) / span) * plotW;
    double yOf(double val) =>
        plotBottom - (val.clamp(0.0, 100.0) / 100.0) * plotH;

    // 1. Horizontal grid lines (0, 25, 50, 75, 100)
    final gridPaint = Paint()
      ..color = p.line.withValues(alpha: 0.65)
      ..strokeWidth = 1;
    for (final v in const [0, 25, 50, 75, 100]) {
      final y = yOf(v.toDouble());
      canvas.drawLine(Offset(plotLeft, y), Offset(plotRight, y), gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: '$v', style: F.over.copyWith(color: p.ink3)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(plotLeft - tp.width - 6, y - tp.height / 2));
    }

    // 2. Activity / sleep / nap / suggestion background bands (clipped to plot)
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(plotLeft, plotTop, plotRight, plotBottom));

    for (final b in bands) {
      if (b.endMin < viewStartMin || b.startMin > viewEndMin) continue;
      final x1 = xOf(b.startMin.toDouble()).clamp(plotLeft, plotRight);
      final x2 = xOf(b.endMin.toDouble()).clamp(plotLeft, plotRight);
      if (x2 - x1 < 1.0) continue;
      final baseCol = _bandColor(b.kind);
      final rect = Rect.fromLTRB(x1, plotTop, x2, plotBottom);
      canvas.drawRect(
        rect,
        Paint()..color = baseCol.withValues(alpha: b.isSuggested ? 0.13 : 0.22),
      );
      if (b.isSuggested) {
        final border = Paint()
          ..color = baseCol.withValues(alpha: 0.7)
          ..strokeWidth = 1.2
          ..style = PaintingStyle.stroke;
        _drawDashedVertical(canvas, x1, plotTop, plotBottom, border);
        _drawDashedVertical(canvas, x2, plotTop, plotBottom, border);
      }
    }

    // 3. Body Battery curve (area fill + zone-coloured stroke segments)
    if (curve.length >= 2) {
      final vis = [
        for (final pt in curve)
          if (pt.minuteOfDay >= viewStartMin - 2 &&
              pt.minuteOfDay <= viewEndMin + 2)
            pt,
      ];
      if (vis.length >= 2) {
        final area = Path()
          ..moveTo(xOf(vis.first.minuteOfDay.toDouble()), plotBottom);
        for (final pt in vis) {
          area.lineTo(
            xOf(pt.minuteOfDay.toDouble()),
            yOf(pt.value.toDouble()),
          );
        }
        area
          ..lineTo(xOf(vis.last.minuteOfDay.toDouble()), plotBottom)
          ..close();

        final fillPaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              C.green.withValues(alpha: 0.28),
              C.orange.withValues(alpha: 0.14),
              C.crimson.withValues(alpha: 0.04),
            ],
          ).createShader(Rect.fromLTRB(plotLeft, plotTop, plotRight, plotBottom));
        canvas.drawPath(area, fillPaint);

        // Draw smooth zone-coloured segments
        final segPaint = Paint()
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;
        for (var i = 1; i < vis.length; i++) {
          final a = vis[i - 1];
          final b = vis[i];
          segPaint.color = _accentFor(_zoneOf(b.value));
          canvas.drawLine(
            Offset(xOf(a.minuteOfDay.toDouble()), yOf(a.value.toDouble())),
            Offset(xOf(b.minuteOfDay.toDouble()), yOf(b.value.toDouble())),
            segPaint,
          );
        }
      }
    }

    // 4. Vertical scrub cursor + glowing point
    if (selectedMin >= viewStartMin && selectedMin <= viewEndMin) {
      final sx = xOf(selectedMin.toDouble());
      canvas.drawLine(
        Offset(sx, plotTop),
        Offset(sx, plotBottom),
        Paint()
          ..color = p.ink2.withValues(alpha: 0.55)
          ..strokeWidth = 1.2,
      );
      if (selectedMin < curve.length) {
        final pt = curve[selectedMin];
        final sy = yOf(pt.value.toDouble());
        final dotColor = _accentFor(_zoneOf(pt.value));
        canvas.drawCircle(
          Offset(sx, sy),
          8,
          Paint()..color = dotColor.withValues(alpha: 0.25),
        );
        canvas.drawCircle(Offset(sx, sy), 4.5, Paint()..color = dotColor);
        canvas.drawCircle(
          Offset(sx, sy),
          2.0,
          Paint()..color = p.card,
        );
      }
    }

    canvas.restore();

    // 5. X-axis time labels adapting to zoom level
    final stepMin = span <= 90
        ? 15
        : span <= 240
            ? 30
            : span <= 480
                ? 60
                : span <= 900
                    ? 180
                    : 360;
    final firstTick = (viewStartMin / stepMin).ceil() * stepMin;
    for (var m = firstTick; m <= viewEndMin; m += stepMin) {
      if (m > 1439) break;
      final tx = xOf(m.toDouble());
      final tp = TextPainter(
        text: TextSpan(
          text: formatMinuteClock(m),
          style: F.over.copyWith(color: p.ink3),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final left = (tx - tp.width / 2).clamp(plotLeft, plotRight - tp.width);
      tp.paint(canvas, Offset(left, plotBottom + 6));
    }
  }

  void _drawDashedVertical(
    Canvas canvas,
    double x,
    double top,
    double bottom,
    Paint paint,
  ) {
    const dash = 4.0;
    const gap = 4.0;
    var y = top;
    while (y < bottom) {
      canvas.drawLine(
        Offset(x, y),
        Offset(x, math.min(y + dash, bottom)),
        paint,
      );
      y += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _BatteryTimelinePainter old) =>
      old.curve != curve ||
      old.bands != bands ||
      old.selectedMin != selectedMin ||
      old.viewStartMin != viewStartMin ||
      old.viewEndMin != viewEndMin ||
      old.p.dark != p.dark;
}

// ── Zoom Bar & 24h Minimap Pan Bar ───────────────────────────────────────────

class _BatteryZoomBar extends StatelessWidget {
  const _BatteryZoomBar({
    required this.viewSpanMin,
    required this.isZoomed,
    required this.onSelectSpan,
    required this.onZoomOut,
    required this.onZoomIn,
    required this.onPanLeft,
    required this.onPanRight,
  });

  final double viewSpanMin;
  final bool isZoomed;
  final ValueChanged<double> onSelectSpan;
  final VoidCallback onZoomOut;
  final VoidCallback onZoomIn;
  final VoidCallback onPanLeft;
  final VoidCallback onPanRight;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Wrap(
      spacing: S.x2,
      runSpacing: S.x2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final span in kHrZoomSpansMin)
          Pressable(
            onTap: () => onSelectSpan(span),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: S.x3,
                vertical: S.x1,
              ),
              decoration: BoxDecoration(
                color: (viewSpanMin - span).abs() < 1
                    ? p.fill(C.green)
                    : p.card2,
                borderRadius: R.rPill,
                border: Border.all(
                  color: (viewSpanMin - span).abs() < 1
                      ? p.fill(C.green)
                      : p.line,
                ),
              ),
              child: Text(
                '${(span / 60).round()}h',
                style: F.cap.copyWith(
                  color: (viewSpanMin - span).abs() < 1
                      ? p.inkOnFill
                      : p.ink2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        Pressable(
          onTap: onZoomOut,
          semanticLabel: 'Riduci zoom',
          child: Icon(LucideIcons.zoomOut, size: 18, color: p.ink2),
        ),
        Pressable(
          onTap: onZoomIn,
          semanticLabel: 'Aumenta zoom',
          child: Icon(LucideIcons.zoomIn, size: 18, color: p.ink2),
        ),
        if (isZoomed) ...[
          Pressable(
            onTap: onPanLeft,
            semanticLabel: 'Sposta a sinistra',
            child: Icon(LucideIcons.chevronLeft, size: 18, color: p.ink),
          ),
          Pressable(
            onTap: onPanRight,
            semanticLabel: 'Sposta a destra',
            child: Icon(LucideIcons.chevronRight, size: 18, color: p.ink),
          ),
        ],
      ],
    );
  }
}

class _BatteryMinimapBar extends StatelessWidget {
  const _BatteryMinimapBar({
    required this.viewStartMin,
    required this.viewEndMin,
    required this.bands,
    required this.onPanCenter,
  });

  final double viewStartMin;
  final double viewEndMin;
  final List<DayHrBand> bands;
  final ValueChanged<double> onPanCenter;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final centerFrac =
        (((viewStartMin + viewEndMin) / 2.0) / 1440.0).clamp(0.0, 1.0);
    return Scrubber(
      value: centerFrac,
      label: 'Barra di scorrimento delle 24 ore',
      describe: (v) => formatMinuteClock((v * 1440.0).round().clamp(0, 1439)),
      onChanged: (v) => onPanCenter(v.clamp(0.0, 1.0) * 1440.0),
      child: Container(
        height: 22,
        width: double.infinity,
        decoration: BoxDecoration(
          color: p.card2,
          borderRadius: R.rSm,
          border: Border.all(color: p.line),
        ),
        child: CustomPaint(
          painter: _MinimapPainter(
            viewStartMin: viewStartMin,
            viewEndMin: viewEndMin,
            bands: bands,
            p: p,
          ),
        ),
      ),
    );
  }
}

class _MinimapPainter extends CustomPainter {
  final double viewStartMin;
  final double viewEndMin;
  final List<DayHrBand> bands;
  final P p;

  const _MinimapPainter({
    required this.viewStartMin,
    required this.viewEndMin,
    required this.bands,
    required this.p,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final b in bands) {
      final x1 = (b.startMin / 1440.0) * size.width;
      final x2 = (b.endMin / 1440.0) * size.width;
      canvas.drawRect(
        Rect.fromLTRB(x1, 3, x2, size.height - 3),
        Paint()..color = _bandColor(b.kind).withValues(alpha: 0.35),
      );
    }
    final vx1 = (viewStartMin / 1440.0) * size.width;
    final vx2 = (viewEndMin / 1440.0) * size.width;
    final rect = Rect.fromLTRB(vx1, 1, vx2, size.height - 1);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(R.sm)),
      Paint()..color = C.green.withValues(alpha: 0.25),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(R.sm)),
      Paint()
        ..color = p.on(C.green)
        ..strokeWidth = 1.5
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _MinimapPainter old) =>
      old.viewStartMin != viewStartMin ||
      old.viewEndMin != viewEndMin ||
      old.bands != bands ||
      old.p.dark != p.dark;
}

// ── Legend, Period Rows, Stats & Breakdown Card ──────────────────────────────

class _BatteryLegendRow extends StatelessWidget {
  const _BatteryLegendRow({required this.hasSuggestions});
  final bool hasSuggestions;

  @override
  Widget build(BuildContext c) {
    return Wrap(
      spacing: S.x3,
      runSpacing: S.x1,
      children: [
        const _LegendItem(color: C.indigo, label: 'Sonno'),
        const _LegendItem(color: C.teal, label: 'Riposino'),
        const _LegendItem(color: C.orange, label: 'Attività'),
        if (hasSuggestions)
          const _LegendItem(color: C.purple, label: 'Suggerito (da verificare)'),
      ],
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.7),
            borderRadius: R.rPill,
          ),
        ),
        const SizedBox(width: S.x1),
        Text(label, style: F.cap.copyWith(color: p.ink2)),
      ],
    );
  }
}

class _MiniStatTile extends StatelessWidget {
  const _MiniStatTile({
    required this.label,
    required this.value,
    required this.sub,
    required this.accent,
  });

  final String label;
  final String value;
  final String sub;
  final Color accent;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Container(
      padding: const EdgeInsets.all(S.x3),
      decoration: BoxDecoration(
        color: p.card2,
        borderRadius: R.rSm,
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: F.over.copyWith(color: p.ink3)),
          const SizedBox(height: S.x1),
          Text(value, style: F.t2.copyWith(color: p.on(accent))),
          if (sub.isNotEmpty)
            Text(
              sub,
              style: F.cap.copyWith(color: p.ink2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }
}

class _PeriodImpactRow extends StatelessWidget {
  const _PeriodImpactRow({
    required this.band,
    required this.delta,
    required this.onTap,
  });

  final DayHrBand band;
  final int? delta;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final col = _bandColor(band.kind);
    final d = delta;
    final deltaText = d == null
        ? null
        : d > 0
            ? '+$d'
            : '$d';
    final deltaCol = (d ?? 0) >= 0 ? C.green : C.crimson;

    return Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: S.x3),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: p.wash(col),
                borderRadius: R.rSm,
              ),
              child: Icon(_bandIcon(band.kind), size: 16, color: p.on(col)),
            ),
            const SizedBox(width: S.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    band.label,
                    style: F.body.copyWith(
                      color: p.ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${formatMinuteClock(band.startMin)} – ${formatMinuteClock(band.endMin)}',
                    style: F.cap.copyWith(color: p.ink2),
                  ),
                ],
              ),
            ),
            if (deltaText != null) Pill(deltaText, deltaCol),
          ],
        ),
      ),
    );
  }
}

class _BreakdownCard extends StatelessWidget {
  const _BreakdownCard({required this.reading});
  final BodyBatteryReading reading;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('BILANCIO BATTERIA', style: F.over.copyWith(color: p.ink3)),
          const SizedBox(height: S.x3),
          _BreakdownRow(
            icon: LucideIcons.sunrise,
            color: C.green,
            title: 'Ricarica notturna (partenza)',
            subtitle: reading.isEstimated
                ? 'Stimata dal sonno (Recovery non ancora disponibile)'
                : (reading.sleepMin != null
                    ? 'Basata su Recovery + Sonno (${reading.readinessValue!.round()}/100)'
                    : 'Ancorata alla Recovery ${reading.readinessValue!.round()}/100'),
            value: '+${reading.morningCharge}',
          ),
          Divider(height: S.x4, color: p.line),
          _BreakdownRow(
            icon: LucideIcons.flame,
            color: C.crimson,
            title: 'Consumo da Strain',
            subtitle: reading.strainValue != null
                ? 'Strain ${reading.strainValue!.toStringAsFixed(1)} su target ${reading.strainTargetValue.toStringAsFixed(1)}'
                    '${reading.preSleepStrain >= 0.1 ? ' (escluso ${reading.preSleepStrain.toStringAsFixed(1)} pre-sonno)' : ''}'
                : 'Nessuno strain registrato',
            value: '-${reading.strainDrain.round()}',
          ),
          Divider(height: S.x4, color: p.line),
          _BreakdownRow(
            icon: LucideIcons.clock,
            color: C.orange,
            title: 'Consumo di veglia',
            subtitle: '${reading.hoursAwake.toStringAsFixed(1)} ore sveglio',
            value: '-${reading.awakeDrain.round()}',
          ),
          if (reading.napMin > 0) ...[
            Divider(height: S.x4, color: p.line),
            _BreakdownRow(
              icon: LucideIcons.sparkles,
              color: C.teal,
              title: 'Recupero da riposini',
              subtitle: '${reading.napMin} min di nap registrati',
              value: '+${reading.napRecovery.round()}',
            ),
          ],
        ],
      ),
    );
  }
}

class _BreakdownRow extends StatelessWidget {
  const _BreakdownRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.value,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String value;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Row(
      children: [
        Icon(icon, size: 18, color: p.on(color)),
        const SizedBox(width: S.x3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600),
              ),
              Text(subtitle, style: F.cap.copyWith(color: p.ink2)),
            ],
          ),
        ),
        Text(
          value,
          style: F.head.copyWith(color: p.on(color)),
        ),
      ],
    );
  }
}

// ── Pure helpers ─────────────────────────────────────────────────────────────

BodyBatteryZone _zoneOf(int score) {
  if (score >= 65) return BodyBatteryZone.high;
  if (score >= 30) return BodyBatteryZone.medium;
  return BodyBatteryZone.low;
}

Color _accentFor(BodyBatteryZone z) => switch (z) {
      BodyBatteryZone.high => C.green,
      BodyBatteryZone.medium => C.orange,
      BodyBatteryZone.low => C.crimson,
    };

String _statusLabel(BodyBatteryZone z) => switch (z) {
      BodyBatteryZone.high => 'Carica alta',
      BodyBatteryZone.medium => 'In calo',
      BodyBatteryZone.low => 'Riserva',
    };

IconData _statusIcon(BodyBatteryZone z) => switch (z) {
      BodyBatteryZone.high => LucideIcons.batteryCharging,
      BodyBatteryZone.medium => LucideIcons.batteryMedium,
      BodyBatteryZone.low => LucideIcons.batteryLow,
    };

Color _bandColor(DayHrBandKind kind) => switch (kind) {
      DayHrBandKind.sleep => C.indigo,
      DayHrBandKind.nap => C.teal,
      DayHrBandKind.workout => C.orange,
      DayHrBandKind.suggestedNap => C.teal,
      DayHrBandKind.suggestedWorkout => C.purple,
    };

IconData _bandIcon(DayHrBandKind kind) => switch (kind) {
      DayHrBandKind.sleep => LucideIcons.moon,
      DayHrBandKind.nap => LucideIcons.coffee,
      DayHrBandKind.workout => LucideIcons.flame,
      DayHrBandKind.suggestedNap => LucideIcons.sparkles,
      DayHrBandKind.suggestedWorkout => LucideIcons.sparkles,
    };

({String label, Color color, IconData icon})? _minuteContextPill({
  required BatterySleepStage? stage,
  required int? bpm,
  required int? zone,
  required int? rhr,
  required bool isSleep,
}) {
  final hrTag = bpm != null ? ' · $bpm bpm' : '';
  if (stage != null) {
    return switch (stage) {
      BatterySleepStage.deep => (
          label: 'Profondo (ricarica max)$hrTag',
          color: C.indigo,
          icon: LucideIcons.moonStar,
        ),
      BatterySleepStage.rem => (
          label: 'REM (ricarica alta)$hrTag',
          color: C.purple,
          icon: LucideIcons.sparkles,
        ),
      BatterySleepStage.light => (
          label: 'Sonno leggero$hrTag',
          color: C.blue,
          icon: LucideIcons.moon,
        ),
      BatterySleepStage.awake => (
          label: 'Risveglio notturno$hrTag',
          color: C.orange,
          icon: LucideIcons.eye,
        ),
    };
  }
  if (isSleep) {
    if (bpm == null) return null;
    final calm = rhr == null || bpm <= rhr + 6;
    return (
      label: calm ? 'Sonno riposante$hrTag' : 'Sonno agitato$hrTag',
      color: calm ? C.indigo : C.orange,
      icon: LucideIcons.heartPulse,
    );
  }
  if (zone != null && zone >= 1) {
    final zName = switch (zone) {
      1 => 'Zona 1 · Leggero',
      2 => 'Zona 2 · Aerobico',
      3 => 'Zona 3 · Tempo',
      4 => 'Zona 4 · Soglia',
      _ => 'Zona 5 · Massimale',
    };
    return (
      label: '$zName$hrTag',
      color: zone >= 3 ? C.crimson : C.orange,
      icon: LucideIcons.flame,
    );
  }
  if (bpm == null) return null;
  final base = (rhr ?? 60);
  if (bpm <= base + 8) {
    return (
      label: 'Riposo$hrTag',
      color: C.green,
      icon: LucideIcons.heart,
    );
  }
  if (bpm >= base + 22) {
    return (
      label: 'Sforzo / stress$hrTag',
      color: C.orange,
      icon: LucideIcons.activity,
    );
  }
  return (
    label: 'Veglia attiva$hrTag',
    color: C.blue,
    icon: LucideIcons.heartPulse,
  );
}
