import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite_plus/sqlite_plus.dart';
import 'package:sqlite_plus_browser/src/recent_files.dart';
import 'package:sqlite_plus_browser/src/session.dart';

void main() {
  test('BrowserSession.openFile streams paged mode with keyset afterRowid',
      () async {
    final dir = Directory.systemTemp.createTempSync('browser-paged-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/big.db';

    final db = await MutableSqliteDatabase.create();
    await db.execute(
        'CREATE TABLE records(id INTEGER PRIMARY KEY, label TEXT NOT NULL)');
    await db.execute('CREATE INDEX idx_records_label ON records(label)');
    await db.execute('BEGIN');
    for (var i = 1; i <= 150; i++) {
      await db.execute('INSERT INTO records VALUES (?, ?)', [i, 'row-$i']);
    }
    await db.execute('COMMIT');
    await File(path).writeAsBytes(db.exportImage(), flush: true);
    await db.close();

    final session = BrowserSession();
    addTearDown(session.close);

    // Force paged mode (simulating >16 MiB / 1 GB file).
    await session.openFile(path, forcePaged: true, maxCachedPages: 16);
    expect(session.isOpen, isTrue);
    expect(session.isReadOnly, isTrue);
    expect(session.filePath, path);
    expect(session.objects.map((o) => o.name),
        containsAll(['records', 'idx_records_label']));

    // First page via offset 0.
    final page1 = await session.slice('records', limit: 20);
    expect(page1.rows.length, 20);
    expect(page1.rows.first[0], BigInt.one);
    expect(page1.rows.last[0], BigInt.from(20));

    // Jump via O(log N) keyset afterRowid.
    final pageJump =
        await session.slice('records', limit: 10, afterRowid: BigInt.from(120));
    expect(pageJump.rows.length, 10);
    expect(pageJump.rows.first[0], BigInt.from(121));
    expect(pageJump.rows.last[0], BigInt.from(130));
    expect(pageJump.hasMore, isTrue);
    expect(pageJump.hasPrevious, isTrue);

    // Step backward via O(log N) keyset beforeRowid (returned in ascending order).
    final pagePrev = await session.slice('records',
        limit: 10, beforeRowid: BigInt.from(121));
    expect(pagePrev.rows.length, 10);
    expect(pagePrev.rows.first[0], BigInt.from(111));
    expect(pagePrev.rows.last[0], BigInt.from(120));
    expect(pagePrev.hasMore, isTrue);
    expect(pagePrev.hasPrevious, isTrue);

    // Jump to end via O(log N) reverse scan without needing COUNT(*).
    final pageEnd = await session.slice('records', limit: 10, fromEnd: true);
    expect(pageEnd.rows.length, 10);
    expect(pageEnd.rows.first[0], BigInt.from(141));
    expect(pageEnd.rows.last[0], BigInt.from(150));
    expect(pageEnd.offset, -1);
    expect(pageEnd.hasMore, isFalse);
    expect(pageEnd.hasPrevious, isTrue);

    // SQL read works; writes and exportBytes fail clearly without crashing.
    final queried =
        await session.run("SELECT label FROM records WHERE id = 145");
    expect(queried.rows, [
      ['row-145']
    ]);
    await expectLater(
      session.updateCell('records', BigInt.one, 'label', 'blocked'),
      throwsA(isA<SqlException>()),
    );
    expect(session.exportBytes, throwsStateError);

    // RecentStore.rememberPath does not duplicate bytes into copies/.
    final recents = RecentStore.directory(Directory('${dir.path}/recents'));
    await recents.rememberPath(name: 'big.db', path: path);
    expect(recents.readablePath(recents.files.single), path);
    expect(Directory('${dir.path}/recents/copies').existsSync(), isFalse);
  });

  test('BrowserSession.openFile with pagedWritable edits in place on disk',
      () async {
    final dir = Directory.systemTemp.createTempSync('browser-paged-rw-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/editable.db';

    final db = await MutableSqliteDatabase.create();
    await db.execute(
        'CREATE TABLE items(id INTEGER PRIMARY KEY, label TEXT NOT NULL)');
    await db
        .execute('INSERT INTO items VALUES (1, ?), (2, ?)', ['old-1', 'old-2']);
    await File(path).writeAsBytes(db.exportImage(), flush: true);
    await db.close();

    final session = BrowserSession();
    await session.openFile(path,
        forcePaged: true, pagedWritable: true, maxCachedPages: 16);
    expect(session.isOpen, isTrue);
    expect(session.isPaged, isTrue);
    expect(session.isReadOnly, isFalse);

    await session.updateCell('items', BigInt.from(2), 'label', 'edited-2');
    final check = await session.run('SELECT label FROM items WHERE id = 2');
    expect(check.rows, [
      ['edited-2']
    ]);
    await session.close();

    // Verify persistence on disk after reopening.
    final verify = BrowserSession();
    addTearDown(verify.close);
    await verify.openFile(path, forcePaged: true);
    final persisted = await verify.run('SELECT label FROM items WHERE id = 2');
    expect(persisted.rows, [
      ['edited-2']
    ]);
  });
}
