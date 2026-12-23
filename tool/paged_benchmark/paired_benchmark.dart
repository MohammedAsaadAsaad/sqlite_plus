import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite_plus/sqlite_plus.dart';
import 'package:sqlite_plus/sqlite_plus_io.dart';

/// Paired AOT benchmark workload using only APIs present in both baseline
/// `90d9327` and `feat/large-db-paged-engine`.
///
/// Usage: `paired_benchmark <dbPath>`
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Usage: paired_benchmark <dbPath>');
    exit(2);
  }
  final dbPath = args[0];
  final fileBytes = Uint8List.fromList(await File(dbPath).readAsBytes());

  final results = <String, double>{};

  // 1) In-memory read-only point lookups (2,000 queries across 25,000 rows).
  {
    final storage = MemoryStorageBackend();
    await storage.write(0, fileBytes);
    final db = await SqliteDatabase.openReadOnly(storage);
    // Warmup
    for (var i = 1; i <= 50; i++) {
      await db.query('SELECT tag FROM items WHERE id = ?', [i * 100]);
    }
    final sw = Stopwatch()..start();
    var sum = 0;
    for (var i = 0; i < 2000; i++) {
      final id = ((i * 7919) % 25000) + 1;
      final r = await db.query('SELECT id, tag FROM items WHERE id = ?', [id]);
      sum += r.rows.length;
    }
    sw.stop();
    if (sum != 2000) throw StateError('Unexpected row count: $sum');
    results['memory_point_lookup_2000_ms'] =
        double.parse((sw.elapsedMicroseconds / 1000.0).toStringAsFixed(3));
    await db.close();
  }

  // 2) In-memory range scans (200 scans of 100 rows each).
  {
    final storage = MemoryStorageBackend();
    await storage.write(0, fileBytes);
    final db = await SqliteDatabase.openReadOnly(storage);
    final sw = Stopwatch()..start();
    var sum = 0;
    for (var i = 0; i < 200; i++) {
      final start = (i * 100) + 1;
      final r = await db.query(
          'SELECT id, tag FROM items WHERE id >= ? AND id < ?',
          [start, start + 100]);
      sum += r.rows.length;
    }
    sw.stop();
    if (sum != 20000) throw StateError('Unexpected range sum: $sum');
    results['memory_range_scan_200x100_ms'] =
        double.parse((sw.elapsedMicroseconds / 1000.0).toStringAsFixed(3));
    await db.close();
  }

  // 3) On-disk openReadOnlyFile point lookups (1,000 queries on 25,000-row ~20 MB DB).
  {
    final db = await openReadOnlyFile(dbPath);
    // Warmup working set
    for (var i = 0; i < 20; i++) {
      await db.query('SELECT id, tag FROM items WHERE id = ?', [(i * 500) + 1]);
    }
    final sw = Stopwatch()..start();
    var sum = 0;
    for (var i = 0; i < 1000; i++) {
      // Working set of 200 hot keys across the 25k table
      final id = ((i % 200) * 123) + 1;
      final r = await db.query('SELECT id, tag FROM items WHERE id = ?', [id]);
      sum += r.rows.length;
    }
    sw.stop();
    if (sum != 1000) throw StateError('Unexpected file lookup sum: $sum');
    results['file_point_lookup_1000_ms'] =
        double.parse((sw.elapsedMicroseconds / 1000.0).toStringAsFixed(3));
    await db.close();
  }

  // 4) On-disk openReadOnlyFile secondary index seeks (500 queries).
  {
    final db = await openReadOnlyFile(dbPath);
    final sw = Stopwatch()..start();
    var sum = 0;
    for (var i = 0; i < 500; i++) {
      final id = ((i % 100) * 241) + 1;
      final r = await db
          .query('SELECT id, tag FROM items WHERE tag = ?', ['tag-$id']);
      sum += r.rows.length;
    }
    sw.stop();
    if (sum != 500) throw StateError('Unexpected index seek sum: $sum');
    results['file_index_seek_500_ms'] =
        double.parse((sw.elapsedMicroseconds / 1000.0).toStringAsFixed(3));
    await db.close();
  }

  // 5) MutableSqliteDatabase 2,000-row transaction insert + 500 point lookups.
  {
    final sw = Stopwatch()..start();
    final db = await MutableSqliteDatabase.create();
    await db.execute(
        'CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT NOT NULL, score INTEGER)');
    await db.execute('BEGIN');
    for (var i = 1; i <= 2000; i++) {
      await db
          .execute('INSERT INTO t VALUES (?, ?, ?)', [i, 'item-$i', i % 100]);
    }
    await db.execute('COMMIT');
    var sum = 0;
    for (var i = 0; i < 500; i++) {
      final id = ((i * 37) % 2000) + 1;
      final r = await db.query('SELECT name FROM t WHERE id = ?', [id]);
      sum += r.rows.length;
    }
    sw.stop();
    if (sum != 500) throw StateError('Unexpected mutable sum: $sum');
    results['mutable_insert2k_query500_ms'] =
        double.parse((sw.elapsedMicroseconds / 1000.0).toStringAsFixed(3));
    await db.close();
  }

  stdout.writeln(jsonEncode(results));
}
