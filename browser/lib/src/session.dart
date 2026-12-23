import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqlite_plus/sqlite_plus.dart';
import 'package:sqlite_plus/sqlite_plus_io.dart';

import 'format.dart';
import 'index_stats.dart';

abstract interface class _SessionBackend {
  bool get isReadOnly;
  bool get isPaged;
  String? get filePath;
  Future<QueryResult> query(String sql, [List<Object?> parameters = const []]);
  Future<QueryResult> browse(String sql, [List<Object?> parameters = const []]);
  Future<MutationResult> execute(String sql,
      [List<Object?> parameters = const []]);
  Uint8List? tryExportImage();
  Future<void> close();
}

final class _MutableBackend implements _SessionBackend {
  _MutableBackend(this.database, {this.filePath});
  final MutableSqliteDatabase database;
  @override
  final String? filePath;
  @override
  bool get isReadOnly => false;
  @override
  bool get isPaged => false;
  @override
  Future<QueryResult> query(String sql,
          [List<Object?> parameters = const []]) =>
      database.query(sql, parameters);
  @override
  Future<QueryResult> browse(String sql,
          [List<Object?> parameters = const []]) =>
      database.browse(sql, parameters);
  @override
  Future<MutationResult> execute(String sql,
          [List<Object?> parameters = const []]) =>
      database.execute(sql, parameters);
  @override
  Uint8List? tryExportImage() => database.exportImage();
  @override
  Future<void> close() => database.close();
}

final class _ReadOnlyFileBackend implements _SessionBackend {
  _ReadOnlyFileBackend(this.database, this.filePath);
  final SqliteDatabase database;
  @override
  final String filePath;
  @override
  bool get isReadOnly => true;
  @override
  bool get isPaged => true;
  @override
  Future<QueryResult> query(String sql,
          [List<Object?> parameters = const []]) =>
      database.query(sql, parameters);
  @override
  Future<QueryResult> browse(String sql,
          [List<Object?> parameters = const []]) =>
      database.browse(sql, parameters);
  @override
  Future<MutationResult> execute(String sql,
          [List<Object?> parameters = const []]) =>
      Future.error(const SqlException(
          'Database is open in paged read-only mode (large file)'));
  @override
  Uint8List? tryExportImage() => null;
  @override
  Future<void> close() => database.close();
}

final class _PagedFileBackend implements _SessionBackend {
  _PagedFileBackend(this.database, this.filePath);
  final PagedSqliteDatabase database;
  @override
  final String filePath;
  @override
  bool get isReadOnly => false;
  @override
  bool get isPaged => true;
  @override
  Future<QueryResult> query(String sql,
          [List<Object?> parameters = const []]) =>
      database.query(sql, parameters);
  @override
  Future<QueryResult> browse(String sql,
          [List<Object?> parameters = const []]) =>
      database.browse(sql, parameters);
  @override
  Future<MutationResult> execute(String sql,
          [List<Object?> parameters = const []]) =>
      database.execute(sql, parameters);
  @override
  Uint8List? tryExportImage() => null;
  @override
  Future<void> close() => database.close();
}

/// One object from `sqlite_schema`.
class SchemaObject {
  const SchemaObject({
    required this.type,
    required this.name,
    required this.table,
    required this.sql,
    this.columns = const [],
    this.foreignKeys = const [],
    this.indexColumns = const [],
    this.unique = false,
    this.rootPage,
    this.entries,
    this.byteSize,
  });

  final String type;
  final String name;
  final String table;
  final String? sql;

  /// Columns for a table or view. Empty for an index or trigger.
  final List<ColumnInfo> columns;

  /// Foreign keys of a table.
  final List<ForeignKeyInfo> foreignKeys;

  /// Indexed columns when [type] is `index`.
  final List<String> indexColumns;

  /// True when an index was declared UNIQUE.
  final bool unique;

  /// `sqlite_schema.rootpage` for this object.
  final int? rootPage;

  /// Cells of an index, including keys promoted onto interior pages.
  final int? entries;

  /// Pages used by an index, in bytes. Null until the page walk succeeds.
  final int? byteSize;
}

/// A column from `PRAGMA table_info`.
class ColumnInfo {
  const ColumnInfo({
    required this.name,
    required this.type,
    required this.notNull,
    required this.primaryKey,
    this.keyPosition = 0,
    this.defaultValue,
  });

  final String name;
  final String type;
  final bool notNull;

  /// True when this column is any part of the primary key.
  final bool primaryKey;

  /// `PRAGMA table_info` key order, starting at 1. Zero when [primaryKey] is
  /// false, or when an older caller only set the flag.
  final int keyPosition;
  final String? defaultValue;
}

/// One column of a foreign key from `PRAGMA foreign_key_list`.
class ForeignKeyInfo {
  const ForeignKeyInfo({
    required this.from,
    required this.table,
    required this.to,
    required this.onUpdate,
    required this.onDelete,
    this.constraint = 0,
    this.position = 0,
  });

  final String from;
  final String table;
  final String? to;
  final String onUpdate;
  final String onDelete;

  /// `PRAGMA foreign_key_list` id. Columns that share it are one key.
  final int constraint;

  /// Position of this column inside [constraint], starting at 0.
  final int position;
}

/// One page of a table.
class TableSlice {
  const TableSlice({
    required this.columns,
    required this.rows,
    required this.hasRowid,
    required this.total,
    required this.offset,
    required this.limit,
    this.hasMore = false,
    this.hasPrevious = false,
  });

  final List<ColumnInfo> columns;
  final List<List<Object?>> rows;
  final bool hasRowid;

  /// `-1` while a full page is still waiting for [BrowserSession.countRows]
  /// or when browsing a large paged database without scanning `COUNT(*)`.
  final int total;

  /// 0-based row offset, or `-1` when anchored from the end via keyset paging.
  final int offset;
  final int limit;

  /// True when at least one row exists after this page.
  final bool hasMore;

  /// True when at least one row exists before this page.
  final bool hasPrevious;

  bool get totalKnown => total >= 0;

  static const empty = TableSlice(
    columns: [],
    rows: [],
    hasRowid: false,
    total: 0,
    offset: 0,
    limit: 50,
  );
}

/// Rows of one table whose column matches the given values.
class MatchedRows {
  const MatchedRows({
    required this.columns,
    required this.rows,
    required this.more,
  });

  final List<String> columns;
  final List<List<Object?>> rows;

  /// The value list or the page was longer than the returned rows.
  final bool more;

  static const empty = MatchedRows(columns: [], rows: [], more: false);
}

/// How many SQL result rows are shown at once.
const sqlPageSize = 50;

/// Rows from a read, or a change count from a write.
class StatementResult {
  const StatementResult.query(
    this.columns,
    this.rows, {
    this.offset = 0,
    this.limit = 0,
    this.more = false,
    this.cached,
  })  : changes = null,
        lastInsertRowid = null;

  const StatementResult.write(this.changes, this.lastInsertRowid)
      : columns = const [],
        rows = const [],
        offset = 0,
        limit = 0,
        more = false,
        cached = null;

  final List<String> columns;
  final List<List<Object?>> rows;
  final int? changes;
  final BigInt? lastInsertRowid;

  /// First visible row, counting from zero.
  final int offset;

  /// Page size. Zero when the result was not paged.
  final int limit;

  /// Another page follows this one.
  final bool more;

  /// Every row, when the statement already had its own limit.
  final List<List<Object?>>? cached;

  bool get isQuery => changes == null;

  /// Another window of a cached result.
  StatementResult window(int next) {
    final source = cached;
    if (source == null) {
      throw StateError('This result has no cached pages');
    }
    final size = limit <= 0 ? source.length : limit;
    final start = next < 0 ? 0 : next;
    if (start >= source.length) {
      return StatementResult.query(
        columns,
        const [],
        offset: start,
        limit: size,
        cached: source,
      );
    }
    final end = start + size > source.length ? source.length : start + size;
    return StatementResult.query(
      columns,
      source.sublist(start, end),
      offset: start,
      limit: size,
      more: end < source.length,
      cached: source,
    );
  }
}

/// An open sqlite_plus database: schema, pages, SQL, and cell edits.
///
/// Small images open in memory for editing. Large filesystem databases open
/// page-by-page through [openFile] with bounded LRU cache memory.
class BrowserSession extends ChangeNotifier {
  _SessionBackend? _backend;
  Future<void> _tail = Future<void>.value();

  /// File name or `Memory`.
  String label = 'Memory';

  /// Filesystem path when opened from disk, or null for memory images.
  String? filePath;

  /// File size in bytes when opened from disk, or null for memory images.
  int? fileSizeBytes;

  /// A write happened since the last open or save.
  bool dirty = false;

  /// True when the open database is in paged read-only mode.
  bool get isReadOnly => _backend?.isReadOnly ?? false;

  /// True when the open database streams pages directly from disk.
  bool get isPaged => _backend?.isPaged ?? false;

  /// Known `count(*)` values. A full page leaves this empty until [countRows].
  final Map<String, int> _rowCounts = {};

  /// Schema objects, excluding `sqlite_%` names.
  List<SchemaObject> objects = const [];

  /// True after [openEmpty], [openBytes], or [openFile], until [close].
  bool get isOpen => _backend != null;

  /// Default threshold (16 MiB) above which [openFile] streams pages directly
  /// from disk instead of loading the entire database image into RAM.
  static const defaultPagedThresholdBytes = 16 * 1024 * 1024;

  /// Opens an empty database.
  Future<void> openEmpty() {
    return _enqueue(() async {
      final next = await MutableSqliteDatabase.create();
      await _adopt(_MutableBackend(next), 'Memory');
    });
  }

  /// Replaces the image with [bytes].
  Future<void> openBytes(Uint8List bytes, {required String label}) {
    return _enqueue(() async {
      final next = await MutableSqliteDatabase.fromImage(bytes);
      await _adopt(_MutableBackend(next), label, sizeBytes: bytes.length);
    });
  }

  /// Opens a database directly from [path].
  ///
  /// Files larger than [pagedThresholdBytes] (or when [forcePaged] is true)
  /// stream pages directly from disk with a bounded LRU cache of
  /// [maxCachedPages] pages so multi-gigabyte databases open in milliseconds
  /// with constant RAM. When [pagedWritable] is true, attempts in-place
  /// transactional page writes via [openPagedDatabase] and falls back to
  /// [openReadOnlyFile] if the file uses WAL, auto-vacuum, or read-only
  /// permissions.
  Future<void> openFile(
    String path, {
    String? label,
    int pagedThresholdBytes = defaultPagedThresholdBytes,
    int maxCachedPages = 1024,
    bool forcePaged = false,
    bool pagedWritable = false,
  }) {
    return _enqueue(() async {
      final file = File(path);
      final length = file.lengthSync();
      final leaf = path.split(RegExp(r'[/\\]')).last;
      final name = (label != null && label.trim().isNotEmpty)
          ? label.trim()
          : (leaf.isEmpty ? path : leaf);
      if (forcePaged || length > pagedThresholdBytes) {
        if (pagedWritable) {
          try {
            final paged = await openPagedDatabase(
              path,
              create: false,
              maxCachedPages: maxCachedPages,
            );
            await _adopt(_PagedFileBackend(paged, path), name,
                sizeBytes: length);
            return;
          } on UnsupportedError {
            // Fall back to read-only paged mode for WAL / auto-vacuum files.
          } on FileSystemException {
            // Fall back to read-only paged mode for read-only permissions.
          }
        }
        final reader =
            await openReadOnlyFile(path, maxCachedPages: maxCachedPages);
        await _adopt(_ReadOnlyFileBackend(reader, path), name,
            sizeBytes: length);
      } else {
        final bytes = Uint8List.fromList(file.readAsBytesSync());
        final next = await MutableSqliteDatabase.fromImage(bytes);
        await _adopt(_MutableBackend(next, filePath: path), name,
            sizeBytes: length);
      }
    });
  }

  /// Bytes a file can store. Throws [StateError] when open in paged read-only mode.
  Uint8List exportBytes() {
    final backend = _backend;
    if (backend == null) throw StateError('No database is open');
    final bytes = backend.tryExportImage();
    if (bytes == null) {
      throw StateError('Large database is open in paged read-only mode');
    }
    return bytes;
  }

  /// Clears [dirty] after the bytes are stored.
  void markSaved(String label) {
    this.label = label;
    dirty = false;
    notifyListeners();
  }

  /// Runs one statement.
  ///
  /// A read without an outer `LIMIT` returns at most [sqlPageSize] rows from
  /// [offset]. The next page is the same statement with a later offset.
  Future<StatementResult> run(String sql, {int offset = 0}) {
    final text = sql.trim();
    if (text.isEmpty) {
      throw const SqlException('SQL is empty');
    }
    return _enqueue(() async {
      final database = _required();
      final result = await _run(database, text, offset: offset);
      if (!result.isQuery) {
        _changed();
        await _loadSchema(database);
      }
      notifyListeners();
      return result;
    });
  }

  /// Runs [statements] in one transaction and reloads the schema.
  ///
  /// A failure rolls the transaction back and leaves the open image as it was.
  Future<void> runAll(List<String> statements) {
    if (statements.isEmpty) {
      throw const SqlException('SQL is empty');
    }
    return _enqueue(() async {
      final database = _required();
      await database.execute('BEGIN');
      try {
        for (final statement in statements) {
          await database.execute(statement);
        }
        await database.execute('COMMIT');
      } catch (error) {
        try {
          await database.execute('ROLLBACK');
        } catch (_) {}
        rethrow;
      }
      _changed();
      await _loadSchema(database);
      notifyListeners();
    });
  }

  /// Creates two books so the grid has something to show.
  Future<void> insertSample() {
    return _enqueue(() async {
      final database = _required();
      await database.execute(
        'CREATE TABLE IF NOT EXISTS books ('
        'id INTEGER PRIMARY KEY, title TEXT NOT NULL, pages INTEGER)',
      );
      await database.execute(
        'INSERT INTO books(title, pages) VALUES (?, ?), (?, ?)',
        ['Kept Garden', 320, 'Other Atlas', 40],
      );
      _changed();
      await _loadSchema(database);
      notifyListeners();
    });
  }

  /// One page of [table]. The first value of each row is the rowid when present.
  ///
  /// Pass [afterRowid], [beforeRowid], or [fromEnd] for O(log N) keyset paging
  /// on unfiltered, default-order rowid tables (essential for multi-gigabyte
  /// tables). Otherwise [offset] uses `browse` bounded by `LIMIT/OFFSET`.
  Future<TableSlice> slice(
    String table, {
    int offset = 0,
    int limit = 50,
    String? orderBy,
    bool ascending = true,
    Map<String, String> contains = const {},
    BigInt? afterRowid,
    BigInt? beforeRowid,
    bool fromEnd = false,
  }) {
    return _enqueue(() async {
      final database = _required();
      final known = _knownColumns(table);
      final columns =
          known.isNotEmpty ? known : await _columns(database, table);
      final quoted = quoteIdent(table);
      final window = limit + 1;
      final query = _rowQuery(
        contains: contains,
        orderBy: orderBy,
        ascending: ascending,
      );
      final key = _countKey(table, query);
      final plainOrder = query.where.isEmpty && query.order.isEmpty;
      QueryResult page;
      var hasRowid = true;
      var reversed = false;

      if (fromEnd && plainOrder) {
        try {
          page = await database.browse(
            'SELECT rowid AS _browser_rowid, * FROM $quoted '
            'ORDER BY rowid DESC LIMIT ?',
            [window],
          );
          reversed = true;
        } on SqlException {
          hasRowid = false;
          page = await database.browse(
            'SELECT * FROM $quoted LIMIT ? OFFSET ?',
            [window, offset < 0 ? 0 : offset],
          );
        }
      } else if (beforeRowid != null && plainOrder) {
        try {
          page = await database.browse(
            'SELECT rowid AS _browser_rowid, * FROM $quoted '
            'WHERE rowid < ? ORDER BY rowid DESC LIMIT ?',
            [beforeRowid, window],
          );
          reversed = true;
        } on SqlException {
          hasRowid = false;
          page = await database.browse(
            'SELECT * FROM $quoted LIMIT ? OFFSET ?',
            [window, offset < 0 ? 0 : offset],
          );
        }
      } else if (afterRowid != null && plainOrder) {
        try {
          page = await database.browse(
            'SELECT rowid AS _browser_rowid, * FROM $quoted '
            'WHERE rowid > ? ORDER BY rowid LIMIT ?',
            [afterRowid, window],
          );
        } on SqlException {
          hasRowid = false;
          page = await database.browse(
            'SELECT * FROM $quoted LIMIT ? OFFSET ?',
            [window, offset < 0 ? 0 : offset],
          );
        }
      } else {
        final safeOffset = offset < 0 ? 0 : offset;
        try {
          page = await database.browse(
            'SELECT rowid AS _browser_rowid, * FROM $quoted'
            '${query.where}${query.order} LIMIT ? OFFSET ?',
            [...query.args, window, safeOffset],
          );
        } on SqlException {
          hasRowid = false;
          page = await database.browse(
            'SELECT * FROM $quoted${query.where}${query.order} LIMIT ? OFFSET ?',
            [...query.args, window, safeOffset],
          );
        }
      }

      if (reversed) {
        final hasPrev = page.rows.length > limit;
        var rows = (hasPrev ? page.rows.sublist(0, limit) : page.rows)
            .reversed
            .toList();
        var effectiveOffset = hasPrev ? (fromEnd ? -1 : offset) : 0;
        var hasNext = !fromEnd;
        // If stepping backwards reached the start with fewer than a full page,
        // reload the first full page cleanly from offset 0.
        if (!fromEnd && !hasPrev && rows.length < limit) {
          final first = await database.browse(
            'SELECT rowid AS _browser_rowid, * FROM $quoted '
            'ORDER BY rowid LIMIT ?',
            [window],
          );
          hasNext = first.rows.length > limit;
          rows = hasNext ? first.rows.sublist(0, limit) : first.rows;
          effectiveOffset = 0;
        }
        var total = _rowCounts[key];
        if (!hasPrev && !hasNext) {
          total = rows.length;
          _rowCounts[key] = total;
        }
        return TableSlice(
          columns: columns,
          rows: rows,
          hasRowid: hasRowid,
          total: total ?? -1,
          offset: effectiveOffset,
          limit: limit,
          hasMore: hasNext,
          hasPrevious: hasPrev,
        );
      }

      final more = page.rows.length > limit;
      final rows = more ? page.rows.sublist(0, limit) : page.rows;
      var total = _rowCounts[key];
      if (!more && afterRowid == null && offset >= 0) {
        total = offset + rows.length;
        _rowCounts[key] = total;
      }
      return TableSlice(
        columns: columns,
        rows: rows,
        hasRowid: hasRowid,
        total: total ?? -1,
        offset: offset,
        limit: limit,
        hasMore: more,
        hasPrevious: afterRowid != null || offset > 0,
      );
    });
  }

  /// Exact row count for [table]. Later pages reuse it until a write.
  ///
  /// [contains] limits the count to rows whose column text includes the value.
  Future<int> countRows(
    String table, {
    Map<String, String> contains = const {},
  }) {
    return _enqueue(() async {
      final query = _rowQuery(contains: contains);
      final key = _countKey(table, query);
      final known = _rowCounts[key];
      if (known != null) return known;
      final database = _required();
      final counted = await database.query(
        'SELECT count(*) FROM ${quoteIdent(table)}${query.where}',
        query.args,
      );
      final total = _asInt(counted.rows.single.single);
      _rowCounts[key] = total;
      return total;
    });
  }

  /// Parent rows whose [column] is one of [values].
  ///
  /// Null values are skipped, because `NULL` does not match `NULL`. At most
  /// [limit] values are sent, and the read stops after [limit] rows.
  Future<MatchedRows> rowsMatching({
    required String table,
    required String column,
    required List<Object?> values,
    int limit = 50,
  }) {
    return _enqueue(() async {
      final database = _required();
      final known = _knownColumns(table);
      final described =
          known.isNotEmpty ? known : await _columns(database, table);
      final names = [for (final item in described) item.name];
      final usable = [
        for (final value in values)
          if (value != null) value,
      ];
      if (usable.isEmpty) {
        return MatchedRows(columns: names, rows: const [], more: false);
      }
      final moreValues = usable.length > limit;
      final capped = moreValues ? usable.sublist(0, limit) : usable;
      final marks = List.filled(capped.length, '?').join(', ');
      final page = await database.browse(
        'SELECT * FROM ${quoteIdent(table)} '
        'WHERE ${quoteIdent(column)} IN ($marks) '
        'ORDER BY ${quoteIdent(column)} LIMIT ?',
        [...capped, limit + 1],
      );
      final more = moreValues || page.rows.length > limit;
      final rows = more && page.rows.length > limit
          ? page.rows.sublist(0, limit)
          : page.rows;
      return MatchedRows(
        columns: page.columns.isEmpty ? names : page.columns,
        rows: rows,
        more: more,
      );
    });
  }

  /// Writes one cell located by rowid.
  Future<void> updateCell(
    String table,
    BigInt rowid,
    String column,
    Object? value,
  ) {
    return _enqueue(() async {
      final database = _required();
      await database.execute(
        'UPDATE ${quoteIdent(table)} SET ${quoteIdent(column)} = ? '
        'WHERE rowid = ?',
        [value, rowid],
      );
      _changed();
      notifyListeners();
    });
  }

  /// Deletes the row with this rowid.
  Future<void> deleteRow(String table, BigInt rowid) {
    return _enqueue(() async {
      final database = _required();
      await database.execute(
        'DELETE FROM ${quoteIdent(table)} WHERE rowid = ?',
        [rowid],
      );
      _changed();
      notifyListeners();
    });
  }

  /// Inserts one default row.
  Future<void> insertDefault(String table) {
    return _enqueue(() async {
      final database = _required();
      await database.execute('INSERT INTO ${quoteIdent(table)} DEFAULT VALUES');
      _changed();
      notifyListeners();
    });
  }

  /// Releases the database handle and returns to an empty session.
  Future<void> close() {
    return _enqueue(() async {
      final previous = _backend;
      _backend = null;
      label = 'Memory';
      filePath = null;
      fileSizeBytes = null;
      dirty = false;
      objects = const [];
      _rowCounts.clear();
      await previous?.close();
      notifyListeners();
    });
  }

  Future<void> _adopt(_SessionBackend next, String nextLabel,
      {int? sizeBytes}) async {
    final previous = _backend;
    _backend = next;
    label = nextLabel;
    filePath = next.filePath;
    fileSizeBytes = sizeBytes;
    dirty = false;
    _rowCounts.clear();
    await _loadSchema(next);
    await previous?.close();
    notifyListeners();
  }

  Future<StatementResult> _run(
    _SessionBackend database,
    String text, {
    int offset = 0,
  }) async {
    final words = sqlWords(text);
    final read = statementReads(text);
    if (read && words.isNotEmpty && words.first == 'pragma') {
      try {
        return _sliceCached(await _query(database, text), offset);
      } on SqlException {
        return _write(database, text);
      }
    }
    if (read && _pageable(words) && !outerSqlLimit(text)) {
      return _limitedPage(database, text, offset);
    }
    if (read) return _sliceCached(await _query(database, text), offset);
    return _write(database, text);
  }

  bool _pageable(List<String> words) {
    if (words.isEmpty) return false;
    final first = words.first;
    return first == 'select' || first == 'values' || first == 'with';
  }

  Future<StatementResult> _limitedPage(
    _SessionBackend database,
    String text,
    int offset,
  ) async {
    final body = _stripSemicolon(text);
    final window = '$body LIMIT ${sqlPageSize + 1} OFFSET $offset';
    try {
      final result = await database.browse(window);
      final more = result.rows.length > sqlPageSize;
      final rows = more ? result.rows.sublist(0, sqlPageSize) : result.rows;
      return StatementResult.query(
        result.columns,
        rows,
        offset: offset,
        limit: sqlPageSize,
        more: more,
      );
    } on SqlException {
      return _sliceCached(await _query(database, text), offset);
    }
  }

  StatementResult _sliceCached(StatementResult full, int offset) {
    return StatementResult.query(
      full.columns,
      full.rows,
      limit: sqlPageSize,
      more: full.rows.length > sqlPageSize,
      cached: full.rows,
    ).window(offset);
  }

  String _stripSemicolon(String sql) {
    var text = sql.trim();
    while (text.endsWith(';')) {
      text = text.substring(0, text.length - 1).trimRight();
    }
    return text;
  }

  Future<StatementResult> _query(_SessionBackend database, String text) async {
    final result = await database.query(text);
    return StatementResult.query(result.columns, result.rows);
  }

  Future<StatementResult> _write(_SessionBackend database, String text) async {
    final result = await database.execute(text);
    return StatementResult.write(result.changes, result.lastInsertRowid);
  }

  Future<void> _loadSchema(_SessionBackend database) async {
    final result = await database.query(
      'SELECT type, name, tbl_name, rootpage, sql FROM sqlite_schema '
      "WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name",
    );
    final listed = [
      for (final row in result.rows)
        SchemaObject(
          type: row[0]! as String,
          name: row[1]! as String,
          table: (row[2] as String?) ?? row[1]! as String,
          rootPage: _root(row[3]),
          sql: row[4] as String?,
        ),
    ];
    final indexMeta = <String, ({bool unique, List<String> columns})>{};
    final filled = <SchemaObject>[];
    for (final object in listed) {
      if (object.type == 'table') {
        final columns = await _columns(database, object.name);
        final foreignKeys = await _foreignKeys(database, object.name);
        await _readIndexes(database, object.name, indexMeta);
        filled.add(SchemaObject(
          type: object.type,
          name: object.name,
          table: object.table,
          sql: object.sql,
          rootPage: object.rootPage,
          columns: columns,
          foreignKeys: foreignKeys,
        ));
        continue;
      }
      if (object.type == 'view') {
        filled.add(SchemaObject(
          type: object.type,
          name: object.name,
          table: object.table,
          sql: object.sql,
          rootPage: object.rootPage,
          columns: await _columns(database, object.name),
        ));
        continue;
      }
      filled.add(object);
    }
    Uint8List? image;
    if (!database.isReadOnly &&
        filled.any((object) => object.type == 'index')) {
      try {
        image = database.tryExportImage();
      } on Object {
        image = null;
      }
    }
    objects = [
      for (final object in filled)
        if (object.type == 'index')
          _indexObject(object, indexMeta[object.name], image)
        else
          object,
    ];
  }

  SchemaObject _indexObject(
    SchemaObject object,
    ({bool unique, List<String> columns})? meta,
    Uint8List? image,
  ) {
    IndexMeasure? measured;
    final root = object.rootPage;
    if (image != null && root != null && root > 0) {
      try {
        measured = measureIndex(image, root);
      } on FormatException {
        measured = null;
      }
    }
    return SchemaObject(
      type: object.type,
      name: object.name,
      table: object.table,
      sql: object.sql,
      rootPage: object.rootPage,
      indexColumns: meta?.columns ?? const [],
      unique: meta?.unique ?? false,
      entries: measured?.entries,
      byteSize: measured?.bytes,
    );
  }

  List<ColumnInfo> _knownColumns(String table) {
    for (final object in objects) {
      if (object.name == table &&
          (object.type == 'table' || object.type == 'view') &&
          object.columns.isNotEmpty) {
        return object.columns;
      }
    }
    return const [];
  }

  void _changed() {
    dirty = true;
    _rowCounts.clear();
  }

  Future<List<ColumnInfo>> _columns(
      _SessionBackend database, String table) async {
    final QueryResult result;
    try {
      result = await database.query(
        'PRAGMA table_info(${pragmaIdent(table)})',
      );
    } on SqlException {
      return const [];
    }
    return [
      for (final row in result.rows)
        ColumnInfo(
          name: row[1]! as String,
          type: (row[2] as String?) ?? '',
          notNull: _flag(row[3]),
          primaryKey: _integer(row[5]) > 0,
          keyPosition: _integer(row[5]),
          defaultValue: row[4]?.toString(),
        ),
    ];
  }

  Future<List<ForeignKeyInfo>> _foreignKeys(
      _SessionBackend database, String table) async {
    try {
      final result = await database.query(
        'PRAGMA foreign_key_list(${pragmaIdent(table)})',
      );
      return [
        for (final row in result.rows)
          ForeignKeyInfo(
            from: row[3]! as String,
            table: row[2]! as String,
            to: row[4] as String?,
            onUpdate: (row[5] as String?) ?? '',
            onDelete: (row[6] as String?) ?? '',
            constraint: _integer(row[0]),
            position: _integer(row[1]),
          ),
      ];
    } on SqlException {
      return const [];
    }
  }

  Future<void> _readIndexes(
    _SessionBackend database,
    String table,
    Map<String, ({bool unique, List<String> columns})> into,
  ) async {
    QueryResult list;
    try {
      list = await database.query(
        'PRAGMA index_list(${pragmaIdent(table)})',
      );
    } on SqlException {
      return;
    }
    for (final row in list.rows) {
      final name = row[1];
      if (name is! String || name.startsWith('sqlite_')) continue;
      QueryResult info;
      try {
        info = await database.query(
          'PRAGMA index_info(${pragmaIdent(name)})',
        );
      } on SqlException {
        continue;
      }
      into[name] = (
        unique: _flag(row[2]),
        columns: [
          for (final column in info.rows)
            if (column[2] is String) column[2]! as String,
        ],
      );
    }
  }

  _SessionBackend _required() {
    final database = _backend;
    if (database == null) throw StateError('No database is open');
    return database;
  }

  Future<T> _enqueue<T>(Future<T> Function() body) {
    final run = _tail.then((_) => body());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }
}

class _RowQuery {
  const _RowQuery(this.where, this.order, this.args);

  final String where;
  final String order;
  final List<Object?> args;
}

_RowQuery _rowQuery({
  Map<String, String> contains = const {},
  String? orderBy,
  bool ascending = true,
}) {
  final args = <Object?>[];
  final clauses = <String>[];
  final names = contains.keys.toList()..sort();
  for (final name in names) {
    final text = contains[name]?.trim() ?? '';
    if (text.isEmpty) continue;
    clauses.add('instr(lower(CAST(${quoteIdent(name)} AS TEXT)), ?) > 0');
    args.add(text.toLowerCase());
  }
  final where = clauses.isEmpty ? '' : ' WHERE ${clauses.join(' AND ')}';
  final column = orderBy?.trim() ?? '';
  final order = column.isEmpty
      ? ''
      : ' ORDER BY ${quoteIdent(column)} COLLATE NOCASE '
          '${ascending ? 'ASC' : 'DESC'}';
  return _RowQuery(where, order, args);
}

String _countKey(String table, _RowQuery query) {
  return '$table\u0000${query.where}\u0000${query.args.join('\u0001')}';
}

bool _flag(Object? value) => value == BigInt.one || value == 1 || value == true;

int _integer(Object? value) {
  if (value is BigInt) return value.toInt();
  if (value is int) return value;
  return 0;
}

int? _root(Object? value) {
  if (value is BigInt) return value.toInt();
  if (value is int) return value;
  return null;
}

int _asInt(Object? value) {
  if (value is BigInt) return value.toInt();
  if (value is int) return value;
  throw FormatException('Expected an integer count, got $value');
}
