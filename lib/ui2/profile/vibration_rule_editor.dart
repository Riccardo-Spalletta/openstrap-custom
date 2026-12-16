// BuzzKill-style interactive sentence builder for a single NotificationRule.
//
// Users tap highlighted inline pills inside a natural Italian sentence:
//   "Quando ricevo una notifica da [App] che [condizioni E/O] allora [vibrazione]"
// plus quick option controls for cooldown, schedule, screen-off, and quiet hours.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../ble/android_background.dart';
import '../../models/notification_rule.dart';
import '../../notify/notification_relay.dart';
import '../../state/app_state.dart';
import '../ui2.dart';

class VibrationRuleEditorScreen extends StatefulWidget {
  const VibrationRuleEditorScreen({
    super.key,
    this.initialRule,
    this.fromHistory,
  });

  /// Existing rule when editing; null when creating a new rule.
  final NotificationRule? initialRule;

  /// Optional RAM history entry used to pre-populate a new rule in 1 tap.
  final NotificationHistoryEntry? fromHistory;

  @override
  State<VibrationRuleEditorScreen> createState() =>
      _VibrationRuleEditorScreenState();
}

class _VibrationRuleEditorScreenState extends State<VibrationRuleEditorScreen> {
  late NotificationRule _draft;
  bool get _isEditing => widget.initialRule != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.initialRule;
    final hist = widget.fromHistory;
    if (existing != null) {
      _draft = existing;
    } else if (hist != null) {
      final seedQuery = hist.title.trim().isNotEmpty
          ? hist.title.trim()
          : hist.body.trim();
      _draft = NotificationRule(
        id: 'rule_${DateTime.now().microsecondsSinceEpoch}',
        enabled: true,
        appMode: AppMatchMode.include,
        packages: [hist.packageName],
        combinator: ConditionCombinator.and,
        conditions: [
          seedQuery.isNotEmpty
              ? TextCondition(
                  scope: TextMatchScope.both,
                  operator: TextMatchOperator.contains,
                  query: seedQuery,
                )
              : const TextCondition(operator: TextMatchOperator.any),
        ],
        vibration: NativeVibrationType.fast,
        repeatCount: 1,
        loop: false,
        cooldownSec: 4,
      );
    } else {
      _draft = NotificationRule(
        id: 'rule_${DateTime.now().microsecondsSinceEpoch}',
        enabled: true,
        appMode: AppMatchMode.any,
        packages: const [],
        combinator: ConditionCombinator.and,
        conditions: const [TextCondition(operator: TextMatchOperator.any)],
        vibration: NativeVibrationType.normal,
        repeatCount: 1,
        loop: false,
        cooldownSec: 4,
      );
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AppState>().notificationRelay.loadInstalledApps();
    });
  }

  void _update(NotificationRule next) {
    setState(() => _draft = next);
  }

  String _appPillLabel(NotificationRelay relay) {
    return switch (_draft.appMode) {
      AppMatchMode.any => 'qualsiasi app',
      AppMatchMode.include => _draft.packages.isEmpty
          ? 'scegli app…'
          : _draft.packages.length == 1
              ? relay.displayNameFor(_draft.packages.first)
              : '${relay.displayNameFor(_draft.packages.first)} +${_draft.packages.length - 1}',
      AppMatchMode.exclude => _draft.packages.isEmpty
          ? 'tutte le app'
          : _draft.packages.length == 1
              ? 'tutte tranne ${relay.displayNameFor(_draft.packages.first)}'
              : 'tutte tranne ${_draft.packages.length} app',
    };
  }

  String _conditionPillLabel(TextCondition cond) {
    if (cond.operator == TextMatchOperator.any) {
      return 'qualsiasi contenuto';
    }
    final q = cond.query.trim();
    final scopePrefix = switch (cond.scope) {
      TextMatchScope.both => '',
      TextMatchScope.title => '[Titolo] ',
      TextMatchScope.body => '[Testo] ',
    };
    if (q.isEmpty) {
      return '$scopePrefix${cond.operator.label} “…”';
    }
    return '$scopePrefix${cond.operator.label} “$q”';
  }

  String _cooldownLabel(int sec) {
    if (sec <= 0) return 'Nessuno';
    if (sec < 60) return '${sec}s';
    final min = sec ~/ 60;
    return '${min}m';
  }

  String _scheduleLabel(RuleSchedule s) {
    if (!s.enabled) return 'Sempre attiva';
    final days = s.weekdays.length == 7
        ? 'Tutti i giorni'
        : _formatDaysShort(s.weekdays);
    return '${s.summary} · $days';
  }

  String _formatDaysShort(List<int> days) {
    const names = {
      1: 'Lun',
      2: 'Mar',
      3: 'Mer',
      4: 'Gio',
      5: 'Ven',
      6: 'Sab',
      7: 'Dom',
    };
    final sorted = [...days]..sort();
    return sorted.map((d) => names[d] ?? '').where((s) => s.isNotEmpty).join(', ');
  }

  Future<void> _openAppPicker(NotificationRelay relay) async {
    final result = await showModalBottomSheet<({AppMatchMode mode, List<String> packages})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: P.of(context).card,
      sheetAnimationStyle: sheetMotion(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(R.lg)),
      ),
      builder: (ctx) => _AppPickerSheet(
        relay: relay,
        initialMode: _draft.appMode,
        initialPackages: _draft.packages,
      ),
    );
    if (result != null && mounted) {
      _update(_draft.copyWith(
        appMode: result.mode,
        packages: result.packages,
      ));
    }
  }

  Future<void> _openConditionEditor(int index) async {
    final existing = _draft.conditions[index];
    final canDelete = _draft.conditions.length > 1;
    final result = await showModalBottomSheet<_ConditionSheetResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: P.of(context).card,
      sheetAnimationStyle: sheetMotion(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(R.lg)),
      ),
      builder: (ctx) => _ConditionEditorSheet(
        initial: existing,
        canDelete: canDelete,
      ),
    );
    if (result == null || !mounted) return;
    final next = [..._draft.conditions];
    if (result.deleted) {
      next.removeAt(index);
      if (next.isEmpty) next.add(const TextCondition(operator: TextMatchOperator.any));
    } else if (result.condition != null) {
      next[index] = result.condition!;
    }
    _update(_draft.copyWith(conditions: next));
  }

  Future<void> _addCondition() async {
    final result = await showModalBottomSheet<_ConditionSheetResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: P.of(context).card,
      sheetAnimationStyle: sheetMotion(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(R.lg)),
      ),
      builder: (ctx) => const _ConditionEditorSheet(
        initial: TextCondition(
          scope: TextMatchScope.both,
          operator: TextMatchOperator.contains,
          query: '',
        ),
        canDelete: false,
      ),
    );
    if (result == null || result.deleted || result.condition == null || !mounted) {
      return;
    }
    final current = [..._draft.conditions];
    // Replace a single default "any" placeholder cleanly instead of stacking it.
    if (current.length == 1 && current.first.operator == TextMatchOperator.any) {
      _update(_draft.copyWith(conditions: [result.condition!]));
    } else {
      _update(_draft.copyWith(conditions: [...current, result.condition!]));
    }
  }

  Future<void> _openVibrationPicker(NotificationRelay relay, bool connected) async {
    final result = await showModalBottomSheet<({
      NativeVibrationType type,
      int repeatCount,
      bool loop,
    })>(
      context: context,
      isScrollControlled: true,
      backgroundColor: P.of(context).card,
      sheetAnimationStyle: sheetMotion(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(R.lg)),
      ),
      builder: (ctx) => _VibrationActionSheet(
        relay: relay,
        connected: connected,
        initialType: _draft.vibration,
        initialRepeat: _draft.repeatCount,
        initialLoop: _draft.loop,
      ),
    );
    if (result != null && mounted) {
      _update(_draft.copyWith(
        vibration: result.type,
        repeatCount: result.repeatCount,
        loop: result.loop,
      ));
    }
  }

  Future<void> _openScheduleEditor() async {
    final result = await showModalBottomSheet<RuleSchedule>(
      context: context,
      isScrollControlled: true,
      backgroundColor: P.of(context).card,
      sheetAnimationStyle: sheetMotion(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(R.lg)),
      ),
      builder: (ctx) => _ScheduleEditorSheet(initial: _draft.schedule),
    );
    if (result != null && mounted) {
      _update(_draft.copyWith(schedule: result));
    }
  }

  Future<void> _save(NotificationRelay relay) async {
    if (_draft.appMode == AppMatchMode.include && _draft.packages.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Seleziona almeno un’app oppure scegli “qualsiasi app”.',
            style: F.cap.copyWith(color: P.of(context).inkOnFill),
          ),
          backgroundColor: P.of(context).fill(C.crimson),
        ),
      );
      return;
    }
    if (_isEditing) {
      await relay.updateRule(_draft);
    } else {
      await relay.addRule(_draft);
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final app = c.watch<AppState>();
    final relay = app.notificationRelay;
    final connected = app.isConnected;

    return AnimatedBuilder(
      animation: relay,
      builder: (c, _) {
        final looping = relay.isLooping;
        return Scaffold(
          backgroundColor: p.bg,
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: S.x4),
                  child: NavBar(
                    _isEditing ? 'Modifica regola' : 'Nuova regola',
                    sub: 'TOCCA LE PILLOLE PER COMPORRE LA FRASE',
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(S.x4, S.x2, S.x4, S.x10),
                    children: [
                      // ── BuzzKill Interactive Sentence Card ──
                      Surface(
                        pad: const EdgeInsets.all(S.x4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  LucideIcons.sparkles,
                                  size: 16,
                                  color: p.on(C.crimson),
                                ),
                                const SizedBox(width: S.x2),
                                Text(
                                  'REGOLA',
                                  style: F.over.copyWith(color: p.on(C.crimson)),
                                ),
                              ],
                            ),
                            const SizedBox(height: S.x3),
                            Wrap(
                              spacing: S.x2,
                              runSpacing: S.x2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Quando ricevo una notifica da',
                                  style: F.body.copyWith(color: p.ink),
                                ),
                                _SentencePill(
                                  text: _appPillLabel(relay),
                                  color: C.blue,
                                  icon: LucideIcons.smartphone,
                                  onTap: () => _openAppPicker(relay),
                                ),
                                Text(
                                  'che',
                                  style: F.body.copyWith(color: p.ink),
                                ),
                                for (var i = 0; i < _draft.conditions.length; i++) ...[
                                  if (i > 0)
                                    _SentencePill(
                                      text: _draft.combinator.label,
                                      color: C.indigo,
                                      onTap: () => _update(
                                        _draft.copyWith(
                                          combinator: _draft.combinator ==
                                                  ConditionCombinator.and
                                              ? ConditionCombinator.or
                                              : ConditionCombinator.and,
                                        ),
                                      ),
                                    ),
                                  _SentencePill(
                                    text: _conditionPillLabel(_draft.conditions[i]),
                                    color: C.purple,
                                    icon: LucideIcons.search,
                                    onTap: () => _openConditionEditor(i),
                                  ),
                                ],
                                _SentencePill(
                                  text: '+ condizione',
                                  color: C.teal,
                                  subtle: true,
                                  onTap: _addCondition,
                                ),
                                Text(
                                  'allora fai vibrare la band',
                                  style: F.body.copyWith(color: p.ink),
                                ),
                                _SentencePill(
                                  text: _draft.actionSummary,
                                  color: C.crimson,
                                  icon: _draft.loop
                                      ? LucideIcons.repeat
                                      : LucideIcons.vibrate,
                                  onTap: () => _openVibrationPicker(relay, connected),
                                ),
                              ],
                            ),
                            if (_draft.loop) ...[
                              const SizedBox(height: S.x3),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(S.x3),
                                decoration: BoxDecoration(
                                  color: p.wash(C.crimson),
                                  borderRadius: R.rSm,
                                  border: Border.all(
                                    color: p.on(C.crimson).withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      LucideIcons.hand,
                                      size: 16,
                                      color: p.on(C.crimson),
                                    ),
                                    const SizedBox(width: S.x2),
                                    Expanded(
                                      child: Text(
                                        'Modalità Loop: doppio tap sulla band, rimuovi la notifica o premi Ferma (stop automatico dopo 60s).',
                                        style: F.cap.copyWith(color: p.ink),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: S.x3),

                      // ── BuzzKill Options Card ──
                      Surface(
                        pad: const EdgeInsets.all(S.x4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'OPZIONI AVANZATE',
                              style: F.over.copyWith(color: p.ink2),
                            ),
                            const SizedBox(height: S.x3),

                            // Cooldown selector
                            Row(
                              children: [
                                Icon(LucideIcons.timer, size: 16, color: p.on(C.teal)),
                                const SizedBox(width: S.x2),
                                Text(
                                  'Cooldown (anti-raffica)',
                                  style: F.body.copyWith(color: p.ink),
                                ),
                              ],
                            ),
                            const SizedBox(height: S.x2),
                            Wrap(
                              spacing: S.x2,
                              runSpacing: S.x2,
                              children: [
                                for (final sec in const [0, 4, 15, 30, 60, 300])
                                  _ChoiceChipPill(
                                    label: _cooldownLabel(sec),
                                    selected: _draft.cooldownSec == sec,
                                    color: C.teal,
                                    onTap: () =>
                                        _update(_draft.copyWith(cooldownSec: sec)),
                                  ),
                              ],
                            ),
                            const SizedBox(height: S.x4),

                            // Schedule row
                            Pressable(
                              onTap: _openScheduleEditor,
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: S.x3,
                                  vertical: S.x3,
                                ),
                                decoration: BoxDecoration(
                                  color: p.card2,
                                  borderRadius: R.rSm,
                                  border: Border.all(color: p.line),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      LucideIcons.clock,
                                      size: 18,
                                      color: p.on(C.indigo),
                                    ),
                                    const SizedBox(width: S.x3),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Fascia oraria e giorni',
                                            style: F.body.copyWith(color: p.ink),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            _scheduleLabel(_draft.schedule),
                                            style: F.cap.copyWith(color: p.ink2),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Icon(
                                      LucideIcons.chevronRight,
                                      size: 18,
                                      color: p.ink2,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: S.x3),

                            // Only screen off toggle
                            _ToggleOptionRow(
                              icon: LucideIcons.smartphoneNfc,
                              color: C.blue,
                              title: 'Solo a schermo spento',
                              subtitle:
                                  'Non vibrare se stai già guardando il telefono',
                              value: _draft.onlyScreenOff,
                              onChanged: (v) =>
                                  _update(_draft.copyWith(onlyScreenOff: v)),
                            ),
                            const SizedBox(height: S.x2),

                            // Ignore quiet hours toggle
                            _ToggleOptionRow(
                              icon: LucideIcons.moon,
                              color: C.orange,
                              title: 'Ignora Ore silenziose',
                              subtitle:
                                  'Fai vibrare comunque anche durante la notte',
                              value: _draft.ignoreQuietHours,
                              onChanged: (v) =>
                                  _update(_draft.copyWith(ignoreQuietHours: v)),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: S.x4),

                      // ── Test & Save Buttons ──
                      if (looping)
                        BigButton(
                          'Ferma vibrazione in corso',
                          icon: LucideIcons.square,
                          color: C.crimson,
                          onTap: relay.stopActiveLoop,
                        )
                      else
                        BigButton(
                          connected
                              ? 'Prova sulla band (${_draft.actionSummary})'
                              : 'Collega la band per provare',
                          icon: LucideIcons.play,
                          color: C.indigo,
                          soft: true,
                          onTap: connected ? () => relay.testRule(_draft) : null,
                        ),
                      const SizedBox(height: S.x3),
                      BigButton(
                        _isEditing ? 'Salva modifiche' : 'Salva regola',
                        icon: LucideIcons.check,
                        color: C.crimson,
                        onTap: () => _save(relay),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ── Tappable BuzzKill Sentence Pill ──────────────────────────────────────────

class _SentencePill extends StatelessWidget {
  const _SentencePill({
    required this.text,
    required this.color,
    this.icon,
    this.subtle = false,
    required this.onTap,
  });

  final String text;
  final Color color;
  final IconData? icon;
  final bool subtle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final ink = p.on(color);
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
        decoration: BoxDecoration(
          color: subtle ? p.card2 : p.wash(color),
          borderRadius: R.rPill,
          border: Border.all(
            color: subtle ? p.line : ink.withValues(alpha: 0.45),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: ink),
              const SizedBox(width: S.x1),
            ],
            Flexible(
              child: Text(
                text,
                style: F.body.copyWith(
                  color: subtle ? p.ink2 : ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChoiceChipPill extends StatelessWidget {
  const _ChoiceChipPill({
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
          border: Border.all(
            color: selected ? fill : p.line,
          ),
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

class _ToggleOptionRow extends StatelessWidget {
  const _ToggleOptionRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Pressable(
      onTap: () => onChanged(!value),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
        decoration: BoxDecoration(
          color: p.card2,
          borderRadius: R.rSm,
          border: Border.all(color: p.line),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: p.on(color)),
            const SizedBox(width: S.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: F.body.copyWith(color: p.ink)),
                  Text(subtitle, style: F.cap.copyWith(color: p.ink2)),
                ],
              ),
            ),
            Switch(
              value: value,
              onChanged: onChanged,
              activeTrackColor: p.fill(color),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Installed Apps Picker Bottom Sheet ───────────────────────────────────────

class _AppPickerSheet extends StatefulWidget {
  const _AppPickerSheet({
    required this.relay,
    required this.initialMode,
    required this.initialPackages,
  });

  final NotificationRelay relay;
  final AppMatchMode initialMode;
  final List<String> initialPackages;

  @override
  State<_AppPickerSheet> createState() => _AppPickerSheetState();
}

class _AppPickerSheetState extends State<_AppPickerSheet> {
  late AppMatchMode _mode;
  late Set<String> _selected;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _selected = {...widget.initialPackages};
    widget.relay.loadInstalledApps();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<InstalledAppInfo> _buildMergedApps(NotificationRelay relay) {
    final byPkg = <String, InstalledAppInfo>{};
    for (final a in relay.installedApps) {
      byPkg[a.packageName] = a;
    }
    // Include any recently-seen or already-selected packages even if non-launcher.
    for (final pkg in {...relay.seenPackages, ..._selected}) {
      byPkg.putIfAbsent(
        pkg,
        () => InstalledAppInfo(
          packageName: pkg,
          label: relay.displayNameFor(pkg),
          iconBytes: relay.iconFor(pkg),
        ),
      );
    }
    final q = _query.trim().toLowerCase();
    final items = byPkg.values.where((a) {
      if (q.isEmpty) return true;
      return a.label.toLowerCase().contains(q) ||
          a.packageName.toLowerCase().contains(q);
    }).toList();

    // Sort selected apps first, then alphabetical by label.
    items.sort((a, b) {
      final aSel = _selected.contains(a.packageName) ? 0 : 1;
      final bSel = _selected.contains(b.packageName) ? 0 : 1;
      if (aSel != bSel) return aSel.compareTo(bSel);
      return a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });
    return items;
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final maxH = MediaQuery.of(c).size.height * 0.85;

    return AnimatedBuilder(
      animation: widget.relay,
      builder: (c, _) {
        final apps = _buildMergedApps(widget.relay);
        return SizedBox(
          height: maxH,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(S.x4, S.x3, S.x4, S.x4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: p.line,
                      borderRadius: R.rPill,
                    ),
                  ),
                ),
                const SizedBox(height: S.x3),
                Text('Scegli le app', style: F.head.copyWith(color: p.ink)),
                const SizedBox(height: S.x2),
                Wrap(
                  spacing: S.x2,
                  runSpacing: S.x2,
                  children: [
                    for (final m in AppMatchMode.values)
                      _ChoiceChipPill(
                        label: switch (m) {
                          AppMatchMode.any => 'Qualsiasi app',
                          AppMatchMode.include => 'Solo selezionate',
                          AppMatchMode.exclude => 'Tutte tranne…',
                        },
                        selected: _mode == m,
                        color: C.blue,
                        onTap: () => setState(() => _mode = m),
                      ),
                  ],
                ),
                const SizedBox(height: S.x3),
                if (_mode == AppMatchMode.any)
                  Expanded(
                    child: Center(
                      child: Text(
                        'La regola si applica alle notifiche di qualsiasi app installata.',
                        style: F.body.copyWith(color: p.ink2),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                else ...[
                  TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    style: F.body.copyWith(color: p.ink),
                    decoration: InputDecoration(
                      hintText: 'Cerca app (es. WhatsApp, Gmail…)',
                      hintStyle: F.body.copyWith(color: p.ink2),
                      prefixIcon: Icon(LucideIcons.search, size: 18, color: p.ink2),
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
                  const SizedBox(height: S.x2),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '${_selected.length} selezionate · ${apps.length} app',
                        style: F.cap.copyWith(color: p.ink2),
                      ),
                      if (_selected.isNotEmpty)
                        Pressable(
                          onTap: () => setState(() => _selected.clear()),
                          child: Text(
                            'Deseleziona tutto',
                            style: F.cap.copyWith(color: p.on(C.crimson)),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: S.x2),
                  Expanded(
                    child: widget.relay.loadingApps && apps.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircularProgressIndicator(color: p.on(C.crimson)),
                                const SizedBox(height: S.x3),
                                Text(
                                  'Carico le app installate…',
                                  style: F.cap.copyWith(color: p.ink2),
                                ),
                              ],
                            ),
                          )
                        : ListView.separated(
                            itemCount: apps.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: S.x1),
                            itemBuilder: (c, idx) {
                              final app = apps[idx];
                              final picked = _selected.contains(app.packageName);
                              return Pressable(
                                onTap: () {
                                  setState(() {
                                    if (picked) {
                                      _selected.remove(app.packageName);
                                    } else {
                                      _selected.add(app.packageName);
                                    }
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: S.x3,
                                    vertical: S.x2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: picked ? p.wash(C.blue) : p.card2,
                                    borderRadius: R.rSm,
                                    border: Border.all(
                                      color: picked
                                          ? p.on(C.blue).withValues(alpha: 0.5)
                                          : p.line,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      _AppIconAvatar(
                                        label: app.label,
                                        iconBytes: app.iconBytes,
                                      ),
                                      const SizedBox(width: S.x3),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              app.label,
                                              style: F.body.copyWith(color: p.ink),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            Text(
                                              app.packageName,
                                              style: F.cap.copyWith(color: p.ink2),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                      Icon(
                                        picked
                                            ? LucideIcons.circleCheck
                                            : LucideIcons.circle,
                                        size: 20,
                                        color: picked ? p.on(C.blue) : p.ink2,
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
                const SizedBox(height: S.x3),
                BigButton(
                  'Conferma',
                  icon: LucideIcons.check,
                  color: C.blue,
                  onTap: () => Navigator.of(c).pop((
                    mode: _mode,
                    packages: _mode == AppMatchMode.any
                        ? <String>[]
                        : (_selected.toList()..sort()),
                  )),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AppIconAvatar extends StatelessWidget {
  const _AppIconAvatar({required this.label, this.iconBytes});
  final String label;
  final Uint8List? iconBytes;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final bytes = iconBytes;
    if (bytes != null && bytes.isNotEmpty) {
      return ClipRRect(
        borderRadius: R.rSm,
        child: Image.memory(
          bytes,
          width: 32,
          height: 32,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _fallback(p),
        ),
      );
    }
    return _fallback(p);
  }

  Widget _fallback(P p) {
    final letter = label.trim().isEmpty ? '?' : label.trim()[0].toUpperCase();
    return Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: p.wash(C.blue),
        borderRadius: R.rSm,
      ),
      child: Text(letter, style: F.body.copyWith(color: p.on(C.blue))),
    );
  }
}

// ── Text Condition Editor Sheet ──────────────────────────────────────────────

class _ConditionSheetResult {
  const _ConditionSheetResult({this.condition, this.deleted = false});
  final TextCondition? condition;
  final bool deleted;
}

class _ConditionEditorSheet extends StatefulWidget {
  const _ConditionEditorSheet({
    required this.initial,
    required this.canDelete,
  });

  final TextCondition initial;
  final bool canDelete;

  @override
  State<_ConditionEditorSheet> createState() => _ConditionEditorSheetState();
}

class _ConditionEditorSheetState extends State<_ConditionEditorSheet> {
  late TextMatchOperator _operator;
  late TextMatchScope _scope;
  late bool _caseSensitive;
  late TextEditingController _queryCtrl;

  @override
  void initState() {
    super.initState();
    _operator = widget.initial.operator;
    _scope = widget.initial.scope;
    _caseSensitive = widget.initial.caseSensitive;
    _queryCtrl = TextEditingController(text: widget.initial.query);
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final bottomInset = MediaQuery.of(c).viewInsets.bottom;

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
            Text('Condizione sul contenuto', style: F.head.copyWith(color: p.ink)),
            const SizedBox(height: S.x3),
            Text('TIPO DI CONFRONTO', style: F.over.copyWith(color: p.ink2)),
            const SizedBox(height: S.x2),
            Wrap(
              spacing: S.x2,
              runSpacing: S.x2,
              children: [
                for (final op in TextMatchOperator.values)
                  _ChoiceChipPill(
                    label: op.label,
                    selected: _operator == op,
                    color: C.purple,
                    onTap: () => setState(() => _operator = op),
                  ),
              ],
            ),
            if (_operator != TextMatchOperator.any) ...[
              const SizedBox(height: S.x4),
              Text('DOVE CERCARE', style: F.over.copyWith(color: p.ink2)),
              const SizedBox(height: S.x2),
              Wrap(
                spacing: S.x2,
                runSpacing: S.x2,
                children: [
                  for (final sc in TextMatchScope.values)
                    _ChoiceChipPill(
                      label: sc.label,
                      selected: _scope == sc,
                      color: C.indigo,
                      onTap: () => setState(() => _scope = sc),
                    ),
                ],
              ),
              const SizedBox(height: S.x4),
              Text('TESTO / PAROLE', style: F.over.copyWith(color: p.ink2)),
              const SizedBox(height: S.x2),
              TextField(
                controller: _queryCtrl,
                autofocus: true,
                style: F.body.copyWith(color: p.ink),
                decoration: InputDecoration(
                  hintText: 'Es. Mamma, urgente, codice OTP',
                  helperText: 'Puoi separare più parole con la virgola (,)',
                  helperStyle: F.cap.copyWith(color: p.ink2),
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
              const SizedBox(height: S.x3),
              _ToggleOptionRow(
                icon: LucideIcons.caseSensitive,
                color: C.purple,
                title: 'Distingui maiuscole/minuscole',
                subtitle: 'Es. “OTP” diverso da “otp”',
                value: _caseSensitive,
                onChanged: (v) => setState(() => _caseSensitive = v),
              ),
            ],
            const SizedBox(height: S.x4),
            Row(
              children: [
                if (widget.canDelete) ...[
                  Expanded(
                    child: BigButton(
                      'Rimuovi',
                      icon: LucideIcons.trash2,
                      color: C.crimson,
                      soft: true,
                      onTap: () => Navigator.of(c).pop(
                        const _ConditionSheetResult(deleted: true),
                      ),
                    ),
                  ),
                  const SizedBox(width: S.x3),
                ],
                Expanded(
                  flex: 2,
                  child: BigButton(
                    'Applica',
                    icon: LucideIcons.check,
                    color: C.purple,
                    onTap: () => Navigator.of(c).pop(
                      _ConditionSheetResult(
                        condition: TextCondition(
                          scope: _scope,
                          operator: _operator,
                          query: _operator == TextMatchOperator.any
                              ? ''
                              : _queryCtrl.text.trim(),
                          caseSensitive: _caseSensitive,
                        ),
                      ),
                    ),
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

// ── Vibration Action Picker Sheet ────────────────────────────────────────────

class _VibrationActionSheet extends StatefulWidget {
  const _VibrationActionSheet({
    required this.relay,
    required this.connected,
    required this.initialType,
    required this.initialRepeat,
    required this.initialLoop,
  });

  final NotificationRelay relay;
  final bool connected;
  final NativeVibrationType initialType;
  final int initialRepeat;
  final bool initialLoop;

  @override
  State<_VibrationActionSheet> createState() => _VibrationActionSheetState();
}

class _VibrationActionSheetState extends State<_VibrationActionSheet> {
  late NativeVibrationType _type;
  late int _repeat;
  late bool _loop;

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
    _repeat = widget.initialRepeat;
    _loop = widget.initialLoop;
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Padding(
      padding: const EdgeInsets.fromLTRB(S.x4, S.x3, S.x4, S.x4),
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
            Text('Vibrazione sulla band', style: F.head.copyWith(color: p.ink)),
            const SizedBox(height: S.x1),
            Text(
              'I 3 pattern nativi supportati dal firmware della band.',
              style: F.cap.copyWith(color: p.ink2),
            ),
            const SizedBox(height: S.x3),
            for (final t in NativeVibrationType.values) ...[
              Pressable(
                onTap: () => setState(() => _type = t),
                child: Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: S.x2),
                  padding: const EdgeInsets.all(S.x3),
                  decoration: BoxDecoration(
                    color: _type == t ? p.wash(C.crimson) : p.card2,
                    borderRadius: R.rSm,
                    border: Border.all(
                      color: _type == t
                          ? p.on(C.crimson).withValues(alpha: 0.6)
                          : p.line,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        switch (t) {
                          NativeVibrationType.normal => LucideIcons.vibrate,
                          NativeVibrationType.fast => LucideIcons.zap,
                          NativeVibrationType.alarm => LucideIcons.bellRing,
                        },
                        size: 20,
                        color: _type == t ? p.on(C.crimson) : p.ink2,
                      ),
                      const SizedBox(width: S.x3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.label, style: F.body.copyWith(color: p.ink)),
                            Text(
                              '${t.subtitle} (~${t.waveformMs} ms)',
                              style: F.cap.copyWith(color: p.ink2),
                            ),
                          ],
                        ),
                      ),
                      if (widget.connected)
                        Pressable(
                          onTap: () => widget.relay.testNativePattern(t),
                          semanticLabel: 'Prova ${t.label}',
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: S.x3,
                              vertical: S.x1,
                            ),
                            decoration: BoxDecoration(
                              color: p.card,
                              borderRadius: R.rPill,
                              border: Border.all(color: p.line),
                            ),
                            child: Text(
                              'Prova',
                              style: F.cap.copyWith(color: p.on(C.crimson)),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: S.x2),
            _ToggleOptionRow(
              icon: LucideIcons.repeat,
              color: C.crimson,
              title: 'Ripeti in Loop continuo',
              subtitle: 'Si ferma con doppio tap sulla band o rimuovendo la notifica',
              value: _loop,
              onChanged: (v) => setState(() => _loop = v),
            ),
            if (!_loop) ...[
              const SizedBox(height: S.x3),
              Text('RIPETIZIONI', style: F.over.copyWith(color: p.ink2)),
              const SizedBox(height: S.x2),
              Wrap(
                spacing: S.x2,
                children: [
                  for (final n in const [1, 2, 3, 4, 5])
                    _ChoiceChipPill(
                      label: '$n×',
                      selected: _repeat == n,
                      color: C.crimson,
                      onTap: () => setState(() => _repeat = n),
                    ),
                ],
              ),
            ],
            const SizedBox(height: S.x4),
            BigButton(
              'Conferma vibrazione',
              icon: LucideIcons.check,
              color: C.crimson,
              onTap: () => Navigator.of(c).pop((
                type: _type,
                repeatCount: _repeat,
                loop: _loop,
              )),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Schedule Editor Sheet ────────────────────────────────────────────────────

class _ScheduleEditorSheet extends StatefulWidget {
  const _ScheduleEditorSheet({required this.initial});
  final RuleSchedule initial;

  @override
  State<_ScheduleEditorSheet> createState() => _ScheduleEditorSheetState();
}

class _ScheduleEditorSheetState extends State<_ScheduleEditorSheet> {
  late bool _enabled;
  late int _startMin;
  late int _endMin;
  late Set<int> _days;

  @override
  void initState() {
    super.initState();
    _enabled = widget.initial.enabled;
    _startMin = widget.initial.startMin;
    _endMin = widget.initial.endMin;
    _days = {...widget.initial.weekdays};
  }

  Future<void> _pickTime({required bool isStart}) async {
    final current = isStart ? _startMin : _endMin;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current ~/ 60, minute: current % 60),
    );
    if (picked != null && mounted) {
      final min = picked.hour * 60 + picked.minute;
      setState(() {
        if (isStart) {
          _startMin = min;
        } else {
          _endMin = min;
        }
      });
    }
  }

  String _fmt(int m) =>
      '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    const dayLabels = [
      (1, 'L'),
      (2, 'M'),
      (3, 'M'),
      (4, 'G'),
      (5, 'V'),
      (6, 'S'),
      (7, 'D'),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(S.x4, S.x3, S.x4, S.x4),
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
          Text('Fascia oraria', style: F.head.copyWith(color: p.ink)),
          const SizedBox(height: S.x3),
          _ToggleOptionRow(
            icon: LucideIcons.clock,
            color: C.indigo,
            title: 'Limita a orari specifici',
            subtitle: 'Supporta anche fasce notturne (es. 22:00 – 07:00)',
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          if (_enabled) ...[
            const SizedBox(height: S.x3),
            Row(
              children: [
                Expanded(
                  child: Pressable(
                    onTap: () => _pickTime(isStart: true),
                    child: Container(
                      padding: const EdgeInsets.all(S.x3),
                      decoration: BoxDecoration(
                        color: p.card2,
                        borderRadius: R.rSm,
                        border: Border.all(color: p.line),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('DALLE', style: F.over.copyWith(color: p.ink2)),
                          const SizedBox(height: S.x1),
                          Text(_fmt(_startMin), style: F.head.copyWith(color: p.ink)),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: S.x3),
                Expanded(
                  child: Pressable(
                    onTap: () => _pickTime(isStart: false),
                    child: Container(
                      padding: const EdgeInsets.all(S.x3),
                      decoration: BoxDecoration(
                        color: p.card2,
                        borderRadius: R.rSm,
                        border: Border.all(color: p.line),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('ALLE', style: F.over.copyWith(color: p.ink2)),
                          const SizedBox(height: S.x1),
                          Text(_fmt(_endMin), style: F.head.copyWith(color: p.ink)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: S.x3),
            Text('GIORNI ATTIVI', style: F.over.copyWith(color: p.ink2)),
            const SizedBox(height: S.x2),
            Wrap(
              spacing: S.x2,
              runSpacing: S.x2,
              children: [
                for (final (day, letter) in dayLabels)
                  _ChoiceChipPill(
                    label: letter,
                    selected: _days.contains(day),
                    color: C.indigo,
                    onTap: () {
                      setState(() {
                        if (_days.contains(day) && _days.length > 1) {
                          _days.remove(day);
                        } else {
                          _days.add(day);
                        }
                      });
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: S.x4),
          BigButton(
            'Applica orario',
            icon: LucideIcons.check,
            color: C.indigo,
            onTap: () => Navigator.of(c).pop(
              RuleSchedule(
                enabled: _enabled,
                startMin: _startMin,
                endMin: _endMin,
                weekdays: (_days.toList()..sort()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
