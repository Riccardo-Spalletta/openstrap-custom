import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/compute/derivation_engine.dart' show kAlgoVersion;
import 'package:openstrap_edge/data/activity_store.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/models/activity_suggestion.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<Database> openTestDb() async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await db.execute('''CREATE TABLE sleep_nap (
      id TEXT PRIMARY KEY, day_id TEXT NOT NULL, start_ts INTEGER NOT NULL,
      end_ts INTEGER NOT NULL, source TEXT NOT NULL, payload_json TEXT
    )''');
    await db.execute('''CREATE TABLE sessions (
      id TEXT PRIMARY KEY, start_ts INTEGER NOT NULL, end_ts INTEGER
    )''');
    await db.execute('''CREATE TABLE workout_suggestions (
      id TEXT PRIMARY KEY, date TEXT, start_ts INTEGER, end_ts INTEGER,
      dismissed INTEGER, created_at INTEGER
    )''');
    await db.execute('''CREATE TABLE day_result (
      day_id TEXT NOT NULL, algo_version INTEGER NOT NULL,
      payload_json TEXT NOT NULL, PRIMARY KEY (day_id, algo_version)
    )''');
    await ActivityStore.create(db);
    await db.update('activity_review_meta', {'activated_at': 0, 'legacy_migrated': 1});
    return db;
  }

  Future<void> insertMainSleep(Database db, String dayId, int onsetSec, int offsetSec) async {
    final payload = jsonEncode({
      'sleep': {
        'window': {
          'value': {'onset_ms': onsetSec * 1000, 'offset_ms': offsetSec * 1000},
        },
      },
    });
    await db.insert('day_result', {
      'day_id': dayId,
      'algo_version': kAlgoVersion,
      'payload_json': payload,
    });
  }

  test('pending() and pendingCount() automatically retire stale naps overlapping main sleep', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final store = ActivityStore(db);

    final sleepStart = DateTime(2026, 12, 15, 23, 30).millisecondsSinceEpoch ~/ 1000;
    final sleepEnd = DateTime(2026, 12, 16, 7, 30).millisecondsSinceEpoch ~/ 1000;
    final napStart = DateTime(2026, 12, 16, 0, 15).millisecondsSinceEpoch ~/ 1000;
    final napEnd = DateTime(2026, 12, 16, 1, 15).millisecondsSinceEpoch ~/ 1000;
    final afternoonNapStart = DateTime(2026, 12, 16, 14, 0).millisecondsSinceEpoch ~/ 1000;
    final afternoonNapEnd = DateTime(2026, 12, 16, 14, 45).millisecondsSinceEpoch ~/ 1000;
    final nowTs = DateTime(2026, 12, 16, 16, 0).millisecondsSinceEpoch ~/ 1000;

    // 1. Before main sleep settles, both naps are accepted as pending.
    await store.reconcile(ActivityKind.nap, [
      {'start': napStart, 'end': napEnd, 'duration_min': 60},
      {'start': afternoonNapStart, 'end': afternoonNapEnd, 'duration_min': 45},
    ]);
    expect(await store.pendingCount(nowTs: nowTs), 2);

    // 2. Main sleep later settles and covers [23:30..07:30].
    final wakeDay = dayLabelOf(DateTime(2026, 12, 16, 7, 30));
    await insertMainSleep(db, wakeDay, sleepStart, sleepEnd);

    // 3. Reading pendingCount() / pending() automatically retires the overlapping nap,
    // while keeping the genuine afternoon nap.
    expect(await store.pendingCount(nowTs: nowTs), 1);
    final remaining = await store.pending(nowTs: nowTs);
    expect(remaining, hasLength(1));
    expect(remaining.single.startTs, afternoonNapStart);
  });

  test('reconcile() drops new candidates and retires pending naps overlapping extraSleepWindows', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final store = ActivityStore(db);

    final sleepStart = DateTime(2026, 12, 15, 23, 0).millisecondsSinceEpoch ~/ 1000;
    final sleepEnd = DateTime(2026, 12, 16, 7, 0).millisecondsSinceEpoch ~/ 1000;
    final staleStart = DateTime(2026, 12, 15, 23, 15).millisecondsSinceEpoch ~/ 1000;
    final staleEnd = DateTime(2026, 12, 16, 0, 10).millisecondsSinceEpoch ~/ 1000;
    final newOverlapStart = DateTime(2026, 12, 16, 5, 30).millisecondsSinceEpoch ~/ 1000;
    final newOverlapEnd = DateTime(2026, 12, 16, 6, 30).millisecondsSinceEpoch ~/ 1000;
    final nowTs = DateTime(2026, 12, 16, 12, 0).millisecondsSinceEpoch ~/ 1000;

    // Existing pending nap from an earlier partial derive.
    await store.reconcile(ActivityKind.nap, [
      {'start': staleStart, 'end': staleEnd, 'duration_min': 55},
    ]);
    expect(await store.pendingCount(nowTs: nowTs), 1);

    // Next derive computes main sleep [23:00..07:00] BEFORE putDayResult commits it.
    final created = await store.reconcile(
      ActivityKind.nap,
      [
        {'start': newOverlapStart, 'end': newOverlapEnd, 'duration_min': 60},
      ],
      extraSleepWindows: [(startSec: sleepStart, endSec: sleepEnd)],
    );

    expect(created, isEmpty);
    expect(await store.pendingCount(nowTs: nowTs), 0);
  });
}
