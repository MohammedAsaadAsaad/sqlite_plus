import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import '../format/database_header.dart';
import '../format/hot_journal.dart';
import '../storage/durable_storage_backend.dart';
import '../storage/storage_backend.dart';

final class _PageSavepoint {
  _PageSavepoint(
    this.name,
    this.dirty,
    this.pageCount,
    this.firstFreelistTrunk,
    this.freelistPages,
    this.schemaCookie,
  );
  final String name;
  final Map<int, Uint8List> dirty;
  final int pageCount;
  final int firstFreelistTrunk;
  final int freelistPages;
  final int schemaCookie;
}

/// Fault-injection hook for deterministic crash-recovery tests.
enum PagePagerCrashPoint {
  none,
  afterJournalSync,
  midDatabaseWrite,
}

/// True page-level transactional pager with a bounded LRU clean cache,
/// copy-on-write dirty page map, savepoints, SQLite freelist allocation,
/// and official SQLite 3.53.1 rollback-journal durability.
///
/// Supports multi-gigabyte database files in constant O(cache + dirty) RAM.
/// Every committed database file and hot rollback journal conforms to the
/// official SQLite 3 binary format so both `sqlite_plus` and official SQLite
/// can open and recover the file cleanly.
final class MutablePagePager {
  MutablePagePager._(
    this._database,
    this._journal,
    this._header,
    this._pageCount,
    this.maxCachedPages,
  )   : _committedPageCount = _pageCount,
        _firstFreelistTrunk = _header.firstFreelistTrunk,
        _freelistPages = _header.freelistPages,
        _committedFreelistTrunk = _header.firstFreelistTrunk,
        _committedFreelistPages = _header.freelistPages,
        _schemaCookie = _header.schemaCookie,
        _committedSchemaCookie = _header.schemaCookie,
        _changeCounter = _header.changeCounter;

  final DurableStorageBackend _database;
  final DurableStorageBackend? _journal;
  DatabaseHeader _header;
  int _pageCount;
  int _committedPageCount;
  int _firstFreelistTrunk;
  int _freelistPages;
  int _committedFreelistTrunk;
  int _committedFreelistPages;
  int _schemaCookie;
  int _committedSchemaCookie;
  int _changeCounter;

  /// Maximum clean pages retained in the LRU cache.
  final int maxCachedPages;
  final LinkedHashMap<int, Uint8List> _cleanCache =
      LinkedHashMap<int, Uint8List>();
  final Map<int, Uint8List> _dirty = <int, Uint8List>{};
  final List<_PageSavepoint> _savepoints = [];

  bool _inTransaction = false;
  bool _closed = false;
  bool _poisoned = false;

  /// Test-only crash injection point for deterministic recovery testing.
  PagePagerCrashPoint crashPoint = PagePagerCrashPoint.none;

  /// Logical page reads issued through this pager.
  int pagesRead = 0;

  /// Physical page reads fetched from [_database].
  int diskPagesRead = 0;

  /// Physical page writes flushed to [_database].
  int diskPagesWritten = 0;

  /// Clean-cache + dirty-map hits.
  int cacheHits = 0;

  /// Cache misses requiring a backend read.
  int cacheMisses = 0;

  /// Default clean cache size (~8 MiB at 4 KiB pages).
  static const defaultMaxCachedPages = 2048;

  DatabaseHeader get header => _header;
  int get pageSize => _header.pageSize;
  int get usableSize => _header.usableSize;
  int get pageCount => _pageCount;
  int get firstFreelistTrunk => _firstFreelistTrunk;
  int get freelistPages => _freelistPages;
  int get schemaCookie => _schemaCookie;
  int get cachedPageCount => _cleanCache.length;
  int get dirtyPageCount => _dirty.length;
  bool get inTransaction => _inTransaction;
  bool get isClosed => _closed;

  /// Opens [database] with optional rollback [journal] for page-level R/W.
  ///
  /// If [journal] contains a hot official SQLite rollback journal, recovery
  /// streams page-by-page without loading the full database into RAM.
  static Future<MutablePagePager> open(
    DurableStorageBackend database,
    DurableStorageBackend? journal, {
    int maxCachedPages = defaultMaxCachedPages,
  }) async {
    if (maxCachedPages < 1) {
      throw RangeError.value(maxCachedPages, 'maxCachedPages');
    }
    if (journal != null) {
      await _recoverHotJournal(database, journal);
    }
    final headBytes = await _readExact(database, 0, 100);
    final header = DatabaseHeader.decode(headBytes);
    final physicalPages = header.validateFileLength(await database.length());
    if (header.writeVersion != 1 || header.readVersion != 1) {
      throw UnsupportedError(
          'MutablePagePager requires rollback-format (version 1) database');
    }
    if (header.autoVacuumMode != 0) {
      throw UnsupportedError(
          'MutablePagePager does not yet mutate auto_vacuum pointer maps');
    }
    final pages =
        header.hasValidDatabaseSize ? header.databaseSize : physicalPages;
    return MutablePagePager._(database, journal, header, pages, maxCachedPages);
  }

  /// Streams a hot official SQLite rollback journal back onto [database]
  /// page-by-page using O(1) RAM regardless of database size.
  static Future<void> _recoverHotJournal(
    DurableStorageBackend database,
    DurableStorageBackend journal,
  ) async {
    final jLen = await journal.length();
    if (jLen < 28) return;
    final head = await _readExact(journal, 0, 28);
    if (!HotJournal.looksHot(head) || !HotJournal.matchesMagic(head)) return;
    final dbLen = await database.length();
    if (dbLen < 100) return;
    final dbHead = DatabaseHeader.decode(await _readExact(database, 0, 100));
    final fields = ByteData.sublistView(head);
    final sector = fields.getUint32(20);
    final encodedPage = fields.getUint32(24);
    if (sector < 32 ||
        sector > 65536 ||
        (sector & (sector - 1)) != 0 ||
        jLen < sector) {
      return;
    }
    final pageSize = encodedPage == 0 ? dbHead.pageSize : encodedPage;
    if (pageSize < 512 ||
        pageSize > 65536 ||
        (pageSize & (pageSize - 1)) != 0) {
      return;
    }
    final recordSize = pageSize + 8;
    final recordBuf = Uint8List(recordSize);
    final recordData = ByteData.sublistView(recordBuf);
    final pageView = Uint8List.sublistView(recordBuf, 4, 4 + pageSize);
    final secHeader = Uint8List(28);
    var offset = 0;
    var appliedTruncate = false;
    var targetPages = dbLen ~/ pageSize;

    while (offset + sector <= jLen) {
      await _readIntoExact(journal, offset, secHeader);
      if (!HotJournal.matchesMagic(secHeader)) break;
      final secFields = ByteData.sublistView(secHeader);
      final countField = secFields.getUint32(8);
      final checksumInit = secFields.getUint32(12);
      final originalPages = secFields.getUint32(16);
      offset += sector;
      var count =
          countField == 0xffffffff ? (jLen - sector) ~/ recordSize : countField;
      if (!appliedTruncate) {
        if (originalPages == 0) break;
        targetPages = originalPages;
        await database.truncate(originalPages * pageSize);
        appliedTruncate = true;
      }
      final available = (jLen - offset) ~/ recordSize;
      if (count > available) count = available;
      final pending = (0x40000000 ~/ pageSize) + 1;
      var stop = false;
      for (var i = 0; i < count; i++) {
        await _readIntoExact(journal, offset, recordBuf);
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
        if (number <= targetPages) {
          await database.write((number - 1) * pageSize, pageView);
        }
      }
      if (stop || offset == 0) break;
      offset = ((offset - 1) ~/ sector + 1) * sector;
    }
    if (appliedTruncate) {
      await database.sync();
      await journal.truncate(0);
      await journal.sync();
    }
  }

  static int _journalChecksum(Uint8List page, int seed) {
    var sum = seed & 0xffffffff;
    var index = page.length - 200;
    while (index > 0) {
      sum = (sum + page[index]) & 0xffffffff;
      index -= 200;
    }
    return sum;
  }

  void _ensureUsable() {
    if (_closed || _poisoned) {
      throw StateError('MutablePagePager is closed or requires recovery');
    }
  }

  /// Reads one page (dirty overlay -> clean LRU cache -> disk) and returns an
  /// independent mutable copy safe for modification before [writePage].
  Future<Uint8List> readPage(int pageNumber) async {
    return Uint8List.fromList(await readPageView(pageNumber));
  }

  /// Reads one page without copying. Callers MUST NOT mutate the returned view.
  Future<Uint8List> readPageView(int pageNumber) async {
    _ensureUsable();
    pagesRead++;
    if (pageNumber < 1 || pageNumber > _pageCount) {
      throw const FormatException('Page reference outside database');
    }
    final dirty = _dirty[pageNumber];
    if (dirty != null) {
      cacheHits++;
      return dirty;
    }
    final cached = _cleanCache.remove(pageNumber);
    if (cached != null) {
      _cleanCache[pageNumber] = cached;
      cacheHits++;
      return cached;
    }
    cacheMisses++;
    diskPagesRead++;
    final bytes =
        await _readExact(_database, (pageNumber - 1) * pageSize, pageSize);
    _putClean(pageNumber, bytes);
    return bytes;
  }

  /// Stages a modified page in the current transaction's dirty map.
  void writePage(int pageNumber, Uint8List bytes) {
    _ensureUsable();
    if (!_inTransaction) {
      throw StateError('writePage requires an active transaction');
    }
    if (pageNumber < 1 || pageNumber > _pageCount) {
      throw RangeError.range(pageNumber, 1, _pageCount, 'pageNumber');
    }
    if (bytes.length != pageSize) {
      throw ArgumentError('Page length ${bytes.length} != $pageSize');
    }
    _dirty[pageNumber] = Uint8List.fromList(bytes);
  }

  /// Allocates a free page from the SQLite freelist or appends a new page.
  Future<int> allocatePage() async {
    _ensureUsable();
    if (!_inTransaction) {
      throw StateError('allocatePage requires an active transaction');
    }
    if (_firstFreelistTrunk != 0 && _freelistPages > 0) {
      final trunkNo = _firstFreelistTrunk;
      final trunk = await readPage(trunkNo);
      final data = ByteData.sublistView(trunk);
      final nextTrunk = data.getUint32(0);
      final leafCount = data.getUint32(4);
      if (leafCount > 0) {
        final allocated = data.getUint32(8 + (leafCount - 1) * 4);
        data.setUint32(4, leafCount - 1);
        data.setUint32(8 + (leafCount - 1) * 4, 0);
        writePage(trunkNo, trunk);
        _freelistPages--;
        final blank = Uint8List(pageSize);
        writePage(allocated, blank);
        return allocated;
      }
      // Trunk itself becomes the allocated page.
      _firstFreelistTrunk = nextTrunk;
      _freelistPages--;
      final blank = Uint8List(pageSize);
      writePage(trunkNo, blank);
      return trunkNo;
    }
    _pageCount++;
    final allocated = _pageCount;
    // Skip SQLite's pending lock-byte page at 1 GiB boundary if hit.
    final lockBytePage = (0x40000000 ~/ pageSize) + 1;
    if (allocated == lockBytePage) {
      _dirty[allocated] = Uint8List(pageSize);
      _pageCount++;
      final next = _pageCount;
      _dirty[next] = Uint8List(pageSize);
      return next;
    }
    _dirty[allocated] = Uint8List(pageSize);
    return allocated;
  }

  /// Returns an unused page to the SQLite freelist.
  Future<void> freePage(int pageNumber) async {
    _ensureUsable();
    if (!_inTransaction) {
      throw StateError('freePage requires an active transaction');
    }
    if (pageNumber <= 1 || pageNumber > _pageCount) {
      throw RangeError.range(pageNumber, 2, _pageCount, 'pageNumber');
    }
    final maxLeaves = (usableSize - 8) ~/ 4;
    if (_firstFreelistTrunk != 0) {
      final trunkNo = _firstFreelistTrunk;
      final trunk = await readPage(trunkNo);
      final data = ByteData.sublistView(trunk);
      final leafCount = data.getUint32(4);
      if (leafCount < maxLeaves) {
        data.setUint32(8 + leafCount * 4, pageNumber);
        data.setUint32(4, leafCount + 1);
        writePage(trunkNo, trunk);
        _freelistPages++;
        return;
      }
    }
    // Make freed page the new freelist trunk.
    final newTrunk = Uint8List(pageSize);
    final data = ByteData.sublistView(newTrunk);
    data.setUint32(0, _firstFreelistTrunk);
    data.setUint32(4, 0);
    writePage(pageNumber, newTrunk);
    _firstFreelistTrunk = pageNumber;
    _freelistPages++;
  }

  /// Marks that schema metadata changed so SQLite's `schema_cookie` increments.
  void bumpSchemaCookie() {
    _ensureUsable();
    if (!_inTransaction) {
      throw StateError('bumpSchemaCookie requires an active transaction');
    }
    _schemaCookie = (_schemaCookie + 1) & 0xffffffff;
  }

  /// Begins a page-level transaction.
  void beginTransaction() {
    _ensureUsable();
    if (_inTransaction) {
      throw StateError('Transaction already active');
    }
    _inTransaction = true;
    _dirty.clear();
    _savepoints.clear();
  }

  /// Creates an O(dirty pages) savepoint inside the active transaction.
  void savepoint(String name) {
    _ensureUsable();
    if (!_inTransaction) beginTransaction();
    _savepoints.add(_PageSavepoint(
      name,
      {for (final e in _dirty.entries) e.key: Uint8List.fromList(e.value)},
      _pageCount,
      _firstFreelistTrunk,
      _freelistPages,
      _schemaCookie,
    ));
  }

  /// Releases the most recent savepoint matching [name] (and nested ones).
  void releaseSavepoint(String name) {
    _ensureUsable();
    final idx = _findSavepoint(name);
    if (idx < 0) throw StateError('No such savepoint: $name');
    _savepoints.removeRange(idx, _savepoints.length);
  }

  /// Rolls back dirty pages to the most recent savepoint matching [name].
  void rollbackToSavepoint(String name) {
    _ensureUsable();
    final idx = _findSavepoint(name);
    if (idx < 0) throw StateError('No such savepoint: $name');
    final sp = _savepoints[idx];
    _savepoints.removeRange(idx + 1, _savepoints.length);
    _dirty
      ..clear()
      ..addAll({
        for (final e in sp.dirty.entries) e.key: Uint8List.fromList(e.value)
      });
    _pageCount = sp.pageCount;
    _firstFreelistTrunk = sp.firstFreelistTrunk;
    _freelistPages = sp.freelistPages;
    _schemaCookie = sp.schemaCookie;
  }

  int _findSavepoint(String name) {
    final target = name.toLowerCase();
    for (var i = _savepoints.length - 1; i >= 0; i--) {
      if (_savepoints[i].name.toLowerCase() == target) return i;
    }
    return -1;
  }

  /// Discards all dirty pages and restores committed header metadata in O(1) I/O.
  void rollback() {
    _ensureUsable();
    _dirty.clear();
    _savepoints.clear();
    _pageCount = _committedPageCount;
    _firstFreelistTrunk = _committedFreelistTrunk;
    _freelistPages = _committedFreelistPages;
    _schemaCookie = _committedSchemaCookie;
    _inTransaction = false;
  }

  /// Atomically commits all dirty pages using an official SQLite rollback journal.
  Future<void> commit() async {
    _ensureUsable();
    if (!_inTransaction) return;
    if (_dirty.isEmpty &&
        _pageCount == _committedPageCount &&
        _firstFreelistTrunk == _committedFreelistTrunk &&
        _freelistPages == _committedFreelistPages &&
        _schemaCookie == _committedSchemaCookie) {
      _savepoints.clear();
      _inTransaction = false;
      return;
    }

    // Update page 1 header fields cleanly inside dirty map.
    final page1 = await readPage(1);
    final nextChange = (_changeCounter + 1) & 0xffffffff;
    final hd = ByteData.sublistView(page1);
    hd.setUint32(24, nextChange);
    hd.setUint32(28, _pageCount);
    hd.setUint32(32, _firstFreelistTrunk);
    hd.setUint32(36, _freelistPages);
    hd.setUint32(40, _schemaCookie);
    hd.setUint32(92, nextChange);
    _dirty[1] = page1;

    final sortedDirty = _dirty.keys.toList()..sort();

    try {
      // Phase 1: Write & sync official SQLite rollback journal for overwritten/truncated pages.
      final journal = _journal;
      if (journal != null) {
        final beforeImages = <(int, Uint8List)>[];
        for (final pageNo in sortedDirty) {
          if (pageNo <= _committedPageCount) {
            final original = await _readCommittedPage(pageNo);
            beforeImages.add((pageNo, original));
          }
        }
        for (var pageNo = _pageCount + 1;
            pageNo <= _committedPageCount;
            pageNo++) {
          if (!_dirty.containsKey(pageNo)) {
            beforeImages.add((pageNo, await _readCommittedPage(pageNo)));
          }
        }
        if (beforeImages.isNotEmpty) {
          final seed = (nextChange * 2654435761) & 0xffffffff;
          final journalBytes = HotJournal.encode(
            pages: beforeImages,
            originalPages: _committedPageCount,
            sectorSize: 512,
            checksumInit: seed,
          );
          await journal.truncate(0);
          await journal.write(0, journalBytes);
          await journal.sync();
          if (crashPoint == PagePagerCrashPoint.afterJournalSync) {
            _poisoned = true;
            throw StateError('Simulated crash after journal sync');
          }
        }
      }

      // Phase 2: Write only dirty pages to main database file and sync.
      var written = 0;
      for (final pageNo in sortedDirty) {
        final bytes = _dirty[pageNo]!;
        await _database.write((pageNo - 1) * pageSize, bytes);
        diskPagesWritten++;
        written++;
        if (crashPoint == PagePagerCrashPoint.midDatabaseWrite &&
            written == math.max(1, sortedDirty.length ~/ 2)) {
          _poisoned = true;
          throw StateError('Simulated crash mid database write');
        }
      }
      if (_pageCount < _committedPageCount) {
        await _database.truncate(_pageCount * pageSize);
      }
      await _database.sync();

      // Phase 3: Commit boundary — clear rollback journal and sync.
      if (journal != null) {
        await journal.truncate(0);
        await journal.sync();
      }
    } catch (_) {
      _poisoned = true;
      rethrow;
    }

    // Promote committed dirty pages into clean LRU cache.
    for (final entry in _dirty.entries) {
      _putClean(entry.key, entry.value);
    }
    _cleanCache.removeWhere((pageNo, _) => pageNo > _pageCount);
    _dirty.clear();
    _savepoints.clear();
    _header = DatabaseHeader.decode(page1);
    _changeCounter = nextChange;
    _committedPageCount = _pageCount;
    _committedFreelistTrunk = _firstFreelistTrunk;
    _committedFreelistPages = _freelistPages;
    _committedSchemaCookie = _schemaCookie;
    _inTransaction = false;
  }

  Future<Uint8List> _readCommittedPage(int pageNumber) async {
    final cached = _cleanCache[pageNumber];
    if (cached != null) return cached;
    diskPagesRead++;
    return _readExact(_database, (pageNumber - 1) * pageSize, pageSize);
  }

  void _putClean(int pageNumber, Uint8List bytes) {
    _cleanCache.remove(pageNumber);
    if (_cleanCache.length >= maxCachedPages) {
      _cleanCache.remove(_cleanCache.keys.first);
    }
    _cleanCache[pageNumber] = bytes;
  }

  /// Returns a read-only [StorageBackend] view over this pager's live state
  /// (including uncommitted dirty pages in the current transaction).
  ///
  /// Closing the returned view does NOT close this [MutablePagePager].
  StorageBackend asStorageView() => _PagerStorageView(this);

  /// Evicts clean cached pages to reclaim RAM (dirty pages stay intact).
  void clearCleanCache() {
    _cleanCache.clear();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _dirty.clear();
    _cleanCache.clear();
    _savepoints.clear();
    try {
      await _journal?.close();
    } finally {
      await _database.close();
    }
  }

  static Future<Uint8List> _readExact(
      StorageBackend storage, int offset, int size) async {
    final result = Uint8List(size);
    await _readIntoExact(storage, offset, result);
    return result;
  }

  static Future<void> _readIntoExact(
      StorageBackend storage, int offset, Uint8List target) async {
    var read = 0;
    while (read < target.length) {
      final remaining = Uint8List.sublistView(target, read);
      final count = await storage.read(offset + read, remaining);
      if (count <= 0 || count > remaining.length) {
        throw const FormatException('Truncated database read');
      }
      read += count;
    }
  }
}

/// Non-owning read-only [StorageBackend] view backed by a live [MutablePagePager].
final class _PagerStorageView implements StorageBackend {
  _PagerStorageView(this._pager);
  final MutablePagePager _pager;
  bool _closed = false;

  @override
  Future<int> read(int offset, Uint8List buffer) async {
    if (_closed) throw StateError('Storage view closed');
    if (offset < 0) throw RangeError.value(offset, 'offset');
    final totalLength = _pager.pageCount * _pager.pageSize;
    if (offset >= totalLength || buffer.isEmpty) return 0;
    final total = math.min(buffer.length, totalLength - offset);
    final ps = _pager.pageSize;
    var done = 0;
    while (done < total) {
      final pos = offset + done;
      final pageNo = (pos ~/ ps) + 1;
      final inPage = pos % ps;
      final chunk = math.min(total - done, ps - inPage);
      final page = await _pager.readPageView(pageNo);
      buffer.setRange(done, done + chunk, page, inPage);
      done += chunk;
    }
    return total;
  }

  @override
  Future<int> length() async {
    if (_closed) throw StateError('Storage view closed');
    return _pager.pageCount * _pager.pageSize;
  }

  @override
  Future<void> write(int offset, Uint8List bytes) async =>
      throw UnsupportedError('Read-only pager view');

  @override
  Future<void> truncate(int size) async =>
      throw UnsupportedError('Read-only pager view');

  @override
  Future<void> sync() async {}

  @override
  Future<void> close() async {
    _closed = true;
  }
}

/// Page-array backed [DurableStorageBackend] for in-memory [MutablePagePager]
/// testing and growth without contiguous Uint8List reallocations.
final class PagedMemoryStorage implements DurableStorageBackend {
  PagedMemoryStorage({this.pageSize = 4096});
  final int pageSize;
  final List<Uint8List> _pages = [];
  int _length = 0;
  bool _closed = false;

  void _check() {
    if (_closed) throw StateError('Storage closed');
  }

  @override
  Future<int> read(int offset, Uint8List buffer) async {
    _check();
    if (offset < 0) throw RangeError.value(offset, 'offset');
    if (offset >= _length || buffer.isEmpty) return 0;
    final total = math.min(buffer.length, _length - offset);
    var done = 0;
    while (done < total) {
      final pos = offset + done;
      final idx = pos ~/ pageSize;
      final inPage = pos % pageSize;
      final chunk = math.min(total - done, pageSize - inPage);
      buffer.setRange(done, done + chunk, _pages[idx], inPage);
      done += chunk;
    }
    return total;
  }

  @override
  Future<void> write(int offset, Uint8List bytes) async {
    _check();
    if (offset < 0) throw RangeError.value(offset, 'offset');
    final end = offset + bytes.length;
    final neededPages = (end + pageSize - 1) ~/ pageSize;
    while (_pages.length < neededPages) {
      _pages.add(Uint8List(pageSize));
    }
    var done = 0;
    while (done < bytes.length) {
      final pos = offset + done;
      final idx = pos ~/ pageSize;
      final inPage = pos % pageSize;
      final chunk = math.min(bytes.length - done, pageSize - inPage);
      _pages[idx].setRange(inPage, inPage + chunk, bytes, done);
      done += chunk;
    }
    if (end > _length) _length = end;
  }

  @override
  Future<void> truncate(int size) async {
    _check();
    if (size < 0) throw RangeError.value(size, 'size');
    final neededPages = size == 0 ? 0 : (size + pageSize - 1) ~/ pageSize;
    if (neededPages < _pages.length) {
      _pages.removeRange(neededPages, _pages.length);
    } else {
      while (_pages.length < neededPages) {
        _pages.add(Uint8List(pageSize));
      }
    }
    if (size < _length && neededPages > 0) {
      final tail = size % pageSize;
      if (tail != 0) {
        _pages.last.fillRange(tail, pageSize, 0);
      }
    }
    _length = size;
  }

  @override
  Future<int> length() async {
    _check();
    return _length;
  }

  @override
  Future<void> sync() async {
    _check();
  }

  @override
  Future<void> close() async {
    _closed = true;
    _pages.clear();
    _length = 0;
  }
}
