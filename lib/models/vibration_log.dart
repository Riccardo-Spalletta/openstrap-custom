// Persistent local log of all vibrations sent to the strap.
//
// Privacy: never stores raw notification body/message text — only the source,
// app/trigger title, short reason/rule summary, optional pattern label, and
// delivery status.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Origin category for a vibration sent to the strap.
enum VibrationSource {
  notification,
  alarm,
  smartWake,
  workout,
  breathing,
  water,
  medication,
  inactivity,
  tasker,
  findBand,
  test,
  other;

  static VibrationSource fromName(String? raw) =>
      VibrationSource.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => VibrationSource.other,
      );
}

/// Immutable record of a single vibration event triggered on the strap.
class VibrationLogEntry {
  final String id;
  final int timestampMs;
  final VibrationSource source;
  final String title;
  final String detail;
  final String? patternLabel;
  final bool delivered;

  const VibrationLogEntry({
    required this.id,
    required this.timestampMs,
    required this.source,
    required this.title,
    this.detail = '',
    this.patternLabel,
    this.delivered = true,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestampMs': timestampMs,
        'source': source.name,
        'title': title,
        'detail': detail,
        if (patternLabel != null) 'patternLabel': patternLabel,
        'delivered': delivered,
      };

  factory VibrationLogEntry.fromJson(Map<String, dynamic> json) {
    final rawLabel = json['patternLabel']?.toString();
    final patternLabel =
        rawLabel == null || rawLabel.trim().isEmpty ? null : rawLabel;
    return VibrationLogEntry(
      id: json['id']?.toString() ?? '',
      timestampMs: (json['timestampMs'] as num?)?.toInt() ?? 0,
      source: VibrationSource.fromName(json['source']?.toString()),
      title: json['title']?.toString() ?? '',
      detail: json['detail']?.toString() ?? '',
      patternLabel: patternLabel,
      delivered: json['delivered'] != false,
    );
  }
}

/// Ring-buffered, SharedPreferences-backed store of recent strap vibrations.
class VibrationLogStore extends ChangeNotifier {
  VibrationLogStore({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const String prefsKey = 'vibration_log_v1';
  static const int maxEntries = 200;

  final DateTime Function() _now;
  List<VibrationLogEntry> _entries = const [];
  int _seq = 0;
  Future<void> _ioQueue = Future.value();

  /// Entries ordered newest first.
  List<VibrationLogEntry> get entries => List.unmodifiable(_entries);

  /// Load persisted log entries from [SharedPreferences]. Tolerates corrupt JSON.
  Future<void> load() async {
    await _ioQueue;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.trim().isEmpty) {
        _entries = const [];
      } else {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final parsed = <VibrationLogEntry>[
            for (final item in decoded.whereType<Map>())
              VibrationLogEntry.fromJson(item.cast<String, dynamic>()),
          ];
          _entries = List.unmodifiable(
            parsed.length > maxEntries ? parsed.sublist(0, maxEntries) : parsed,
          );
        } else {
          _entries = const [];
        }
      }
    } catch (_) {
      _entries = const [];
    }
    notifyListeners();
  }

  /// Record a new strap vibration event (newest first) and persist asynchronously.
  void record({
    required VibrationSource source,
    required String title,
    String detail = '',
    String? patternLabel,
    bool delivered = true,
    int? timestampMs,
  }) {
    final ts = timestampMs ?? _now().millisecondsSinceEpoch;
    final cleanLabel =
        patternLabel == null || patternLabel.trim().isEmpty
            ? null
            : patternLabel.trim();
    final entry = VibrationLogEntry(
      id: 'vib_${ts}_${++_seq}',
      timestampMs: ts,
      source: source,
      title: title,
      detail: detail,
      patternLabel: cleanLabel,
      delivered: delivered,
    );
    final next = [entry, ..._entries];
    _entries = List.unmodifiable(
      next.length > maxEntries ? next.sublist(0, maxEntries) : next,
    );
    notifyListeners();
    _ioQueue = _ioQueue.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode([for (final e in _entries) e.toJson()]);
      await prefs.setString(prefsKey, encoded);
    }).catchError((_) {});
    unawaited(_ioQueue);
  }

  /// Remove all entries from memory and persistent storage.
  Future<void> clear() {
    _entries = const [];
    notifyListeners();
    _ioQueue = _ioQueue.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(prefsKey);
    }).catchError((_) {});
    return _ioQueue;
  }
}
