import 'dart:typed_data';

import '../format/database_header.dart';
import '../format/record_codec.dart';
import '../format/record_encoder.dart';

/// Minimal changed-page delta produced by [RowidPagePatch] without allocating a
/// full database image copy.
final class RowidPageDelta {
  const RowidPageDelta(this.changedPages, this.pageCount);

  /// 1-based page number -> complete modified page bytes.
  final Map<int, Uint8List> changedPages;

  /// Resulting database page count after applying [changedPages].
  final int pageCount;

  /// Applies this delta onto [base] in place when the page count is unchanged,
  /// or returns a resized buffer containing all untouched pages plus [changedPages].
  Uint8List applyTo(Uint8List base, int pageSize) {
    final targetLength = pageCount * pageSize;
    final Uint8List target;
    if (base.length == targetLength) {
      target = base;
    } else {
      target = Uint8List(targetLength);
      final copyLen = base.length < targetLength ? base.length : targetLength;
      target.setRange(0, copyLen, base);
    }
    for (final entry in changedPages.entries) {
      final start = (entry.key - 1) * pageSize;
      target.setRange(start, start + pageSize, entry.value);
    }
    return target;
  }
}

/// Right-edge edits of one ordinary rowid table inside an existing image.
///
/// A null result means the caller must rebuild the image. The input bytes are
/// left unchanged. Overflow pages, reusing a freeblock for a later insert,
/// descending keys, and interior pages that cannot take one more child are
/// left to that rebuild. A deleted cell becomes a freeblock.
abstract final class RowidPagePatch {
  /// Physical catalog roots, including a multi-page/overflow sqlite_schema.
  /// Null preserves the caller's conservative full-rebuild fallback.
  static Map<String, int>? schemaRoots(Uint8List image) {
    try {
      final local = _localSchemaRoots(image);
      if (local != null) return local;
      final header = DatabaseHeader.decode(image);
      final size = header.pageSize;
      if (header.reservedBytes != 0 ||
          image.length != header.databaseSize * size) {
        return null;
      }
      final roots = <String, int>{};
      final physicalRoots = <int>{};
      final visited = <int>{};
      final stack = <(int, int)>[(1, 0)];
      BigInt? previousRowid;
      Uint8List? page(int number) {
        if (number < 1 ||
            number > header.databaseSize ||
            !visited.add(number)) {
          return null;
        }
        return Uint8List.sublistView(image, (number - 1) * size, number * size);
      }

      while (stack.isNotEmpty) {
        final (number, depth) = stack.removeLast();
        if (depth > 64) return null;
        final bytes = page(number);
        if (bytes == null) return null;
        final start = number == 1 ? 100 : 0;
        final kind = bytes[start];
        if (kind != 5 && kind != 13) return null;
        final data = ByteData.sublistView(bytes);
        final count = data.getUint16(start + 3);
        final pointers = start + (kind == 5 ? 12 : 8);
        final pointerEnd = pointers + count * 2;
        if (pointerEnd > size) return null;
        final children = <int>[];
        final ranges = <(int, int)>[];
        for (var i = 0; i < count; i++) {
          final offset = data.getUint16(pointers + i * 2);
          if (offset < pointerEnd || offset >= size) return null;
          final reader = SqliteByteReader(bytes, offset: offset, end: size);
          if (kind == 5) {
            if (offset + 4 >= size) return null;
            children.add(data.getUint32(offset));
            reader.offset += 4;
            reader.varint();
            ranges.add((offset, reader.offset));
            continue;
          }
          final payloadSize = reader.varint();
          final rowid = reader.varint().toSigned(64);
          if (previousRowid != null && rowid <= previousRowid) return null;
          previousRowid = rowid;
          if (payloadSize < BigInt.one ||
              payloadSize > BigInt.from(image.length)) {
            return null;
          }
          final length = payloadSize.toInt();
          final maximum = size - 35;
          final minimum = ((size - 12) * 32 ~/ 255) - 23;
          var local = length;
          if (length > maximum) {
            local = minimum + (length - minimum) % (size - 4);
            if (local > maximum) local = minimum;
          }
          final end = reader.offset + local;
          if (end + (local < length ? 4 : 0) > size) return null;
          final payload = Uint8List(length);
          payload.setRange(0, local, bytes, reader.offset);
          var used = local;
          var next = local < length ? data.getUint32(end) : 0;
          ranges.add((offset, end + (local < length ? 4 : 0)));
          while (used < length) {
            final overflow = page(next);
            if (overflow == null) return null;
            next = ByteData.sublistView(overflow).getUint32(0);
            final take = length - used < size - 4 ? length - used : size - 4;
            payload.setRange(used, used + take, overflow, 4);
            used += take;
          }
          if (next != 0) return null;
          final values =
              RecordCodec.decode(payload, encoding: header.textEncoding);
          if (values.length != 5 ||
              values[0] is! String ||
              values[1] is! String ||
              values[3] is! BigInt) {
            return null;
          }
          final root = values[3] as BigInt;
          if (root.isNegative || root > BigInt.from(header.databaseSize)) {
            return null;
          }
          if (root > BigInt.zero) {
            if (root < BigInt.two || !physicalRoots.add(root.toInt())) {
              return null;
            }
            if (values[0] != 'table' && values[0] != 'index') return null;
            final name = String.fromCharCodes((values[1] as String)
                .codeUnits
                .map((c) => c >= 65 && c <= 90 ? c + 32 : c));
            if (roots.containsKey(name)) return null;
            roots[name] = root.toInt();
          }
        }
        ranges.sort((a, b) => a.$1.compareTo(b.$1));
        for (var i = 1; i < ranges.length; i++) {
          if (ranges[i].$1 < ranges[i - 1].$2) return null;
        }
        if (kind == 5) {
          children.add(data.getUint32(start + 8));
          stack.addAll(children.reversed.map((child) => (child, depth + 1)));
        }
      }
      if (physicalRoots.any(visited.contains)) return null;
      return roots;
    } on FormatException {
      return null;
    } on RangeError {
      return null;
    }
  }

  static Map<String, int>? _localSchemaRoots(Uint8List image) {
    final header = DatabaseHeader.decode(image);
    if (image.length < header.pageSize || header.reservedBytes != 0) {
      return null;
    }
    final page = Uint8List.sublistView(image, 0, header.pageSize);
    if (page[100] != 13) return null;
    final cells = _cells(page, 1, header.pageSize);
    if (cells == null) return null;
    final roots = <String, int>{};
    for (final cell in cells) {
      final values = _values(page, cell, header);
      if (values == null || values.length < 4) return null;
      final type = values[0];
      final name = values[1];
      final root = values[3];
      if (type is! String || name is! String || root is! BigInt) return null;
      if (root < BigInt.zero || root > BigInt.from(0x7fffffff)) return null;
      roots[name.toLowerCase()] = root.toInt();
    }
    return roots;
  }

  /// Appends [rowId] when it is greater than every key already in the tree.
  static Uint8List? append(
      Uint8List image, int root, BigInt rowId, List<Object?> values) {
    final pages = _appendPages(image, root, rowId, values);
    return pages?.assemble();
  }

  /// Appends [rowId] and returns only the modified pages without copying [image].
  static RowidPageDelta? appendDelta(
      Uint8List image, int root, BigInt rowId, List<Object?> values) {
    final pages = _appendPages(image, root, rowId, values);
    return pages?.delta();
  }

  static _Pages? _appendPages(
      Uint8List image, int root, BigInt rowId, List<Object?> values) {
    if (root < 1 || rowId < -(BigInt.one << 63) || rowId >= BigInt.one << 63) {
      return null;
    }
    final pages = _Pages.tryOpen(image);
    if (pages == null) return null;
    final cell = pages.tableCell(rowId, values);
    if (cell == null) return null;
    if (_appendRow(pages, root, cell, rowId)) {
      pages.touch();
      return pages;
    }
    return null;
  }

  /// Appends [rowIds] in ascending order when each is past the tree's maximum.
  ///
  /// One page buffer serves the whole batch. A null result leaves [image]
  /// unchanged and means the caller rebuilds the table.
  static Uint8List? appendAll(Uint8List image, int root, List<BigInt> rowIds,
      List<List<Object?>> values) {
    if (root < 2 ||
        rowIds.isEmpty ||
        rowIds.length != values.length ||
        rowIds.length > 1000000) {
      return null;
    }
    for (var i = 1; i < rowIds.length; i++) {
      if (rowIds[i] <= rowIds[i - 1]) return null;
    }
    final pages = _Pages.tryOpen(image);
    if (pages == null) return null;
    for (var i = 0; i < rowIds.length; i++) {
      if (rowIds[i] < -(BigInt.one << 63) || rowIds[i] >= BigInt.one << 63) {
        return null;
      }
      final cell = pages.tableCell(rowIds[i], values[i]);
      if (cell == null || !_appendRow(pages, root, cell, rowIds[i])) {
        return null;
      }
    }
    pages.touch();
    return pages.assemble();
  }

  static bool _appendRow(_Pages pages, int root, Uint8List cell, BigInt rowId) {
    final path = <int>[];
    var page = root;
    while (true) {
      if (path.length > 64 || page < 1 || page > pages.pageCount) {
        return false;
      }
      path.add(page);
      final kind = pages.type(page);
      if (kind == 13) break;
      if (kind != 5) return false;
      final right = pages.rightChild(page);
      if (right == null) return false;
      page = right;
    }
    final count = pages.count(page);
    if (count == null) return false;
    if (count > 0) {
      final bounds = pages.cellBounds(page, count - 1);
      if (bounds == null) return false;
      final max = _rowid(pages.bytes(page), bounds.start, pages.pageSize);
      if (max == null || rowId <= max) return false;
    }
    if (pages.fits(page, cell.length)) {
      return pages.appendLeafCell(page, cell);
    }
    if (count < 1) return false;
    final fresh = pages.allocate();
    if (fresh == null || !pages.writeLeaf(fresh, [cell])) return false;
    final bounds = pages.cellBounds(page, count - 1);
    if (bounds == null) return false;
    final max = _rowid(pages.bytes(page), bounds.start, pages.pageSize);
    if (max == null) return false;
    return _bubbleRow(pages, path, page, max, fresh);
  }

  /// Installs a right-edge split. [left] stays as it is; [right] holds the
  /// greater keys. A full parent bubbles the same edge upward.
  static bool _bubbleRow(
      _Pages pages, List<int> path, int left, BigInt key, int right) {
    if (path.isEmpty || path.last != left) return false;
    if (path.length == 1) return _liftRowRoot(pages, left, key, right);
    final parent = path[path.length - 2];
    final separator = pages.interiorCell(left, key);
    if (separator == null) return false;
    if (pages.fits(parent, separator.length)) {
      final cells = pages.interiorCells(parent);
      if (cells == null) return false;
      cells.add(separator);
      return pages.writeInterior(parent, cells, right);
    }
    return _bubbleRow(
        pages, path.sublist(0, path.length - 1), parent, key, right);
  }

  static bool _liftRowRoot(_Pages pages, int root, BigInt key, int right) {
    final saved = Uint8List.fromList(pages.bytes(root));
    final moved = pages.allocate();
    if (moved == null) return false;
    pages.setPage(moved, saved);
    final separator = pages.interiorCell(moved, key);
    if (separator == null) return false;
    return pages.writeInterior(root, [separator], right);
  }

  /// Replaces the payload of [rowId]. The rowid itself stays in place.
  static Uint8List? replace(
      Uint8List image, int root, BigInt rowId, List<Object?> values) {
    final pages = _replacePages(image, root, rowId, values);
    return pages?.assemble();
  }

  /// Replaces the payload of [rowId] and returns only modified pages.
  static RowidPageDelta? replaceDelta(
      Uint8List image, int root, BigInt rowId, List<Object?> values) {
    final pages = _replacePages(image, root, rowId, values);
    return pages?.delta();
  }

  static _Pages? _replacePages(
      Uint8List image, int root, BigInt rowId, List<Object?> values) {
    if (root < 1) return null;
    final pages = _Pages.tryOpen(image);
    if (pages == null) return null;
    final found = pages.find(root, rowId);
    if (found == null) return null;
    final cell = pages.tableCell(rowId, values);
    if (cell == null) return null;
    final bounds = pages.cellBounds(found.leaf, found.index);
    if (bounds == null) return null;
    if (cell.length == bounds.length) {
      pages.cow(found.leaf).setRange(bounds.start, bounds.end, cell);
      pages.touch();
      return pages;
    }
    final cells = pages.leafCells(found.leaf);
    if (cells == null) return null;
    cells[found.index] = cell;
    if (!pages.writeLeaf(found.leaf, cells)) return null;
    pages.touch();
    return pages;
  }

  /// Removes [rowId], unlinking emptied non-root leaves onto the freelist.
  static Uint8List? delete(Uint8List image, int root, BigInt rowId) {
    final pages = _deletePages(image, root, rowId);
    return pages?.assemble();
  }

  /// Removes [rowId] and returns only the modified pages.
  static RowidPageDelta? deleteDelta(Uint8List image, int root, BigInt rowId) {
    final pages = _deletePages(image, root, rowId);
    return pages?.delta();
  }

  static _Pages? _deletePages(Uint8List image, int root, BigInt rowId) {
    if (root < 1) return null;
    final pages = _Pages.tryOpen(image);
    if (pages == null) return null;
    final found = pages.find(root, rowId);
    if (found == null) return null;
    final total = pages.count(found.leaf);
    if (total == null || found.index < 0 || found.index >= total) return null;
    if (total == 1 && found.leaf != root) {
      if (!pages.unlinkEmpty(root, found.leaf)) return null;
      pages.touch();
      return pages;
    }
    if (total == 1) {
      if (!pages.writeLeaf(found.leaf, const [])) return null;
    } else if (!pages.dropLeafCell(found.leaf, found.index)) {
      return null;
    }
    // In SQLite 3 table B-trees, an interior separator K only requires
    // left-subtree keys <= K < right-subtree keys, so removing a key from a
    // non-empty leaf preserves the separator invariant without rewriting
    // ancestor pages.
    pages.touch();
    return pages;
  }

  /// Adds [deltas] into decoded record fields when every leaf can be rewritten
  /// without splitting. Keys are indexes in the stored record.
  static Uint8List? addColumns(
      Uint8List image, int root, Map<int, BigInt> deltas) {
    if (root < 1 || deltas.isEmpty) return null;
    final inplace = _Pages.tryOpen(image);
    if (inplace != null && _addInPlace(inplace, root, deltas, <int>{})) {
      inplace.touch();
      return inplace.assemble();
    }
    final pages = _Pages.tryOpen(image);
    if (pages == null) return null;
    if (!_addLeaves(pages, root, deltas, <int>{})) return null;
    pages.touch();
    return pages.assemble();
  }

  /// Empties [root] and drops pages past it when no other catalog root uses them.
  static Uint8List? clearRoot(Uint8List image, int root) {
    final pages = _clearRootPages(image, root);
    return pages?.assemble();
  }

  /// Empties [root] and returns only the modified pages plus new page count.
  static RowidPageDelta? clearRootDelta(Uint8List image, int root) {
    final pages = _clearRootPages(image, root);
    return pages?.delta();
  }

  static _Pages? _clearRootPages(Uint8List image, int root) {
    if (root < 2) return null;
    // Truncation still requires a local single-leaf schema: otherwise schema
    // children/overflow pages beyond this root must not be discarded.
    final roots = _localSchemaRoots(image);
    final pages = _Pages.tryOpen(image);
    if (roots == null || pages == null || root > pages.pageCount) {
      return null;
    }
    for (final other in roots.values) {
      if (other > root) return null;
    }
    final leaf = Uint8List(pages.pageSize);
    leaf[0] = 13;
    ByteData.sublistView(leaf)
        .setUint16(5, pages.pageSize == 65536 ? 0 : pages.pageSize);
    pages.setPage(root, leaf);
    if (pages.pageCount > root) {
      pages.truncate(root);
    }
    final header = pages.cow(1);
    final data = ByteData.sublistView(header);
    data.setUint32(32, 0);
    data.setUint32(36, 0);
    pages.touch();
    return pages;
  }

  static bool _addInPlace(
      _Pages pages, int number, Map<int, BigInt> deltas, Set<int> seen) {
    if (!seen.add(number)) return false;
    final type = pages.type(number);
    if (type == 13) {
      final preview = pages.leafCells(number);
      if (preview == null) return false;
      final fits =
          preview.every((cell) => _bumpCell(Uint8List.fromList(cell), deltas));
      if (!fits) return _rewriteLeaf(pages, number, deltas);
      pages.cow(number);
      final cells = pages.leafCells(number);
      if (cells == null) return false;
      for (final cell in cells) {
        if (!_bumpCell(cell, deltas)) return false;
      }
      return true;
    }
    if (type != 5) return false;
    final children = pages.children(number);
    if (children == null) return false;
    for (final child in children) {
      if (!_addInPlace(pages, child, deltas, seen)) return false;
    }
    return true;
  }

  static bool _bumpCell(Uint8List cell, Map<int, BigInt> deltas) {
    try {
      final reader = SqliteByteReader(cell);
      final headerSize = reader.varint().toInt();
      if (headerSize < reader.offset || headerSize > cell.length) return false;
      final serials = <int>[];
      while (reader.offset < headerSize) {
        final serial = reader.varint();
        if (serial > BigInt.from(0x7fffffff)) return false;
        serials.add(serial.toInt());
      }
      if (reader.offset != headerSize) return false;
      var body = headerSize;
      for (var slot = 0; slot < serials.length; slot++) {
        final width = _serialWidth(serials[slot]);
        if (width < 0 || body + width > cell.length) return false;
        final delta = deltas[slot];
        if (delta != null &&
            delta != BigInt.zero &&
            !_storeInteger(cell, body, serials[slot], width, delta)) {
          return false;
        }
        body += width;
      }
      return body == cell.length;
    } on FormatException {
      return false;
    }
  }

  static int _serialWidth(int serial) {
    const fixed = [0, 1, 2, 3, 4, 6, 8, 8, 0, 0];
    if (serial < 0) return -1;
    if (serial < fixed.length) return fixed[serial];
    if (serial >= 12) return (serial - 12) ~/ 2;
    return -1;
  }

  static bool _storeInteger(
      Uint8List cell, int body, int serial, int width, BigInt delta) {
    if (serial < 1 || serial > 6) return false;
    var integer = BigInt.zero;
    for (var i = 0; i < width; i++) {
      integer = (integer << 8) | BigInt.from(cell[body + i]);
    }
    final next = integer.toSigned(width * 8) + delta;
    final bits = width * 8;
    final min = -(BigInt.one << (bits - 1));
    final max = (BigInt.one << (bits - 1)) - BigInt.one;
    if (next < min || next > max) return false;
    var unsigned = next.toUnsigned(bits);
    for (var i = width - 1; i >= 0; i--) {
      cell[body + i] = (unsigned & BigInt.from(255)).toInt();
      unsigned >>= 8;
    }
    return true;
  }

  static bool _rewriteLeaf(_Pages pages, int number, Map<int, BigInt> deltas) {
    final cells = pages.leafCells(number);
    if (cells == null) return false;
    for (var i = 0; i < cells.length; i++) {
      final rowid = _rowid(cells[i], 0, cells[i].length);
      final decoded = _payloadValues(cells[i], pages.encoding);
      if (rowid == null || decoded == null) return false;
      final values = List<Object?>.of(decoded);
      for (final entry in deltas.entries) {
        if (entry.key < 0 || entry.key >= values.length) return false;
        final value = values[entry.key];
        if (value == null) continue;
        if (value is! BigInt) return false;
        values[entry.key] = value + entry.value;
      }
      final cell = pages.tableCell(rowid, values);
      if (cell == null) return false;
      cells[i] = cell;
    }
    return pages.writeLeaf(number, cells);
  }

  static bool _addLeaves(
      _Pages pages, int number, Map<int, BigInt> deltas, Set<int> seen) {
    if (!seen.add(number)) return false;
    final type = pages.type(number);
    if (type == 13) return _rewriteLeaf(pages, number, deltas);
    if (type != 5) return false;
    final children = pages.children(number);
    if (children == null) return false;
    for (final child in children) {
      if (!_addLeaves(pages, child, deltas, seen)) return false;
    }
    return true;
  }

  /// Adds empty tables, empty indexes, or rootless schema rows.
  ///
  /// A null result leaves [image] unchanged. Populated trees, overflow schema
  /// records, auto-vacuum, and reserved bytes stay on the full rebuild path.
  static Uint8List? appendSchema(Uint8List image, List<SchemaAppend> objects) {
    if (objects.isEmpty) return image;
    final pages = _Pages.tryOpen(image);
    if (pages == null) return null;
    final maxId = pages.maximumRowid(1);
    if (maxId == null) return null;
    var next = maxId + BigInt.one;
    for (final object in objects) {
      var root = 0;
      if (object.allocatePage) {
        final number = pages.allocate();
        if (number == null ||
            !pages.writeEmpty(number, object.indexLeaf ? 10 : 13)) {
          return null;
        }
        root = number;
      }
      final cell = pages.tableCell(next, [
        object.type,
        object.name,
        object.table,
        BigInt.from(root),
        object.sql
      ]);
      final leaf = pages.rightmost(1);
      // Splitting the schema tree is a full rebuild. Appending is only safe
      // while the new row fits on the current rightmost leaf.
      if (cell == null ||
          leaf == null ||
          !pages.fits(leaf, cell.length) ||
          !_appendRow(pages, 1, cell, next)) {
        return null;
      }
      next += BigInt.one;
    }
    pages.touch();
    final header = pages.cow(1);
    final fields = ByteData.sublistView(header);
    fields.setUint32(40, fields.getUint32(40) + 1);
    return pages.assemble();
  }

  static List<SchemaRecord>? schemaRecords(Uint8List image) {
    final pages = _Pages.tryOpen(image);
    if (pages == null) return null;
    final records = <SchemaRecord>[];
    if (!pages.collectSchema(1, records)) return null;
    return records;
  }

  static List<(int, int)>? _cells(Uint8List page, int number, int pageSize) {
    final start = number == 1 ? 100 : 0;
    if (page[start] != 13 && page[start] != 5) return null;
    final data = ByteData.sublistView(page);
    final count = data.getUint16(start + 3);
    final header = page[start] == 13 ? 8 : 12;
    final offsets = <(int, int)>[];
    for (var i = 0; i < count; i++) {
      final offset = data.getUint16(start + header + i * 2);
      if (offset < start + header || offset >= pageSize) return null;
      offsets.add((offset, 0));
    }
    return offsets;
  }

  static List<Object?>? _values(
      Uint8List page, (int, int) cell, DatabaseHeader header) {
    final rowid = _rowid(page, cell.$1, header.pageSize);
    if (rowid == null) return null;
    return _payloadValues(
        Uint8List.sublistView(page, cell.$1), header.textEncoding);
  }

  static List<Object?>? _payloadValues(Uint8List cell, int encoding) {
    try {
      final reader = SqliteByteReader(cell);
      final size = reader.varint();
      reader.varint();
      if (size > BigInt.from(cell.length - reader.offset)) return null;
      final length = size.toInt();
      final payload =
          Uint8List.sublistView(cell, reader.offset, reader.offset + length);
      return RecordCodec.decode(payload, encoding: encoding);
    } on FormatException {
      return null;
    }
  }

  static BigInt? _rowid(Uint8List bytes, int offset, int end) {
    try {
      final reader = SqliteByteReader(bytes, offset: offset, end: end);
      reader.varint();
      return reader.varint().toSigned(64);
    } on FormatException {
      return null;
    }
  }
}

/// One sqlite_schema row to append. [allocatePage] creates an empty root.
final class SchemaAppend {
  SchemaAppend(this.type, this.name, this.table, this.sql,
      {required this.allocatePage, required this.indexLeaf});
  final String type;
  final String name;
  final String table;
  final String? sql;
  final bool allocatePage;
  final bool indexLeaf;
}

/// A sqlite_schema row already stored in an image.
final class SchemaRecord {
  SchemaRecord(this.type, this.name, this.table, this.root, this.sql);
  final String type;
  final String name;
  final String table;
  final int root;
  final String? sql;
}

final class _Found {
  _Found(this.leaf, this.index, this.separator);
  final int leaf;
  final int index;
  final BigInt? separator;
}

final class _Bounds {
  _Bounds(this.start, this.end);
  final int start;
  final int end;
  int get length => end - start;
}

final class _Pages {
  _Pages(this._base, this._pageCount, this.pageSize, this.encoding);
  final Uint8List _base;
  int _pageCount;
  final int pageSize;
  final int encoding;
  final Map<int, Uint8List> _dirty = {};

  int get pageCount => _pageCount;

  static _Pages? tryOpen(Uint8List image) {
    DatabaseHeader header;
    try {
      header = DatabaseHeader.decode(image);
    } on FormatException {
      return null;
    }
    if (header.reservedBytes != 0 ||
        header.largestRootPage != 0 ||
        header.pageSize == 0 ||
        image.length != header.databaseSize * header.pageSize) {
      return null;
    }
    return _Pages(
        image, header.databaseSize, header.pageSize, header.textEncoding);
  }

  Uint8List bytes(int number) {
    final dirty = _dirty[number];
    if (dirty != null) return dirty;
    final start = (number - 1) * pageSize;
    return Uint8List.sublistView(_base, start, start + pageSize);
  }

  Uint8List cow(int number) => _dirty.putIfAbsent(number, () {
        final start = (number - 1) * pageSize;
        final copy = Uint8List(pageSize);
        copy.setRange(0, pageSize, _base, start);
        return copy;
      });

  void setPage(int number, Uint8List page) {
    _dirty[number] = page;
  }

  void truncate(int newCount) {
    _pageCount = newCount;
    _dirty.removeWhere((number, _) => number > newCount);
  }

  int? allocate() {
    if (_pageCount >= 0x7fffffff) return null;
    _pageCount++;
    _dirty[_pageCount] = Uint8List(pageSize);
    return _pageCount;
  }

  bool writeEmpty(int number, int kind) {
    if (number <= 1 || (kind != 13 && kind != 10)) return false;
    final page = cow(number);
    page.fillRange(0, page.length, 0);
    page[0] = kind;
    ByteData.sublistView(page).setUint16(5, pageSize == 65536 ? 0 : pageSize);
    return true;
  }

  BigInt? maximumRowid(int root) {
    final leaf = rightmost(root);
    if (leaf == null) return null;
    final cells = count(leaf);
    if (cells == null) return null;
    if (cells == 0) return BigInt.zero;
    final bounds = cellBounds(leaf, cells - 1);
    if (bounds == null) return null;
    return RowidPagePatch._rowid(bytes(leaf), bounds.start, pageSize);
  }

  bool collectSchema(int number, List<SchemaRecord> records) {
    final kind = type(number);
    if (kind == 5) {
      final kids = children(number);
      if (kids == null) return false;
      for (final child in kids) {
        if (!collectSchema(child, records)) return false;
      }
      return true;
    }
    if (kind != 13) return false;
    final cells = count(number);
    if (cells == null) return false;
    final page = bytes(number);
    for (var i = 0; i < cells; i++) {
      final bounds = cellBounds(number, i);
      if (bounds == null) return false;
      final values = RowidPagePatch._payloadValues(
          Uint8List.sublistView(page, bounds.start, bounds.end), encoding);
      if (values == null || values.length < 5) return false;
      final typeName = values[0];
      final name = values[1];
      final table = values[2];
      final root = values[3];
      final sql = values[4];
      if (typeName is! String ||
          name is! String ||
          table is! String ||
          root is! BigInt ||
          (sql != null && sql is! String)) {
        return false;
      }
      records.add(
          SchemaRecord(typeName, name, table, root.toInt(), sql as String?));
    }
    return true;
  }

  int? type(int number) {
    if (number < 1 || number > _pageCount) return null;
    final start = number == 1 ? 100 : 0;
    return bytes(number)[start];
  }

  int? count(int number) {
    final kind = type(number);
    if (kind != 13 && kind != 5) return null;
    final start = number == 1 ? 100 : 0;
    return ByteData.sublistView(bytes(number)).getUint16(start + 3);
  }

  int? rightChild(int number) {
    if (type(number) != 5) return null;
    final start = number == 1 ? 100 : 0;
    final child = ByteData.sublistView(bytes(number)).getUint32(start + 8);
    if (child < 1 || child > _pageCount) return null;
    return child;
  }

  int? rightmost(int root) {
    var number = root;
    final seen = <int>{};
    while (true) {
      if (!seen.add(number)) return null;
      final kind = type(number);
      if (kind == 13) return number;
      if (kind != 5) return null;
      final start = number == 1 ? 100 : 0;
      final child = ByteData.sublistView(bytes(number)).getUint32(start + 8);
      if (child < 1 || child > _pageCount) return null;
      number = child;
    }
  }

  int? parentOfRightmost(int root, int leaf) {
    var number = root;
    int? parent;
    final seen = <int>{};
    while (number != leaf) {
      if (!seen.add(number)) return null;
      if (type(number) != 5) return null;
      parent = number;
      final start = number == 1 ? 100 : 0;
      number = ByteData.sublistView(bytes(number)).getUint32(start + 8);
      if (number < 1 || number > _pageCount) return null;
    }
    return parent;
  }

  bool fits(int number, int cellLength) {
    final kind = type(number);
    if (kind != 13 && kind != 5) return false;
    final start = number == 1 ? 100 : 0;
    final data = ByteData.sublistView(bytes(number));
    final cells = data.getUint16(start + 3);
    final header = kind == 13 ? 8 : 12;
    final raw = data.getUint16(start + 5);
    final content = raw == 0 ? 65536 : raw;
    if (content > pageSize) return false;
    final pointerEnd = start + header + 2 * cells;
    return content - pointerEnd >= cellLength + 2;
  }

  /// Appends [cell] to the end of leaf [number] in place without decoding or
  /// rewriting existing cells. Caller must verify key > max and [fits].
  bool appendLeafCell(int number, Uint8List cell) {
    if (cell.isEmpty || type(number) != 13) return false;
    final start = number == 1 ? 100 : 0;
    final page = cow(number);
    final data = ByteData.sublistView(page);
    final cells = data.getUint16(start + 3);
    final raw = data.getUint16(start + 5);
    final content = raw == 0 ? 65536 : raw;
    if (content > pageSize) return false;
    final pointerEnd = start + 8 + 2 * cells;
    final nextContent = content - cell.length;
    if (nextContent < pointerEnd + 2) return false;
    page.setRange(nextContent, content, cell);
    data.setUint16(pointerEnd, nextContent);
    data.setUint16(start + 3, cells + 1);
    data.setUint16(start + 5, nextContent == 65536 ? 0 : nextContent);
    return true;
  }

  _Bounds? cellBounds(int number, int index) {
    final kind = type(number);
    if (kind != 13) return null;
    final start = number == 1 ? 100 : 0;
    final page = bytes(number);
    final data = ByteData.sublistView(page);
    final cells = data.getUint16(start + 3);
    if (index < 0 || index >= cells) return null;
    final offset = data.getUint16(start + 8 + index * 2);
    final length = _cellLength(page, offset);
    if (length == null) return null;
    return _Bounds(offset, offset + length);
  }

  List<Uint8List>? leafCells(int number) {
    final total = count(number);
    if (total == null || type(number) != 13) return null;
    final page = bytes(number);
    final cells = <Uint8List>[];
    for (var i = 0; i < total; i++) {
      final bounds = cellBounds(number, i);
      if (bounds == null) return null;
      // Copy. A later rewrite of this page must not clear the bytes it reads.
      cells.add(Uint8List.fromList(page.sublist(bounds.start, bounds.end)));
    }
    return cells;
  }

  List<Uint8List>? interiorCells(int number) {
    if (type(number) != 5) return null;
    final start = number == 1 ? 100 : 0;
    final page = bytes(number);
    final data = ByteData.sublistView(page);
    final cells = data.getUint16(start + 3);
    final result = <Uint8List>[];
    for (var i = 0; i < cells; i++) {
      final offset = data.getUint16(start + 12 + i * 2);
      final length = _interiorLength(page, offset);
      if (length == null) return null;
      result.add(Uint8List.fromList(page.sublist(offset, offset + length)));
    }
    return result;
  }

  List<int>? children(int number) {
    if (type(number) != 5) return null;
    final start = number == 1 ? 100 : 0;
    final page = bytes(number);
    final data = ByteData.sublistView(page);
    final cells = data.getUint16(start + 3);
    final result = <int>[];
    for (var i = 0; i < cells; i++) {
      final offset = data.getUint16(start + 12 + i * 2);
      if (offset + 4 > pageSize) return null;
      result.add(data.getUint32(offset));
    }
    final right = data.getUint32(start + 8);
    if (right < 1 || right > _pageCount) return null;
    result.add(right);
    return result;
  }

  _Found? find(int root, BigInt key) {
    var number = root;
    BigInt? separator;
    final seen = <int>{};
    while (true) {
      if (!seen.add(number)) return null;
      final kind = type(number);
      if (kind == 13) {
        final start = number == 1 ? 100 : 0;
        final page = bytes(number);
        final data = ByteData.sublistView(page);
        final total = data.getUint16(start + 3);
        var lo = 0;
        var hi = total - 1;
        while (lo <= hi) {
          final mid = (lo + hi) >> 1;
          final offset = data.getUint16(start + 8 + mid * 2);
          final rowid = RowidPagePatch._rowid(page, offset, pageSize);
          if (rowid == null) return null;
          if (rowid == key) {
            if (_cellLength(page, offset) == null) return null;
            return _Found(number, mid, separator);
          }
          if (rowid < key) {
            lo = mid + 1;
          } else {
            hi = mid - 1;
          }
        }
        return null;
      }
      if (kind != 5) return null;
      final start = number == 1 ? 100 : 0;
      final page = bytes(number);
      final data = ByteData.sublistView(page);
      final cells = data.getUint16(start + 3);
      var lo = 0;
      var hi = cells;
      BigInt? matchSep;
      int? matchLeft;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        final offset = data.getUint16(start + 12 + mid * 2);
        if (offset + 4 > pageSize) return null;
        final rowid = _interiorKey(page, offset + 4);
        if (rowid == null) return null;
        if (key <= rowid) {
          matchSep = rowid;
          matchLeft = data.getUint32(offset);
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      final int child;
      if (lo < cells && matchLeft != null) {
        child = matchLeft;
        separator = matchSep;
      } else {
        child = data.getUint32(start + 8);
        separator = null;
      }
      if (child < 1 || child > _pageCount) return null;
      number = child;
    }
  }

  Uint8List? tableCell(BigInt rowId, List<Object?> values) {
    try {
      final payload = RecordEncoder.encode(values, encoding: encoding);
      if (payload.length > pageSize - 35) return null;
      final sizeVarint = RecordEncoder.varint(BigInt.from(payload.length));
      final keyVarint = RecordEncoder.varint(rowId.toUnsigned(64));
      final cell =
          Uint8List(sizeVarint.length + keyVarint.length + payload.length);
      var cursor = 0;
      cell.setRange(cursor, cursor + sizeVarint.length, sizeVarint);
      cursor += sizeVarint.length;
      cell.setRange(cursor, cursor + keyVarint.length, keyVarint);
      cursor += keyVarint.length;
      cell.setRange(cursor, cell.length, payload);
      return cell;
    } on Object {
      return null;
    }
  }

  Uint8List? interiorCell(int child, BigInt key) {
    try {
      final body = RecordEncoder.varint(key.toUnsigned(64));
      final cell = Uint8List(4 + body.length);
      ByteData.sublistView(cell).setUint32(0, child);
      cell.setRange(4, cell.length, body);
      return cell;
    } on Object {
      return null;
    }
  }

  /// Removes one leaf cell and leaves its bytes as a freeblock.
  ///
  /// Repacking would move every later cell and make a file commit rewrite the
  /// page. The pointer array stays in key order. A span smaller than 4 bytes
  /// is counted as fragmented free space.
  bool dropLeafCell(int number, int index) {
    final bounds = cellBounds(number, index);
    if (bounds == null || type(number) != 13) return false;
    final start = number == 1 ? 100 : 0;
    final page = cow(number);
    final data = ByteData.sublistView(page);
    final cells = data.getUint16(start + 3);
    if (index < 0 || index >= cells) return false;
    final array = start + 8;
    for (var i = index + 1; i < cells; i++) {
      data.setUint16(array + (i - 1) * 2, data.getUint16(array + i * 2));
    }
    data.setUint16(start + 3, cells - 1);
    return _releaseSpan(data, start, bounds.start, bounds.end, page.length);
  }

  bool _releaseSpan(ByteData data, int header, int from, int to, int usable) {
    var content = data.getUint16(header + 5);
    if (content == 0) content = 65536;
    if (from == content) {
      var end = to;
      final taken = _unlinkFreeblock(data, header, to);
      if (taken != null) end += taken;
      if (end > usable) return false;
      data.setUint16(header + 5, end == 65536 ? 0 : end);
      return true;
    }
    final size = to - from;
    if (size <= 0 || from < content || to > usable) return false;
    if (size < 4) {
      final fragments = data.getUint8(header + 7) + size;
      if (fragments > 60) return false;
      data.setUint8(header + 7, fragments);
      return true;
    }
    return _linkFreeblock(data, header, from, size, usable);
  }

  /// Removes the freeblock that starts at [offset] and returns its size.
  int? _unlinkFreeblock(ByteData data, int header, int offset) {
    var previous = header + 1;
    var block = data.getUint16(header + 1);
    while (block != 0) {
      final size = data.getUint16(block + 2);
      final next = data.getUint16(block);
      if (block == offset) {
        data.setUint16(previous, next);
        return size;
      }
      if (size < 4) return null;
      previous = block;
      block = next;
    }
    return null;
  }

  bool _linkFreeblock(
      ByteData data, int header, int from, int size, int usable) {
    var previous = header + 1;
    var block = data.getUint16(header + 1);
    while (block != 0 && block < from) {
      final blockSize = data.getUint16(block + 2);
      if (blockSize < 4 || block + blockSize > from) return false;
      if (from - (block + blockSize) < 4) {
        size = from + size - block;
        from = block;
        data.setUint16(previous, data.getUint16(block));
        block = data.getUint16(previous);
        break;
      }
      previous = block;
      block = data.getUint16(block);
    }
    var end = from + size;
    if (block != 0 && block < end + 4) {
      final nextSize = data.getUint16(block + 2);
      if (nextSize < 4 || block + nextSize > usable) return false;
      final merged = block + nextSize;
      if (merged > end) end = merged;
      size = end - from;
      data.setUint16(previous, data.getUint16(block));
      block = data.getUint16(previous);
    }
    if (from + size > usable || size < 4) return false;
    if (block != 0 && block < from + size + 4) return false;
    data.setUint16(from, block);
    data.setUint16(from + 2, size);
    data.setUint16(previous, from);
    return true;
  }

  bool writeLeaf(int number, List<Uint8List> cells) =>
      _write(number, cells, 13, null);

  bool writeInterior(int number, List<Uint8List> cells, int right) =>
      _write(number, cells, 5, right);

  bool _write(int number, List<Uint8List> cells, int kind, int? right) {
    final start = number == 1 ? 100 : 0;
    final header = kind == 13 ? 8 : 12;
    var total = header;
    for (final cell in cells) {
      total += cell.length + 2;
    }
    if (start + total > pageSize) return false;
    final page = cow(number);
    page.fillRange(start, pageSize, 0);
    final data = ByteData.sublistView(page);
    page[start] = kind;
    data.setUint16(start + 3, cells.length);
    if (right != null) data.setUint32(start + 8, right);
    var end = pageSize;
    for (var i = 0; i < cells.length; i++) {
      end -= cells[i].length;
      if (end < start + header + 2 * cells.length) return false;
      page.setRange(end, end + cells[i].length, cells[i]);
      data.setUint16(start + header + i * 2, end);
    }
    data.setUint16(start + 5, end == 65536 ? 0 : end);
    return true;
  }

  bool unlinkEmpty(int root, int leaf) {
    final edge = _findEdge(root, leaf, <int>{});
    if (edge == null) return false;
    final parent = edge.$1;
    final cells = interiorCells(parent);
    if (cells == null) return false;
    final start = parent == 1 ? 100 : 0;
    final right = ByteData.sublistView(bytes(parent)).getUint32(start + 8);
    if (edge.$3) {
      if (cells.isEmpty) {
        if (parent != root || parent == 1) return false;
        final empty = Uint8List(pageSize);
        empty[0] = 13;
        ByteData.sublistView(empty)
            .setUint16(5, pageSize == 65536 ? 0 : pageSize);
        setPage(parent, empty);
        return _freePage(leaf);
      }
      final last = cells.removeLast();
      if (last.length < 4) return false;
      final left = ByteData.sublistView(last).getUint32(0);
      if (!writeInterior(parent, cells, left)) return false;
    } else {
      if (edge.$2 < 0 || edge.$2 >= cells.length) return false;
      cells.removeAt(edge.$2);
      if (!writeInterior(parent, cells, right)) return false;
    }
    if (count(parent) == 0 && !_collapse(root, parent)) return false;
    return _freePage(leaf);
  }

  bool replaceSeparator(int root, BigInt oldKey, BigInt newKey) =>
      _replaceKey(root, oldKey, newKey, <int>{});

  bool _replaceKey(int number, BigInt oldKey, BigInt newKey, Set<int> seen) {
    if (!seen.add(number) || type(number) != 5) return false;
    final cells = interiorCells(number);
    final kids = children(number);
    if (cells == null || kids == null) return false;
    final start = number == 1 ? 100 : 0;
    final right = ByteData.sublistView(bytes(number)).getUint32(start + 8);
    for (var i = 0; i < cells.length; i++) {
      if (_cellKey(cells[i]) != oldKey) continue;
      final child = ByteData.sublistView(cells[i]).getUint32(0);
      final replacement = interiorCell(child, newKey);
      if (replacement == null) return false;
      cells[i] = replacement;
      return writeInterior(number, cells, right);
    }
    for (final child in kids) {
      if (type(child) == 5 && _replaceKey(child, oldKey, newKey, seen)) {
        return true;
      }
    }
    return false;
  }

  bool _collapse(int root, int parent) {
    final start = parent == 1 ? 100 : 0;
    final child = ByteData.sublistView(bytes(parent)).getUint32(start + 8);
    if (child < 1 || child > _pageCount || child == parent) return false;
    if (parent == root) {
      if (parent == 1) return false;
      setPage(parent, Uint8List.fromList(bytes(child)));
      return _freePage(child);
    }
    final edge = _findEdge(root, parent, <int>{});
    if (edge == null || !_retarget(edge, child)) return false;
    return _freePage(parent);
  }

  bool _retarget((int, int, bool) edge, int child) {
    final parent = edge.$1;
    final cells = interiorCells(parent);
    if (cells == null) return false;
    final start = parent == 1 ? 100 : 0;
    final right = ByteData.sublistView(bytes(parent)).getUint32(start + 8);
    if (edge.$3) return writeInterior(parent, cells, child);
    if (edge.$2 < 0 || edge.$2 >= cells.length) return false;
    final key = _cellKey(cells[edge.$2]);
    if (key == null) return false;
    final replacement = interiorCell(child, key);
    if (replacement == null) return false;
    cells[edge.$2] = replacement;
    return writeInterior(parent, cells, right);
  }

  bool _freePage(int number) {
    if (number < 2 || number > _pageCount) return false;
    final page = cow(number);
    page.fillRange(0, pageSize, 0);
    final trunk = ByteData.sublistView(page);
    final header = ByteData.sublistView(cow(1));
    trunk.setUint32(0, header.getUint32(32));
    trunk.setUint32(4, 0);
    header.setUint32(32, number);
    header.setUint32(36, header.getUint32(36) + 1);
    return true;
  }

  (int, int, bool)? _findEdge(int node, int target, Set<int> seen) {
    if (!seen.add(node) || type(node) != 5) return null;
    final start = node == 1 ? 100 : 0;
    final page = bytes(node);
    final data = ByteData.sublistView(page);
    final cells = data.getUint16(start + 3);
    for (var i = 0; i < cells; i++) {
      final offset = data.getUint16(start + 12 + i * 2);
      if (offset + 4 > pageSize) return null;
      if (data.getUint32(offset) == target) return (node, i, false);
    }
    final right = data.getUint32(start + 8);
    if (right == target) return (node, -1, true);
    for (var i = 0; i < cells; i++) {
      final offset = data.getUint16(start + 12 + i * 2);
      final found = _findEdge(data.getUint32(offset), target, seen);
      if (found != null) return found;
    }
    return _findEdge(right, target, seen);
  }

  BigInt? _cellKey(Uint8List cell) {
    if (cell.length < 5) return null;
    return _interiorKey(cell, 4);
  }

  void touch() {
    final page = cow(1);
    final data = ByteData.sublistView(page);
    final counter = data.getUint32(24) + 1;
    data.setUint32(24, counter);
    data.setUint32(92, counter);
    data.setUint32(28, _pageCount);
  }

  RowidPageDelta delta() => RowidPageDelta(
        {
          for (final entry in _dirty.entries)
            if (entry.key >= 1 && entry.key <= _pageCount)
              entry.key: entry.value
        },
        _pageCount,
      );

  Uint8List assemble() {
    final totalLength = _pageCount * pageSize;
    final image = Uint8List(totalLength);
    final copyLength = _base.length < totalLength ? _base.length : totalLength;
    image.setRange(0, copyLength, _base);
    for (final entry in _dirty.entries) {
      if (entry.key < 1 || entry.key > _pageCount) continue;
      final start = (entry.key - 1) * pageSize;
      image.setRange(start, start + pageSize, entry.value);
    }
    return image;
  }

  static int? _cellLength(Uint8List page, int offset) {
    try {
      final reader = SqliteByteReader(page, offset: offset);
      final size = reader.varint();
      reader.varint();
      if (size > BigInt.from(page.length - 35)) return null;
      final end = reader.offset + size.toInt();
      if (end > page.length) return null;
      return end - offset;
    } on FormatException {
      return null;
    }
  }

  static int? _interiorLength(Uint8List page, int offset) {
    try {
      final reader = SqliteByteReader(page, offset: offset + 4);
      reader.varint();
      return reader.offset - offset;
    } on FormatException {
      return null;
    }
  }

  static BigInt? _interiorKey(Uint8List page, int offset) {
    try {
      return SqliteByteReader(page, offset: offset).varint().toSigned(64);
    } on FormatException {
      return null;
    }
  }
}
