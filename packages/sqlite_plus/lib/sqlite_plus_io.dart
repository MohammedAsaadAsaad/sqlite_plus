/// Optional Pure Dart dart:io adapter. Do not import this library on the Web.
library;

import 'dart:io';
import 'dart:typed_data';

import 'src/btree/database_image_builder.dart';
import 'src/crypto/sqlcipher.dart';
import 'src/crypto/sqlcipher_storage.dart';
import 'src/pager/page_pager.dart';
import 'src/sql/database.dart';
import 'src/sql/mutable_database.dart';
import 'src/sql/paged_database.dart';
import 'src/storage/durable_file_storage_backend.dart';
import 'src/storage/official_file_storage.dart';
import 'src/storage/read_only_file_storage_backend.dart';

export 'src/crypto/sqlcipher.dart'
    show SqlCipher, SqlCipherDatabase, SqlCipherKeys;
export 'src/crypto/sqlcipher_storage.dart' show SqlCipherStorage;
export 'src/storage/read_only_file_storage_backend.dart';
export 'src/storage/durable_file_storage_backend.dart';
export 'src/storage/official_file_storage.dart'
    show OfficialFileStorage, SqliteLock;
export 'src/app/app_commands.dart' show Batch, ConflictAlgorithm, Transaction;
export 'src/connection/database_owner.dart';
export 'src/pager/page_pager.dart';
export 'src/sql/paged_database.dart';
export 'src/pagination/pagination.dart';
export 'src/pagination/pagination_io.dart';

export 'src/sql/mutable_database.dart' show MutableSqliteDatabase;

/// Opens [path] for page-level read/write access with bounded LRU memory.
///
/// Unlike [openFileImage] (which loads the full database into RAM) or
/// [openDatabase] (which uses an isolate + image pager), [openPagedDatabase]
/// streams pages directly from disk with official SQLite rollback-journal
/// durability and no loopback sockets — suitable for multi-gigabyte databases
/// and Android/iOS release builds.
///
/// Missing files are provisioned as an empty SQLite database when [create] is
/// true (default).
Future<PagedSqliteDatabase> openPagedDatabase(
  String path, {
  bool create = true,
  int pageSize = 4096,
  int encoding = 1,
  int maxCachedPages = MutablePagePager.defaultMaxCachedPages,
  bool directoryEntriesDurable = true,
}) async {
  if (!directoryEntriesDurable) {
    throw UnsupportedError('Durably provision database and sidecar first');
  }
  final dbFile = File(path);
  final journalFile = File('$path-journal');
  if (create && !await dbFile.exists()) {
    await dbFile.parent.create(recursive: true);
    final empty =
        DatabaseImageBuilder.empty(pageSize: pageSize, encoding: encoding);
    await dbFile.writeAsBytes(empty, flush: true);
  }
  if (!await dbFile.exists()) {
    throw FileSystemException('Database file does not exist', path);
  }
  if (!await journalFile.exists()) {
    await journalFile.parent.create(recursive: true);
    await journalFile.writeAsBytes(const <int>[], flush: true);
  }
  final main = await DurableFileStorageBackend.openExclusive(path,
      directoryEntryIsDurable: true);
  DurableFileStorageBackend? journal;
  MutablePagePager? pager;
  try {
    journal = await DurableFileStorageBackend.openExisting('$path-journal',
        directoryEntryIsDurable: true);
    pager = await MutablePagePager.open(main, journal,
        maxCachedPages: maxCachedPages);
    return await PagedSqliteDatabase.open(pager);
  } catch (_) {
    if (pager != null) {
      await pager.close();
    } else {
      await journal?.close();
      await main.close();
    }
    rethrow;
  }
}

/// Opens [path] as an in-process database image.
///
/// A missing file starts empty and is not created. An existing file is read
/// and is not replaced. Later SQL stays in memory until the caller writes
/// [MutableSqliteDatabase.exportImage]. Register a tokenizer or a module on
/// this connection. [openDatabase] keeps the file and does not receive that
/// registration.
Future<MutableSqliteDatabase> openFileImage(String path) async {
  final file = File(path);
  if (await file.exists()) {
    return MutableSqliteDatabase.fromImage(
        Uint8List.fromList(await file.readAsBytes()));
  }
  return MutableSqliteDatabase.create();
}

/// Opens [path] for reading. A pending `-wal` or hot `-journal` is overlaid
/// page-by-page without loading the database image into RAM, supporting
/// multi-gigabyte files. The file and its sidecars are not modified. A shared
/// SQLite lock is held until the database is closed.
Future<SqliteDatabase> openReadOnlyFile(String path,
    {int? maxImageBytes, int? maxCachedPages}) async {
  final storage =
      await OfficialFileStorage.open(path, maxImageBytes: maxImageBytes);
  try {
    return await SqliteDatabase.openReadOnly(storage,
        maxCachedPages: maxCachedPages);
  } catch (_) {
    await storage.close();
    rethrow;
  }
}

/// Opens a SQLCipher 4 database file for page-level streaming read-only access.
///
/// Pages are decrypted and authenticated on demand and kept inside a bounded
/// LRU cache (`maxCachedPages`, default 2048), enabling multi-gigabyte
/// encrypted SQLCipher 4 files to open in constant memory. Derived keys are
/// zeroized when the database is closed.
Future<SqliteDatabase> openReadOnlySqlCipherFile(
  String path,
  String passphrase, {
  int iterations = SqlCipher.iterations,
  int pageSize = 4096,
  int? maxCachedPages,
}) async {
  final fileStorage = await ReadOnlyFileStorageBackend.open(path);
  SqlCipherStorage? cipherStorage;
  try {
    cipherStorage = await SqlCipherStorage.open(
      fileStorage,
      passphrase,
      iterations: iterations,
      pageSize: pageSize,
    );
    return await SqliteDatabase.openReadOnly(
      cipherStorage,
      maxCachedPages: maxCachedPages,
    );
  } catch (_) {
    if (cipherStorage != null) {
      await cipherStorage.close();
    } else {
      await fileStorage.close();
    }
    rethrow;
  }
}

/// Reads a SQLCipher 4 database file.
///
/// The bytes are decrypted once. Later SQL uses the plaintext image. This does
/// not take a SQLite lock and does not read a `-wal` file.
Future<SqlCipherDatabase> openSqlCipher(String path, String passphrase,
    {int iterations = SqlCipher.iterations, int pageSize = 4096}) async {
  final bytes = await File(path).readAsBytes();
  return SqlCipherDatabase.open(Uint8List.fromList(bytes), passphrase,
      iterations: iterations, pageSize: pageSize);
}

/// Atomically replaces [path] with the current SQLCipher image.
///
/// Writes and flushes a sibling temporary file before renaming it over [path]
/// so crashes during the write do not leave a torn destination file.
Future<void> saveSqlCipher(String path, SqlCipherDatabase database) async {
  final bytes = database.encryptedImage();
  final tempPath = '$path.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}';
  final tempFile = File(tempPath);
  try {
    await tempFile.parent.create(recursive: true);
    await tempFile.writeAsBytes(bytes, flush: true);
    await tempFile.rename(path);
  } catch (_) {
    try {
      if (await tempFile.exists()) await tempFile.delete();
    } catch (_) {}
    rethrow;
  }
}
