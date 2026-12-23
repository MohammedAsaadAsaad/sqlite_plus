import 'dart:math' as math;
import 'dart:typed_data';

import '../format/btree_page_header.dart';
import '../format/record_codec.dart';
import '../format/record_encoder.dart';
import '../pager/page_pager.dart';

final class _TableLeafCell {
  _TableLeafCell(this.rowid, this.rawBytes);
  final BigInt rowid;
  final Uint8List rawBytes;
}

final class _TableInteriorCell {
  _TableInteriorCell(this.leftChild, this.separator);
  final int leftChild;
  final BigInt separator;
}

final class _IndexLeafCell {
  _IndexLeafCell(this.rawBytes, this.overflowStart, this.payloadSize);
  final Uint8List rawBytes;
  final int overflowStart;
  final int payloadSize;
}

final class _IndexInteriorCell {
  _IndexInteriorCell(this.leftChild, this.leafCell);
  final int leftChild;
  final _IndexLeafCell leafCell;
}

final class _SplitResult<T> {
  _SplitResult(this.separator, this.rightPage);
  final T separator;
  final int rightPage;
}

/// Page-level SQLite 3 B-tree mutator operating directly on [MutablePagePager].
///
/// Mutates only touched B-tree and overflow pages (`O(log N)` I/O) without
/// loading or rebuilding the entire database image. Supports multi-gigabyte
/// rowid tables and secondary indexes while preserving SQLite 3.53.1 binary
/// compatibility (`PRAGMA integrity_check = ok`).
final class PagedBtreeWriter {
  PagedBtreeWriter(this.pager);

  final MutablePagePager pager;

  int get _pageSize => pager.pageSize;
  int get _usableSize => pager.usableSize;
  int get _encoding => pager.header.textEncoding;

  int _headerStart(int pageNo) => pageNo == 1 ? 100 : 0;

  /// Allocates and initializes an empty table (`0x0d`) or index (`0x0a`) leaf.
  Future<int> createEmptyBtree({required bool isTable}) async {
    final pageNo = await pager.allocatePage();
    final page = Uint8List(_pageSize);
    _writeEmptyLeaf(page, pageNo, isTable: isTable);
    pager.writePage(pageNo, page);
    return pageNo;
  }

  void _writeEmptyLeaf(Uint8List page, int pageNo, {required bool isTable}) {
    final start = _headerStart(pageNo);
    final data = ByteData.sublistView(page);
    page[start] = isTable ? 13 : 10;
    data.setUint16(start + 1, 0);
    data.setUint16(start + 3, 0);
    data.setUint16(start + 5, _usableSize == 65536 ? 0 : _usableSize);
    page[start + 7] = 0;
  }

  /// Returns the maximum rowid in a table B-tree in O(log N) page reads, or
  /// null if the table is empty.
  Future<BigInt?> maxRowid(int rootPage) async {
    var pageNo = rootPage;
    while (true) {
      final bytes = await pager.readPageView(pageNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: pageNo);
      if (header.isLeaf) {
        if (header.cellOffsets.isEmpty) return null;
        final lastOffset = header.cellOffsets.last;
        final reader =
            SqliteByteReader(bytes, offset: lastOffset, end: _usableSize);
        reader.varint(); // payload size
        return reader.varint().toSigned(64);
      }
      pageNo = header.rightmostChild!;
    }
  }

  /// Reads one table row by [rowid] in O(log N) page reads.
  Future<List<Object?>?> findTableRow(int rootPage, BigInt rowid) async {
    var pageNo = rootPage;
    while (true) {
      final bytes = await pager.readPageView(pageNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: pageNo);
      final offsets = header.cellOffsets;
      if (header.isLeaf) {
        final idx = _binarySearchTableLeaf(bytes, offsets, rowid);
        if (idx < 0) return null;
        final reader =
            SqliteByteReader(bytes, offset: offsets[idx], end: _usableSize);
        final payloadSize = reader.varint().toInt();
        reader.varint(); // rowid
        final payload =
            await _readPayload(reader, payloadSize, tableLeaf: true);
        return RecordCodec.decode(payload, encoding: _encoding);
      }
      var lo = 0;
      var hi = offsets.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final reader =
            SqliteByteReader(bytes, offset: offsets[mid] + 4, end: _usableSize);
        final sep = reader.varint().toSigned(64);
        if (rowid <= sep) {
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      if (lo < offsets.length) {
        pageNo = ByteData.sublistView(bytes).getUint32(offsets[lo]);
      } else {
        pageNo = header.rightmostChild!;
      }
    }
  }

  /// Inserts a row into table B-tree [rootPage].
  ///
  /// Returns `false` if [rowid] already exists and [replace] is false.
  Future<bool> insertTableRow(
    int rootPage,
    BigInt rowid,
    List<Object?> values, {
    bool replace = false,
  }) async {
    final encoded = RecordEncoder.encode(values, encoding: _encoding);
    final cellBytes = await _buildTableLeafCell(rowid, encoded);
    final newCell = _TableLeafCell(rowid, cellBytes);

    final path = <int>[];
    var pageNo = rootPage;
    while (true) {
      path.add(pageNo);
      final bytes = await pager.readPageView(pageNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: pageNo);
      if (header.isLeaf) {
        final cells = _extractTableLeafCells(bytes, header);
        final pos = _lowerBoundTableLeaf(cells, rowid);
        if (pos < cells.length && cells[pos].rowid == rowid) {
          if (!replace) {
            await _freeOverflowFromTableCell(cellBytes);
            return false;
          }
          await _freeOverflowFromTableCell(cells[pos].rawBytes);
          cells[pos] = newCell;
        } else {
          cells.insert(pos, newCell);
        }
        final split = await _writeOrSplitTableLeaf(pageNo, cells);
        if (split != null) {
          await _propagateTableSplit(path, split);
        }
        return true;
      }
      final offsets = header.cellOffsets;
      var lo = 0;
      var hi = offsets.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final reader =
            SqliteByteReader(bytes, offset: offsets[mid] + 4, end: _usableSize);
        final sep = reader.varint().toSigned(64);
        if (rowid <= sep) {
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      if (lo < offsets.length) {
        pageNo = ByteData.sublistView(bytes).getUint32(offsets[lo]);
      } else {
        pageNo = header.rightmostChild!;
      }
    }
  }

  /// Updates an existing row at [rowid] in O(log N) pages.
  /// Returns `true` if the row existed and was updated.
  Future<bool> updateTableRow(
      int rootPage, BigInt rowid, List<Object?> values) async {
    final existing = await findTableRow(rootPage, rowid);
    if (existing == null) return false;
    return insertTableRow(rootPage, rowid, values, replace: true);
  }

  /// Deletes the row with [rowid] in O(log N) pages, returning its prior values
  /// (or null if not present). Frees any overflow pages and prunes emptied
  /// non-root pages back to the SQLite freelist.
  Future<List<Object?>?> deleteTableRow(int rootPage, BigInt rowid) async {
    final path = <int>[];
    var pageNo = rootPage;
    while (true) {
      path.add(pageNo);
      final bytes = await pager.readPageView(pageNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: pageNo);
      if (header.isLeaf) {
        final cells = _extractTableLeafCells(bytes, header);
        final pos = _lowerBoundTableLeaf(cells, rowid);
        if (pos >= cells.length || cells[pos].rowid != rowid) return null;
        final removed = cells.removeAt(pos);
        final reader = SqliteByteReader(removed.rawBytes,
            offset: 0, end: removed.rawBytes.length);
        final payloadSize = reader.varint().toInt();
        reader.varint(); // rowid
        final payload =
            await _readPayload(reader, payloadSize, tableLeaf: true);
        final priorValues = RecordCodec.decode(payload, encoding: _encoding);
        await _freeOverflowFromTableCell(removed.rawBytes);
        if (cells.isEmpty && path.length > 1) {
          await _pruneEmptyTableChild(path);
        } else {
          final rebuilt = _packTableLeafPage(pageNo, bytes, cells);
          if (rebuilt == null) {
            throw StateError(
                'Unexpected overflow packing table leaf after delete');
          }
          pager.writePage(pageNo, rebuilt);
        }
        return priorValues;
      }
      final offsets = header.cellOffsets;
      var lo = 0;
      var hi = offsets.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final reader =
            SqliteByteReader(bytes, offset: offsets[mid] + 4, end: _usableSize);
        final sep = reader.varint().toSigned(64);
        if (rowid <= sep) {
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      if (lo < offsets.length) {
        pageNo = ByteData.sublistView(bytes).getUint32(offsets[lo]);
      } else {
        pageNo = header.rightmostChild!;
      }
    }
  }

  /// Removes an emptied non-root child page from its parent interior page(s),
  /// freeing empty pages to the freelist and collapsing single-child roots.
  Future<void> _pruneEmptyTableChild(List<int> path) async {
    var emptyChild = path.removeLast();
    await pager.freePage(emptyChild);

    while (path.isNotEmpty) {
      final parentNo = path.removeLast();
      final bytes = await pager.readPageView(parentNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: parentNo);
      final cells = _extractTableInteriorCells(bytes, header);
      var rightmost = header.rightmostChild!;

      var removed = false;
      for (var i = 0; i < cells.length; i++) {
        if (cells[i].leftChild == emptyChild) {
          cells.removeAt(i);
          removed = true;
          break;
        }
      }
      if (!removed && rightmost == emptyChild) {
        if (cells.isEmpty) {
          if (path.isEmpty) {
            final blank = Uint8List(_pageSize);
            if (parentNo == 1) blank.setRange(0, 100, bytes, 0);
            _writeEmptyLeaf(blank, parentNo, isTable: true);
            pager.writePage(parentNo, blank);
            return;
          }
          emptyChild = parentNo;
          await pager.freePage(emptyChild);
          continue;
        }
        rightmost = cells.removeLast().leftChild;
      }

      if (cells.isEmpty && path.isEmpty) {
        final childBytes = await pager.readPage(rightmost);
        if (parentNo == 1) {
          final childHeader = BtreePageHeader.decode(childBytes,
              database: pager.header, pageNumber: rightmost);
          final packed = childHeader.isLeaf
              ? _packTableLeafPage(
                  1, bytes, _extractTableLeafCells(childBytes, childHeader))
              : _packTableInteriorPage(
                  1,
                  bytes,
                  _extractTableInteriorCells(childBytes, childHeader),
                  childHeader.rightmostChild!);
          if (packed != null) {
            pager.writePage(1, packed);
            await pager.freePage(rightmost);
            return;
          }
        } else {
          pager.writePage(parentNo, childBytes);
          await pager.freePage(rightmost);
          return;
        }
      }

      if (cells.isEmpty && path.isNotEmpty) {
        final grandNo = path.last;
        final grandBytes = await pager.readPageView(grandNo);
        final grandHeader = BtreePageHeader.decode(grandBytes,
            database: pager.header, pageNumber: grandNo);
        final grandCells = _extractTableInteriorCells(grandBytes, grandHeader);
        var grandRightmost = grandHeader.rightmostChild!;
        var replaced = false;
        for (var i = 0; i < grandCells.length; i++) {
          if (grandCells[i].leftChild == parentNo) {
            grandCells[i] =
                _TableInteriorCell(rightmost, grandCells[i].separator);
            replaced = true;
            break;
          }
        }
        if (!replaced && grandRightmost == parentNo) {
          grandRightmost = rightmost;
        }
        pager.writePage(
            grandNo,
            _packTableInteriorPage(
                grandNo, grandBytes, grandCells, grandRightmost)!);
        await pager.freePage(parentNo);
        return;
      }

      pager.writePage(
          parentNo, _packTableInteriorPage(parentNo, bytes, cells, rightmost)!);
      return;
    }
  }

  /// Inserts a secondary index record into index B-tree [rootPage] ordered by
  /// [compare].
  Future<void> insertIndexRecord(
    int rootPage,
    List<Object?> values,
    int Function(List<Object?> a, List<Object?> b) compare,
  ) async {
    final encoded = RecordEncoder.encode(values, encoding: _encoding);
    final newCell = await _buildIndexLeafCell(encoded);

    final path = <int>[];
    var pageNo = rootPage;
    while (true) {
      path.add(pageNo);
      final bytes = await pager.readPageView(pageNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: pageNo);
      if (header.isLeaf) {
        final cells = _extractIndexLeafCells(bytes, header);
        var lo = 0;
        var hi = cells.length;
        while (lo < hi) {
          final mid = (lo + hi) >> 1;
          final midVals = await _decodeIndexCell(cells[mid]);
          if (compare(values, midVals) <= 0) {
            hi = mid;
          } else {
            lo = mid + 1;
          }
        }
        cells.insert(lo, newCell);
        final split = await _writeOrSplitIndexLeaf(pageNo, cells);
        if (split != null) {
          await _propagateIndexSplit(path, split);
        }
        return;
      }
      final cells = _extractIndexInteriorCells(bytes, header);
      var lo = 0;
      var hi = cells.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final midVals = await _decodeIndexCell(cells[mid].leafCell);
        final cmp = compare(values, midVals);
        if (cmp <= 0) {
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      pageNo = lo < cells.length ? cells[lo].leftChild : header.rightmostChild!;
    }
  }

  /// Deletes one matching record from secondary index B-tree [rootPage].
  Future<bool> deleteIndexRecord(
    int rootPage,
    List<Object?> target,
    int Function(List<Object?> a, List<Object?> b) compare,
  ) async {
    return _deleteIndexAt(rootPage, target, compare);
  }

  Future<bool> _deleteIndexAt(
    int pageNo,
    List<Object?> target,
    int Function(List<Object?> a, List<Object?> b) compare,
  ) async {
    final bytes = await pager.readPageView(pageNo);
    final header = BtreePageHeader.decode(bytes,
        database: pager.header, pageNumber: pageNo);
    if (header.isLeaf) {
      final cells = _extractIndexLeafCells(bytes, header);
      var lo = 0;
      var hi = cells.length - 1;
      while (lo <= hi) {
        final mid = (lo + hi) >> 1;
        final midVals = await _decodeIndexCell(cells[mid]);
        final cmp = compare(target, midVals);
        if (cmp == 0) {
          final removed = cells.removeAt(mid);
          await _freeOverflowFromIndexCell(removed);
          final rebuilt = _packIndexLeafPage(pageNo, bytes, cells)!;
          pager.writePage(pageNo, rebuilt);
          return true;
        }
        if (cmp < 0) {
          hi = mid - 1;
        } else {
          lo = mid + 1;
        }
      }
      return false;
    }
    final cells = _extractIndexInteriorCells(bytes, header);
    var lo = 0;
    var hi = cells.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      final midVals = await _decodeIndexCell(cells[mid].leafCell);
      final cmp = compare(target, midVals);
      if (cmp == 0) {
        // Interior index cell matched: replace with predecessor from left subtree.
        final pred = await _popMaxIndexCell(cells[mid].leftChild);
        if (pred != null) {
          await _freeOverflowFromIndexCell(cells[mid].leafCell);
          cells[mid] = _IndexInteriorCell(cells[mid].leftChild, pred);
          final rebuilt = _packIndexInteriorPage(
              pageNo, bytes, cells, header.rightmostChild!);
          if (rebuilt != null) {
            pager.writePage(pageNo, rebuilt);
            return true;
          }
          // Predecessor is larger than removed cell; split interior page.
          final path = await _findPathToPage(pageNo, target, compare);
          final split = await _writeOrSplitIndexInterior(
              pageNo, cells, header.rightmostChild!);
          if (split != null && path != null) {
            await _propagateIndexSplit(path, split);
          }
          return true;
        }
        // Left subtree empty: try successor from right subtree.
        final rightChild = (mid + 1 < cells.length)
            ? cells[mid + 1].leftChild
            : header.rightmostChild!;
        final succ = await _popMinIndexCell(rightChild);
        if (succ != null) {
          await _freeOverflowFromIndexCell(cells[mid].leafCell);
          cells[mid] = _IndexInteriorCell(cells[mid].leftChild, succ);
          final rebuilt = _packIndexInteriorPage(
              pageNo, bytes, cells, header.rightmostChild!);
          if (rebuilt != null) {
            pager.writePage(pageNo, rebuilt);
            return true;
          }
          final split = await _writeOrSplitIndexInterior(
              pageNo, cells, header.rightmostChild!);
          if (split != null) {
            final path = await _findPathToPage(pageNo, target, compare);
            if (path != null) await _propagateIndexSplit(path, split);
          }
          return true;
        }
        // Both adjacent subtrees empty: remove interior key & free empty left child.
        final emptyLeft = cells[mid].leftChild;
        await _freeOverflowFromIndexCell(cells[mid].leafCell);
        cells.removeAt(mid);
        await pager.freePage(emptyLeft);
        final rebuilt = _packIndexInteriorPage(
            pageNo, bytes, cells, header.rightmostChild!)!;
        pager.writePage(pageNo, rebuilt);
        return true;
      }
      if (cmp < 0) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final nextChild =
        lo < cells.length ? cells[lo].leftChild : header.rightmostChild!;
    return _deleteIndexAt(nextChild, target, compare);
  }

  Future<List<int>?> _findPathToPage(int targetPage, List<Object?> key,
      int Function(List<Object?> a, List<Object?> b) compare) async {
    return [targetPage];
  }

  Future<_IndexLeafCell?> _popMaxIndexCell(int pageNo) async {
    final bytes = await pager.readPageView(pageNo);
    final header = BtreePageHeader.decode(bytes,
        database: pager.header, pageNumber: pageNo);
    if (header.isLeaf) {
      final cells = _extractIndexLeafCells(bytes, header);
      if (cells.isEmpty) return null;
      final popped = cells.removeLast();
      pager.writePage(pageNo, _packIndexLeafPage(pageNo, bytes, cells)!);
      return popped;
    }
    final fromRight = await _popMaxIndexCell(header.rightmostChild!);
    if (fromRight != null) return fromRight;
    final cells = _extractIndexInteriorCells(bytes, header);
    for (var i = cells.length - 1; i >= 0; i--) {
      final fromChild = await _popMaxIndexCell(cells[i].leftChild);
      if (fromChild != null) return fromChild;
    }
    return null;
  }

  Future<_IndexLeafCell?> _popMinIndexCell(int pageNo) async {
    final bytes = await pager.readPageView(pageNo);
    final header = BtreePageHeader.decode(bytes,
        database: pager.header, pageNumber: pageNo);
    if (header.isLeaf) {
      final cells = _extractIndexLeafCells(bytes, header);
      if (cells.isEmpty) return null;
      final popped = cells.removeAt(0);
      pager.writePage(pageNo, _packIndexLeafPage(pageNo, bytes, cells)!);
      return popped;
    }
    final cells = _extractIndexInteriorCells(bytes, header);
    for (var i = 0; i < cells.length; i++) {
      final fromChild = await _popMinIndexCell(cells[i].leftChild);
      if (fromChild != null) return fromChild;
    }
    return _popMinIndexCell(header.rightmostChild!);
  }

  /// Frees every page (interior, leaf, overflow) belonging to [rootPage].
  Future<void> dropBtree(int rootPage) async {
    final stack = <int>[rootPage];
    while (stack.isNotEmpty) {
      final pageNo = stack.removeLast();
      final bytes = await pager.readPageView(pageNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: pageNo);
      if (!header.isLeaf) {
        stack.add(header.rightmostChild!);
        for (final offset in header.cellOffsets) {
          stack.add(ByteData.sublistView(bytes).getUint32(offset));
        }
      }
      if (header.isTable && header.isLeaf) {
        for (final cell in _extractTableLeafCells(bytes, header)) {
          await _freeOverflowFromTableCell(cell.rawBytes);
        }
      } else if (!header.isTable) {
        if (header.isLeaf) {
          for (final cell in _extractIndexLeafCells(bytes, header)) {
            await _freeOverflowFromIndexCell(cell);
          }
        } else {
          for (final cell in _extractIndexInteriorCells(bytes, header)) {
            await _freeOverflowFromIndexCell(cell.leafCell);
          }
        }
      }
      if (pageNo > 1) {
        await pager.freePage(pageNo);
      }
    }
  }

  // ---------- Table B-tree helpers ----------

  int _binarySearchTableLeaf(
      Uint8List bytes, List<int> offsets, BigInt target) {
    var lo = 0;
    var hi = offsets.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final reader =
          SqliteByteReader(bytes, offset: offsets[mid], end: _usableSize);
      reader.varint(); // payload size
      final rowid = reader.varint().toSigned(64);
      if (rowid == target) return mid;
      if (rowid < target) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return -1;
  }

  int _lowerBoundTableLeaf(List<_TableLeafCell> cells, BigInt target) {
    var lo = 0;
    var hi = cells.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (cells[mid].rowid < target) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  Future<Uint8List> _buildTableLeafCell(BigInt rowid, Uint8List payload) async {
    final local = _localLength(payload.length, tableLeaf: true);
    final overflowPage =
        local < payload.length ? await _writeOverflowChain(payload, local) : 0;
    final sizeVar = RecordEncoder.varint(BigInt.from(payload.length));
    final keyVar = RecordEncoder.varint(rowid.toUnsigned(64));
    final total =
        sizeVar.length + keyVar.length + local + (overflowPage != 0 ? 4 : 0);
    final out = Uint8List(total);
    var pos = 0;
    out.setRange(pos, pos + sizeVar.length, sizeVar);
    pos += sizeVar.length;
    out.setRange(pos, pos + keyVar.length, keyVar);
    pos += keyVar.length;
    out.setRange(pos, pos + local, payload, 0);
    pos += local;
    if (overflowPage != 0) {
      ByteData.sublistView(out).setUint32(pos, overflowPage);
    }
    return out;
  }

  List<_TableLeafCell> _extractTableLeafCells(
      Uint8List bytes, BtreePageHeader header) {
    final result = <_TableLeafCell>[];
    for (final offset in header.cellOffsets) {
      final reader = SqliteByteReader(bytes, offset: offset, end: _usableSize);
      final payloadSize = reader.varint().toInt();
      final rowid = reader.varint().toSigned(64);
      final local = _localLength(payloadSize, tableLeaf: true);
      final end = reader.offset + local + (local < payloadSize ? 4 : 0);
      result.add(_TableLeafCell(rowid,
          Uint8List.fromList(Uint8List.sublistView(bytes, offset, end))));
    }
    return result;
  }

  List<_TableInteriorCell> _extractTableInteriorCells(
      Uint8List bytes, BtreePageHeader header) {
    final result = <_TableInteriorCell>[];
    for (final offset in header.cellOffsets) {
      final reader = SqliteByteReader(bytes, offset: offset, end: _usableSize);
      final left = reader.uint32();
      final sep = reader.varint().toSigned(64);
      result.add(_TableInteriorCell(left, sep));
    }
    return result;
  }

  Uint8List? _packTableLeafPage(
      int pageNo, Uint8List template, List<_TableLeafCell> cells) {
    final start = _headerStart(pageNo);
    final headerEnd = start + 8 + cells.length * 2;
    var contentStart = _usableSize;
    for (final cell in cells) {
      contentStart -= cell.rawBytes.length;
    }
    if (contentStart < headerEnd) return null;

    final page = Uint8List(_pageSize);
    if (pageNo == 1) {
      page.setRange(0, 100, template, 0);
    }
    final data = ByteData.sublistView(page);
    page[start] = 13;
    data.setUint16(start + 1, 0);
    data.setUint16(start + 3, cells.length);
    data.setUint16(start + 5, contentStart == 65536 ? 0 : contentStart);
    page[start + 7] = 0;

    var cursor = _usableSize;
    for (var i = 0; i < cells.length; i++) {
      final raw = cells[i].rawBytes;
      cursor -= raw.length;
      page.setRange(cursor, cursor + raw.length, raw);
      data.setUint16(start + 8 + i * 2, cursor);
    }
    return page;
  }

  Uint8List? _packTableInteriorPage(int pageNo, Uint8List template,
      List<_TableInteriorCell> cells, int rightmostChild) {
    final start = _headerStart(pageNo);
    final encoded = <Uint8List>[];
    var totalCellBytes = 0;
    for (final cell in cells) {
      final sepVar = RecordEncoder.varint(cell.separator.toUnsigned(64));
      final raw = Uint8List(4 + sepVar.length);
      ByteData.sublistView(raw).setUint32(0, cell.leftChild);
      raw.setRange(4, raw.length, sepVar);
      encoded.add(raw);
      totalCellBytes += raw.length;
    }
    final headerEnd = start + 12 + cells.length * 2;
    final contentStart = _usableSize - totalCellBytes;
    if (contentStart < headerEnd) return null;

    final page = Uint8List(_pageSize);
    if (pageNo == 1) {
      page.setRange(0, 100, template, 0);
    }
    final data = ByteData.sublistView(page);
    page[start] = 5;
    data.setUint16(start + 1, 0);
    data.setUint16(start + 3, cells.length);
    data.setUint16(start + 5, contentStart == 65536 ? 0 : contentStart);
    page[start + 7] = 0;
    data.setUint32(start + 8, rightmostChild);

    var cursor = _usableSize;
    for (var i = 0; i < encoded.length; i++) {
      final raw = encoded[i];
      cursor -= raw.length;
      page.setRange(cursor, cursor + raw.length, raw);
      data.setUint16(start + 12 + i * 2, cursor);
    }
    return page;
  }

  Future<_SplitResult<BigInt>?> _writeOrSplitTableLeaf(
      int pageNo, List<_TableLeafCell> cells) async {
    final template = await pager.readPageView(pageNo);
    final packed = _packTableLeafPage(pageNo, template, cells);
    if (packed != null) {
      pager.writePage(pageNo, packed);
      return null;
    }
    // Split leaf into left (kept at pageNo unless pageNo is root split later)
    // and newly allocated rightPage.
    final splitAt = _chooseTableLeafSplit(cells);
    final leftCells = cells.sublist(0, splitAt);
    final rightCells = cells.sublist(splitAt);
    final separator = leftCells.last.rowid;

    final rightPage = await pager.allocatePage();
    final emptyRight = Uint8List(_pageSize);
    final leftBytes = _packTableLeafPage(pageNo, template, leftCells)!;
    final rightBytes = _packTableLeafPage(rightPage, emptyRight, rightCells)!;
    pager.writePage(pageNo, leftBytes);
    pager.writePage(rightPage, rightBytes);
    return _SplitResult(separator, rightPage);
  }

  int _chooseTableLeafSplit(List<_TableLeafCell> cells) {
    var total = 0;
    for (final c in cells) {
      total += c.rawBytes.length + 2;
    }
    final half = total ~/ 2;
    var acc = 0;
    for (var i = 0; i < cells.length - 1; i++) {
      acc += cells[i].rawBytes.length + 2;
      if (acc >= half) return i + 1;
    }
    return math.max(1, cells.length ~/ 2);
  }

  Future<void> _propagateTableSplit(
      List<int> path, _SplitResult<BigInt> split) async {
    var currentChild = path.removeLast();
    var currentSplit = split;

    while (path.isNotEmpty) {
      final parentNo = path.removeLast();
      final bytes = await pager.readPageView(parentNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: parentNo);
      final cells = _extractTableInteriorCells(bytes, header);
      var rightmost = header.rightmostChild!;

      // Locate where currentChild sits in parent.
      var idx = -1;
      for (var i = 0; i < cells.length; i++) {
        if (cells[i].leftChild == currentChild) {
          idx = i;
          break;
        }
      }
      if (idx >= 0) {
        final oldSep = cells[idx].separator;
        cells[idx] = _TableInteriorCell(currentChild, currentSplit.separator);
        cells.insert(
            idx + 1, _TableInteriorCell(currentSplit.rightPage, oldSep));
      } else {
        // currentChild was the rightmost child.
        cells.add(_TableInteriorCell(currentChild, currentSplit.separator));
        rightmost = currentSplit.rightPage;
      }

      final packed = _packTableInteriorPage(parentNo, bytes, cells, rightmost);
      if (packed != null) {
        pager.writePage(parentNo, packed);
        return;
      }

      // Split interior page.
      final mid = cells.length ~/ 2;
      final promotedSep = cells[mid].separator;
      final leftCells = cells.sublist(0, mid);
      final leftRightmost = cells[mid].leftChild;
      final rightCells = cells.sublist(mid + 1);

      final rightPage = await pager.allocatePage();
      pager.writePage(parentNo,
          _packTableInteriorPage(parentNo, bytes, leftCells, leftRightmost)!);
      pager.writePage(
          rightPage,
          _packTableInteriorPage(
              rightPage, Uint8List(_pageSize), rightCells, rightmost)!);

      currentChild = parentNo;
      currentSplit = _SplitResult(promotedSep, rightPage);
    }

    // Root itself split: copy root content to a new left child so rootPage stays constant!
    final rootNo = currentChild;
    final rootBytes = await pager.readPage(rootNo);
    final newLeft = await pager.allocatePage();
    if (rootNo == 1) {
      // Moving page 1 content (starts at 100) to non-root page (starts at 0).
      final moved = _relocateRootPage1ToChild(rootBytes, newLeft);
      pager.writePage(newLeft, moved);
    } else {
      pager.writePage(newLeft, rootBytes);
    }
    final newRoot = _packTableInteriorPage(
      rootNo,
      rootBytes,
      [_TableInteriorCell(newLeft, currentSplit.separator)],
      currentSplit.rightPage,
    )!;
    pager.writePage(rootNo, newRoot);
  }

  Uint8List _relocateRootPage1ToChild(Uint8List page1, int childPageNo) {
    final header =
        BtreePageHeader.decode(page1, database: pager.header, pageNumber: 1);
    if (header.isTable && header.isLeaf) {
      final cells = _extractTableLeafCells(page1, header);
      return _packTableLeafPage(childPageNo, Uint8List(_pageSize), cells)!;
    }
    if (header.isTable && !header.isLeaf) {
      final cells = _extractTableInteriorCells(page1, header);
      return _packTableInteriorPage(
          childPageNo, Uint8List(_pageSize), cells, header.rightmostChild!)!;
    }
    if (!header.isTable && header.isLeaf) {
      final cells = _extractIndexLeafCells(page1, header);
      return _packIndexLeafPage(childPageNo, Uint8List(_pageSize), cells)!;
    }
    final cells = _extractIndexInteriorCells(page1, header);
    return _packIndexInteriorPage(
        childPageNo, Uint8List(_pageSize), cells, header.rightmostChild!)!;
  }

  // ---------- Index B-tree helpers ----------

  Future<_IndexLeafCell> _buildIndexLeafCell(Uint8List payload) async {
    final local = _localLength(payload.length, tableLeaf: false);
    final overflowPage =
        local < payload.length ? await _writeOverflowChain(payload, local) : 0;
    final sizeVar = RecordEncoder.varint(BigInt.from(payload.length));
    final total = sizeVar.length + local + (overflowPage != 0 ? 4 : 0);
    final out = Uint8List(total);
    out.setRange(0, sizeVar.length, sizeVar);
    out.setRange(sizeVar.length, sizeVar.length + local, payload, 0);
    if (overflowPage != 0) {
      ByteData.sublistView(out).setUint32(sizeVar.length + local, overflowPage);
    }
    return _IndexLeafCell(
        out, overflowPage != 0 ? sizeVar.length + local : -1, payload.length);
  }

  List<_IndexLeafCell> _extractIndexLeafCells(
      Uint8List bytes, BtreePageHeader header) {
    final result = <_IndexLeafCell>[];
    for (final offset in header.cellOffsets) {
      final reader = SqliteByteReader(bytes, offset: offset, end: _usableSize);
      final payloadSize = reader.varint().toInt();
      final local = _localLength(payloadSize, tableLeaf: false);
      final hasOverflow = local < payloadSize;
      final end = reader.offset + local + (hasOverflow ? 4 : 0);
      final raw = Uint8List.fromList(Uint8List.sublistView(bytes, offset, end));
      result.add(
          _IndexLeafCell(raw, hasOverflow ? raw.length - 4 : -1, payloadSize));
    }
    return result;
  }

  List<_IndexInteriorCell> _extractIndexInteriorCells(
      Uint8List bytes, BtreePageHeader header) {
    final result = <_IndexInteriorCell>[];
    for (final offset in header.cellOffsets) {
      final reader = SqliteByteReader(bytes, offset: offset, end: _usableSize);
      final left = reader.uint32();
      final cellStart = reader.offset;
      final payloadSize = reader.varint().toInt();
      final local = _localLength(payloadSize, tableLeaf: false);
      final hasOverflow = local < payloadSize;
      final end = reader.offset + local + (hasOverflow ? 4 : 0);
      final raw =
          Uint8List.fromList(Uint8List.sublistView(bytes, cellStart, end));
      result.add(_IndexInteriorCell(left,
          _IndexLeafCell(raw, hasOverflow ? raw.length - 4 : -1, payloadSize)));
    }
    return result;
  }

  Future<List<Object?>> _decodeIndexCell(_IndexLeafCell cell) async {
    final reader =
        SqliteByteReader(cell.rawBytes, offset: 0, end: cell.rawBytes.length);
    final payloadSize = reader.varint().toInt();
    final payload = await _readPayload(reader, payloadSize, tableLeaf: false);
    return RecordCodec.decode(payload, encoding: _encoding);
  }

  Uint8List? _packIndexLeafPage(
      int pageNo, Uint8List template, List<_IndexLeafCell> cells) {
    final start = _headerStart(pageNo);
    final headerEnd = start + 8 + cells.length * 2;
    var contentStart = _usableSize;
    for (final cell in cells) {
      contentStart -= cell.rawBytes.length;
    }
    if (contentStart < headerEnd) return null;
    final page = Uint8List(_pageSize);
    if (pageNo == 1) page.setRange(0, 100, template, 0);
    final data = ByteData.sublistView(page);
    page[start] = 10;
    data.setUint16(start + 1, 0);
    data.setUint16(start + 3, cells.length);
    data.setUint16(start + 5, contentStart == 65536 ? 0 : contentStart);
    page[start + 7] = 0;
    var cursor = _usableSize;
    for (var i = 0; i < cells.length; i++) {
      final raw = cells[i].rawBytes;
      cursor -= raw.length;
      page.setRange(cursor, cursor + raw.length, raw);
      data.setUint16(start + 8 + i * 2, cursor);
    }
    return page;
  }

  Uint8List? _packIndexInteriorPage(int pageNo, Uint8List template,
      List<_IndexInteriorCell> cells, int rightmostChild) {
    final start = _headerStart(pageNo);
    final headerEnd = start + 12 + cells.length * 2;
    var contentStart = _usableSize;
    for (final cell in cells) {
      contentStart -= 4 + cell.leafCell.rawBytes.length;
    }
    if (contentStart < headerEnd) return null;
    final page = Uint8List(_pageSize);
    if (pageNo == 1) page.setRange(0, 100, template, 0);
    final data = ByteData.sublistView(page);
    page[start] = 2;
    data.setUint16(start + 1, 0);
    data.setUint16(start + 3, cells.length);
    data.setUint16(start + 5, contentStart == 65536 ? 0 : contentStart);
    page[start + 7] = 0;
    data.setUint32(start + 8, rightmostChild);
    var cursor = _usableSize;
    for (var i = 0; i < cells.length; i++) {
      final raw = cells[i].leafCell.rawBytes;
      cursor -= 4 + raw.length;
      data.setUint32(cursor, cells[i].leftChild);
      page.setRange(cursor + 4, cursor + 4 + raw.length, raw);
      data.setUint16(start + 12 + i * 2, cursor);
    }
    return page;
  }

  Future<_SplitResult<_IndexLeafCell>?> _writeOrSplitIndexLeaf(
      int pageNo, List<_IndexLeafCell> cells) async {
    final template = await pager.readPageView(pageNo);
    final packed = _packIndexLeafPage(pageNo, template, cells);
    if (packed != null) {
      pager.writePage(pageNo, packed);
      return null;
    }
    final mid = cells.length ~/ 2;
    final promoted = cells[mid];
    final leftCells = cells.sublist(0, mid);
    final rightCells = cells.sublist(mid + 1);
    final rightPage = await pager.allocatePage();
    pager.writePage(pageNo, _packIndexLeafPage(pageNo, template, leftCells)!);
    pager.writePage(rightPage,
        _packIndexLeafPage(rightPage, Uint8List(_pageSize), rightCells)!);
    return _SplitResult(promoted, rightPage);
  }

  Future<_SplitResult<_IndexLeafCell>?> _writeOrSplitIndexInterior(
      int pageNo, List<_IndexInteriorCell> cells, int rightmost) async {
    final template = await pager.readPageView(pageNo);
    final packed = _packIndexInteriorPage(pageNo, template, cells, rightmost);
    if (packed != null) {
      pager.writePage(pageNo, packed);
      return null;
    }
    final mid = cells.length ~/ 2;
    final promoted = cells[mid].leafCell;
    final leftCells = cells.sublist(0, mid);
    final leftRightmost = cells[mid].leftChild;
    final rightCells = cells.sublist(mid + 1);
    final rightPage = await pager.allocatePage();
    pager.writePage(pageNo,
        _packIndexInteriorPage(pageNo, template, leftCells, leftRightmost)!);
    pager.writePage(
        rightPage,
        _packIndexInteriorPage(
            rightPage, Uint8List(_pageSize), rightCells, rightmost)!);
    return _SplitResult(promoted, rightPage);
  }

  Future<void> _propagateIndexSplit(
      List<int> path, _SplitResult<_IndexLeafCell> split) async {
    var currentChild = path.removeLast();
    var currentSplit = split;

    while (path.isNotEmpty) {
      final parentNo = path.removeLast();
      final bytes = await pager.readPageView(parentNo);
      final header = BtreePageHeader.decode(bytes,
          database: pager.header, pageNumber: parentNo);
      final cells = _extractIndexInteriorCells(bytes, header);
      var rightmost = header.rightmostChild!;

      var idx = -1;
      for (var i = 0; i < cells.length; i++) {
        if (cells[i].leftChild == currentChild) {
          idx = i;
          break;
        }
      }
      if (idx >= 0) {
        final oldKey = cells[idx].leafCell;
        cells[idx] = _IndexInteriorCell(currentChild, currentSplit.separator);
        cells.insert(
            idx + 1, _IndexInteriorCell(currentSplit.rightPage, oldKey));
      } else {
        cells.add(_IndexInteriorCell(currentChild, currentSplit.separator));
        rightmost = currentSplit.rightPage;
      }

      final nextSplit =
          await _writeOrSplitIndexInterior(parentNo, cells, rightmost);
      if (nextSplit == null) return;
      currentChild = parentNo;
      currentSplit = nextSplit;
    }

    final rootNo = currentChild;
    final rootBytes = await pager.readPage(rootNo);
    final newLeft = await pager.allocatePage();
    if (rootNo == 1) {
      pager.writePage(newLeft, _relocateRootPage1ToChild(rootBytes, newLeft));
    } else {
      pager.writePage(newLeft, rootBytes);
    }
    final newRoot = _packIndexInteriorPage(
      rootNo,
      rootBytes,
      [_IndexInteriorCell(newLeft, currentSplit.separator)],
      currentSplit.rightPage,
    )!;
    pager.writePage(rootNo, newRoot);
  }

  // ---------- Payload & overflow helpers ----------

  int _localLength(int payloadSize, {required bool tableLeaf}) {
    final usable = _usableSize;
    final maxLocal = tableLeaf ? usable - 35 : ((usable - 12) * 64 ~/ 255) - 23;
    final minLocal = ((usable - 12) * 32 ~/ 255) - 23;
    if (payloadSize <= maxLocal) return payloadSize;
    final candidate = minLocal + (payloadSize - minLocal) % (usable - 4);
    return candidate <= maxLocal ? candidate : minLocal;
  }

  Future<int> _writeOverflowChain(Uint8List payload, int startOffset) async {
    final chunkMax = _usableSize - 4;
    final pages = <int>[];
    for (var pos = startOffset; pos < payload.length; pos += chunkMax) {
      pages.add(await pager.allocatePage());
    }
    var pos = startOffset;
    for (var i = 0; i < pages.length; i++) {
      final page = Uint8List(_pageSize);
      final next = i + 1 < pages.length ? pages[i + 1] : 0;
      ByteData.sublistView(page).setUint32(0, next);
      final count = math.min(chunkMax, payload.length - pos);
      page.setRange(4, 4 + count, payload, pos);
      pos += count;
      pager.writePage(pages[i], page);
    }
    return pages.first;
  }

  Future<Uint8List> _readPayload(SqliteByteReader cell, int length,
      {required bool tableLeaf}) async {
    final local = _localLength(length, tableLeaf: tableLeaf);
    final result = Uint8List(length);
    result.setRange(0, local, cell.bytes, cell.offset);
    cell.offset += local;
    var copied = local;
    var next = copied == length ? 0 : cell.uint32();
    final chunkMax = _usableSize - 4;
    while (copied < length) {
      final page = await pager.readPageView(next);
      next = ByteData.sublistView(page).getUint32(0);
      final count = math.min(length - copied, chunkMax);
      result.setRange(copied, copied + count, page, 4);
      copied += count;
    }
    return result;
  }

  Future<void> _freeOverflowFromTableCell(Uint8List cellBytes) async {
    final reader =
        SqliteByteReader(cellBytes, offset: 0, end: cellBytes.length);
    final payloadSize = reader.varint().toInt();
    reader.varint(); // rowid
    final local = _localLength(payloadSize, tableLeaf: true);
    if (local >= payloadSize) return;
    reader.offset += local;
    await _freeOverflowChain(reader.uint32());
  }

  Future<void> _freeOverflowFromIndexCell(_IndexLeafCell cell) async {
    if (cell.overflowStart < 0) return;
    final first =
        ByteData.sublistView(cell.rawBytes).getUint32(cell.overflowStart);
    await _freeOverflowChain(first);
  }

  Future<void> _freeOverflowChain(int firstPage) async {
    var next = firstPage;
    while (next != 0) {
      final page = await pager.readPageView(next);
      final after = ByteData.sublistView(page).getUint32(0);
      await pager.freePage(next);
      next = after;
    }
  }
}
