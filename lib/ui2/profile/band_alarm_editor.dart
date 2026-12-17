// Phone-clock-style bottom sheet editor for creating or editing a BandAlarm.
//
// Supports:
//  • Tap-to-pick time (native TimePicker)
//  • Repeating days (presets: Una volta / Ogni giorno / Lun–Ven / Weekend + custom L..D toggles)
//  • One-shot mode with "Elimina dopo che ha suonato" (default ON)
//  • Optional label & Smart Wake Window (Off / 15m / 30m / 45m)

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/band_alarm.dart';
import '../../state/clock_format.dart' show formatClock;
import '../ui2.dart';

class BandAlarmSheetResult {
  const BandAlarmSheetResult({this.alarm, this.deleted = false});
  final BandAlarm? alarm;
  final bool deleted;
}

class BandAlarmEditorSheet extends StatefulWidget {
  const BandAlarmEditorSheet({
    super.key,
    this.initial,
    this.now,
    this.connected = false,
    this.onTestVibration,
    this.onStopVibration,
  });

  final BandAlarm? initial;
  final DateTime? now;
  final bool connected;
  final Future<void> Function(
    AlarmVibrationType vibration,
    int repeatCount,
    bool loop,
  )? onTestVibration;
  final VoidCallback? onStopVibration;

  @override
  State<BandAlarmEditorSheet> createState() => _BandAlarmEditorSheetState();
}

class _BandAlarmEditorSheetState extends State<BandAlarmEditorSheet> {
  late int _hour;
  late int _minute;
  late Set<int> _weekdays; // 0=Mon..6=Sun; empty = one-shot
  late bool _deleteAfterFire;
  late int _smartWindowMinutes;
  late AlarmVibrationType _vibration;
  late int _vibrationRepeatCount;
  late bool _vibrationLoop;
  bool _testing = false;
  late TextEditingController _labelCtrl;

  bool get _isEditing => widget.initial != null;
  bool get _isOneShot => _weekdays.isEmpty;

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    if (init != null) {
      _hour = init.hour;
      _minute = init.minute;
      _weekdays = {...init.weekdays};
      _deleteAfterFire = init.deleteAfterFire;
      _smartWindowMinutes = init.smartWindowMinutes;
      _vibration = init.vibration;
      _vibrationRepeatCount = init.vibrationRepeatCount;
      _vibrationLoop = init.vibrationLoop;
      _labelCtrl = TextEditingController(text: init.label);
    } else {
      final ref = widget.now ?? DateTime.now();
      _hour = (ref.hour + 1) % 24;
      _minute = 0;
      _weekdays = {}; // Default to quick one-shot (1 tap to add repeating days)
      _deleteAfterFire = true;
      _smartWindowMinutes = 0;
      _vibration = AlarmVibrationType.strapDefault;
      _vibrationRepeatCount = 3;
      _vibrationLoop = true;
      _labelCtrl = TextEditingController();
    }
  }

  @override
  void dispose() {
    _labelCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _hour, minute: _minute),
    );
    if (picked != null && mounted) {
      setState(() {
        _hour = picked.hour;
        _minute = picked.minute;
      });
    }
  }

  bool _sameDays(Set<int> a, List<int> b) =>
      a.length == b.length && b.every(a.contains);

  String _oneShotPreview() {
    final ref = widget.now ?? DateTime.now();
    final target = BandAlarm.nextOneShotInstant(_hour, _minute, ref);
    final isToday = target.year == ref.year &&
        target.month == ref.month &&
        target.day == ref.day;
    final dayWord = isToday ? 'oggi' : 'domani';
    return 'Suonerà $dayWord alle ${formatClock(_hour, _minute)}';
  }

  Future<void> _toggleTestVibration() async {
    final onTest = widget.onTestVibration;
    if (onTest == null) return;
    final isLoopTest = _vibration.isCustom && _vibrationLoop;
    if (_testing && isLoopTest) {
      widget.onStopVibration?.call();
      setState(() => _testing = false);
      return;
    }
    if (!widget.connected) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(content: Text('Connetti prima il cinturino')),
        );
      return;
    }
    setState(() => _testing = true);
    var failed = false;
    try {
      await onTest(_vibration, _vibrationRepeatCount, isLoopTest);
    } catch (e) {
      failed = true;
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))),
          );
      }
    } finally {
      if (mounted && (failed || !isLoopTest)) {
        setState(() => _testing = false);
      }
    }
  }

  void _save() {
    final sortedDays = _weekdays.toList()..sort();
    final id = widget.initial?.id ??
        'alarm_${DateTime.now().microsecondsSinceEpoch}';
    final draft = BandAlarm(
      id: id,
      hour: _hour,
      minute: _minute,
      label: _labelCtrl.text.trim(),
      enabled: true,
      weekdays: sortedDays,
      deleteAfterFire: sortedDays.isEmpty ? _deleteAfterFire : false,
      smartWindowMinutes: _smartWindowMinutes,
      vibration: _vibration,
      vibrationRepeatCount: _vibrationRepeatCount,
      vibrationLoop: _vibrationLoop,
    ).withResolvedOneShot(widget.now ?? DateTime.now());
    Navigator.of(context).pop(BandAlarmSheetResult(alarm: draft));
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final bottomInset = MediaQuery.of(c).viewInsets.bottom;
    const dayButtons = [
      (0, 'L'),
      (1, 'M'),
      (2, 'M'),
      (3, 'G'),
      (4, 'V'),
      (5, 'S'),
      (6, 'D'),
    ];

    return Padding(
      padding: EdgeInsets.fromLTRB(S.x4, S.x3, S.x4, S.x4 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: p.line, borderRadius: R.rPill),
              ),
            ),
            const SizedBox(height: S.x3),
            Text(
              _isEditing ? 'Modifica sveglia' : 'Nuova sveglia',
              style: F.head.copyWith(color: p.ink),
            ),
            const SizedBox(height: S.x3),

            // ── Tappable Big Time Card ──
            Pressable(
              onTap: _pickTime,
              semanticLabel: 'Scegli orario sveglia',
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: S.x4,
                  vertical: S.x4,
                ),
                decoration: BoxDecoration(
                  color: p.card2,
                  borderRadius: R.rMd,
                  border: Border.all(color: p.line),
                ),
                child: Row(
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('ORARIO', style: F.over.copyWith(color: p.ink3)),
                        const SizedBox(height: S.x1),
                        Text(
                          formatClock(_hour, _minute),
                          style: F.n48.copyWith(color: p.ink),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Pill('Cambia ora', C.crimson, icon: LucideIcons.clock),
                  ],
                ),
              ),
            ),
            const SizedBox(height: S.x4),

            // ── Repeat Mode Presets ──
            Text('RIPETIZIONE', style: F.over.copyWith(color: p.ink3)),
            const SizedBox(height: S.x2),
            Wrap(
              spacing: S.x2,
              runSpacing: S.x2,
              children: [
                _AlarmChip(
                  label: 'Solo una volta',
                  selected: _isOneShot,
                  color: C.blue,
                  onTap: () => setState(() => _weekdays.clear()),
                ),
                _AlarmChip(
                  label: 'Ogni giorno',
                  selected: _sameDays(_weekdays, const [0, 1, 2, 3, 4, 5, 6]),
                  color: C.orange,
                  onTap: () => setState(() => _weekdays = {0, 1, 2, 3, 4, 5, 6}),
                ),
                _AlarmChip(
                  label: 'Lun–Ven',
                  selected: _sameDays(_weekdays, const [0, 1, 2, 3, 4]),
                  color: C.orange,
                  onTap: () => setState(() => _weekdays = {0, 1, 2, 3, 4}),
                ),
                _AlarmChip(
                  label: 'Weekend',
                  selected: _sameDays(_weekdays, const [5, 6]),
                  color: C.orange,
                  onTap: () => setState(() => _weekdays = {5, 6}),
                ),
              ],
            ),
            const SizedBox(height: S.x3),

            // ── 7-Day Custom Picker (L M M G V S D) ──
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final (day, letter) in dayButtons)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Pressable(
                        onTap: () {
                          setState(() {
                            if (_weekdays.contains(day)) {
                              _weekdays.remove(day);
                            } else {
                              _weekdays.add(day);
                            }
                          });
                        },
                        child: Container(
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _weekdays.contains(day)
                                ? p.fill(C.crimson)
                                : p.card2,
                            borderRadius: R.rSm,
                            border: Border.all(
                              color: _weekdays.contains(day)
                                  ? p.fill(C.crimson)
                                  : p.line,
                            ),
                          ),
                          child: Text(
                            letter,
                            style: F.body.copyWith(
                              color: _weekdays.contains(day)
                                  ? p.inkOnFill
                                  : p.ink2,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),

            // ── One-shot auto-delete option ──
            if (_isOneShot) ...[
              const SizedBox(height: S.x3),
              Pressable(
                onTap: () =>
                    setState(() => _deleteAfterFire = !_deleteAfterFire),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: S.x3,
                    vertical: S.x2,
                  ),
                  decoration: BoxDecoration(
                    color: p.wash(C.blue),
                    borderRadius: R.rSm,
                    border: Border.all(
                      color: p.on(C.blue).withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(LucideIcons.trash2, size: 18, color: p.on(C.blue)),
                      const SizedBox(width: S.x3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Elimina dopo che ha suonato',
                              style: F.body.copyWith(
                                color: p.ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              _oneShotPreview(),
                              style: F.cap.copyWith(color: p.ink2),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: _deleteAfterFire,
                        onChanged: (v) => setState(() => _deleteAfterFire = v),
                        activeTrackColor: p.fill(C.blue),
                      ),
                    ],
                  ),
                ),
              ),
            ],

            const SizedBox(height: S.x4),

            // ── Optional Label ──
            Text('ETICHETTA (OPZIONALE)', style: F.over.copyWith(color: p.ink3)),
            const SizedBox(height: S.x2),
            TextField(
              controller: _labelCtrl,
              style: F.body.copyWith(color: p.ink),
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: 'Es. Lavoro, Palestra, Integratori…',
                hintStyle: F.body.copyWith(color: p.ink2),
                filled: true,
                fillColor: p.card2,
                border: OutlineInputBorder(
                  borderRadius: R.rSm,
                  borderSide: BorderSide(color: p.line),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: R.rSm,
                  borderSide: BorderSide(color: p.line),
                ),
              ),
            ),

            const SizedBox(height: S.x4),

            // ── Smart Wake Window ──
            Text('SMART WAKE WINDOW', style: F.over.copyWith(color: p.ink3)),
            const SizedBox(height: S.x1),
            Text(
              'Può svegliarti in sonno leggero prima dell’ora fissata (l’orario resta il limite massimo).',
              style: F.cap.copyWith(color: p.ink2),
            ),
            const SizedBox(height: S.x2),
            Wrap(
              spacing: S.x2,
              runSpacing: S.x2,
              children: [
                for (final m in const [0, 15, 30, 45])
                  _AlarmChip(
                    label: m == 0 ? 'Off' : '-$m min',
                    selected: _smartWindowMinutes == m,
                    color: C.purple,
                    onTap: () => setState(() => _smartWindowMinutes = m),
                  ),
              ],
            ),

            const SizedBox(height: S.x4),

            // ── Vibration Type & Repeats ──
            Row(
              children: [
                Text('VIBRAZIONE', style: F.over.copyWith(color: p.ink3)),
                const Spacer(),
                if (widget.onTestVibration != null)
                  Pressable(
                    onTap: _toggleTestVibration,
                    semanticLabel:
                        _testing && _vibration.isCustom && _vibrationLoop
                            ? 'Ferma prova vibrazione'
                            : 'Prova vibrazione',
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: S.x3,
                        vertical: S.x1,
                      ),
                      decoration: BoxDecoration(
                        color: p.card2,
                        borderRadius: R.rPill,
                        border: Border.all(
                          color: widget.connected
                              ? p
                                  .on(_testing &&
                                          _vibration.isCustom &&
                                          _vibrationLoop
                                      ? C.crimson
                                      : C.blue)
                                  .withValues(alpha: 0.45)
                              : p.line,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _testing && _vibration.isCustom && _vibrationLoop
                                ? LucideIcons.square
                                : LucideIcons.vibrate,
                            size: 14,
                            color: widget.connected
                                ? p.on(_testing &&
                                        _vibration.isCustom &&
                                        _vibrationLoop
                                    ? C.crimson
                                    : C.blue)
                                : p.ink3,
                          ),
                          const SizedBox(width: S.x1),
                          Text(
                            _testing && _vibration.isCustom && _vibrationLoop
                                ? 'Ferma'
                                : 'Prova',
                            style: F.cap.copyWith(
                              color: widget.connected
                                  ? p.on(_testing &&
                                          _vibration.isCustom &&
                                          _vibrationLoop
                                      ? C.crimson
                                      : C.blue)
                                  : p.ink3,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: S.x2),
            Wrap(
              spacing: S.x2,
              runSpacing: S.x2,
              children: [
                for (final v in AlarmVibrationType.values)
                  _AlarmChip(
                    label: v.label,
                    selected: _vibration == v,
                    color: C.blue,
                    onTap: () {
                      if (_testing) widget.onStopVibration?.call();
                      setState(() {
                        _vibration = v;
                        _testing = false;
                      });
                    },
                  ),
              ],
            ),
            if (_vibration.isCustom) ...[
              const SizedBox(height: S.x3),
              Text('RIPETIZIONI', style: F.over.copyWith(color: p.ink3)),
              const SizedBox(height: S.x2),
              Wrap(
                spacing: S.x2,
                runSpacing: S.x2,
                children: [
                  for (final count in const [1, 3, 5])
                    _AlarmChip(
                      label: '$count×',
                      selected:
                          !_vibrationLoop && _vibrationRepeatCount == count,
                      color: C.crimson,
                      onTap: () {
                        if (_testing) widget.onStopVibration?.call();
                        setState(() {
                          _vibrationLoop = false;
                          _vibrationRepeatCount = count;
                          _testing = false;
                        });
                      },
                    ),
                  _AlarmChip(
                    label: 'Loop',
                    selected: _vibrationLoop,
                    color: C.crimson,
                    onTap: () {
                      if (_testing) widget.onStopVibration?.call();
                      setState(() {
                        _vibrationLoop = true;
                        _testing = false;
                      });
                    },
                  ),
                ],
              ),
            ],
            const SizedBox(height: S.x2),
            Text(
              _vibration.isCustom
                  ? 'Richiede il telefono connesso. Se disconnesso, dopo 45s parte la vibrazione predefinita come riserva. Doppio tap sulla band per fermare il loop.'
                  : 'Vibrazione autonoma del cinturino (~24s), funziona anche a telefono spento.',
              style: F.cap.copyWith(color: p.ink2),
            ),

            const SizedBox(height: S.x4),

            // ── Save & Optional Delete Buttons ──
            Row(
              children: [
                if (_isEditing) ...[
                  Expanded(
                    child: BigButton(
                      'Elimina',
                      icon: LucideIcons.trash2,
                      color: C.red,
                      soft: true,
                      onTap: () => Navigator.of(c).pop(
                        const BandAlarmSheetResult(deleted: true),
                      ),
                    ),
                  ),
                  const SizedBox(width: S.x3),
                ],
                Expanded(
                  flex: 2,
                  child: BigButton(
                    _isEditing ? 'Salva sveglia' : 'Aggiungi sveglia',
                    icon: LucideIcons.check,
                    color: C.crimson,
                    onTap: _save,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AlarmChip extends StatelessWidget {
  const _AlarmChip({
    required this.label,
    required this.selected,
    required this.color,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final fill = p.fill(color);
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
        decoration: BoxDecoration(
          color: selected ? fill : p.card2,
          borderRadius: R.rPill,
          border: Border.all(color: selected ? fill : p.line),
        ),
        child: Text(
          label,
          style: F.cap.copyWith(
            color: selected ? p.inkOnFill : p.ink,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
