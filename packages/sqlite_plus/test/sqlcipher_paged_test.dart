import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite_plus/sqlite_plus_io.dart';
import 'package:test/test.dart';

void main() {
  test(
      'openReadOnlySqlCipherFile streams multi-page encrypted DB with LRU cache',
      () async {
    final dir = await Directory.systemTemp.createTemp('sqlcipher-paged-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/vault.db';

    // Create a multi-page encrypted database (> 40 pages).
    final cipher = await SqlCipherDatabase.create(
      'correct-horse-battery-staple',
      iterations: 2000,
    );
    await cipher.database.execute(
        'CREATE TABLE secrets(id INTEGER PRIMARY KEY, note TEXT NOT NULL)');
    await cipher.database.execute('BEGIN');
    for (var i = 1; i <= 200; i++) {
      await cipher.database.execute(
        'INSERT INTO secrets VALUES (?, ?)',
        [i, 'secret-$i-${'x' * 700}'],
      );
    }
    await cipher.database.execute('COMMIT');
    await saveSqlCipher(path, cipher);
    await cipher.close();

    // Ensure no temp files were left behind by atomic saveSqlCipher.
    final files = dir.listSync().map((e) => e.uri.pathSegments.last).toList();
    expect(files, ['vault.db']);

    // Open streaming page-level SQLCipher reader with small LRU cache (8 pages).
    final db = await openReadOnlySqlCipherFile(
      path,
      'correct-horse-battery-staple',
      iterations: 2000,
      maxCachedPages: 8,
    );
    try {
      final totalPages = File(path).lengthSync() ~/ 4096;
      expect(totalPages, greaterThan(20));
      // Opening only decrypted page 1 + sqlite_schema — far fewer than all pages!
      expect(db.diskPagesRead, lessThan(totalPages));

      // Point lookup via B-tree seek touches only O(log N) pages.
      final diskBeforeSeek = db.diskPagesRead;
      final row = await db.query('SELECT note FROM secrets WHERE id = 173');
      expect(row.rows, [
        ['secret-173-${'x' * 700}']
      ]);
      expect(db.diskPagesRead - diskBeforeSeek, lessThanOrEqualTo(4));

      // Repeated lookup hits LRU cache with zero extra decryptions/reads.
      final diskBeforeRepeat = db.diskPagesRead;
      final hitsBeforeRepeat = db.cacheHits;
      final repeat = await db.query('SELECT note FROM secrets WHERE id = 173');
      expect(repeat.rows, row.rows);
      expect(db.diskPagesRead, diskBeforeRepeat);
      expect(db.cacheHits, greaterThan(hitsBeforeRepeat));
      expect(db.cachedPageCount, lessThanOrEqualTo(8));
    } finally {
      await db.close();
    }
  });

  test('SqlCipherStorage rejects wrong passphrase and tampered ciphertext',
      () async {
    final dir = await Directory.systemTemp.createTemp('sqlcipher-tamper-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/tamper.db';

    final cipher =
        await SqlCipherDatabase.create('top-secret', iterations: 1000);
    await cipher.database
        .execute('CREATE TABLE t(id INTEGER PRIMARY KEY, body TEXT)');
    await cipher.database.execute('INSERT INTO t VALUES (1, ?)', ['a' * 2000]);
    await cipher.database.execute('INSERT INTO t VALUES (2, ?)', ['b' * 2000]);
    await cipher.database.execute('INSERT INTO t VALUES (3, ?)', ['c' * 2000]);
    await saveSqlCipher(path, cipher);
    await cipher.close();

    // Wrong passphrase fails immediately at open (page 1 MAC mismatch).
    await expectLater(
      openReadOnlySqlCipherFile(path, 'wrong-pass', iterations: 1000),
      throwsFormatException,
    );

    // Flip 1 byte in page 2 (leaves page 1 valid so open succeeds, page 2 fails).
    final bytes = Uint8List.fromList(await File(path).readAsBytes());
    expect(bytes.length, greaterThanOrEqualTo(8192));
    bytes[4096 + 100] ^= 0x01;
    final tamperedPath = '${dir.path}/tampered_p2.db';
    await File(tamperedPath).writeAsBytes(bytes, flush: true);

    final db = await openReadOnlySqlCipherFile(tamperedPath, 'top-secret',
        iterations: 1000, maxCachedPages: 4);
    try {
      await expectLater(
        db.query('SELECT * FROM t'),
        throwsFormatException,
      );
    } finally {
      await db.close();
    }
  });

  test('SqlCipherKeys.zeroize clears key material in place', () {
    final salt = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
    final keys = SqlCipher.derive('passphrase', salt, iterations: 100);
    expect(keys.encryptionKey.any((b) => b != 0), isTrue);
    expect(keys.hmacKey.any((b) => b != 0), isTrue);
    keys.zeroize();
    expect(keys.encryptionKey.every((b) => b == 0), isTrue);
    expect(keys.hmacKey.every((b) => b == 0), isTrue);
  });
}
