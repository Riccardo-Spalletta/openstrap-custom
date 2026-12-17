import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../compute/body_battery.dart';
import '../ui2.dart';

/// BioCharge / Body Battery card on Home.
///
/// Renders the current day's (or past day's) 5..100 energy score with dynamic
/// status colour, horizontal gauge bar, morning-vs-drain balance line, and an
/// honest empty state when neither Recovery nor Sleep is available. Tapping
/// opens a transparent breakdown bottom sheet.
class BodyBatteryCard extends StatelessWidget {
  final BodyBatteryReading reading;
  final VoidCallback? onTap;

  const BodyBatteryCard({super.key, required this.reading, this.onTap});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    if (reading.isEmpty) {
      return _emptyCard(c, p);
    }

    final score = reading.score!;
    final accent = _accentFor(reading.zone!);
    final statusLabel = _statusLabel(reading.zone!);
    final statusIcon = _statusIcon(reading.zone!);
    final morning = reading.morningCharge!;
    final netDrain = reading.netDrainRounded;

    final startPrefix = reading.isCarryOver ? 'Ieri' : 'Mattina';
    final hasRecoveryAndSleep =
        reading.basis == BodyBatteryBasis.recovery && reading.sleepMin != null;
    final startPart = reading.isEstimated
        ? '$startPrefix ~$morning (stima sonno)'
        : hasRecoveryAndSleep
            ? '$startPrefix $morning (Recovery + Sonno · ${reading.readinessValue!.round()})'
            : '$startPrefix $morning (Recovery ${reading.readinessValue!.round()})';
    final drainPart = _drainSummary(reading, netDrain);

    return Surface(
      onTap: onTap ?? () => _showBreakdownSheet(c, reading),
      semanticLabel: 'Batteria $score su 100, $statusLabel. Tocca per il dettaglio.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.zap, size: 15, color: p.on(accent)),
              const SizedBox(width: S.x2),
              Expanded(
                child: Wrap(
                  spacing: S.x2,
                  runSpacing: S.x1,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'BATTERIA',
                      style: F.over.copyWith(color: p.ink3),
                    ),
                    if (reading.isCarryOver)
                      const Pill('PRE-SONNO', C.indigo),
                    if (reading.isEstimated)
                      const Pill('STIMA', C.orange),
                  ],
                ),
              ),
              const SizedBox(width: S.x2),
              Pill(statusLabel, accent, icon: statusIcon),
            ],
          ),
          const SizedBox(height: S.x3),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text('$score', style: F.n48.copyWith(color: p.ink)),
                      const SizedBox(width: S.x2),
                      Text('/ 100', style: F.body.copyWith(color: p.ink3)),
                    ],
                  ),
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 18, color: p.ink3),
            ],
          ),
          const SizedBox(height: S.x3),
          _BatteryGaugeBar(fraction: score / 100.0, accent: accent),
          const SizedBox(height: S.x3),
          Text(
            '$startPart · $drainPart',
            style: F.cap.copyWith(color: p.ink2),
          ),
        ],
      ),
    );
  }

  Widget _emptyCard(BuildContext c, P p) {
    return Surface(
      onTap: onTap ?? () => _showBreakdownSheet(c, reading),
      semanticLabel: 'Batteria non disponibile per questa giornata.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.batteryWarning, size: 15, color: p.ink3),
              const SizedBox(width: S.x2),
              Text('BATTERIA', style: F.over.copyWith(color: p.ink3)),
              const Spacer(),
              const Pill('In attesa', C.silverDark),
            ],
          ),
          const SizedBox(height: S.x3),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('—', style: F.n34.copyWith(color: p.ink3)),
              const SizedBox(width: S.x2),
              Text('/ 100', style: F.body.copyWith(color: p.ink3)),
            ],
          ),
          const SizedBox(height: S.x2),
          Text(
            reading.isPastDay
                ? 'Nessun dato di Recovery o sonno registrato per questa giornata.'
                : 'Sincronizza la band per calcolare la carica dalla Recovery o dal sonno.',
            style: F.cap.copyWith(color: p.ink3),
          ),
        ],
      ),
    );
  }
}

class _BatteryGaugeBar extends StatelessWidget {
  final double fraction;
  final Color accent;

  const _BatteryGaugeBar({required this.fraction, required this.accent});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final clamped = fraction.clamp(0.05, 1.0);
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: R.rPill,
            child: Container(
              height: S.x2 + 2,
              color: p.track,
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: clamped,
                child: Container(
                  decoration: BoxDecoration(
                    color: p.fill(accent),
                    borderRadius: R.rPill,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: S.x1),
        Container(
          width: S.x1,
          height: S.x2 - 2,
          decoration: BoxDecoration(
            color: clamped >= 0.98 ? p.fill(accent) : p.track,
            borderRadius: R.rPill,
          ),
        ),
      ],
    );
  }
}

Color _accentFor(BodyBatteryZone zone) => switch (zone) {
      BodyBatteryZone.high => C.green,
      BodyBatteryZone.medium => C.orange,
      BodyBatteryZone.low => C.crimson,
    };

String _statusLabel(BodyBatteryZone zone) => switch (zone) {
      BodyBatteryZone.high => 'Carica alta',
      BodyBatteryZone.medium => 'In calo',
      BodyBatteryZone.low => 'Riserva',
    };

IconData _statusIcon(BodyBatteryZone zone) => switch (zone) {
      BodyBatteryZone.high => LucideIcons.batteryCharging,
      BodyBatteryZone.medium => LucideIcons.batteryMedium,
      BodyBatteryZone.low => LucideIcons.batteryLow,
    };

String _drainSummary(BodyBatteryReading r, int netDrain) {
  final strainStr = r.strainValue != null
      ? 'Strain ${r.strainValue!.toStringAsFixed(1)}'
      : 'veglia';
  final sign = netDrain >= 0 ? '-$netDrain' : '+${netDrain.abs()}';
  final base = r.isPastDay
      ? 'Consumo $sign ($strainStr)'
      : 'Consumo finora $sign ($strainStr)';
  if (r.napMin > 0 && r.napRecovery >= 1) {
    return '$base · +${r.napRecovery.round()} nap';
  }
  return base;
}

String _formatHoursMin(double minutes) {
  final total = minutes.round();
  final h = total ~/ 60;
  final m = total % 60;
  if (h <= 0) return '${m}m';
  if (m == 0) return '${h}h';
  return '${h}h ${m}m';
}

Future<void> _showBreakdownSheet(BuildContext c, BodyBatteryReading r) {
  final p = P.of(c);
  return showModalBottomSheet<void>(
    context: c,
    isScrollControlled: true,
    backgroundColor: p.card,
    sheetAnimationStyle: sheetMotion(c),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(R.xl)),
    ),
    builder: (ctx) => _BodyBatterySheet(reading: r),
  );
}

class _BodyBatterySheet extends StatelessWidget {
  final BodyBatteryReading reading;

  const _BodyBatterySheet({required this.reading});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final accent = reading.zone != null ? _accentFor(reading.zone!) : C.silverDark;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(S.x4, S.x3, S.x4, S.x5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: S.x10,
                height: S.x1,
                decoration: BoxDecoration(
                  color: p.track,
                  borderRadius: R.rPill,
                ),
              ),
            ),
            const SizedBox(height: S.x4),
            Row(
              children: [
                Icon(LucideIcons.zap, size: 18, color: p.on(accent)),
                const SizedBox(width: S.x2),
                Expanded(
                  child: Text(
                    'Bilancio Batteria',
                    style: F.t2.copyWith(color: p.ink),
                  ),
                ),
                if (!reading.isEmpty)
                  Pill(
                    '${reading.score} / 100',
                    accent,
                    icon: _statusIcon(reading.zone!),
                  ),
              ],
            ),
            const SizedBox(height: S.x1),
            Text(
              reading.isEmpty
                  ? 'Calcolo locale da Recovery, sonno e Strain giornaliero.'
                  : reading.isCarryOver
                      ? 'Giornata in corso da ieri (non hai ancora dormito): si ricaricherà al risveglio.'
                      : reading.isPastDay
                          ? 'Bilancio stimato a fine giornata (ricarica notturna vs consumo diurno).'
                          : 'Come varia oggi la tua carica tra ricarica notturna e consumo finora.',
              style: F.cap.copyWith(color: p.ink3),
            ),
            const SizedBox(height: S.x4),
            if (reading.isEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(S.x4),
                decoration: BoxDecoration(
                  color: p.card2,
                  borderRadius: R.rMd,
                ),
                child: Text(
                  'Per evitare numeri inventati, la Batteria viene calcolata solo quando la giornata ha almeno la Recovery o il sonno sincronizzato.',
                  style: F.body.copyWith(color: p.ink2),
                ),
              ),
            ] else ...[
              if (reading.isCarryOver) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(S.x3),
                  decoration: BoxDecoration(
                    color: p.wash(C.indigo),
                    borderRadius: R.rMd,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(LucideIcons.moon, size: 16, color: p.on(C.indigo)),
                      const SizedBox(width: S.x2),
                      Expanded(
                        child: Text(
                          'Pre-sonno (da ieri): sei ancora sveglio dopo mezzanotte, quindi la carica continua dalla giornata precedente finché non sincronizzi la nuova notte.',
                          style: F.cap.copyWith(color: p.ink),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: S.x3),
              ],
              if (reading.isEstimated) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(S.x3),
                  decoration: BoxDecoration(
                    color: p.wash(C.orange),
                    borderRadius: R.rMd,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(LucideIcons.info, size: 16, color: p.on(C.orange)),
                      const SizedBox(width: S.x2),
                      Expanded(
                        child: Text(
                          'Stima parziale: la Recovery non è ancora disponibile, quindi la carica mattutina è stimata solo dalla durata del sonno.',
                          style: F.cap.copyWith(color: p.ink),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: S.x3),
              ],
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(S.x4),
                decoration: BoxDecoration(
                  color: p.card2,
                  borderRadius: R.rMd,
                ),
                child: Column(
                  children: [
                    _BreakdownRow(
                      icon: LucideIcons.moonStar,
                      color: C.green,
                      label: reading.isEstimated
                          ? 'Partenza stimata (sonno)'
                          : 'Ricarica notturna (partenza)',
                      detail: reading.isEstimated
                          ? '${_formatHoursMin(reading.sleepMin!)} su ${_formatHoursMin(reading.sleepNeedMin ?? kDefaultSleepNeedMin)}'
                          : (reading.sleepMin != null
                              ? 'Basata su Recovery + Sonno (${reading.readinessValue!.round()}% · ${_formatHoursMin(reading.sleepMin!)})'
                              : 'Basata su Recovery ${reading.readinessValue!.round()}%'),
                      delta: '+${reading.morningCharge}',
                    ),
                    const SizedBox(height: S.x3),
                    _BreakdownRow(
                      icon: LucideIcons.flame,
                      color: C.crimson,
                      label: 'Consumo da Strain',
                      detail: reading.strainValue != null
                          ? 'Strain ${reading.strainValue!.toStringAsFixed(1)} su target ${reading.strainTargetValue.toStringAsFixed(1)}${reading.strainTargetPersonalized ? '' : ' (std)'}${reading.preSleepStrain >= 0.1 ? ' · escluso ${reading.preSleepStrain.toStringAsFixed(1)} pre-sonno' : ''}'
                          : 'Nessuno strain registrato',
                      delta: '-${reading.strainDrain.round()}',
                    ),
                    const SizedBox(height: S.x3),
                    _BreakdownRow(
                      icon: LucideIcons.sun,
                      color: C.orange,
                      label: 'Consumo di veglia',
                      detail: reading.isPastDay
                          ? 'Giornata completa (${reading.hoursAwake.toStringAsFixed(0)} h)'
                          : '${reading.hoursAwake.toStringAsFixed(1)} h trascorse dal risveglio',
                      delta: '-${reading.awakeDrain.round()}',
                    ),
                    if (reading.napMin > 0) ...[
                      const SizedBox(height: S.x3),
                      _BreakdownRow(
                        icon: LucideIcons.sparkles,
                        color: C.blue,
                        label: 'Recupero da riposini',
                        detail: '${reading.napMin} min di riposino',
                        delta: '+${reading.napRecovery.round()}',
                      ),
                    ],
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: S.x3),
                      child: Divider(height: 1, color: p.track),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            reading.isPastDay
                                ? 'Batteria a fine giornata'
                                : 'Batteria attuale',
                            style: F.head.copyWith(color: p.ink),
                          ),
                        ),
                        Text(
                          '${reading.score} / 100',
                          style: F.n24.copyWith(color: p.on(accent)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: S.x3),
              Text(
                'Valore mantenuto nel range realistico 5–100 e ricalcolato sul dispositivo a ogni sincronizzazione.',
                style: F.over.copyWith(color: p.ink3),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BreakdownRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String detail;
  final String delta;

  const _BreakdownRow({
    required this.icon,
    required this.color,
    required this.label,
    required this.detail,
    required this.delta,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final ink = p.on(color);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(S.x2),
          decoration: BoxDecoration(
            color: p.wash(color),
            borderRadius: R.rSm,
          ),
          child: Icon(icon, size: 15, color: ink),
        ),
        const SizedBox(width: S.x3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: F.body.copyWith(
                  color: p.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(detail, style: F.cap.copyWith(color: p.ink3)),
            ],
          ),
        ),
        const SizedBox(width: S.x2),
        Text(delta, style: F.n17.copyWith(color: ink)),
      ],
    );
  }
}
