import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../format/database_header.dart';
import '../format/hot_journal.dart';
import '../format/wal_log.dart';
import '../sql/tokenizer.dart';
import 'storage_backend.dart';

/// Byte ranges SQLite locks. Rollback locks are in the database file.
/// WAL locks are in the `-shm` file, starting at byte 120.
abstract final class SqliteLock {
  static const pendingByte = 0x40000000;
  static const reservedByte = pendingByte + 1;
  static const sharedFirst = pendingByte + 2;
  static const sharedCount = 510;
  static const walRead = 123;
  static const walReadCount = 5;
}

/// Read-only open of an official SQLite file of arbitrary size.
///
/// A shared lock is held until close. Pending `-wal` frames and hot `-journal`
/// records are indexed as page-level byte-offset overlays so multi-gigabyte
/// databases open in constant memory without copying the main database into RAM.
/// The file and its sidecars are left unchanged. Failed opens close all handles.
final class OfficialFileStorage implements CacheableStorageBackend {
  OfficialFileStorage._(
    this._file,
    this._physicalLength,
    this._logicalLength,
    this._pageSize,
    this._journalFile,
    this._journalOffsets,
    this._walFile,
    this._walOffsets,
    this._shm,
    this._walLock,
  );

  final RandomAccessFile _file;
  final int _physicalLength;
  final int _logicalLength;
  final int _pageSize;
  final RandomAccessFile? _journalFile;
  final Map<int, int> _journalOffsets;
  final RandomAccessFile? _walFile;
  final Map<int, int> _walOffsets;
  final RandomAccessFile? _shm;
  final int? _walLock;
  Future<void> _pending = Future.value();
  bool _closed = false;

  /// Number of pages overlaid from a hot rollback journal.
  int get journalOverlayPages => _journalOffsets.length;

  /// Number of pages overlaid from a pending WAL file.
  int get walOverlayPages => _walOffsets.length;

  /// Opens [path] for read-only page-level access.
  ///
  /// When [maxImageBytes] is provided, databases whose logical length exceeds
  /// that limit fail with [FormatException]. When omitted (`null`), files of
  /// arbitrary size (including multi-gigabyte databases) are supported.
  static Future<OfficialFileStorage> open(String path,
      {int? maxImageBytes}) async {
    if (maxImageBytes != null && maxImageBytes < 100) {
      throw RangeError.value(maxImageBytes);
    }
    RandomAccessFile? file;
    RandomAccessFile? journalRaf;
    RandomAccessFile? walRaf;
    RandomAccessFile? shm;
    int? walLock;
    var writable = true;
    try {
      try {
        file = await File(path).open(mode: FileMode.append);
      } on FileSystemException {
        writable = false;
        file = await File(path).open(mode: FileMode.read);
      }
      if (!await _tryLock(file, FileLock.shared, SqliteLock.sharedFirst,
          SqliteLock.sharedFirst + 1)) {
        throw const SqlException('database is locked');
      }
      final physicalLength = await file.length();
      var logicalLength = physicalLength;
      var pageSize = 4096;
      if (physicalLength >= 100) {
        final headerBytes = await _readRange(file, 0, 100);
        pageSize = DatabaseHeader.decode(headerBytes).pageSize;
      }

      var journalOffsets = const <int, int>{};
      final journalFile = File('$path-journal');
      if (journalFile.existsSync() && writable) {
        final jLen = await journalFile.length();
        if (jLen > 0) {
          final probe = await _openAndCheckJournal(
              file, journalFile, jLen, pageSize, maxImageBytes);
          if (probe != null) {
            journalRaf = probe.raf;
            journalOffsets = probe.offsets;
            logicalLength = probe.logicalLength;
            pageSize = probe.pageSize;
          }
        }
      }

      var walOffsets = const <int, int>{};
      final walFile = File('$path-wal');
      if (walFile.existsSync()) {
        final shmFile = File('$path-shm');
        // A live SQLite connection keeps the locks in `-shm`. Creating that
        // file would change the sidecar set, so a leftover WAL with no
        // `-shm` is recovered without one.
        if (shmFile.existsSync()) {
          shm = await shmFile.open(mode: FileMode.read);
          for (var byte = SqliteLock.walRead;
              byte < SqliteLock.walRead + SqliteLock.walReadCount;
              byte++) {
            if (await _tryLock(shm, FileLock.shared, byte, byte + 1)) {
              walLock = byte;
              break;
            }
          }
          if (walLock == null) {
            throw const SqlException('database is locked');
          }
        }
        final walLen = await walFile.length();
        if (walLen > 0) {
          if (maxImageBytes != null && logicalLength > maxImageBytes) {
            throw const FormatException('Image limit exceeded');
          }
          final walProbe = await _scanWalOverlay(
              walFile, walLen, pageSize, logicalLength, maxImageBytes);
          walRaf = walProbe.raf;
          walOffsets = walProbe.offsets;
          logicalLength = walProbe.logicalLength;
        }
      }

      if (maxImageBytes != null && logicalLength > maxImageBytes) {
        throw const FormatException('Image limit exceeded');
      }

      return OfficialFileStorage._(
        file,
        physicalLength,
        logicalLength,
        pageSize,
        journalRaf,
        journalOffsets,
        walRaf,
        walOffsets,
        shm,
        walLock,
      );
    } catch (_) {
      await walRaf?.close();
      await journalRaf?.close();
      if (shm != null) {
        try {
          if (walLock != null) {
            await shm.unlock(walLock, walLock + 1);
          }
        } catch (_) {}
        await shm.close();
      }
      if (file != null) {
        try {
          await file.unlock(SqliteLock.sharedFirst, SqliteLock.sharedFirst + 1);
        } catch (_) {}
        await file.close();
      }
      rethrow;
    }
  }

  static Future<
      ({
        RandomAccessFile? raf,
        Map<int, int> offsets,
        int logicalLength,
        int pageSize
      })?> _openAndCheckJournal(
    RandomAccessFile dbFile,
    File journalFile,
    int jLen,
    int dbPageSize,
    int? maxImageBytes,
  ) async {
    final raf = await journalFile.open(mode: FileMode.read);
    try {
      final headLen = math.min(28, jLen);
      final head = await _readRange(raf, 0, headLen);
      if (!HotJournal.looksHot(head) ||
          headLen < 28 ||
          !HotJournal.matchesMagic(head)) {
        await raf.close();
        return null;
      }
      if (!await _tryLock(dbFile, FileLock.exclusive, SqliteLock.reservedByte,
          SqliteLock.reservedByte + 1)) {
        await raf.close();
        return null;
      }
      try {
        // Check optional super-journal trailer (last <= 528 bytes).
        final tailLen = math.min(528, jLen);
        final tail = await _readRange(raf, jLen - tailLen, tailLen);
        final superName = HotJournal.superJournalName(tail);
        if (superName != null && !File(superName).existsSync()) {
          await raf.close();
          return null;
        }
        final fields = ByteData.sublistView(head);
        final sector = fields.getUint32(20);
        final encodedPage = fields.getUint32(24);
        if (!_powerOfTwo(sector, 32, 65536) ||
            (encodedPage != 0 && !_powerOfTwo(encodedPage, 512, 65536)) ||
            jLen < sector) {
          await raf.close();
          return null;
        }
        final pageSize = encodedPage == 0 ? dbPageSize : encodedPage;
        final offsets = <int, int>{};
        var logicalLength = await dbFile.length();
        var appliedTruncate = false;
        var offset = 0;
        final secHeader = Uint8List(28);
        final recordSize = pageSize + 8;
        final recordBuf = Uint8List(recordSize);
        final recordData = ByteData.sublistView(recordBuf);
        final pageView = Uint8List.sublistView(recordBuf, 4, 4 + pageSize);

        while (offset + sector <= jLen) {
          await _readIntoExact(raf, offset, secHeader);
          if (!HotJournal.matchesMagic(secHeader)) break;
          final secFields = ByteData.sublistView(secHeader);
          final countField = secFields.getUint32(8);
          final checksumInit = secFields.getUint32(12);
          final originalPages = secFields.getUint32(16);
          offset += sector;
          var count = countField;
          if (count == 0xffffffff) {
            count = (jLen - sector) ~/ recordSize;
          }
          if (!appliedTruncate) {
            if (originalPages == 0 || originalPages > 0x7fffffff ~/ pageSize) {
              break;
            }
            logicalLength = originalPages * pageSize;
            if (maxImageBytes != null && logicalLength > maxImageBytes) {
              throw const FormatException('Image limit exceeded');
            }
            appliedTruncate = true;
          }
          final available = (jLen - offset) ~/ recordSize;
          if (count > available) count = available;
          final pending = (0x40000000 ~/ pageSize) + 1;
          var stop = false;
          for (var i = 0; i < count; i++) {
            final recordOffset = offset;
            await _readIntoExact(raf, recordOffset, recordBuf);
            offset += recordSize;
            final number = recordData.getUint32(0);
            final stored = recordData.getUint32(4 + pageSize);
            if (number == 0 || number == pending) {
              stop = true;
              break;
            }
            if (_journalChecksum(pageView, checksumInit) != stored) {
              stop = true;
              break;
            }
            final limit = logicalLength ~/ pageSize;
            if (number > limit) continue;
            offsets[number] = recordOffset + 4;
          }
          if (stop || offset == 0) break;
          offset = ((offset - 1) ~/ sector + 1) * sector;
        }

        if (offsets.isEmpty) {
          await raf.close();
          return (
            raf: null,
            offsets: const <int, int>{},
            logicalLength: logicalLength,
            pageSize: pageSize,
          );
        }
        return (
          raf: raf,
          offsets: offsets,
          logicalLength: logicalLength,
          pageSize: pageSize,
        );
      } finally {
        await dbFile.unlock(
            SqliteLock.reservedByte, SqliteLock.reservedByte + 1);
      }
    } catch (_) {
      await raf.close();
      rethrow;
    }
  }

  static Future<
          ({RandomAccessFile? raf, Map<int, int> offsets, int logicalLength})>
      _scanWalOverlay(
    File walFile,
    int walLen,
    int pageSize,
    int baseLogicalLength,
    int? maxImageBytes,
  ) async {
    final raf = await walFile.open(mode: FileMode.read);
    try {
      if (walLen < 32) {
        throw const FormatException('Truncated WAL header');
      }
      final header = await _readRange(raf, 0, 32);
      final data = ByteData.sublistView(header);
      final magic = data.getUint32(0);
      if (![0x377f0682, 0x377f0683].contains(magic) ||
          data.getUint32(4) != 3007000 ||
          data.getUint32(8) != pageSize) {
        throw const FormatException('Invalid WAL header');
      }
      final endian = magic == 0x377f0682 ? Endian.little : Endian.big;
      var sum =
          walChecksum(Uint8List.sublistView(header, 0, 24), (0, 0), endian);
      if (sum.$1 != data.getUint32(24) || sum.$2 != data.getUint32(28)) {
        throw const FormatException('Invalid WAL header checksum');
      }
      final salt1 = data.getUint32(16);
      final salt2 = data.getUint32(20);
      final stride = 24 + pageSize;
      final frameBuf = Uint8List(stride);
      final frameData = ByteData.sublistView(frameBuf);
      final prefixView = Uint8List.sublistView(frameBuf, 0, 8);
      final pageView = Uint8List.sublistView(frameBuf, 24, stride);

      final pending = <int, int>{};
      var committed = <int, int>{};
      int? databasePages;

      for (var offset = 32; offset + stride <= walLen; offset += stride) {
        await _readIntoExact(raf, offset, frameBuf);
        final number = frameData.getUint32(0);
        final size = frameData.getUint32(4);
        if (number == 0 ||
            frameData.getUint32(8) != salt1 ||
            frameData.getUint32(12) != salt2) {
          break;
        }
        final next =
            walChecksum(pageView, walChecksum(prefixView, sum, endian), endian);
        if (next.$1 != frameData.getUint32(16) ||
            next.$2 != frameData.getUint32(20)) {
          break;
        }
        if (maxImageBytes != null &&
            (number * pageSize > maxImageBytes ||
                size * pageSize > maxImageBytes)) {
          throw const FormatException('WAL image limit exceeded');
        }
        sum = next;
        pending[number] = offset + 24;
        if (size != 0) {
          databasePages = size;
          pending.removeWhere((p, _) => p > size);
          committed = Map<int, int>.of(pending);
        }
      }

      final logicalLength =
          databasePages != null ? databasePages * pageSize : baseLogicalLength;
      if (committed.isEmpty) {
        await raf.close();
        return (
          raf: null,
          offsets: const <int, int>{},
          logicalLength: logicalLength
        );
      }
      return (raf: raf, offsets: committed, logicalLength: logicalLength);
    } catch (_) {
      await raf.close();
      rethrow;
    }
  }

  static bool _powerOfTwo(int value, int minimum, int maximum) =>
      value >= minimum && value <= maximum && (value & (value - 1)) == 0;

  static int _journalChecksum(Uint8List page, int seed) {
    var sum = seed & 0xffffffff;
    var index = page.length - 200;
    while (index > 0) {
      sum = (sum + page[index]) & 0xffffffff;
      index -= 200;
    }
    return sum;
  }

  static Future<bool> _tryLock(
      RandomAccessFile file, FileLock mode, int start, int end) async {
    try {
      await file.lock(mode, start, end);
      return true;
    } on FileSystemException catch (error) {
      final code = error.osError?.errorCode;
      if (code == 11 || code == 13 || code == 33 || code == 35) return false;
      rethrow;
    }
  }

  static Future<Uint8List> _readRange(
      RandomAccessFile file, int offset, int length) async {
    final bytes = Uint8List(length);
    await _readIntoExact(file, offset, bytes);
    return bytes;
  }

  static Future<void> _readIntoExact(
      RandomAccessFile file, int offset, Uint8List target) async {
    var read = 0;
    while (read < target.length) {
      await file.setPosition(offset + read);
      final count = await file.readInto(Uint8List.sublistView(target, read));
      if (count <= 0) {
        throw const FormatException('Truncated database read');
      }
      read += count;
    }
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _pending.then((_) async {
      if (_closed) throw StateError('Storage is closed');
      return operation();
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  @override
  Future<int> read(int offset, Uint8List buffer) => _serialize(() async {
        if (offset < 0) throw RangeError.value(offset, 'offset');
        if (offset >= _logicalLength || buffer.isEmpty) return 0;
        final total = math.min(buffer.length, _logicalLength - offset);
        if (_walOffsets.isEmpty &&
            _journalOffsets.isEmpty &&
            _logicalLength == _physicalLength) {
          await _file.setPosition(offset);
          return _file.readInto(total == buffer.length
              ? buffer
              : Uint8List.sublistView(buffer, 0, total));
        }
        var done = 0;
        while (done < total) {
          final pos = offset + done;
          final pageNumber = (pos ~/ _pageSize) + 1;
          final inPage = pos % _pageSize;
          final chunk = math.min(total - done, _pageSize - inPage);
          final target = Uint8List.sublistView(buffer, done, done + chunk);
          final walOffset = _walOffsets[pageNumber];
          if (walOffset != null) {
            await _readIntoExact(_walFile!, walOffset + inPage, target);
          } else {
            final journalOffset = _journalOffsets[pageNumber];
            if (journalOffset != null) {
              await _readIntoExact(
                  _journalFile!, journalOffset + inPage, target);
            } else if (pos < _physicalLength) {
              final avail = math.min(chunk, _physicalLength - pos);
              await _readIntoExact(
                  _file, pos, Uint8List.sublistView(target, 0, avail));
              if (avail < chunk) {
                target.fillRange(avail, chunk, 0);
              }
            } else {
              target.fillRange(0, chunk, 0);
            }
          }
          done += chunk;
        }
        return total;
      });

  @override
  Future<int> length() => _serialize(() async => _logicalLength);

  @override
  Future<void> write(int offset, Uint8List bytes) async =>
      throw UnsupportedError('Read-only storage');

  @override
  Future<void> truncate(int size) async =>
      throw UnsupportedError('Read-only storage');

  @override
  Future<void> sync() => _serialize(() async {});

  @override
  Future<void> close() {
    final result = _pending.then((_) async {
      if (_closed) return;
      _closed = true;
      try {
        await _walFile?.close();
        await _journalFile?.close();
        final walLock = _walLock;
        if (walLock != null) {
          await _shm!.unlock(walLock, walLock + 1);
        }
        await _shm?.close();
        await _file.unlock(SqliteLock.sharedFirst, SqliteLock.sharedFirst + 1);
      } finally {
        await _file.close();
      }
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }
}
