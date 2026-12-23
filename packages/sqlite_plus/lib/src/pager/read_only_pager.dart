import 'dart:collection';
import 'dart:typed_data';

import '../format/btree_page_header.dart';
import '../format/database_header.dart';
import '../storage/memory_storage_backend.dart';
import '../storage/storage_backend.dart';

/// Mutable validation metadata attached to one cached page entry.
final class CachedPageMeta {
  BtreePageHeader? btreeHeader;
  bool tableValidated = false;
}

final class _CachedPage {
  _CachedPage(this.bytes);
  final Uint8List bytes;
  final CachedPageMeta meta = CachedPageMeta();
}

/// Read-only pages of one database image, with an optional bounded LRU page cache.
///
/// A non-vacuum rollback image is read as stored. An auto-vacuum image is
/// read through its B-tree pointers; pointer-map pages are not B-tree pages.
/// Write version 2 is the checkpointed or already recovered WAL image.
/// Sidecar recovery and the SQLite lock protocol belong to the file open.
/// Owns the backend after a successful open; failed opens leave it to the caller.
final class ReadOnlyPager {
  ReadOnlyPager._(this._storage, this.header, this.pageCount,
      this.maxCachedPages, this._byteImage, this._memoryStorage)
      : _cache = maxCachedPages > 0 ? LinkedHashMap<int, _CachedPage>() : null,
        _memoryMutationCount = _memoryStorage?.mutationCount ?? 0;

  final StorageBackend _storage;
  final ByteImageStorage? _byteImage;
  final MemoryStorageBackend? _memoryStorage;
  int _memoryMutationCount;
  final DatabaseHeader header;
  final int pageCount;

  /// Maximum number of pages retained in the LRU cache (0 disables caching).
  final int maxCachedPages;
  final LinkedHashMap<int, _CachedPage>? _cache;

  /// Total logical page reads requested through this pager.
  int pagesRead = 0;

  /// Actual page reads issued to the underlying [StorageBackend].
  int diskPagesRead = 0;

  /// Logical page reads satisfied from the LRU page cache.
  int cacheHits = 0;

  /// Logical page reads that missed the LRU page cache.
  int cacheMisses = 0;

  bool _closed = false;

  /// Number of pages currently resident in the LRU cache.
  int get cachedPageCount => _cache?.length ?? 0;

  /// Default cache capacity for file/custom backends (~8 MiB at 4 KiB pages).
  static const defaultMaxCachedPages = 2048;

  static Future<ReadOnlyPager> open(StorageBackend storage,
      {int? maxCachedPages}) async {
    if (maxCachedPages != null && maxCachedPages < 0) {
      throw RangeError.value(maxCachedPages, 'maxCachedPages');
    }
    final bytes = await _readExact(storage, 0, 100);
    final header = DatabaseHeader.decode(bytes);
    if (header.readVersion != header.writeVersion) {
      throw UnsupportedError('Mismatched read and write versions');
    }
    final physicalPages = header.validateFileLength(await storage.length());
    final pages =
        header.hasValidDatabaseSize ? header.databaseSize : physicalPages;
    final byteImage = storage is ByteImageStorage ? storage : null;
    final memoryStorage = storage is MemoryStorageBackend ? storage : null;
    final defaultCacheable = storage is CacheableStorageBackend ||
        memoryStorage != null ||
        (byteImage != null && byteImage.immutable);
    final capacity =
        maxCachedPages ?? (defaultCacheable ? defaultMaxCachedPages : 0);
    return ReadOnlyPager._(
      storage,
      header,
      pages,
      capacity,
      byteImage,
      memoryStorage,
    );
  }

  /// Reads one page and returns an independent mutable copy.
  Future<Uint8List> readPage(int pageNumber) async {
    final view = await readPageView(pageNumber);
    return Uint8List.fromList(view);
  }

  /// Reads one page without defensive copying for trusted read-only consumers.
  ///
  /// Callers MUST NOT mutate the returned bytes.
  Future<Uint8List> readPageView(int pageNumber) {
    final _CachedPage? sync;
    try {
      sync = _tryFetchSync(pageNumber);
    } catch (error, stackTrace) {
      return Future<Uint8List>.error(error, stackTrace);
    }
    if (sync != null) return Future<Uint8List>.value(sync.bytes);
    return _fetchAsync(pageNumber).then((e) => e.bytes);
  }

  /// Reads a B-tree page along with its cached decoded header and validation state.
  ///
  /// Callers MUST NOT mutate the returned bytes.
  Future<(Uint8List, BtreePageHeader, CachedPageMeta)> readBtreePage(
      int pageNumber) {
    final _CachedPage? sync;
    try {
      sync = _tryFetchSync(pageNumber);
    } catch (error, stackTrace) {
      return Future<(Uint8List, BtreePageHeader, CachedPageMeta)>.error(
          error, stackTrace);
    }
    if (sync != null) {
      try {
        final decoded = sync.meta.btreeHeader ??= BtreePageHeader.decode(
            sync.bytes,
            database: header,
            pageNumber: pageNumber);
        return Future<(Uint8List, BtreePageHeader, CachedPageMeta)>.value(
            (sync.bytes, decoded, sync.meta));
      } catch (error, stackTrace) {
        return Future<(Uint8List, BtreePageHeader, CachedPageMeta)>.error(
            error, stackTrace);
      }
    }
    return _fetchAsync(pageNumber).then((entry) {
      final decoded = entry.meta.btreeHeader ??= BtreePageHeader.decode(
          entry.bytes,
          database: header,
          pageNumber: pageNumber);
      return (entry.bytes, decoded, entry.meta);
    });
  }

  _CachedPage? _tryFetchSync(int pageNumber) {
    if (_closed) throw StateError('Pager is closed');
    pagesRead++;
    if (pageNumber < 1 || pageNumber > pageCount) {
      throw const FormatException('Page reference outside database');
    }
    final memory = _memoryStorage;
    if (memory != null && memory.mutationCount != _memoryMutationCount) {
      _cache?.clear();
      _memoryMutationCount = memory.mutationCount;
    }
    final cache = _cache;
    if (cache != null) {
      final hit = cache.remove(pageNumber);
      if (hit != null) {
        cache[pageNumber] = hit;
        cacheHits++;
        return hit;
      }
      cacheMisses++;
    }
    final offset = (pageNumber - 1) * header.pageSize;
    final byteImage = _byteImage;
    if (byteImage != null) {
      diskPagesRead++;
      final end = offset + header.pageSize;
      if (end > byteImage.bytes.length) {
        throw const FormatException('Truncated database read');
      }
      return _putCache(
          pageNumber, Uint8List.sublistView(byteImage.bytes, offset, end));
    }
    if (memory != null) {
      diskPagesRead++;
      return _putCache(pageNumber, memory.viewRange(offset, header.pageSize));
    }
    return null;
  }

  Future<_CachedPage> _fetchAsync(int pageNumber) async {
    diskPagesRead++;
    final offset = (pageNumber - 1) * header.pageSize;
    final bytes = await _readExact(_storage, offset, header.pageSize);
    return _putCache(pageNumber, bytes);
  }

  _CachedPage _putCache(int pageNumber, Uint8List bytes) {
    final entry = _CachedPage(bytes);
    final cache = _cache;
    if (cache != null) {
      if (cache.length >= maxCachedPages) {
        cache.remove(cache.keys.first);
      }
      cache[pageNumber] = entry;
    }
    return entry;
  }

  /// Evicts all cached pages immediately to reclaim memory.
  void clearCache() {
    _cache?.clear();
  }

  static Future<Uint8List> _readExact(
      StorageBackend storage, int offset, int size) async {
    final result = Uint8List(size);
    var read = 0;
    while (read < size) {
      final remaining = Uint8List.sublistView(result, read);
      final count = await storage.read(offset + read, remaining);
      if (count <= 0 || count > remaining.length) {
        throw const FormatException('Truncated database read');
      }
      read += count;
    }
    return result;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _cache?.clear();
    await _storage.close();
  }
}
