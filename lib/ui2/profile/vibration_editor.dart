// VibrationEditorScreen — unified BuzzKill-style Notification → Strap Vibration
// rules screen for Poohw.
//
// Features:
//  • Priority-ordered rules ("Quando ricevo una notifica da [App] che [condizioni]
//    allora [vibra...]"), evaluated strictly on-device.
//  • 3 native WHOOP haptic patterns (Normale / Veloce / Sveglia), 1×..5× repeats
//    or continuous Loop stoppable via band double-tap, dismissing the notification,
//    tapping Ferma, or a 60s safety cap.
//  • Local in-RAM Notification History (last 40 entries, never stored on disk)
//    with 1-tap "Crea regola".
//  • Quick-test strip for the 3 native patterns + collapsible MacroDroid card.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../models/notification_rule.dart';
import '../../models/vibration_log.dart';
import '../../notify/notification_relay.dart';
import '../../state/app_state.dart';
import '../ui2.dart';
import 'vibration_rule_editor.dart';

class VibrationEditorScreen extends StatefulWidget {
  const VibrationEditorScreen({super.key});

  @override
  State<VibrationEditorScreen> createState() => _VibrationEditorScreenState();
}

class _VibrationEditorScreenState extends State<VibrationEditorScreen>
    with WidgetsBindingObserver {
  int _tab = 0; // 0 = Regole, 1 = Notifiche, 2 = Log
  _LogFilter _logFilter = _LogFilter.all;
  bool _macroExpanded = false;
  String? _taskerToken;
  bool _copiedToken = false;

  NotificationRelay get _relay => context.read<AppState>().notificationRelay;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadTaskerToken();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _relay.refreshPermission();
      _relay.loadInstalledApps();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _relay.refreshPermission();
    }
  }

  Future<void> _loadTaskerToken() async {
    const ch = MethodChannel('openstrap/tasker');
    try {
      final token = await ch.invokeMethod<String>('get_auth_token');
      if (mounted) setState(() => _taskerToken = token);
    } catch (_) {}
  }

  Future<void> _copyToken() async {
    final token = _taskerToken;
    if (token == null || token.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: token));
    if (!mounted) return;
    setState(() => _copiedToken = true);
  }

  Future<void> _openNewRule({NotificationHistoryEntry? fromHistory}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => VibrationRuleEditorScreen(fromHistory: fromHistory),
      ),
    );
    if (saved == true && mounted && _tab != 0) {
      setState(() => _tab = 0);
    }
  }

  Future<void> _openEditRule(NotificationRule rule) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => VibrationRuleEditorScreen(initialRule: rule),
      ),
    );
  }

  Future<void> _confirmDelete(NotificationRule rule, NotificationRelay relay) async {
    final p = P.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: p.card,
        shape: RoundedRectangleBorder(borderRadius: R.rMd),
        title: Text('Elimina regola?', style: F.head.copyWith(color: p.ink)),
        content: Text(
          rule.describeSentence(relay.displayNameFor),
          style: F.body.copyWith(color: p.ink2),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Annulla', style: F.body.copyWith(color: p.ink2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Elimina', style: F.body.copyWith(color: p.on(C.crimson))),
          ),
        ],
      ),
    );
    if (ok == true) {
      await relay.deleteRule(rule.id);
    }
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final app = c.watch<AppState>();
    final relay = app.notificationRelay;
    final connected = app.isConnected;

    return AnimatedBuilder(
      animation: Listenable.merge([relay, app.vibrationLog]),
      builder: (c, _) {
        final rules = relay.rules;
        final history = relay.history;
        final logEntries = app.vibrationLog.entries;
        final looping = relay.isLooping;

        return Scaffold(
          backgroundColor: p.bg,
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: S.x4),
                  child: const NavBar(
                    'Regole Vibrazione',
                    sub: 'NOTIFICHE E PATTERN SULLA BAND',
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(S.x4, S.x1, S.x4, S.x10),
                    children: [
                      if (!relay.supported) ...[
                        const StatusCard(
                          'Solo su Android',
                          'Leggere le notifiche delle altre app per far vibrare la band è supportato solo su Android.',
                          icon: LucideIcons.smartphone,
                        ),
                        const SizedBox(height: S.x3),
                        _VibrationLogSection(
                          entries: logEntries,
                          filter: _logFilter,
                          onFilterChanged: (f) =>
                              setState(() => _logFilter = f),
                          onClear: app.vibrationLog.clear,
                        ),
                      ] else ...[
                        // ── Active Loop Stop Banner ──
                        if (looping) ...[
                          _ActiveLoopBanner(
                            summary: relay.activeLoopSummary ?? 'Loop attivo',
                            onStop: relay.stopActiveLoop,
                          ),
                          const SizedBox(height: S.x3),
                        ],

                        // ── Master Control Card ──
                        Surface(
                          pad: const EdgeInsets.all(S.x4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 36,
                                    height: 36,
                                    decoration: BoxDecoration(
                                      color: p.wash(
                                        relay.enabled ? C.crimson : C.n500,
                                      ),
                                      borderRadius: R.rSm,
                                    ),
                                    child: Icon(
                                      LucideIcons.bellRing,
                                      size: 18,
                                      color: relay.enabled
                                          ? p.on(C.crimson)
                                          : p.ink2,
                                    ),
                                  ),
                                  const SizedBox(width: S.x3),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Regole notifiche sulla band',
                                          style: F.body.copyWith(color: p.ink),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          relay.enabled
                                              ? '${relay.enabledRuleCount} regole attive · ${connected ? 'Band connessa' : 'Band disconnessa'}'
                                              : 'Disattivato — nessuna notifica farà vibrare la band',
                                          style: F.cap.copyWith(color: p.ink2),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: relay.enabled,
                                    onChanged: relay.setEnabled,
                                    activeTrackColor: p.fill(C.crimson),
                                  ),
                                ],
                              ),
                              if (relay.enabled && !relay.permissionGranted) ...[
                                const SizedBox(height: S.x3),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(S.x3),
                                  decoration: BoxDecoration(
                                    color: p.wash(C.orange),
                                    borderRadius: R.rSm,
                                    border: Border.all(
                                      color: p.on(C.orange).withValues(alpha: 0.4),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Serve il permesso Accesso alle notifiche',
                                        style: F.body.copyWith(color: p.ink),
                                      ),
                                      const SizedBox(height: S.x1),
                                      Text(
                                        'Serve per leggere mittente e testo e confrontarli con le tue regole. Tutto resta sul tuo telefono, niente viene salvato su disco o inviato fuori.',
                                        style: F.cap.copyWith(color: p.ink2),
                                      ),
                                      const SizedBox(height: S.x3),
                                      BigButton(
                                        'Concedi accesso notifiche',
                                        icon: LucideIcons.shieldCheck,
                                        color: C.orange,
                                        onTap: relay.requestPermission,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: S.x3),

                        // ── Segmented Switcher: Regole | Notifiche | Log ──
                        _SegmentedTabs(
                          activeIndex: _tab,
                          rulesCount: rules.length,
                          historyCount: history.length,
                          logCount: logEntries.length,
                          onSelect: (i) => setState(() => _tab = i),
                        ),
                        const SizedBox(height: S.x3),

                        if (_tab == 0) ...[
                          // ── REGOLE TAB ──
                          BigButton(
                            'Nuova regola',
                            icon: LucideIcons.plus,
                            color: C.crimson,
                            onTap: () => _openNewRule(),
                          ),
                          const SizedBox(height: S.x3),

                          if (rules.length >= 2) ...[
                            Padding(
                              padding: const EdgeInsets.only(bottom: S.x2),
                              child: Text(
                                'Valutate dall’alto verso il basso: vince la prima regola attiva che corrisponde.',
                                style: F.cap.copyWith(color: p.ink2),
                              ),
                            ),
                          ],

                          if (rules.isEmpty)
                            _EmptyRulesCard(onCreate: () => _openNewRule())
                          else
                            for (var i = 0; i < rules.length; i++) ...[
                              _RuleCard(
                                index: i,
                                total: rules.length,
                                rule: rules[i],
                                relay: relay,
                                connected: connected,
                                isThisLooping:
                                    relay.activeLoopRuleId == rules[i].id,
                                onToggle: (v) =>
                                    relay.toggleRule(rules[i].id, v),
                                onMoveUp: i > 0
                                    ? () => relay.moveRule(i, i - 1)
                                    : null,
                                onMoveDown: i < rules.length - 1
                                    ? () => relay.moveRule(i, i + 1)
                                    : null,
                                onTest: () => relay.testRule(rules[i]),
                                onStop: relay.stopActiveLoop,
                                onEdit: () => _openEditRule(rules[i]),
                                onDelete: () =>
                                    _confirmDelete(rules[i], relay),
                              ),
                              const SizedBox(height: S.x3),
                            ],

                          // ── Compact 3 Native Patterns Quick-Test Card ──
                          _NativePatternsCard(
                            connected: connected,
                            onTest: relay.testNativePattern,
                          ),
                          const SizedBox(height: S.x3),

                          // ── Collapsible MacroDroid / Tasker Reference ──
                          _MacroDroidCard(
                            expanded: _macroExpanded,
                            token: _taskerToken,
                            copied: _copiedToken,
                            onToggle: () => setState(
                              () => _macroExpanded = !_macroExpanded,
                            ),
                            onCopyToken: _copyToken,
                          ),
                        ] else if (_tab == 1) ...[
                          // ── NOTIFICHE TAB ──
                          _HistorySection(
                            history: history,
                            relay: relay,
                            onClear: relay.clearHistory,
                            onCreateFrom: (entry) =>
                                _openNewRule(fromHistory: entry),
                          ),
                        ] else ...[
                          // ── LOG VIBRAZIONI TAB ──
                          _VibrationLogSection(
                            entries: logEntries,
                            filter: _logFilter,
                            onFilterChanged: (f) =>
                                setState(() => _logFilter = f),
                            onClear: app.vibrationLog.clear,
                          ),
                        ],
                      ],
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

// ── Active Loop Stop Banner ──────────────────────────────────────────────────

class _ActiveLoopBanner extends StatelessWidget {
  const _ActiveLoopBanner({required this.summary, required this.onStop});
  final String summary;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Surface(
      color: p.wash(C.crimson),
      pad: const EdgeInsets.all(S.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.vibrate, size: 18, color: p.on(C.crimson)),
              const SizedBox(width: S.x2),
              Expanded(
                child: Text(
                  'Vibrazione in loop attiva',
                  style: F.body.copyWith(color: p.on(C.crimson)),
                ),
              ),
            ],
          ),
          const SizedBox(height: S.x1),
          Text(summary, style: F.cap.copyWith(color: p.ink)),
          const SizedBox(height: S.x1),
          Text(
            'Doppio tap sulla band o rimuovi la notifica per fermare.',
            style: F.cap.copyWith(color: p.ink2),
          ),
          const SizedBox(height: S.x3),
          BigButton(
            'Ferma vibrazione',
            icon: LucideIcons.square,
            color: C.crimson,
            onTap: onStop,
          ),
        ],
      ),
    );
  }
}

// ── 3-Tab Segmented Switcher ─────────────────────────────────────────────────

class _SegmentedTabs extends StatelessWidget {
  const _SegmentedTabs({
    required this.activeIndex,
    required this.rulesCount,
    required this.historyCount,
    required this.logCount,
    required this.onSelect,
  });

  final int activeIndex;
  final int rulesCount;
  final int historyCount;
  final int logCount;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Container(
      padding: const EdgeInsets.all(S.x1),
      decoration: BoxDecoration(
        color: p.card2,
        borderRadius: R.rMd,
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: _TabPill(
              label: 'Regole ($rulesCount)',
              icon: LucideIcons.slidersHorizontal,
              active: activeIndex == 0,
              onTap: () => onSelect(0),
            ),
          ),
          const SizedBox(width: S.x1),
          Expanded(
            child: _TabPill(
              label: 'Notifiche ($historyCount)',
              icon: LucideIcons.bell,
              active: activeIndex == 1,
              onTap: () => onSelect(1),
            ),
          ),
          const SizedBox(width: S.x1),
          Expanded(
            child: _TabPill(
              label: 'Log ($logCount)',
              icon: LucideIcons.history,
              active: activeIndex == 2,
              onTap: () => onSelect(2),
            ),
          ),
        ],
      ),
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Pressable(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: S.x2, vertical: S.x2),
        decoration: BoxDecoration(
          color: active ? p.card : C.n900.withValues(alpha: 0),
          borderRadius: R.rSm,
          border: active ? Border.all(color: p.line) : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 14,
              color: active ? p.on(C.crimson) : p.ink2,
            ),
            const SizedBox(width: S.x1),
            Flexible(
              child: Text(
                label,
                style: F.cap.copyWith(
                  color: active ? p.ink : p.ink2,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Rule Card ────────────────────────────────────────────────────────────────

class _RuleCard extends StatelessWidget {
  const _RuleCard({
    required this.index,
    required this.total,
    required this.rule,
    required this.relay,
    required this.connected,
    required this.isThisLooping,
    required this.onToggle,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onTest,
    required this.onStop,
    required this.onEdit,
    required this.onDelete,
  });

  final int index;
  final int total;
  final NotificationRule rule;
  final NotificationRelay relay;
  final bool connected;
  final bool isThisLooping;
  final ValueChanged<bool> onToggle;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback onTest;
  final VoidCallback onStop;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  String _appSummary() => switch (rule.appMode) {
        AppMatchMode.any => 'Qualsiasi app',
        AppMatchMode.include => rule.packages.isEmpty
            ? 'Nessuna app'
            : rule.packages.length == 1
                ? relay.displayNameFor(rule.packages.first)
                : '${relay.displayNameFor(rule.packages.first)} +${rule.packages.length - 1}',
        AppMatchMode.exclude => rule.packages.isEmpty
            ? 'Qualsiasi app'
            : 'Tutte tranne ${rule.packages.length}',
      };

  String _condSummary() {
    final active = [
      for (final cond in rule.conditions)
        if (cond.operator != TextMatchOperator.any &&
            cond.query.trim().isNotEmpty)
          cond,
    ];
    if (active.isEmpty) return 'Qualsiasi contenuto';
    return active
        .map((c) => '${c.operator.label} “${c.query.trim()}”')
        .join(' ${rule.combinator.label} ');
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final dimmed = !rule.enabled;

    return Opacity(
      opacity: dimmed ? 0.58 : 1.0,
      child: Surface(
        pad: const EdgeInsets.all(S.x4),
        onTap: onEdit,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header row: priority badge, up/down reorder, enable switch
            Row(
              children: [
                Pill('#${index + 1}', C.indigo),
                const SizedBox(width: S.x2),
                if (total > 1) ...[
                  _MiniIconBtn(
                    icon: LucideIcons.chevronUp,
                    label: 'Alza priorità',
                    onTap: onMoveUp,
                  ),
                  _MiniIconBtn(
                    icon: LucideIcons.chevronDown,
                    label: 'Abbassa priorità',
                    onTap: onMoveDown,
                  ),
                ],
                const Spacer(),
                Switch(
                  value: rule.enabled,
                  onChanged: onToggle,
                  activeTrackColor: p.fill(C.crimson),
                ),
              ],
            ),
            const SizedBox(height: S.x2),

            // BuzzKill visual pills summary
            Wrap(
              spacing: S.x2,
              runSpacing: S.x2,
              children: [
                Pill(_appSummary(), C.blue, icon: LucideIcons.smartphone),
                Pill(_condSummary(), C.purple, icon: LucideIcons.search, wrap: true),
                Pill(
                  rule.actionSummary,
                  C.crimson,
                  icon: rule.loop ? LucideIcons.repeat : LucideIcons.vibrate,
                ),
              ],
            ),

            // Optional BuzzKill extra badges
            if (rule.cooldownSec > 0 ||
                rule.schedule.enabled ||
                rule.onlyScreenOff ||
                rule.ignoreQuietHours) ...[
              const SizedBox(height: S.x2),
              Wrap(
                spacing: S.x2,
                runSpacing: S.x1,
                children: [
                  if (rule.cooldownSec > 0)
                    Text(
                      '⏱ Cooldown ${rule.cooldownSec >= 60 ? '${rule.cooldownSec ~/ 60}m' : '${rule.cooldownSec}s'}',
                      style: F.cap.copyWith(color: p.ink2),
                    ),
                  if (rule.schedule.enabled)
                    Text(
                      '🕒 ${rule.schedule.summary}',
                      style: F.cap.copyWith(color: p.ink2),
                    ),
                  if (rule.onlyScreenOff)
                    Text(
                      '📱 Solo schermo spento',
                      style: F.cap.copyWith(color: p.ink2),
                    ),
                  if (rule.ignoreQuietHours)
                    Text(
                      '🌙 Ignora silenzioso',
                      style: F.cap.copyWith(color: p.on(C.orange)),
                    ),
                ],
              ),
            ],

            const SizedBox(height: S.x3),
            Divider(height: 1, color: p.line),
            const SizedBox(height: S.x2),

            // Action strip: Prova / Ferma, Modifica, Elimina
            Row(
              children: [
                Pressable(
                  onTap: isThisLooping ? onStop : (connected ? onTest : null),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: S.x3,
                      vertical: S.x1,
                    ),
                    decoration: BoxDecoration(
                      color: isThisLooping
                          ? p.fill(C.crimson)
                          : (connected ? p.wash(C.crimson) : p.card2),
                      borderRadius: R.rPill,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isThisLooping ? LucideIcons.square : LucideIcons.play,
                          size: 13,
                          color: isThisLooping
                              ? p.inkOnFill
                              : (connected ? p.on(C.crimson) : p.ink2),
                        ),
                        const SizedBox(width: S.x1),
                        Text(
                          isThisLooping ? 'Ferma' : 'Prova',
                          style: F.cap.copyWith(
                            color: isThisLooping
                                ? p.inkOnFill
                                : (connected ? p.on(C.crimson) : p.ink2),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: S.x2),
                Pressable(
                  onTap: onEdit,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: S.x2,
                      vertical: S.x1,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(LucideIcons.pencil, size: 14, color: p.ink2),
                        const SizedBox(width: S.x1),
                        Text('Modifica', style: F.cap.copyWith(color: p.ink2)),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                _MiniIconBtn(
                  icon: LucideIcons.trash2,
                  label: 'Elimina regola',
                  color: C.crimson,
                  onTap: onDelete,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniIconBtn extends StatelessWidget {
  const _MiniIconBtn({
    required this.icon,
    required this.label,
    this.color,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final Color? color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final enabled = onTap != null;
    final fg = !enabled
        ? p.ink2.withValues(alpha: 0.35)
        : (color != null ? p.on(color!) : p.ink2);
    return Pressable(
      onTap: onTap,
      semanticLabel: label,
      child: Icon(icon, size: 18, color: fg),
    );
  }
}

// ── Empty Rules Card ─────────────────────────────────────────────────────────

class _EmptyRulesCard extends StatelessWidget {
  const _EmptyRulesCard({required this.onCreate});
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Surface(
      pad: const EdgeInsets.all(S.x5),
      child: Column(
        children: [
          Icon(LucideIcons.sparkles, size: 28, color: p.on(C.crimson)),
          const SizedBox(height: S.x2),
          Text(
            'Nessuna regola configurata',
            style: F.head.copyWith(color: p.ink),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: S.x2),
          Text(
            'Crea regole stile BuzzKill: es. fai vibrare la band in modo Veloce quando arriva un messaggio da WhatsApp che contiene “urgente”, oppure in Loop per le chiamate o gli allarmi.',
            style: F.cap.copyWith(color: p.ink2),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: S.x3),
          Pressable(
            onTap: onCreate,
            child: Pill('Crea la prima regola', C.crimson, icon: LucideIcons.plus),
          ),
        ],
      ),
    );
  }
}

// ── 3 Native Patterns Quick-Test Card ────────────────────────────────────────

class _NativePatternsCard extends StatelessWidget {
  const _NativePatternsCard({required this.connected, required this.onTest});
  final bool connected;
  final Future<bool> Function(NativeVibrationType) onTest;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Surface(
      pad: const EdgeInsets.all(S.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('TEST RAPIDO PATTERN NATIVI', style: F.over.copyWith(color: p.ink2)),
          const SizedBox(height: S.x1),
          Text(
            connected
                ? 'Tocca un pattern per sentirlo subito al polso.'
                : 'Collega la band per testare i 3 pattern nativi.',
            style: F.cap.copyWith(color: p.ink2),
          ),
          const SizedBox(height: S.x3),
          Row(
            children: [
              for (var i = 0; i < NativeVibrationType.values.length; i++) ...[
                if (i > 0) const SizedBox(width: S.x2),
                Expanded(
                  child: _PatternChip(
                    type: NativeVibrationType.values[i],
                    enabled: connected,
                    onTap: () => onTest(NativeVibrationType.values[i]),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _PatternChip extends StatelessWidget {
  const _PatternChip({
    required this.type,
    required this.enabled,
    required this.onTap,
  });

  final NativeVibrationType type;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final icon = switch (type) {
      NativeVibrationType.normal => LucideIcons.vibrate,
      NativeVibrationType.fast => LucideIcons.zap,
      NativeVibrationType.alarm => LucideIcons.bellRing,
    };
    return Pressable(
      onTap: enabled ? onTap : null,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: S.x2, vertical: S.x3),
        decoration: BoxDecoration(
          color: enabled ? p.card2 : p.card2.withValues(alpha: 0.5),
          borderRadius: R.rSm,
          border: Border.all(color: p.line),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 18,
              color: enabled ? p.on(C.crimson) : p.ink2,
            ),
            const SizedBox(height: S.x1),
            Text(
              type.label,
              style: F.body.copyWith(color: enabled ? p.ink : p.ink2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              type.subtitle,
              style: F.cap.copyWith(color: p.ink2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Collapsible MacroDroid / Tasker Card ─────────────────────────────────────

class _MacroDroidCard extends StatelessWidget {
  const _MacroDroidCard({
    required this.expanded,
    required this.token,
    required this.copied,
    required this.onToggle,
    required this.onCopyToken,
  });

  final bool expanded;
  final String? token;
  final bool copied;
  final VoidCallback onToggle;
  final VoidCallback onCopyToken;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Surface(
      pad: const EdgeInsets.all(S.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Pressable(
            onTap: onToggle,
            child: Row(
              children: [
                Icon(LucideIcons.workflow, size: 18, color: p.on(C.indigo)),
                const SizedBox(width: S.x2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'MacroDroid / Tasker (avanzato)',
                        style: F.body.copyWith(color: p.ink),
                      ),
                      Text(
                        'Trigger esterno via Broadcast Intent',
                        style: F.cap.copyWith(color: p.ink2),
                      ),
                    ],
                  ),
                ),
                Icon(
                  expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                  size: 18,
                  color: p.ink2,
                ),
              ],
            ),
          ),
          if (expanded) ...[
            const SizedBox(height: S.x3),
            Text(
              'Azione Intent: wtf.openstrap.openstrap_edge.ACTION_BUZZ\n'
              'Extra opzionale: pattern = 0 (Normale) | 1 (Sveglia) | 2 (Veloce)\n'
              'Extra obbligatorio: token (copiabile sotto)',
              style: F.cap.copyWith(color: p.ink2),
            ),
            if (token != null && token!.isNotEmpty) ...[
              const SizedBox(height: S.x3),
              BigButton(
                copied ? 'Token copiato' : 'Copia token autenticazione',
                icon: copied ? LucideIcons.check : LucideIcons.copy,
                color: C.indigo,
                soft: true,
                onTap: onCopyToken,
              ),
            ],
          ],
        ],
      ),
    );
  }
}

// ── Notification History Tab (In-RAM Only) ───────────────────────────────────

class _HistorySection extends StatelessWidget {
  const _HistorySection({
    required this.history,
    required this.relay,
    required this.onClear,
    required this.onCreateFrom,
  });

  final List<NotificationHistoryEntry> history;
  final NotificationRelay relay;
  final VoidCallback onClear;
  final ValueChanged<NotificationHistoryEntry> onCreateFrom;

  String _fmtTime(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Ultime 40 notifiche solo in RAM (mai salvate su disco). Tocca “Crea regola” per filtrarne subito una.',
                style: F.cap.copyWith(color: p.ink2),
              ),
            ),
            if (history.isNotEmpty) ...[
              const SizedBox(width: S.x2),
              Pressable(
                onTap: onClear,
                child: Pill('Svuota', C.n500, icon: LucideIcons.trash2),
              ),
            ],
          ],
        ),
        const SizedBox(height: S.x3),
        if (history.isEmpty)
          Surface(
            pad: const EdgeInsets.all(S.x5),
            child: Column(
              children: [
                Icon(LucideIcons.inbox, size: 28, color: p.ink2),
                const SizedBox(height: S.x2),
                Text(
                  'Nessuna notifica ricevuta finora',
                  style: F.head.copyWith(color: p.ink),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: S.x1),
                Text(
                  relay.enabled && relay.permissionGranted
                      ? 'Appena arriva una notifica sul telefono comparirà qui con il pulsante per trasformarla in una regola.'
                      : 'Attiva le regole notifiche e concedi il permesso qui sopra per iniziare a vedere le notifiche.',
                  style: F.cap.copyWith(color: p.ink2),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          )
        else
          for (final entry in history) ...[
            Surface(
              pad: const EdgeInsets.all(S.x3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _HistoryIcon(
                        label: relay.displayNameFor(entry.packageName),
                        bytes: entry.iconBytes ?? relay.iconFor(entry.packageName),
                      ),
                      const SizedBox(width: S.x2),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              relay.displayNameFor(entry.packageName),
                              style: F.body.copyWith(color: p.ink),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              entry.packageName,
                              style: F.cap.copyWith(color: p.ink2),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      Text(
                        _fmtTime(entry.receivedAt),
                        style: F.cap.copyWith(color: p.ink2),
                      ),
                    ],
                  ),
                  if (entry.title.trim().isNotEmpty) ...[
                    const SizedBox(height: S.x2),
                    Text(
                      entry.title.trim(),
                      style: F.body.copyWith(color: p.ink),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (entry.body.trim().isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      entry.body.trim(),
                      style: F.cap.copyWith(color: p.ink2),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  const SizedBox(height: S.x2),
                  Row(
                    children: [
                      if (entry.matchedActionSummary != null)
                        Pill(
                          'Attivata: ${entry.matchedActionSummary}',
                          C.green,
                          icon: LucideIcons.check,
                        )
                      else
                        Text(
                          'Nessuna regola attivata',
                          style: F.cap.copyWith(color: p.ink2),
                        ),
                      const Spacer(),
                      Pressable(
                        onTap: () => onCreateFrom(entry),
                        child: Pill(
                          'Crea regola',
                          C.crimson,
                          icon: LucideIcons.plus,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: S.x2),
          ],
      ],
    );
  }
}

class _HistoryIcon extends StatelessWidget {
  const _HistoryIcon({required this.label, this.bytes});
  final String label;
  final Uint8List? bytes;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final b = bytes;
    if (b != null && b.isNotEmpty) {
      return ClipRRect(
        borderRadius: R.rSm,
        child: Image.memory(
          b,
          width: 28,
          height: 28,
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
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.wash(C.blue), borderRadius: R.rSm),
      child: Text(letter, style: F.cap.copyWith(color: p.on(C.blue))),
    );
  }
}

// ── Strap Vibration Log Tab ──────────────────────────────────────────────────

enum _LogFilter {
  all('Tutte'),
  notifications('Notifiche'),
  alarms('Sveglie'),
  reminders('Promemoria'),
  other('Altro');

  const _LogFilter(this.label);
  final String label;

  bool matches(VibrationSource s) => switch (this) {
        _LogFilter.all => true,
        _LogFilter.notifications => s == VibrationSource.notification,
        _LogFilter.alarms =>
          s == VibrationSource.alarm || s == VibrationSource.smartWake,
        _LogFilter.reminders =>
          s == VibrationSource.water ||
              s == VibrationSource.medication ||
              s == VibrationSource.inactivity,
        _LogFilter.other =>
          s == VibrationSource.workout ||
              s == VibrationSource.breathing ||
              s == VibrationSource.tasker ||
              s == VibrationSource.findBand ||
              s == VibrationSource.test ||
              s == VibrationSource.other,
      };
}

class _VibrationLogSection extends StatelessWidget {
  const _VibrationLogSection({
    required this.entries,
    required this.filter,
    required this.onFilterChanged,
    required this.onClear,
  });

  final List<VibrationLogEntry> entries;
  final _LogFilter filter;
  final ValueChanged<_LogFilter> onFilterChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final filtered = [
      for (final e in entries)
        if (filter.matches(e.source)) e,
    ];
    final now = DateTime.now();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < _LogFilter.values.length; i++) ...[
                if (i > 0) const SizedBox(width: S.x2),
                _LogFilterChip(
                  label: _LogFilter.values[i].label,
                  selected: filter == _LogFilter.values[i],
                  onTap: () => onFilterChanged(_LogFilter.values[i]),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: S.x2),
        Row(
          children: [
            Expanded(
              child: Text(
                filtered.length == 1
                    ? '1 vibrazione'
                    : '${filtered.length} vibrazioni',
                style: F.cap.copyWith(color: p.ink2),
              ),
            ),
            if (entries.isNotEmpty)
              Pressable(
                onTap: onClear,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: S.x2,
                    vertical: S.x1,
                  ),
                  child: Text(
                    'Svuota',
                    style: F.cap.copyWith(
                      color: p.on(C.crimson),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: S.x2),
        if (entries.isEmpty)
          const StatusCard(
            'Nessuna vibrazione registrata',
            'Qui compariranno tutte le vibrazioni inviate al cinturino con data, ora e motivo.',
            icon: LucideIcons.history,
          )
        else if (filtered.isEmpty)
          const StatusCard(
            'Nessuna vibrazione in questa categoria',
            'Seleziona un altro filtro per visualizzare le altre vibrazioni registrate.',
            icon: LucideIcons.history,
          )
        else
          for (final entry in filtered) ...[
            _VibrationLogRow(entry: entry, now: now),
            const SizedBox(height: S.x2),
          ],
      ],
    );
  }
}

class _LogFilterChip extends StatelessWidget {
  const _LogFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
        decoration: BoxDecoration(
          color: selected ? p.fill(C.crimson) : p.card2,
          borderRadius: R.rPill,
          border: selected ? null : Border.all(color: p.line),
        ),
        child: Text(
          label,
          style: F.cap.copyWith(
            color: selected ? p.inkOnFill : p.ink2,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _VibrationLogRow extends StatelessWidget {
  const _VibrationLogRow({required this.entry, required this.now});

  final VibrationLogEntry entry;
  final DateTime now;

  static (Color, IconData) _metaFor(VibrationSource source) => switch (source) {
        VibrationSource.notification => (C.crimson, LucideIcons.bell),
        VibrationSource.alarm => (C.orange, LucideIcons.alarmClock),
        VibrationSource.smartWake => (C.domSleep, LucideIcons.sunrise),
        VibrationSource.workout => (C.green, LucideIcons.activity),
        VibrationSource.breathing => (C.teal, LucideIcons.wind),
        VibrationSource.water => (C.blue, LucideIcons.droplet),
        VibrationSource.medication => (C.purple, LucideIcons.pill),
        VibrationSource.inactivity => (C.orange, LucideIcons.footprints),
        VibrationSource.tasker => (C.domSleep, LucideIcons.workflow),
        VibrationSource.findBand => (C.blue, LucideIcons.radar),
        VibrationSource.test => (C.n500, LucideIcons.vibrate),
        VibrationSource.other => (C.n500, LucideIcons.zap),
      };

  static String _fmtTimestamp(int timestampMs, DateTime now) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final date = DateTime(dt.year, dt.month, dt.day);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    if (date == today) return 'Oggi $hh:$mm';
    if (date == yesterday) return 'Ieri $hh:$mm';
    final dd = dt.day.toString().padLeft(2, '0');
    final mo = dt.month.toString().padLeft(2, '0');
    return '$dd/$mo $hh:$mm';
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final (color, icon) = _metaFor(entry.source);
    final hasPattern =
        entry.patternLabel != null && entry.patternLabel!.trim().isNotEmpty;

    return Surface(
      pad: const EdgeInsets.all(S.x3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: p.wash(color),
              borderRadius: R.rSm,
            ),
            child: Icon(icon, size: 18, color: p.on(color)),
          ),
          const SizedBox(width: S.x3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.title,
                  style: F.body.copyWith(
                    color: p.ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (entry.detail.trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    entry.detail,
                    style: F.cap.copyWith(color: p.ink2),
                  ),
                ],
                if (hasPattern || !entry.delivered) ...[
                  const SizedBox(height: S.x1),
                  Wrap(
                    spacing: S.x1,
                    runSpacing: S.x1,
                    children: [
                      if (hasPattern) Pill(entry.patternLabel!, color),
                      if (!entry.delivered)
                        const Pill('Non consegnata', C.n500),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: S.x2),
          Text(
            _fmtTimestamp(entry.timestampMs, now),
            style: F.over.copyWith(color: p.ink3),
            textAlign: TextAlign.right,
          ),
        ],
      ),
    );
  }
}
