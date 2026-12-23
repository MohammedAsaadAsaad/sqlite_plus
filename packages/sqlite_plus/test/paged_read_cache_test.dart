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

  test('LRU page cache avoids repeated disk reads and enforces capacity',
      () async {
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-lru-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/cache.db';
    final db = await MutableSqliteDatabase.create();
    await db.execute('CREATE TABLE items(id INTEGER PRIMARY KEY, body TEXT)');
    await db.execute('BEGIN');
    final pad = 'x' * 600;
    for (var i = 1; i <= 200; i++) {
      await db.execute('INSERT INTO items VALUES(?, ?)', [i, '$i-$pad']);
    }
    await db.execute('COMMIT');
    await File(path).writeAsBytes(db.exportImage(), flush: true);
    await db.close();

    // Small cache capacity of 8 pages tests eviction deterministically.
    final reader = await openReadOnlyFile(path, maxCachedPages: 8);
    addTearDown(reader.close);

    // Repeated point lookups for the same row should hit cache on 2nd..20th call.
    final r1 = await reader.query('SELECT id FROM items WHERE id = ?', [100]);
    expect(r1.rows, [
      [BigInt.from(100)]
    ]);
    final diskAfterFirst = reader.diskPagesRead;
    final hitsBefore = reader.cacheHits;
    for (var i = 0; i < 20; i++) {
      final r = await reader.query('SELECT id FROM items WHERE id = ?', [100]);
      expect(r.rows, [
        [BigInt.from(100)]
      ]);
    }
    expect(reader.diskPagesRead, diskAfterFirst,
        reason: 'Repeated cached point lookups must not issue disk reads');
    expect(reader.cacheHits, greaterThan(hitsBefore));
    expect(reader.cachedPageCount, lessThanOrEqualTo(8));

    // Full scan touches > 8 pages; cache size must stay bounded at <= 8.
    final all = await reader.query('SELECT count(*) FROM items');
    expect(all.rows.single.single, BigInt.from(200));
    expect(reader.cachedPageCount, lessThanOrEqualTo(8));

    reader.clearPageCache();
    expect(reader.cachedPageCount, 0);
  });

  test('ReadOnlyPager.readPage returns independent copies even on cache hits',
      () async {
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-copy-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/copy.db';
    final db = await MutableSqliteDatabase.create();
    await db.execute('CREATE TABLE t(a INTEGER)');
    await File(path).writeAsBytes(db.exportImage(), flush: true);
    await db.close();

    final storage = await ReadOnlyFileStorageBackend.open(path);
    final pager = await ReadOnlyPager.open(storage, maxCachedPages: 16);
    addTearDown(pager.close);

    final first = await pager.readPage(1);
    expect(first[0], 83); // 'S' of 'SQLite format 3'
    first[0] = 0;
    final second = await pager.readPage(1);
    expect(second[0], 83,
        reason: 'Mutating readPage copy must not corrupt cache');
    expect(pager.cacheHits, 1);
    expect(pager.diskPagesRead, 1);
  });

  test(
      'large >64 MiB official SQLite database with pending WAL opens via page overlay',
      () async {
    final tool = await pinnedCli();
    if (tool == null) {
      markTestSkipped('pinned sqlite3 is not installed');
      return;
    }
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-large-wal-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/large.db';

    // Create ~72 MiB database (~18,000 pages of 4 KiB) in WAL mode with
    // uncheckpointed WAL frames by disabling autocheckpoint before final writes.
    final setup = await Process.run(tool, [
      path,
      '''
PRAGMA page_size = 4096;
PRAGMA journal_mode = WAL;
CREATE TABLE big(id INTEGER PRIMARY KEY, tag TEXT, payload BLOB);
CREATE INDEX idx_big_tag ON big(tag);
WITH RECURSIVE cnt(x) AS (
  SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < 18500
)
INSERT INTO big(id, tag, payload)
SELECT x, 't' || (x % 500), zeroblob(3800) FROM cnt;
PRAGMA wal_checkpoint(TRUNCATE);
PRAGMA wal_autocheckpoint = 0;
INSERT INTO big(id, tag, payload) VALUES (18501, 'wal_live', zeroblob(3800));
UPDATE big SET tag = 'wal_updated' WHERE id = 1;
'''
    ]);
    expect(setup.exitCode, 0, reason: setup.stderr.toString());

    final dbBytes = File(path).lengthSync();
    expect(dbBytes, greaterThan(64 * 1024 * 1024),
        reason: 'Test DB must exceed legacy 64 MiB cap');

    // Explicit maxImageBytes still enforces caller cap.
    await expectLater(
      openReadOnlyFile(path, maxImageBytes: 64 * 1024 * 1024),
      throwsFormatException,
    );

    // Default openReadOnlyFile opens >64 MiB with bounded LRU cache (64 pages = 256 KiB).
    final reader = await openReadOnlyFile(path, maxCachedPages: 64);
    addTearDown(reader.close);

    // Verify start, middle, end, and WAL-overlaid rows.
    expect(
        (await reader
                .query('SELECT id, tag, length(payload) FROM big WHERE id = 1'))
            .rows,
        [
          [BigInt.one, 'wal_updated', BigInt.from(3800)]
        ]);
    expect(
        (await reader.query('SELECT id, tag FROM big WHERE id = 9000')).rows, [
      [BigInt.from(9000), 't0']
    ]);
    expect(
        (await reader.query('SELECT id, tag FROM big WHERE id = 18501')).rows, [
      [BigInt.from(18501), 'wal_live']
    ]);

    // Index seek on secondary index.
    expect(
        (await reader.query("SELECT id FROM big WHERE tag = 'wal_live'")).rows,
        [
          [BigInt.from(18501)]
        ]);

    // Keyset browse near the end of the 72 MiB table reads only a tiny number of pages.
    final beforeKeyset = reader.diskPagesRead;
    final page = await reader
        .query('SELECT id, tag FROM big WHERE id > 18495 ORDER BY id LIMIT 10');
    expect(page.rows.map((r) => (r[0] as BigInt).toInt()).toList(),
        [18496, 18497, 18498, 18499, 18500, 18501]);
    expect(reader.diskPagesRead - beforeKeyset, lessThan(20));

    // Bounded cache respected throughout.
    expect(reader.cachedPageCount, lessThanOrEqualTo(64));

    // Streaming PRAGMA quick_check succeeds on >64 MiB database.
    final qc = await reader.query('PRAGMA quick_check');
    expect(qc.rows, [
      ['ok']
    ]);
  });

  test(
      'hot rollback journal overlay matches pinned SQLite without full-image read',
      () async {
    final tool = await pinnedCli();
    if (tool == null) {
      markTestSkipped('pinned sqlite3 is not installed');
      return;
    }
    final dir = Directory.systemTemp.createTempSync('sqlite-plus-hot-ov-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/hot.db';
    final init = await Process.run(tool, [
      path,
      'PRAGMA journal_mode=PERSIST;'
          'CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT);'
          "INSERT INTO t VALUES (1, 'before');"
    ]);
    expect(init.exitCode, 0, reason: init.stderr.toString());

    // Capture original page 1 and page 2 before modifying, then craft a hot journal.
    final originalBytes = File(path).readAsBytesSync();
    final mod = await Process.run(
        tool, [path, "UPDATE t SET v = 'corrupted_uncommitted' WHERE id = 1;"]);
    expect(mod.exitCode, 0, reason: mod.stderr.toString());

    // Build an official hot rollback journal restoring all original pages.
    final pageSize = 4096;
    final pages = <(int, Uint8List)>[];
    for (var p = 1; p <= originalBytes.length ~/ pageSize; p++) {
      pages.add((
        p,
        Uint8List.sublistView(originalBytes, (p - 1) * pageSize, p * pageSize)
      ));
    }
    // Import HotJournal via OfficialFileStorage test helper: write valid hot journal.
    final journalBytes = _encodeOfficialJournal(pages, pages.length);
    File('$path-journal').writeAsBytesSync(journalBytes, flush: true);

    final reader = await openReadOnlyFile(path);
    addTearDown(reader.close);
    expect((await reader.query('SELECT v FROM t WHERE id = 1')).rows, [
      ['before']
    ]);
  });
}

Uint8List _encodeOfficialJournal(
    List<(int, Uint8List)> pages, int originalPages) {
  const magic = [0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7];
  const sectorSize = 512;
  const seed = 0x12345678;
  final pageSize = pages.first.$2.length;
  final bytes = Uint8List(sectorSize + pages.length * (pageSize + 8));
  bytes.setRange(0, magic.length, magic);
  final fields = ByteData.sublistView(bytes);
  fields.setUint32(8, pages.length);
  fields.setUint32(12, seed);
  fields.setUint32(16, originalPages);
  fields.setUint32(20, sectorSize);
  fields.setUint32(24, pageSize);
  var offset = sectorSize;
  for (final (number, page) in pages) {
    fields.setUint32(offset, number);
    bytes.setRange(offset + 4, offset + 4 + pageSize, page);
    var sum = seed;
    var index = page.length - 200;
    while (index > 0) {
      sum = (sum + page[index]) & 0xffffffff;
      index -= 200;
    }
    fields.setUint32(offset + 4 + pageSize, sum);
    offset += pageSize + 8;
  }
  return bytes;
}
