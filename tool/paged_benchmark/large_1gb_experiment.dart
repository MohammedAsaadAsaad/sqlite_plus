import 'dart:convert';
import 'dart:io';

import 'package:sqlite_plus/sqlite_plus_io.dart';

/// Reproducible AOT experiment against a real 1.0+ GiB official SQLite 3.53.1
/// database file.
///
/// Modes (invoked in separate fresh AOT processes so Peak RSS / VmHWM is exact
/// for each workload):
///   `dart compile exe tool/paged_benchmark/large_1gb_experiment.dart -o /tmp/large_1gb_exp`
///   `/tmp/large_1gb_exp readonly <path>`
///   `/tmp/large_1gb_exp wal <path>`
///   `/tmp/large_1gb_exp readwrite <path>`
Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln(
        'Usage: large_1gb_experiment <readonly|wal|readwrite> <dbPath>');
    exit(2);
  }
  final mode = args[0];
  final path = args[1];
  final fileBytes = await File(path).length();

  switch (mode) {
    case 'readonly':
      await _runReadOnly(path, fileBytes);
    case 'wal':
      await _runWal(path, fileBytes);
    case 'readwrite':
      await _runReadWrite(path, fileBytes);
    default:
      stderr.writeln('Unknown mode: $mode');
      exit(2);
  }
}

Map<String, Object?> _rssStats() {
  var vmHwmKiB = -1;
  var vmRssKiB = -1;
  final statusFile = File('/proc/self/status');
  if (statusFile.existsSync()) {
    for (final line in statusFile.readAsLinesSync()) {
      if (line.startsWith('VmHWM:')) {
        vmHwmKiB = int.tryParse(line.split(RegExp(r'\s+'))[1]) ?? -1;
      } else if (line.startsWith('VmRSS:')) {
        vmRssKiB = int.tryParse(line.split(RegExp(r'\s+'))[1]) ?? -1;
      }
    }
  }
  return {
    'vmHwmMiB': vmHwmKiB >= 0
        ? double.parse((vmHwmKiB / 1024).toStringAsFixed(2))
        : null,
    'vmRssMiB': vmRssKiB >= 0
        ? double.parse((vmRssKiB / 1024).toStringAsFixed(2))
        : null,
    'processMaxRssMiB':
        double.parse((ProcessInfo.maxRss / (1024 * 1024)).toStringAsFixed(2)),
    'processCurrentRssMiB': double.parse(
        (ProcessInfo.currentRss / (1024 * 1024)).toStringAsFixed(2)),
  };
}

Future<void> _runReadOnly(String path, int fileBytes) async {
  final sw = Stopwatch()..start();
  final db = await openReadOnlyFile(path, maxCachedPages: 1024);
  final openMs = sw.elapsedMicroseconds / 1000.0;
  final openDiskPages = db.diskPagesRead;

  try {
    sw
      ..reset()
      ..start();
    final schema = await db.query(
        "SELECT type, name FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%'");
    final schemaMs = sw.elapsedMicroseconds / 1000.0;

    sw
      ..reset()
      ..start();
    final firstPage =
        await db.browse('SELECT id, tag FROM items ORDER BY id LIMIT 50');
    final firstPageMs = sw.elapsedMicroseconds / 1000.0;

    sw
      ..reset()
      ..start();
    final midPage = await db.browse(
        'SELECT id, tag FROM items WHERE id > 132500 ORDER BY id LIMIT 50');
    final midPageMs = sw.elapsedMicroseconds / 1000.0;

    sw
      ..reset()
      ..start();
    final endPage = await db.browse(
        'SELECT id, tag FROM items WHERE id > 264950 ORDER BY id LIMIT 50');
    final endPageMs = sw.elapsedMicroseconds / 1000.0;

    final diskBeforeCold = db.diskPagesRead;
    sw
      ..reset()
      ..start();
    final coldLookup =
        await db.query('SELECT id, tag FROM items WHERE id = 200000');
    final coldLookupMs = sw.elapsedMicroseconds / 1000.0;
    final coldLookupDiskPages = db.diskPagesRead - diskBeforeCold;

    final diskBeforeWarm = db.diskPagesRead;
    final hitsBeforeWarm = db.cacheHits;
    sw
      ..reset()
      ..start();
    final warmLookup =
        await db.query('SELECT id, tag FROM items WHERE id = 200000');
    final warmLookupMs = sw.elapsedMicroseconds / 1000.0;
    final warmLookupDiskPages = db.diskPagesRead - diskBeforeWarm;
    final warmLookupCacheHits = db.cacheHits - hitsBeforeWarm;

    final diskBeforeIdx = db.diskPagesRead;
    sw
      ..reset()
      ..start();
    final idxSeek =
        await db.query("SELECT id, tag FROM items WHERE tag = 'tag-199999'");
    final idxSeekMs = sw.elapsedMicroseconds / 1000.0;
    final idxSeekDiskPages = db.diskPagesRead - diskBeforeIdx;

    sw
      ..reset()
      ..start();
    var cursorCount = 0;
    await for (final _ in db.queryCursor(
        'SELECT id, tag FROM items WHERE id > 100000 LIMIT 10000')) {
      cursorCount++;
    }
    final cursor10kMs = sw.elapsedMicroseconds / 1000.0;

    final out = {
      'mode': 'readonly',
      'fileBytes': fileBytes,
      'fileGiB':
          double.parse((fileBytes / (1024 * 1024 * 1024)).toStringAsFixed(3)),
      'totalPages': fileBytes ~/ 4096,
      'maxCachedPages': 1024,
      'openMs': double.parse(openMs.toStringAsFixed(3)),
      'openDiskPages': openDiskPages,
      'schemaCount': schema.rows.length,
      'schemaMs': double.parse(schemaMs.toStringAsFixed(3)),
      'firstPageRows': firstPage.rows.length,
      'firstPageMs': double.parse(firstPageMs.toStringAsFixed(3)),
      'midPageFirstId': midPage.rows.first[0].toString(),
      'midPageRows': midPage.rows.length,
      'midPageMs': double.parse(midPageMs.toStringAsFixed(3)),
      'endPageFirstId': endPage.rows.first[0].toString(),
      'endPageRows': endPage.rows.length,
      'endPageMs': double.parse(endPageMs.toStringAsFixed(3)),
      'coldLookupTag': coldLookup.rows.single[1],
      'coldLookupMs': double.parse(coldLookupMs.toStringAsFixed(3)),
      'coldLookupDiskPages': coldLookupDiskPages,
      'warmLookupTag': warmLookup.rows.single[1],
      'warmLookupMs': double.parse(warmLookupMs.toStringAsFixed(3)),
      'warmLookupDiskPages': warmLookupDiskPages,
      'warmLookupCacheHits': warmLookupCacheHits,
      'indexSeekId': idxSeek.rows.single[0].toString(),
      'indexSeekMs': double.parse(idxSeekMs.toStringAsFixed(3)),
      'indexSeekDiskPages': idxSeekDiskPages,
      'cursor10kRows': cursorCount,
      'cursor10kMs': double.parse(cursor10kMs.toStringAsFixed(3)),
      'totalDiskPagesRead': db.diskPagesRead,
      'totalCacheHits': db.cacheHits,
      'totalCacheMisses': db.cacheMisses,
      'cachedPageCount': db.cachedPageCount,
      'memory': _rssStats(),
    };
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(out));
  } finally {
    await db.close();
  }
}

Future<void> _runWal(String path, int fileBytes) async {
  final walFile = File('$path-wal');
  final walBytes = walFile.existsSync() ? walFile.lengthSync() : 0;
  final sw = Stopwatch()..start();
  final db = await openReadOnlyFile(path, maxCachedPages: 1024);
  final openMs = sw.elapsedMicroseconds / 1000.0;
  try {
    final r1 = await db.query('SELECT tag FROM items WHERE id = 1');
    final rMid = await db.query('SELECT tag FROM items WHERE id = 132500');
    final rEnd = await db.query('SELECT tag FROM items WHERE id = 265000');
    final rNew = await db.query('SELECT tag FROM items WHERE id = 265001');
    final out = {
      'mode': 'wal',
      'fileBytes': fileBytes,
      'fileGiB':
          double.parse((fileBytes / (1024 * 1024 * 1024)).toStringAsFixed(3)),
      'walBytes': walBytes,
      'openMs': double.parse(openMs.toStringAsFixed(3)),
      'row1Tag': r1.rows.single[0],
      'row132500Tag': rMid.rows.single[0],
      'row265000Tag': rEnd.rows.single[0],
      'row265001Tag': rNew.rows.single[0],
      'totalDiskPagesRead': db.diskPagesRead,
      'cachedPageCount': db.cachedPageCount,
      'memory': _rssStats(),
    };
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(out));
  } finally {
    await db.close();
  }
}

Future<void> _runReadWrite(String path, int fileBytes) async {
  final sw = Stopwatch()..start();
  final db = await openPagedDatabase(path, create: false, maxCachedPages: 1024);
  final openMs = sw.elapsedMicroseconds / 1000.0;

  try {
    final readsBefore = db.diskPagesRead;
    final writesBefore = db.diskPagesWritten;
    sw
      ..reset()
      ..start();
    await db.execute('BEGIN');
    await db.execute(
      "UPDATE items SET tag = 'tag-updated-132500' WHERE id = 132500",
    );
    await db.execute(
      "INSERT INTO items(id, tag, payload) VALUES (265002, 'tag-inserted-265002', ?)",
      ['N' * 3800],
    );
    await db.execute('DELETE FROM items WHERE id = 50000');
    await db.execute('COMMIT');
    final txMs = sw.elapsedMicroseconds / 1000.0;
    final txDiskReads = db.diskPagesRead - readsBefore;
    final txDiskWrites = db.diskPagesWritten - writesBefore;

    final checkUpdated =
        await db.query('SELECT tag FROM items WHERE id = 132500');
    final checkInserted = await db
        .query("SELECT id FROM items WHERE tag = 'tag-inserted-265002'");
    final checkDeleted =
        await db.query('SELECT id FROM items WHERE id = 50000');

    final out = {
      'mode': 'readwrite',
      'fileBytes': fileBytes,
      'fileGiB':
          double.parse((fileBytes / (1024 * 1024 * 1024)).toStringAsFixed(3)),
      'totalPages': db.pageCount,
      'openMs': double.parse(openMs.toStringAsFixed(3)),
      'txUpdateInsertDeleteMs': double.parse(txMs.toStringAsFixed(3)),
      'txDiskPagesRead': txDiskReads,
      'txDiskPagesWritten': txDiskWrites,
      'updatedTag': checkUpdated.rows.single[0],
      'insertedIdByIndex': checkInserted.rows.single[0].toString(),
      'deletedRowCount': checkDeleted.rows.length,
      'cachedPageCount': db.cachedPageCount,
      'memory': _rssStats(),
    };
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(out));
  } finally {
    await db.close();
  }
}
