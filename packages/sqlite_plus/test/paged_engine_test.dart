import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite_plus/sqlite_plus.dart';
import 'package:sqlite_plus/sqlite_plus_io.dart';
import 'package:test/test.dart';

const _pin =
    '2026-05-05 10:34:17 c88b22011a54b4f6fbd149e9f8e4de77658ce58143a1af0e3785e4e6475127e9';

void main() {
  String cli() =>
      Platform.environment['SQLITE_PLUS_SQLITE3'] ??
      '/tmp/sqlite-build/sqlite3';

  Future<String?> pinnedCli() async {
    final tool = cli();
    if (!File(tool).existsSync()) return null;
    final id =
        await Process.run(tool, [':memory:', 'SELECT sqlite_source_id();']);
    expect(id.exitCode, 0, reason: id.stderr.toString());
    expect(id.stdout.toString().trim(), _pin);
    return tool;
  }

  Future<String> runCli(String tool, String path, String sql) async {
    final res = await Process.run(tool, [path, sql]);
    expect(res.exitCode, 0, reason: '${res.stderr}\n$sql');
    return res.stdout.toString().trim();
  }

  test(
      'PagedSqliteDatabase multi-level B-tree splits, overflow, secondary index, UPDATE/DELETE match SQLite 3.53.1',
      () async {
    final tool = await pinnedCli();
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-paged-rw-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/paged.db';

    final db = await openPagedDatabase(path, maxCachedPages: 32);
    await db.execute(
        'CREATE TABLE notes(id INTEGER PRIMARY KEY, tag TEXT NOT NULL, body TEXT, raw BLOB)');
    await db.execute('CREATE INDEX idx_notes_tag ON notes(tag)');

    // Insert 1,200 rows including large overflow blobs (>5 KiB) in one transaction.
    await db.execute('BEGIN');
    final bigBlob =
        Uint8List.fromList(List<int>.generate(5200, (i) => i % 251));
    for (var i = 1; i <= 1200; i++) {
      await db.execute(
        'INSERT INTO notes(id, tag, body, raw) VALUES (?, ?, ?, ?)',
        [
          i,
          'tag-${(i * 37) % 100}',
          'item-$i-${'a' * (i % 80)}',
          i % 40 == 0 ? bigBlob : null,
        ],
      );
    }
    await db.execute('COMMIT');

    expect((await db.query('SELECT count(*) FROM notes')).rows.single.single,
        BigInt.from(1200));

    // Update a single row (with overflow replacement) and delete rows.
    await db.execute(
      'UPDATE notes SET tag = ?, body = ? WHERE id = ?',
      ['updated-tag', 'revised-body', 600],
    );
    await db.execute('DELETE FROM notes WHERE id = ?', [40]);
    await db.execute('DELETE FROM notes WHERE id = ?', [80]);

    // Insert after delete to exercise freelist reuse.
    await db.execute(
      'INSERT INTO notes(id, tag, body, raw) VALUES (?, ?, ?, ?)',
      [1201, 'reused-tag', 'after-freelist', bigBlob],
    );

    expect(
        (await db.query("SELECT id, body FROM notes WHERE tag = 'updated-tag'"))
            .rows,
        [
          [BigInt.from(600), 'revised-body']
        ]);
    expect(
        (await db.query('SELECT length(raw) FROM notes WHERE id = 1201'))
            .rows
            .single
            .single,
        BigInt.from(5200));
    expect(db.cachedPageCount, lessThanOrEqualTo(32));
    await db.close();

    // Verify with pinned official SQLite 3.53.1!
    if (tool != null) {
      expect(await runCli(tool, path, 'PRAGMA integrity_check;'), 'ok');
      expect(await runCli(tool, path, 'SELECT count(*) FROM notes;'), '1199');
      expect(
          await runCli(tool, path,
              "SELECT id, body FROM notes WHERE tag='updated-tag';"),
          '600|revised-body');
      expect(
          await runCli(
              tool, path, 'SELECT length(raw) FROM notes WHERE id=1201;'),
          '5200');
    }
  });

  test(
      'savepoints, rollback, and crash recovery (mid-write) recover identically in sqlite_plus and SQLite 3.53.1',
      () async {
    final tool = await pinnedCli();
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-paged-crash-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/crash.db';

    final db = await openPagedDatabase(path, maxCachedPages: 32);
    await db.execute('CREATE TABLE kv(id INTEGER PRIMARY KEY, val TEXT)');
    await db.execute("INSERT INTO kv VALUES (1, 'committed')");

    // Test savepoint rollback.
    await db.execute('BEGIN');
    await db.execute("INSERT INTO kv VALUES (2, 'outer')");
    await db.execute('SAVEPOINT sp1');
    await db.execute("INSERT INTO kv VALUES (3, 'inner')");
    await db.execute('ROLLBACK TO sp1');
    await db.execute('RELEASE sp1');
    await db.execute('COMMIT');

    expect((await db.query('SELECT id, val FROM kv ORDER BY id')).rows, [
      [BigInt.one, 'committed'],
      [BigInt.two, 'outer'],
    ]);

    // Simulate a crash MID-DATABASE-WRITE after syncing official rollback journal!
    db.pager.crashPoint = PagePagerCrashPoint.midDatabaseWrite;
    await db.execute('BEGIN');
    for (var i = 10; i < 60; i++) {
      await db.execute('INSERT INTO kv VALUES (?, ?)', [i, 'uncommitted-$i']);
    }
    await expectLater(db.execute('COMMIT'), throwsStateError);
    await db.close();

    // Verify hot journal exists and copy crashed DB + journal for SQLite 3.53.1 test too.
    final copyPath = '${dir.path}/crash_sqlite_copy.db';
    File(path).copySync(copyPath);
    File('$path-journal').copySync('$copyPath-journal');

    // 1) Recover with sqlite_plus openPagedDatabase (streaming recovery).
    final recovered = await openPagedDatabase(path);
    expect((await recovered.query('SELECT id, val FROM kv ORDER BY id')).rows, [
      [BigInt.one, 'committed'],
      [BigInt.two, 'outer'],
    ]);
    await recovered.close();

    // 2) Recover the exact same crashed files with official SQLite 3.53.1!
    if (tool != null) {
      expect(await runCli(tool, copyPath, 'PRAGMA integrity_check;'), 'ok');
      expect(
          await runCli(tool, copyPath, 'SELECT id, val FROM kv ORDER BY id;'),
          '1|committed\n2|outer');
      expect(await runCli(tool, path, 'PRAGMA integrity_check;'), 'ok');
    }
  });

  test(
      'streaming queryCursor and maxQueryRows guard enforce O(1) iteration and memory caps',
      () async {
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-cursor-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/cursor.db';

    final db = await openPagedDatabase(path, maxCachedPages: 16);
    await db.execute('CREATE TABLE nums(id INTEGER PRIMARY KEY, v TEXT)');
    await db.execute('BEGIN');
    for (var i = 1; i <= 500; i++) {
      await db.execute('INSERT INTO nums VALUES (?, ?)', [i, 'v$i']);
    }
    await db.execute('COMMIT');
    await db.close();

    final reader = await openReadOnlyFile(path, maxCachedPages: 16);
    addTearDown(reader.close);

    // Streaming cursor stops early after 5 rows without scanning the whole table.
    final beforeDisk = reader.diskPagesRead;
    final first5 = await reader
        .queryCursor('SELECT id, v FROM nums WHERE id > 100 ORDER BY id')
        .take(5)
        .toList();
    expect(first5.map((r) => (r[0] as BigInt).toInt()).toList(),
        [101, 102, 103, 104, 105]);
    expect(reader.diskPagesRead - beforeDisk, lessThan(10));

    // maxQueryRows rejects unbounded materialized query cleanly.
    reader.maxQueryRows = 50;
    await expectLater(
      reader.query('SELECT * FROM nums'),
      throwsA(isA<SqlException>()),
    );
    // Bounded query within cap still succeeds.
    expect((await reader.query('SELECT * FROM nums LIMIT 20')).rows.length, 20);
  });

  test(
      'O(log N) page-level INSERT/UPDATE/DELETE directly on >64 MiB official SQLite 3.53.1 database',
      () async {
    final tool = await pinnedCli();
    if (tool == null) {
      markTestSkipped('pinned sqlite3 is not installed');
      return;
    }
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-72mb-rw-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/huge_rw.db';

    // Build ~72 MiB rollback-mode SQLite 3.53.1 DB.
    final res = await Process.run(tool, [
      path,
      '''
PRAGMA page_size = 4096;
PRAGMA journal_mode = DELETE;
CREATE TABLE big(id INTEGER PRIMARY KEY, tag TEXT NOT NULL, payload BLOB);
CREATE INDEX idx_big_tag ON big(tag);
WITH RECURSIVE cnt(x) AS (
  SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < 18500
)
INSERT INTO big(id, tag, payload)
SELECT x, 't' || (x % 500), zeroblob(3800) FROM cnt;
'''
    ]);
    expect(res.exitCode, 0, reason: res.stderr.toString());
    expect(File(path).lengthSync(), greaterThan(64 * 1024 * 1024));

    // Open >64 MiB database for R/W with only 64-page (256 KiB) cache!
    final db = await openPagedDatabase(path, maxCachedPages: 64);
    final writesBefore = db.diskPagesWritten;

    await db.execute(
      'UPDATE big SET tag = ? WHERE id = ?',
      ['edited_in_place', 9250],
    );
    await db.execute(
      'INSERT INTO big(id, tag, payload) VALUES (?, ?, ?)',
      [18501, 'inserted_tail', Uint8List(3800)],
    );
    await db.execute('DELETE FROM big WHERE id = ?', [1]);

    // Mutating 3 rows in a 72 MiB (~18,500 page) database touches only O(log N) pages!
    final pagesTouched = db.diskPagesWritten - writesBefore;
    expect(pagesTouched, lessThan(40),
        reason: 'Only O(log N) pages should be written (wrote $pagesTouched)');
    expect(db.cachedPageCount, lessThanOrEqualTo(64));
    await db.close();

    // Verify official SQLite 3.53.1 integrity_check and modified values!
    expect(await runCli(tool, path, 'PRAGMA integrity_check;'), 'ok');
    expect(
        await runCli(
            tool, path, "SELECT id FROM big WHERE tag='edited_in_place';"),
        '9250');
    expect(
        await runCli(
            tool, path, "SELECT id FROM big WHERE tag='inserted_tail';"),
        '18501');
    expect(
        await runCli(tool, path, 'SELECT count(*) FROM big WHERE id=1;'), '0');
  });
}
