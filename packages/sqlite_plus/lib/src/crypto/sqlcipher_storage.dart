import 'dart:math' as math;
import 'dart:typed_data';

import '../format/database_header.dart';
import '../storage/storage_backend.dart';
import 'sqlcipher.dart';

/// Page-level streaming SQLCipher 4 read-only [CacheableStorageBackend].
///
/// Decrypts and authenticates (HMAC-SHA512 + AES-256-CBC) each page on demand
/// instead of decrypting the entire database file into RAM, enabling
/// multi-gigabyte encrypted SQLCipher 4 files to open in constant memory when
/// paired with [ReadOnlyPager]'s bounded LRU cache.
///
/// Wipes derived keys on [close].
final class SqlCipherStorage implements CacheableStorageBackend {
  SqlCipherStorage._(this._inner, this._keys, this.pageSize, this._length);

  final StorageBackend _inner;
  final SqlCipherKeys _keys;
  final int pageSize;
  final int _length;
  bool _closed = false;

  /// Opens an encrypted SQLCipher 4 [StorageBackend] for streaming page reads.
  ///
  /// Derives keys once from page 1's 16-byte salt and authenticates page 1
  /// immediately so wrong passphrases fail fast at open time.
  static Future<SqlCipherStorage> open(
    StorageBackend storage,
    String passphrase, {
    int iterations = SqlCipher.iterations,
    int pageSize = 4096,
  }) async {
    if (pageSize < 1024 ||
        pageSize > 65536 ||
        pageSize & (pageSize - 1) != 0 ||
        pageSize - SqlCipher.reservedBytes < 480) {
      throw ArgumentError.value(pageSize, 'pageSize');
    }
    final totalLength = await storage.length();
    if (totalLength < pageSize || totalLength % pageSize != 0) {
      throw const FormatException(
          'SQLCipher file length is not a multiple of the page size');
    }
    final page1 = await _readExact(storage, 0, pageSize);
    final salt = Uint8List.fromList(
        Uint8List.sublistView(page1, 0, SqlCipher.saltBytes));
    final keys = SqlCipher.derive(passphrase, salt, iterations: iterations);
    try {
      SqlCipher.decryptPageInPlace(page1, 1, keys);
      final header = DatabaseHeader.decode(page1);
      if (header.writeVersion != 1 || header.readVersion != 1) {
        throw UnsupportedError('SQLCipher WAL images are unsupported');
      }
      if (header.reservedBytes != SqlCipher.reservedBytes) {
        throw const FormatException('SQLCipher reserve is 80 bytes');
      }
    } catch (_) {
      keys.zeroize();
      rethrow;
    }
    return SqlCipherStorage._(storage, keys, pageSize, totalLength);
  }

  static Future<Uint8List> _readExact(
      StorageBackend storage, int offset, int size) async {
    final buf = Uint8List(size);
    var read = 0;
    while (read < size) {
      final count =
          await storage.read(offset + read, Uint8List.sublistView(buf, read));
      if (count <= 0) throw const FormatException('Truncated SQLCipher read');
      read += count;
    }
    return buf;
  }

  @override
  Future<int> read(int offset, Uint8List buffer) async {
    if (_closed) throw StateError('SqlCipherStorage is closed');
    if (offset < 0) throw RangeError.value(offset, 'offset');
    if (offset >= _length || buffer.isEmpty) return 0;
    final total = math.min(buffer.length, _length - offset);
    var done = 0;
    while (done < total) {
      final pos = offset + done;
      final pageNumber = (pos ~/ pageSize) + 1;
      final inPage = pos % pageSize;
      final chunk = math.min(total - done, pageSize - inPage);
      final encrypted =
          await _readExact(_inner, (pageNumber - 1) * pageSize, pageSize);
      SqlCipher.decryptPageInPlace(encrypted, pageNumber, _keys);
      buffer.setRange(done, done + chunk, encrypted, inPage);
      done += chunk;
    }
    return total;
  }

  @override
  Future<int> length() async {
    if (_closed) throw StateError('SqlCipherStorage is closed');
    return _length;
  }

  @override
  Future<void> write(int offset, Uint8List bytes) async =>
      throw UnsupportedError('Read-only SqlCipherStorage');

  @override
  Future<void> truncate(int size) async =>
      throw UnsupportedError('Read-only SqlCipherStorage');

  @override
  Future<void> sync() async {
    if (_closed) throw StateError('SqlCipherStorage is closed');
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _inner.close();
    } finally {
      _keys.zeroize();
    }
  }
}
