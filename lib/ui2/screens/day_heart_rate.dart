import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../compute/manual_session.dart'
    show ManualWindowErrorMessage, ManualWindowException;
import '../../data/day_label.dart' show todayLabel;
import '../../data/local_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/activity_suggestion.dart';
import '../../state/app_state.dart';
import '../activity/catalogue.dart' show activityByName;
import '../ui2.dart';
import 'detected_activities.dart'
    show ActivityProposalCard, NapProposalEditor, themedActivityRoute;
import 'day_heart_rate_live.dart';
import 'home_screen.dart' show go, prettyDay, repoOf;
import 'log_workout.dart' show LogWorkout, bumpInsights;
import 'metric_detail.dart'
    show MetricDetail, dayNavRow, detailLinkRow, detailScaffold, pickDay;

export 'day_heart_rate_live.dart' show LiveHrSample, formatClockSeconds;

/// A single 1-minute heart-rate point inside a calendar day.
typedef MinuteHrPoint = ({int tsSec, int minuteOfDay, int bpm});

/// Category of a background period band drawn behind the 24h heart-rate curve.
enum DayHrBandKind {
  sleep,
  nap,
  workout,
  suggestedNap,
  suggestedWorkout,
}

/// A timed period (sleep, nap, workout, or unconfirmed suggestion) projected
/// onto the displayed day's `[0, 1440]` minute axis.
@immutable
class DayHrBand {
  final DayHrBandKind kind;
  final int startMin;
  final int endMin;
  final String label;
  final ActivitySuggestion? suggestion;

  const DayHrBand({
    required this.kind,
    required this.startMin,
    required this.endMin,
    required this.label,
    this.suggestion,
  });

  bool get isSuggested => suggestion != null;

  bool containsMinute(int minuteOfDay) =>
      minuteOfDay >= startMin && minuteOfDay <= endMin;
}

/// Formats a minute-of-day (0..1439) as `HH:mm`.
String formatMinuteClock(int minuteOfDay) {
  final clamped = minuteOfDay.clamp(0, 1439);
  final h = clamped ~/ 60;
  final m = clamped % 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}

/// Parses `getDayHeart(date)['hr']` (`[{t, v}]`) into sorted, unique-per-minute
/// points anchored to local wall-clock minutes (0..1439).
List<MinuteHrPoint> parseMinuteHrCurve(Object? rawCurve) {
  if (rawCurve is! List) return const [];
  final byMin = <int, MinuteHrPoint>{};
  for (final item in rawCurve) {
    if (item is! Map) continue;
    final t = item['t'];
    final v = item['v'];
    if (t is! num || v is! num) continue;
    final bpm = v.round();
    if (bpm <= 0 || bpm > 260) continue;
    final tsSec = t.toInt();
    final dt = DateTime.fromMillisecondsSinceEpoch(tsSec * 1000);
    final mod = dt.hour * 60 + dt.minute;
    byMin[mod] = (tsSec: tsSec, minuteOfDay: mod, bpm: bpm);
  }
  final sortedKeys = byMin.keys.toList()..sort();
  return [for (final k in sortedKeys) byMin[k]!];
}

/// Finds the exact minute point matching [targetMinute], or the nearest point
/// within [maxDistanceMin] minutes. Returns null across gaps larger than
/// [maxDistanceMin] so off-wrist periods stay honest instead of inventing BPM.
MinuteHrPoint? nearestMinuteHr(
  List<MinuteHrPoint> points,
  int targetMinute, {
  int maxDistanceMin = 3,
}) {
  if (points.isEmpty) return null;
  var lo = 0;
  var hi = points.length - 1;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (points[mid].minuteOfDay < targetMinute) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  MinuteHrPoint best = points[lo];
  var bestDist = (best.minuteOfDay - targetMinute).abs();
  if (lo > 0) {
    final prev = points[lo - 1];
    final prevDist = (prev.minuteOfDay - targetMinute).abs();
    if (prevDist < bestDist) {
      best = prev;
      bestDist = prevDist;
    }
  }
  return bestDist <= maxDistanceMin ? best : null;
}

/// Returns the most relevant band covering [minuteOfDay], prioritizing
/// unconfirmed suggestions and workouts over broader sleep bands.
DayHrBand? bandAtMinute(List<DayHrBand> bands, int minuteOfDay) {
  DayHrBand? best;
  int rank(DayHrBandKind k) => switch (k) {
        DayHrBandKind.suggestedWorkout => 5,
        DayHrBandKind.suggestedNap => 4,
        DayHrBandKind.workout => 3,
        DayHrBandKind.nap => 2,
        DayHrBandKind.sleep => 1,
      };
  for (final b in bands) {
    if (!b.containsMinute(minuteOfDay)) continue;
    if (best == null || rank(b.kind) > rank(best.kind)) {
      best = b;
    }
  }
  return best;
}

/// Clamps an epoch-second interval `[startSec, endSec]` into minutes-of-day
/// `[0, 1440]` relative to [dayStartSec], returning null when outside the day.
({int startMin, int endMin})? clipSpanToDayMinutes(
  int startSec,
  int endSec,
  int dayStartSec,
  int dayEndSec,
) {
  if (endSec <= dayStartSec || startSec >= dayEndSec || endSec <= startSec) {
    return null;
  }
  final s = ((startSec - dayStartSec) / 60).round().clamp(0, 1440);
  final e = ((endSec - dayStartSec) / 60).round().clamp(0, 1440);
  if (e <= s) return null;
  return (startMin: s, endMin: e);
}

/// Supported zoom spans in minutes: full day (24h), 12h, 6h, 3h, 1h.
const List<double> kHrZoomSpansMin = [1440, 720, 360, 180, 60];

/// Computes a clamped `[startMin, endMin]` viewport of width [spanMin] centered
/// around [centerMin] within `[0, 1440]`.
({double startMin, double endMin}) computeZoomWindow({
  required double spanMin,
  required double centerMin,
}) {
  final span = spanMin.clamp(60.0, 1440.0);
  if (span >= 1440.0) return (startMin: 0.0, endMin: 1440.0);
  var start = centerMin - span / 2.0;
  if (start < 0.0) start = 0.0;
  if (start + span > 1440.0) start = 1440.0 - span;
  return (startMin: start, endMin: start + span);
}

/// Pans an existing `[startMin, endMin]` viewport by [deltaMin] while keeping
/// its exact span inside `[0, 1440]`.
({double startMin, double endMin}) panZoomWindow({
  required double startMin,
  required double endMin,
  required double deltaMin,
}) {
  final span = (endMin - startMin).clamp(60.0, 1440.0);
  if (span >= 1440.0) return (startMin: 0.0, endMin: 1440.0);
  final nextStart = (startMin + deltaMin).clamp(0.0, 1440.0 - span);
  return (startMin: nextStart, endMin: nextStart + span);
}

String _activityDisplayLabel(String? rawType) {
  final t = (rawType ?? '').trim();
  if (t.isEmpty || t.toLowerCase() == 'other') return 'Attività';
  final act = activityByName(t);
  if (act != null && act.name.isNotEmpty) return act.name;
  return t[0].toUpperCase() + t.substring(1).replaceAll('_', ' ');
}

class DayHrData {
  final String? day;
  final List<String> days;
  final List<MinuteHrPoint> points;
  final int? restingHr;
  final int? avgHr;
  final MinuteHrPoint? minPoint;
  final MinuteHrPoint? maxPoint;
  final List<DayHrBand> bands;
  final List<ActivitySuggestion> suggestions;

  const DayHrData({
    this.day,
    this.days = const [],
    this.points = const [],
    this.restingHr,
    this.avgHr,
    this.minPoint,
    this.maxPoint,
    this.bands = const [],
    this.suggestions = const [],
  });

  static Future<DayHrData> load(LocalRepository repo, {String? want}) =>
      repo.sharingDayReads(() => _read(repo, want));

  static Future<DayHrData> _read(LocalRepository repo, String? want) async {
    final today = await repo.getToday();
    final days = await repo.availableDays();
    final todayId = (today['status'] as Map?)?['today_day']?.toString();
    final day = pickDay(days, want, todayId);
    if (day == null) return DayHrData(days: days);

    final heart = await repo.getDayHeart(day);
    Map<String, dynamic> timeline = const {};
    try {
      timeline = await repo.getDayTimeline(day);
    } catch (_) {}

    final rawHr = timeline['hr'] is List && (timeline['hr'] as List).isNotEmpty
        ? timeline['hr']
        : heart['hr'];
    final points = parseMinuteHrCurve(rawHr);

    MinuteHrPoint? minP;
    MinuteHrPoint? maxP;
    var sum = 0;
    for (final pt in points) {
      sum += pt.bpm;
      if (minP == null || pt.bpm < minP.bpm) minP = pt;
      if (maxP == null || pt.bpm > maxP.bpm) maxP = pt;
    }

    final dayDt = DateTime.tryParse(day);
    final dayStartSec = dayDt != null
        ? DateTime(dayDt.year, dayDt.month, dayDt.day).millisecondsSinceEpoch ~/
            1000
        : ((timeline['day_start'] as num?)?.toInt() ?? 0);
    final dayEndSec = dayDt != null
        ? DateTime(dayDt.year, dayDt.month, dayDt.day + 1)
                .millisecondsSinceEpoch ~/
            1000
        : dayStartSec + 86400;

    final bands = <DayHrBand>[];

    // 1. Confirmed main sleep spans.
    final sleepList = timeline['sleep'];
    if (sleepList is List) {
      for (final item in sleepList.whereType<Map>()) {
        final on = (item['onset_ts'] as num?)?.toInt();
        final off = (item['wake_ts'] as num?)?.toInt();
        if (on == null || off == null) continue;
        final span = clipSpanToDayMinutes(on, off, dayStartSec, dayEndSec);
        if (span != null) {
          bands.add(DayHrBand(
            kind: DayHrBandKind.sleep,
            startMin: span.startMin,
            endMin: span.endMin,
            label: 'Sonno',
          ));
        }
      }
    }

    // 2. Confirmed / logged naps.
    final napList = timeline['naps'];
    if (napList is List) {
      for (final item in napList.whereType<Map>()) {
        final s = (item['start'] as num?)?.toInt();
        final e = (item['end'] as num?)?.toInt();
        if (s == null || e == null) continue;
        final span = clipSpanToDayMinutes(s, e, dayStartSec, dayEndSec);
        if (span != null) {
          bands.add(DayHrBand(
            kind: DayHrBandKind.nap,
            startMin: span.startMin,
            endMin: span.endMin,
            label: 'Riposino',
          ));
        }
      }
    }

    // 3. Confirmed / saved workouts.
    final sessions = timeline['sessions'];
    if (sessions is List) {
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      for (final item in sessions.whereType<Map>()) {
        final s = (item['start_ts'] as num?)?.toInt();
        final e = (item['end_ts'] as num?)?.toInt() ?? nowSec;
        if (s == null) continue;
        final span = clipSpanToDayMinutes(s, e, dayStartSec, dayEndSec);
        if (span != null) {
          bands.add(DayHrBand(
            kind: DayHrBandKind.workout,
            startMin: span.startMin,
            endMin: span.endMin,
            label: _activityDisplayLabel(
              (item['title'] ?? item['type'])?.toString(),
            ),
          ));
        }
      }
    }

    // 4. Pending (unconfirmed) activity & nap suggestions intersecting this day.
    final daySuggestions = <ActivitySuggestion>[];
    try {
      final allPending = await repo.pendingActivities();
      for (final s in allPending) {
        final span = clipSpanToDayMinutes(
          s.startTs,
          s.endTs,
          dayStartSec,
          dayEndSec,
        );
        if (span == null) continue;
        daySuggestions.add(s);
        final isNap = s.kind == ActivityKind.nap;
        bands.add(DayHrBand(
          kind: isNap
              ? DayHrBandKind.suggestedNap
              : DayHrBandKind.suggestedWorkout,
          startMin: span.startMin,
          endMin: span.endMin,
          label: isNap
              ? 'Riposino (da confermare)'
              : '${_activityDisplayLabel(s.sport)} (da confermare)',
          suggestion: s,
        ));
      }
    } catch (_) {}

    bands.sort((a, b) => a.startMin.compareTo(b.startMin));

    return DayHrData(
      day: day,
      days: days,
      points: points,
      restingHr: (heart['resting_hr'] as num?)?.round(),
      avgHr: points.isNotEmpty
          ? (sum / points.length).round()
          : (heart['avg_hr'] as num?)?.round(),
      minPoint: minP,
      maxPoint: maxP,
      bands: bands,
      suggestions: daySuggestions,
    );
  }
}

/// Interactive all-day minute-by-minute heart rate screen opened from
/// [LiveHrCard] on Home.
class DayHeartRateScreen extends StatefulWidget {
  final String? day;

  /// Test-only preloaded data.
  final DayHrData? data;

  /// Test-only preloaded live single-reading samples.
  final List<LiveHrSample>? liveSamples;

  const DayHeartRateScreen({super.key, this.day, this.data, this.liveSamples});

  @override
  State<DayHeartRateScreen> createState() => _DayHeartRateScreenState();
}

class _DayHeartRateScreenState extends State<DayHeartRateScreen>
    with RevisionReload {
  String? _day;
  DayHrData? _data;
  bool _loading = true;
  bool _failed = false;
  bool _busy = false;
  String? _actionError;

  /// Selected minute of day (0..1439) while scrubbing; null = live/summary mode.
  int? _selectedMin;

  /// Toggle between the 24h minute curve and the live single-reading stream.
  bool _showLiveView = false;

  /// Selected live reading anchored by timestamp (ms) so incoming beats don't
  /// shift the cursor under the user's finger.
  int? _selectedLiveAtMs;

  AppState? _app;

  /// Visible viewport window in minutes of day (`[0, 1440]`).
  double _viewStartMin = 0.0;
  double _viewEndMin = 1440.0;

  double get _viewSpanMin => (_viewEndMin - _viewStartMin).clamp(60.0, 1440.0);
  bool get _isZoomed => _viewSpanMin < 1439.5;

  @override
  void initState() {
    super.initState();
    _day = widget.day;
    if (widget.data != null) {
      _data = widget.data;
      _loading = false;
    } else {
      _load();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.data == null && widget.liveSamples == null) {
      AppState? app;
      try {
        app = context.read<AppState>();
      } catch (_) {}
      if (_app != app) {
        _app?.releaseLiveHrView();
        _app = app;
        _app?.retainLiveHrView();
      }
    }
  }

  @override
  void dispose() {
    _app?.releaseLiveHrView();
    _app = null;
    super.dispose();
  }

  @override
  void reload() {
    if (widget.data == null && !_busy) _load();
  }

  Future<void> _load() async {
    final repo = repoOf(context);
    if (repo == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final loaded = await DayHrData.load(repo, want: _day);
      if (!mounted) return;
      setState(() {
        _data = loaded;
        _loading = false;
        _failed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  void _goDay(String day) {
    setState(() {
      _day = day;
      _selectedMin = null;
      _showLiveView = false;
      _selectedLiveAtMs = null;
      _viewStartMin = 0.0;
      _viewEndMin = 1440.0;
      _actionError = null;
      _loading = true;
    });
    _load();
  }

  void _setZoomSpan(double targetSpanMin, List<MinuteHrPoint> points) {
    final anchor = _selectedMin?.toDouble() ??
        (_isZoomed
            ? (_viewStartMin + _viewEndMin) / 2.0
            : (points.isNotEmpty ? points.last.minuteOfDay.toDouble() : 720.0));
    final win = computeZoomWindow(spanMin: targetSpanMin, centerMin: anchor);
    setState(() {
      _viewStartMin = win.startMin;
      _viewEndMin = win.endMin;
    });
  }

  void _stepZoom(int direction, List<MinuteHrPoint> points) {
    // direction > 0 zooms in (smaller span), direction < 0 zooms out (larger span).
    var idx = 0;
    var bestDiff = (kHrZoomSpansMin[0] - _viewSpanMin).abs();
    for (var i = 1; i < kHrZoomSpansMin.length; i++) {
      final diff = (kHrZoomSpansMin[i] - _viewSpanMin).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        idx = i;
      }
    }
    final nextIdx = (idx + direction).clamp(0, kHrZoomSpansMin.length - 1);
    _setZoomSpan(kHrZoomSpansMin[nextIdx], points);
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

  void _stepMinute(int delta, List<MinuteHrPoint> points) {
    if (points.isEmpty) return;
    final current = _selectedMin ?? points.last.minuteOfDay;
    final next = (current + delta).clamp(0, 1439);
    setState(() {
      _selectedMin = next;
      if (_isZoomed && (next < _viewStartMin || next > _viewEndMin)) {
        final win = computeZoomWindow(
          spanMin: _viewSpanMin,
          centerMin: next.toDouble(),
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
    final d = _data ?? const DayHrData();
    final isToday = d.day == null || d.day == todayLabel();
    final canShowLive = isToday || widget.liveSamples != null;

    int? liveHr;
    if (isToday && widget.data == null) {
      try {
        liveHr = c.select<AppState, int?>((a) => a.liveHr);
      } catch (_) {}
    }

    List<LiveHrSample> liveSamples = const [];
    if (widget.liveSamples != null) {
      liveSamples = widget.liveSamples!;
    } else if (isToday && widget.data == null) {
      try {
        c.select<AppState, int>((a) => a.liveHrTraceRev);
        liveSamples = c.read<AppState>().liveHrSamples();
      } catch (_) {}
    }

    int? selectedLiveIdx;
    if (_selectedLiveAtMs != null) {
      final idx = liveSamples.indexWhere((s) => s.atMs == _selectedLiveAtMs);
      if (idx >= 0) selectedLiveIdx = idx;
    }
    final liveMode = _showLiveView && canShowLive;

    final selMin = _selectedMin;
    final selectedPoint = selMin == null
        ? null
        : nearestMinuteHr(d.points, selMin, maxDistanceMin: 2);
    final activeBand = selMin == null ? null : bandAtMinute(d.bands, selMin);

    return detailScaffold(
      c,
      'Battito del giorno',
      [
        if (d.days.length >= 2) ...dayNavRow(d.day, d.days, _goDay),
        if (_loading)
          const Surface(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: S.x8),
              child: Center(child: CircularProgressIndicator()),
            ),
          )
        else if (_failed)
          StatusCard(
            'Impossibile caricare il battito',
            'Riprova tra un attimo.',
            icon: LucideIcons.heartOff,
            fix: 'Riprova',
            onFix: _load,
          )
        else ...[
          // ── Hero Readout + Interactive 24h Scrubber Chart ──
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (liveMode)
                  _buildLiveReadoutHeader(
                    p,
                    samples: liveSamples,
                    liveHr: liveHr,
                    selectedIdx: selectedLiveIdx,
                  )
                else
                  _buildReadoutHeader(
                    c,
                    p,
                    d: d,
                    isToday: isToday,
                    liveHr: liveHr,
                    selMin: selMin,
                    selectedPoint: selectedPoint,
                    activeBand: activeBand,
                  ),
                if (canShowLive) ...[
                  const SizedBox(height: S.x3),
                  _buildModeToggle(p),
                ],
                const SizedBox(height: S.x4),
                if (liveMode)
                  _buildLiveSection(p, liveSamples, selectedLiveIdx)
                else if (d.points.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: S.x6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Nessun campione registrato per questa giornata.',
                          style: F.body.copyWith(color: p.ink2),
                        ),
                        const SizedBox(height: S.x1),
                        Text(
                          isToday
                              ? 'Sincronizza la band per vedere la curva minuto per minuto.'
                              : 'Usa le frecce in alto per controllare un altro giorno.',
                          style: F.cap.copyWith(color: p.ink3),
                        ),
                      ],
                    ),
                  )
                else ...[
                  _DayHrScrubChart(
                    points: d.points,
                    bands: d.bands,
                    viewStartMin: _viewStartMin,
                    viewEndMin: _viewEndMin,
                    selectedMin: selMin,
                    selectedPoint: selectedPoint,
                    activeSuggestionId: activeBand?.suggestion?.id,
                    onSelectMinute: (m) => setState(() => _selectedMin = m),
                  ),
                  if (_isZoomed) ...[
                    const SizedBox(height: S.x3),
                    _DayHrMinimap(
                      points: d.points,
                      bands: d.bands,
                      viewStartMin: _viewStartMin,
                      viewEndMin: _viewEndMin,
                      onPanToCenter: _panToCenter,
                    ),
                  ],
                  const SizedBox(height: S.x3),
                  _buildZoomBar(c, p, d.points),
                  if (d.bands.isNotEmpty) ...[
                    const SizedBox(height: S.x3),
                    _BandLegend(
                      bands: d.bands,
                      onJumpToBand: (b) => setState(() {
                        final mid = ((b.startMin + b.endMin) ~/ 2).clamp(0, 1439);
                        _selectedMin = mid;
                        if (_isZoomed) {
                          final win = computeZoomWindow(
                            spanMin: _viewSpanMin,
                            centerMin: mid.toDouble(),
                          );
                          _viewStartMin = win.startMin;
                          _viewEndMin = win.endMin;
                        }
                      }),
                    ),
                  ],
                  const SizedBox(height: S.x3),
                  _buildScrubControls(c, p, d.points, selMin),
                ],
              ],
            ),
          ),

          // ── Action error banner if confirm/discard failed ──
          if (_actionError != null) ...[
            const SizedBox(height: S.x3),
            StatusCard(
              'Impossibile completare',
              _actionError!,
              icon: LucideIcons.circleAlert,
            ),
          ],

          // ── Pending (unconfirmed) suggestions directly reviewable from chart ──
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

          // ── Summary stats: Min / Avg / Max / Resting ──
          if (d.points.isNotEmpty) ...[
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
                        child: _StatTile(
                          label: 'MINIMO',
                          value: d.minPoint != null ? '${d.minPoint!.bpm}' : '—',
                          sub: d.minPoint != null
                              ? 'alle ${formatMinuteClock(d.minPoint!.minuteOfDay)}'
                              : '',
                          accent: C.blue,
                        ),
                      ),
                      const SizedBox(width: S.x2),
                      Expanded(
                        child: _StatTile(
                          label: 'MEDIA',
                          value: d.avgHr != null ? '${d.avgHr}' : '—',
                          sub: '${d.points.length} min',
                          accent: C.silver,
                        ),
                      ),
                      const SizedBox(width: S.x2),
                      Expanded(
                        child: _StatTile(
                          label: 'MASSIMO',
                          value: d.maxPoint != null ? '${d.maxPoint!.bpm}' : '—',
                          sub: d.maxPoint != null
                              ? 'alle ${formatMinuteClock(d.maxPoint!.minuteOfDay)}'
                              : '',
                          accent: C.crimson,
                        ),
                      ),
                    ],
                  ),
                  if (d.restingHr != null) ...[
                    const SizedBox(height: S.x3),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: S.x3,
                        vertical: S.x2,
                      ),
                      decoration: BoxDecoration(
                        color: p.card2,
                        borderRadius: R.rSm,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.heartPulse,
                            size: 15,
                            color: p.on(C.crimson),
                          ),
                          const SizedBox(width: S.x2),
                          Expanded(
                            child: Text(
                              'Frequenza a riposo notturna',
                              style: F.cap.copyWith(color: p.ink2),
                            ),
                          ),
                          Text(
                            '${d.restingHr} bpm',
                            style: F.n17.copyWith(color: p.ink),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],

          // ── Doorway to multi-day Resting HR trend ──
          const SizedBox(height: S.x3),
          detailLinkRow(
            c,
            LucideIcons.trendingUp,
            'Trend frequenza a riposo',
            'Andamento RHR sugli ultimi giorni',
            () => go(c, const MetricDetail('resting_hr')),
          ),
        ],
      ],
    );
  }

  Widget _buildModeToggle(P p) {
    Widget chip(String label, bool active, VoidCallback onTap) => Pressable(
          onTap: onTap,
          semanticLabel: 'Vista $label',
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x1 + 2),
            decoration: BoxDecoration(
              color: active ? p.wash(C.crimson) : p.card2,
              borderRadius: R.rPill,
            ),
            child: Text(
              label,
              style: F.over.copyWith(
                color: active ? p.on(C.crimson) : p.ink2,
                fontWeight: active ? FontWeight.w600 : null,
              ),
            ),
          ),
        );

    return Wrap(
      spacing: S.x2,
      runSpacing: S.x1,
      children: [
        chip('Giornata', !_showLiveView, () {
          if (_showLiveView) setState(() => _showLiveView = false);
        }),
        chip('Live (singoli)', _showLiveView, () {
          if (!_showLiveView) setState(() => _showLiveView = true);
        }),
      ],
    );
  }

  Widget _buildLiveReadoutHeader(
    P p, {
    required List<LiveHrSample> samples,
    required int? liveHr,
    required int? selectedIdx,
  }) {
    final isScrubbing = selectedIdx != null;
    final selected = isScrubbing ? samples[selectedIdx] : null;
    final int? displayBpm = isScrubbing
        ? selected!.bpm
        : (liveHr ?? (samples.isNotEmpty ? samples.last.bpm : null));

    final subtitle = isScrubbing
        ? 'Lettura ${selectedIdx + 1} di ${samples.length}'
        : samples.isNotEmpty
            ? 'Ultime ${samples.length} letture · Tocca o trascina per ogni battito'
            : 'In attesa delle letture live dalla band';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.heart, size: 22, color: p.on(C.crimson)),
            const SizedBox(width: S.x2),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      displayBpm != null ? '$displayBpm' : '—',
                      style: F.n48.copyWith(color: p.ink),
                    ),
                    const SizedBox(width: S.x2),
                    Text('bpm', style: F.body.copyWith(color: p.ink3)),
                  ],
                ),
              ),
            ),
            if (isScrubbing)
              Pill(
                formatClockSeconds(selected!.atMs),
                C.crimson,
                icon: LucideIcons.clock,
              )
            else if (samples.isNotEmpty || liveHr != null)
              const Pill('LIVE', C.crimson, icon: LucideIcons.radio)
            else
              const Pill('Offline', C.silverDark),
          ],
        ),
        const SizedBox(height: S.x1),
        Text(
          subtitle,
          style: F.cap.copyWith(color: p.ink3),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Widget _buildLiveSection(
    P p,
    List<LiveHrSample> samples,
    int? selectedIdx,
  ) {
    if (samples.length < 2) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: S.x6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'In attesa delle letture live dalla band…',
              style: F.body.copyWith(color: p.ink2),
            ),
            const SizedBox(height: S.x1),
            Text(
              'Servono almeno 2 letture consecutive per tracciare i singoli battiti.',
              style: F.cap.copyWith(color: p.ink3),
            ),
          ],
        ),
      );
    }

    var mn = samples.first.bpm;
    var mx = samples.first.bpm;
    var sum = 0;
    for (final s in samples) {
      if (s.bpm < mn) mn = s.bpm;
      if (s.bpm > mx) mx = s.bpm;
      sum += s.bpm;
    }
    final avg = (sum / samples.length).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LiveHrScrubChart(
          samples: samples,
          selectedIndex: selectedIdx,
          onSelectIndex: (idx) =>
              setState(() => _selectedLiveAtMs = samples[idx].atMs),
        ),
        const SizedBox(height: S.x3),
        LiveHrScrubControls(
          canStep: samples.length > 1,
          isScrubbing: selectedIdx != null,
          onStep: (delta) {
            final cur = selectedIdx ?? samples.length - 1;
            final next = (cur + delta).clamp(0, samples.length - 1);
            setState(() => _selectedLiveAtMs = samples[next].atMs);
          },
          onReset: () => setState(() => _selectedLiveAtMs = null),
        ),
        const SizedBox(height: S.x3),
        Text(
          'Min $mn · Media $avg · Max $mx bpm (non salvate; stream live)',
          style: F.over.copyWith(color: p.ink3),
        ),
      ],
    );
  }

  Widget _buildReadoutHeader(
    BuildContext c,
    P p, {
    required DayHrData d,
    required bool isToday,
    required int? liveHr,
    required int? selMin,
    required MinuteHrPoint? selectedPoint,
    required DayHrBand? activeBand,
  }) {
    final isScrubbing = selMin != null;
    final int? displayBpm = isScrubbing
        ? selectedPoint?.bpm
        : (liveHr ?? (d.points.isNotEmpty ? d.points.last.bpm : null));

    final String subtitle;
    if (isScrubbing) {
      final base = selectedPoint != null
          ? 'Minuto ${formatMinuteClock(selectedPoint.minuteOfDay)}'
          : 'Nessun dato alle ${formatMinuteClock(selMin)}';
      subtitle = activeBand != null ? '$base · ${activeBand.label}' : base;
    } else if (liveHr != null) {
      subtitle = 'Scorri sul grafico per esplorare ogni minuto';
    } else if (d.points.isNotEmpty) {
      subtitle =
          'Ultimo campione alle ${formatMinuteClock(d.points.last.minuteOfDay)} · Scorri sul grafico';
    } else {
      subtitle = 'Curva cardiaca 24h';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.heart, size: 22, color: p.on(C.crimson)),
            const SizedBox(width: S.x2),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      displayBpm != null ? '$displayBpm' : '—',
                      style: F.n48.copyWith(color: p.ink),
                    ),
                    const SizedBox(width: S.x2),
                    Text('bpm', style: F.body.copyWith(color: p.ink3)),
                  ],
                ),
              ),
            ),
            if (isScrubbing)
              Pill(
                formatMinuteClock(selMin),
                C.crimson,
                icon: LucideIcons.clock,
              )
            else if (liveHr != null)
              const Pill('LIVE', C.crimson, icon: LucideIcons.radio)
            else if (d.day != null)
              Pill(isToday ? 'Oggi' : d.day!, C.silverDark),
          ],
        ),
        const SizedBox(height: S.x1),
        Text(
          subtitle,
          style: F.cap.copyWith(color: p.ink3),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Widget _buildZoomBar(BuildContext c, P p, List<MinuteHrPoint> points) {
    final canZoomOut = _viewSpanMin < 1439.5;
    final canZoomIn = _viewSpanMin > 60.5;
    final canPanLeft = _isZoomed && _viewStartMin > 0.5;
    final canPanRight = _isZoomed && _viewEndMin < 1439.5;
    const presets = <(String, double)>[
      ('24h', 1440),
      ('6h', 360),
      ('3h', 180),
      ('1h', 60),
    ];

    return Wrap(
      spacing: S.x1,
      runSpacing: S.x1,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (label, span) in presets)
          Pressable(
            onTap: () => _setZoomSpan(span, points),
            semanticLabel: 'Zoom $label',
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: S.x2,
                vertical: S.x1 + 2,
              ),
              decoration: BoxDecoration(
                color: (_viewSpanMin - span).abs() < 1
                    ? p.wash(C.crimson)
                    : p.card2,
                borderRadius: R.rPill,
              ),
              child: Text(
                label,
                style: F.over.copyWith(
                  color: (_viewSpanMin - span).abs() < 1
                      ? p.on(C.crimson)
                      : p.ink2,
                ),
              ),
            ),
          ),
        if (_isZoomed) ...[
          Pressable(
            onTap: canPanLeft ? () => _panByFraction(-0.35) : null,
            semanticLabel: 'Sposta grafico a sinistra',
            child: Container(
              padding: const EdgeInsets.all(S.x2),
              decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
              child: Icon(
                LucideIcons.arrowLeft,
                size: 14,
                color: canPanLeft ? p.ink : p.ink3,
              ),
            ),
          ),
          Pressable(
            onTap: canPanRight ? () => _panByFraction(0.35) : null,
            semanticLabel: 'Sposta grafico a destra',
            child: Container(
              padding: const EdgeInsets.all(S.x2),
              decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
              child: Icon(
                LucideIcons.arrowRight,
                size: 14,
                color: canPanRight ? p.ink : p.ink3,
              ),
            ),
          ),
        ],
        Pressable(
          onTap: canZoomOut ? () => _stepZoom(-1, points) : null,
          semanticLabel: 'Riduci zoom',
          child: Container(
            padding: const EdgeInsets.all(S.x2),
            decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
            child: Icon(
              LucideIcons.zoomOut,
              size: 14,
              color: canZoomOut ? p.ink : p.ink3,
            ),
          ),
        ),
        Pressable(
          onTap: canZoomIn ? () => _stepZoom(1, points) : null,
          semanticLabel: 'Aumenta zoom',
          child: Container(
            padding: const EdgeInsets.all(S.x2),
            decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
            child: Icon(
              LucideIcons.zoomIn,
              size: 14,
              color: canZoomIn ? p.ink : p.ink3,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildScrubControls(
    BuildContext c,
    P p,
    List<MinuteHrPoint> points,
    int? selMin,
  ) {
    return Row(
      children: [
        Pressable(
          onTap: () => _stepMinute(-1, points),
          semanticLabel: 'Minuto precedente',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
            decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.chevronLeft, size: 14, color: p.ink2),
                const SizedBox(width: S.x1),
                Text('-1m', style: F.cap.copyWith(color: p.ink2)),
              ],
            ),
          ),
        ),
        const SizedBox(width: S.x2),
        Pressable(
          onTap: () => _stepMinute(1, points),
          semanticLabel: 'Minuto successivo',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
            decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('+1m', style: F.cap.copyWith(color: p.ink2)),
                const SizedBox(width: S.x1),
                Icon(LucideIcons.chevronRight, size: 14, color: p.ink2),
              ],
            ),
          ),
        ),
        const Spacer(),
        if (selMin != null || _isZoomed)
          Pressable(
            onTap: () => setState(() {
              _selectedMin = null;
              _viewStartMin = 0.0;
              _viewEndMin = 1440.0;
            }),
            semanticLabel: 'Ripristina vista 24 ore',
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
              decoration: BoxDecoration(
                color: p.wash(C.crimson),
                borderRadius: R.rPill,
              ),
              child: Text(
                'Reset',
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

Color _bandAccent(DayHrBandKind kind) => switch (kind) {
      DayHrBandKind.sleep => C.indigo,
      DayHrBandKind.nap || DayHrBandKind.suggestedNap => C.blue,
      DayHrBandKind.workout || DayHrBandKind.suggestedWorkout => C.orange,
    };

class _BandLegend extends StatelessWidget {
  final List<DayHrBand> bands;
  final ValueChanged<DayHrBand> onJumpToBand;

  const _BandLegend({
    required this.bands,
    required this.onJumpToBand,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Wrap(
      spacing: S.x2,
      runSpacing: S.x1,
      children: [
        for (final b in bands)
          Pressable(
            onTap: () => onJumpToBand(b),
            semanticLabel:
                '${b.label} ${formatMinuteClock(b.startMin)}–${formatMinuteClock(b.endMin)}',
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: S.x2, vertical: S.x1),
              decoration: BoxDecoration(
                color: b.isSuggested
                    ? _bandAccent(b.kind).withValues(alpha: 0.10)
                    : p.wash(_bandAccent(b.kind)),
                borderRadius: R.rPill,
                border: b.isSuggested
                    ? Border.all(
                        color: _bandAccent(b.kind).withValues(alpha: 0.55),
                        width: 1,
                      )
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: S.x2,
                    height: S.x2,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: b.isSuggested
                          ? _bandAccent(b.kind).withValues(alpha: 0.55)
                          : _bandAccent(b.kind),
                    ),
                  ),
                  const SizedBox(width: S.x1),
                  Text(
                    '${b.label} · ${formatMinuteClock(b.startMin)}–${formatMinuteClock(b.endMin)}',
                    style: F.over.copyWith(
                      color: b.isSuggested ? p.ink2 : p.on(_bandAccent(b.kind)),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  final Color accent;

  const _StatTile({
    required this.label,
    required this.value,
    required this.sub,
    required this.accent,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Container(
      padding: const EdgeInsets.all(S.x3),
      decoration: BoxDecoration(color: p.card2, borderRadius: R.rMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: F.over.copyWith(color: p.ink3)),
          const SizedBox(height: S.x1),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(value, style: F.n24.copyWith(color: p.on(accent))),
              const SizedBox(width: S.x1),
              Text('bpm', style: F.over.copyWith(color: p.ink3)),
            ],
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(sub, style: F.over.copyWith(color: p.ink3)),
          ],
        ],
      ),
    );
  }
}

class _DayHrScrubChart extends StatelessWidget {
  final List<MinuteHrPoint> points;
  final List<DayHrBand> bands;
  final double viewStartMin;
  final double viewEndMin;
  final int? selectedMin;
  final MinuteHrPoint? selectedPoint;
  final String? activeSuggestionId;
  final ValueChanged<int> onSelectMinute;

  const _DayHrScrubChart({
    required this.points,
    required this.bands,
    required this.viewStartMin,
    required this.viewEndMin,
    required this.selectedMin,
    required this.selectedPoint,
    required this.activeSuggestionId,
    required this.onSelectMinute,
  });

  String _formatTick(double minute) {
    final rounded = minute.round();
    if (rounded >= 1440) return '24:00';
    return formatMinuteClock(rounded);
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final span = math.max(1.0, viewEndMin - viewStartMin);

    // Fixed physiological Y-axis range with explicit reference ticks at
    // 50, 100, 150, 200 bpm so the scale never shifts across days or zooms,
    // while still leaving room below 50 bpm for low nocturnal RHR.
    const yLo = 35.0;
    const yHi = 210.0;
    const yTicks = [200, 150, 100, 50];
    const chartH = 220.0;

    final double? scrubFrac = selectedMin != null &&
            selectedMin! >= viewStartMin &&
            selectedMin! <= viewEndMin
        ? ((selectedMin! - viewStartMin) / span).clamp(0.0, 1.0)
        : null;

    final ticks = [
      for (var i = 0; i <= 4; i++) _formatTick(viewStartMin + (span * i / 4.0)),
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
                    for (final bpm in yTicks)
                      Positioned(
                        right: 0,
                        top: ((1.0 - (bpm - yLo) / (yHi - yLo)) * chartH - 7.0)
                            .clamp(0.0, chartH - 14.0),
                        child: Text(
                          '$bpm',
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
                  step: (1.0 / span).clamp(1 / 1440.0, 0.05),
                  label: 'Grafico battito cardiaco',
                  describe: (frac) {
                    final m = (viewStartMin + frac * span).round().clamp(0, 1439);
                    final pt = nearestMinuteHr(points, m, maxDistanceMin: 2);
                    final b = bandAtMinute(bands, m);
                    final bSuffix = b == null ? '' : ', ${b.label}';
                    return pt != null
                        ? '${formatMinuteClock(m)}, ${pt.bpm} bpm$bSuffix'
                        : '${formatMinuteClock(m)}, nessun dato$bSuffix';
                  },
                  onChanged: (frac) {
                    final m = (viewStartMin + frac * span).round().clamp(0, 1439);
                    onSelectMinute(m);
                  },
                  child: ClipRect(
                    child: CustomPaint(
                      painter: _DayHrChartPainter(
                        points: points,
                        bands: bands,
                        viewStartMin: viewStartMin,
                        viewEndMin: viewEndMin,
                        yLo: yLo,
                        yHi: yHi,
                        selectedMin: selectedMin,
                        selectedPoint: selectedPoint,
                        activeSuggestionId: activeSuggestionId,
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
              for (final tick in ticks)
                Text(tick, style: F.over.copyWith(color: p.ink3)),
            ],
          ),
        ),
      ],
    );
  }
}

/// Interactive 24h overview strip shown while zoomed in: drag or tap anywhere
/// along the strip to pan left/right across the full day smoothly.
class _DayHrMinimap extends StatelessWidget {
  final List<MinuteHrPoint> points;
  final List<DayHrBand> bands;
  final double viewStartMin;
  final double viewEndMin;
  final ValueChanged<double> onPanToCenter;

  const _DayHrMinimap({
    required this.points,
    required this.bands,
    required this.viewStartMin,
    required this.viewEndMin,
    required this.onPanToCenter,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final centerFrac = (((viewStartMin + viewEndMin) / 2.0) / 1440.0).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.moveHorizontal, size: 13, color: p.ink3),
            const SizedBox(width: S.x1),
            Text(
              'Trascina per spostarti · ${formatMinuteClock(viewStartMin.round())}–${viewEndMin >= 1440 ? '24:00' : formatMinuteClock(viewEndMin.round())}',
              style: F.over.copyWith(color: p.ink3),
            ),
          ],
        ),
        const SizedBox(height: S.x1),
        ClipRRect(
          borderRadius: R.rSm,
          child: Container(
            height: 36,
            color: p.card2,
            child: Scrubber(
              value: centerFrac,
              step: 0.05,
              label: 'Sposta finestra temporale nel giorno',
              describe: (frac) =>
                  'Centrato alle ${formatMinuteClock((frac * 1439).round())}',
              onChanged: (frac) => onPanToCenter(frac * 1440.0),
              child: CustomPaint(
                painter: _MinimapPainter(
                  points: points,
                  bands: bands,
                  viewStartMin: viewStartMin,
                  viewEndMin: viewEndMin,
                  lineColor: C.crimson,
                  dimColor: p.bg.withValues(alpha: 0.55),
                  frameColor: C.silver,
                ),
                size: Size.infinite,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MinimapPainter extends CustomPainter {
  final List<MinuteHrPoint> points;
  final List<DayHrBand> bands;
  final double viewStartMin;
  final double viewEndMin;
  final Color lineColor;
  final Color dimColor;
  final Color frameColor;

  _MinimapPainter({
    required this.points,
    required this.bands,
    required this.viewStartMin,
    required this.viewEndMin,
    required this.lineColor,
    required this.dimColor,
    required this.frameColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // Bands on 24h overview.
    for (final b in bands) {
      if (b.endMin <= b.startMin) continue;
      final l = (b.startMin / 1440.0) * size.width;
      final r = math.max(l + 2.0, (b.endMin / 1440.0) * size.width);
      canvas.drawRect(
        Rect.fromLTRB(l, 0, r, size.height),
        Paint()
          ..color = _bandAccent(b.kind).withValues(alpha: b.isSuggested ? 0.16 : 0.30),
      );
    }

    // Mini HR trace.
    if (points.length >= 2) {
      var lo = points.first.bpm;
      var hi = points.first.bpm;
      for (final pt in points) {
        if (pt.bpm < lo) lo = pt.bpm;
        if (pt.bpm > hi) hi = pt.bpm;
      }
      final span = math.max(15.0, (hi - lo).toDouble());
      final paint = Paint()
        ..color = lineColor.withValues(alpha: 0.85)
        ..strokeWidth = 1.2
        ..style = PaintingStyle.stroke;
      final path = Path();
      var started = false;
      for (var i = 0; i < points.length; i++) {
        final pt = points[i];
        final x = (pt.minuteOfDay / 1440.0) * size.width;
        final y = size.height - 4 - ((pt.bpm - lo) / span).clamp(0.0, 1.0) * (size.height - 8);
        if (!started || (i > 0 && pt.minuteOfDay - points[i - 1].minuteOfDay > 10)) {
          path.moveTo(x, y);
          started = true;
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, paint);
    }

    // Dim outside the active viewport and highlight active window frame.
    final vl = (viewStartMin / 1440.0) * size.width;
    final vr = (viewEndMin / 1440.0) * size.width;
    final dimPaint = Paint()..color = dimColor;
    if (vl > 0) canvas.drawRect(Rect.fromLTRB(0, 0, vl, size.height), dimPaint);
    if (vr < size.width) {
      canvas.drawRect(Rect.fromLTRB(vr, 0, size.width, size.height), dimPaint);
    }
    canvas.drawRect(
      Rect.fromLTRB(vl + 0.75, 0.75, vr - 0.75, size.height - 0.75),
      Paint()
        ..color = frameColor.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _MinimapPainter old) =>
      old.points != points ||
      old.bands != bands ||
      old.viewStartMin != viewStartMin ||
      old.viewEndMin != viewEndMin;
}

class _DayHrChartPainter extends CustomPainter {
  final List<MinuteHrPoint> points;
  final List<DayHrBand> bands;
  final double viewStartMin;
  final double viewEndMin;
  final double yLo;
  final double yHi;
  final int? selectedMin;
  final MinuteHrPoint? selectedPoint;
  final String? activeSuggestionId;
  final Color lineColor;
  final Color gridColor;
  final Color cursorColor;
  final Color haloColor;

  _DayHrChartPainter({
    required this.points,
    required this.bands,
    required this.viewStartMin,
    required this.viewEndMin,
    required this.yLo,
    required this.yHi,
    required this.selectedMin,
    required this.selectedPoint,
    required this.activeSuggestionId,
    required this.lineColor,
    required this.gridColor,
    required this.cursorColor,
    required this.haloColor,
  });

  double _x(num minuteOfDay, double width) {
    final span = math.max(1.0, viewEndMin - viewStartMin);
    return ((minuteOfDay - viewStartMin) / span) * width;
  }

  double _y(int bpm, double height) {
    final span = math.max(1.0, yHi - yLo);
    final norm = ((bpm - yLo) / span).clamp(0.0, 1.0);
    return height - norm * height;
  }

  void _drawDashedVertical(
    Canvas canvas,
    double x,
    double height,
    Paint paint,
  ) {
    const dash = 5.0;
    const gap = 4.0;
    var y = 0.0;
    while (y < height) {
      canvas.drawLine(
        Offset(x, y),
        Offset(x, math.min(y + dash, height)),
        paint,
      );
      y += dash + gap;
    }
  }

  void _drawDashedHorizontal(
    Canvas canvas,
    double left,
    double right,
    double y,
    Paint paint,
  ) {
    const dash = 5.0;
    const gap = 3.0;
    var x = left;
    while (x < right) {
      canvas.drawLine(
        Offset(x, y),
        Offset(math.min(x + dash, right), y),
        paint,
      );
      x += dash + gap;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // 1. Background bands for confirmed sleep, naps, workouts (solid tint)
    //    and unconfirmed suggestions (semi-transparent + dashed frame).
    for (final b in bands) {
      if (b.endMin <= b.startMin) continue;
      final left = _x(b.startMin, size.width);
      final right = math.max(left + 3.0, _x(b.endMin, size.width));
      final base = _bandAccent(b.kind);
      final isHighlighted =
          b.suggestion != null && b.suggestion!.id == activeSuggestionId;

      if (b.isSuggested) {
        canvas.drawRect(
          Rect.fromLTRB(left, 0, right, size.height),
          Paint()..color = base.withValues(alpha: isHighlighted ? 0.18 : 0.10),
        );
        final borderPaint = Paint()
          ..color = base.withValues(alpha: isHighlighted ? 0.90 : 0.55)
          ..strokeWidth = isHighlighted ? 1.8 : 1.2;
        _drawDashedVertical(canvas, left, size.height, borderPaint);
        _drawDashedVertical(canvas, right, size.height, borderPaint);
        _drawDashedHorizontal(
          canvas,
          left,
          right,
          1.5,
          Paint()
            ..color = base.withValues(alpha: isHighlighted ? 0.95 : 0.65)
            ..strokeWidth = 2.5,
        );
      } else {
        canvas.drawRect(
          Rect.fromLTRB(left, 0, right, size.height),
          Paint()..color = base.withValues(alpha: 0.22),
        );
        canvas.drawRect(
          Rect.fromLTRB(left, 0, right, 3.0),
          Paint()..color = base.withValues(alpha: 0.85),
        );
      }
    }

    // 2. Fixed horizontal reference lines at 50, 100, 150, 200 bpm.
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (final bpm in const [50, 100, 150, 200]) {
      final y = _y(bpm, size.height);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    // 3. Heart rate curve broken cleanly across gaps > 5 minutes.
    if (points.isNotEmpty) {
      final strokePaint = Paint()
        ..color = lineColor
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            lineColor.withValues(alpha: 0.22),
            lineColor.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height))
        ..style = PaintingStyle.fill;

      var segment = <MinuteHrPoint>[];
      void flushSegment() {
        if (segment.isEmpty) return;
        if (segment.length == 1) {
          final pt = segment.single;
          canvas.drawCircle(
            Offset(_x(pt.minuteOfDay, size.width), _y(pt.bpm, size.height)),
            2.2,
            Paint()..color = lineColor,
          );
          return;
        }
        final linePath = Path();
        final fillPath = Path();
        for (var i = 0; i < segment.length; i++) {
          final x = _x(segment[i].minuteOfDay, size.width);
          final y = _y(segment[i].bpm, size.height);
          if (i == 0) {
            linePath.moveTo(x, y);
            fillPath.moveTo(x, size.height);
            fillPath.lineTo(x, y);
          } else {
            linePath.lineTo(x, y);
            fillPath.lineTo(x, y);
          }
        }
        final lastX = _x(segment.last.minuteOfDay, size.width);
        fillPath.lineTo(lastX, size.height);
        fillPath.close();

        canvas.drawPath(fillPath, fillPaint);
        canvas.drawPath(linePath, strokePaint);
      }

      for (final pt in points) {
        if (segment.isNotEmpty &&
            pt.minuteOfDay - segment.last.minuteOfDay > 5) {
          flushSegment();
          segment = <MinuteHrPoint>[];
        }
        segment.add(pt);
      }
      flushSegment();
    }

    // 4. Vertical precision scrub cursor + highlighted point.
    if (selectedMin != null) {
      final cx = _x(selectedMin!, size.width);
      canvas.drawLine(
        Offset(cx, 0),
        Offset(cx, size.height),
        Paint()
          ..color = cursorColor.withValues(alpha: 0.7)
          ..strokeWidth = 1.4,
      );
      final pt = selectedPoint;
      if (pt != null) {
        final px = _x(pt.minuteOfDay, size.width);
        final py = _y(pt.bpm, size.height);
        canvas.drawCircle(Offset(px, py), 6.5, Paint()..color = haloColor);
        canvas.drawCircle(Offset(px, py), 4.5, Paint()..color = lineColor);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DayHrChartPainter old) =>
      old.points != points ||
      old.bands != bands ||
      old.viewStartMin != viewStartMin ||
      old.viewEndMin != viewEndMin ||
      old.selectedMin != selectedMin ||
      old.selectedPoint != selectedPoint ||
      old.activeSuggestionId != activeSuggestionId ||
      old.yLo != yLo ||
      old.yHi != yHi ||
      old.lineColor != lineColor ||
      old.gridColor != gridColor;
}
