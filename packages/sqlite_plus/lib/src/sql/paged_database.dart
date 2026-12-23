import 'dart:async';

import '../btree/btree_reader.dart';
import '../btree/paged_btree_writer.dart';
import '../pager/page_pager.dart';
import '../pager/read_only_pager.dart';
import 'catalog.dart';
import 'database.dart';
import 'function_registry.dart';
import 'index_definition.dart';
import 'mutable_database.dart';
import 'parser.dart';
import 'tokenizer.dart';
import 'values.dart';

/// Page-level read/write SQLite database engine operating directly over
/// [MutablePagePager] and [PagedBtreeWriter].
///
/// Unlike [MutableSqliteDatabase], which holds a full database image in RAM,
/// [PagedSqliteDatabase] keeps only a bounded LRU clean cache plus dirty pages
/// of the current transaction, enabling reads, writes, transactions,
/// savepoints, and official rollback-journal crash recovery on multi-gigabyte
/// SQLite files in constant memory.
final class PagedSqliteDatabase {
  PagedSqliteDatabase._(this._pager, this._writer, this._functions);

  final MutablePagePager _pager;
  final PagedBtreeWriter _writer;
  final SqlFunctionRegistry _functions;

  bool _explicitTransaction = false;
  bool _closed = false;
  int _lastChanges = 0;
  BigInt? _lastInsertRowid;
  SqliteDatabase? _cachedReader;
  Future<void> _tail = Future<void>.value();

  /// Scalar, aggregate, and collation callbacks for this connection.
  SqlFunctionRegistry get functions => _functions;

  /// Underlying page-level transactional pager.
  MutablePagePager get pager => _pager;

  bool get inTransaction => _explicitTransaction || _pager.inTransaction;
  bool get isClosed => _closed;
  int get pageCount => _pager.pageCount;
  int get pagesRead => _pager.pagesRead;
  int get diskPagesRead => _pager.diskPagesRead;
  int get diskPagesWritten => _pager.diskPagesWritten;
  int get cacheHits => _pager.cacheHits;
  int get cacheMisses => _pager.cacheMisses;
  int get cachedPageCount => _pager.cachedPageCount;
  int get dirtyPageCount => _pager.dirtyPageCount;

  /// Opens a [PagedSqliteDatabase] over an existing [MutablePagePager].
  static Future<PagedSqliteDatabase> open(MutablePagePager pager,
      {SqlFunctionRegistry? functions}) async {
    final db = PagedSqliteDatabase._(
      pager,
      PagedBtreeWriter(pager),
      functions ?? SqlFunctionRegistry(),
    );
    await db._reader();
    return db;
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _tail.then((_) async {
      if (_closed) throw StateError('PagedSqliteDatabase is closed');
      return action();
    });
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  Future<SqliteDatabase> _reader() async {
    final existing = _cachedReader;
    if (existing != null) return existing;
    final opened = await SqliteDatabase.openReadOnly(
      _pager.asStorageView(),
      functions: _functions,
      maxCachedPages: 0,
    );
    _cachedReader = opened;
    return opened;
  }

  Future<void> _invalidateReader() async {
    final existing = _cachedReader;
    _cachedReader = null;
    if (existing != null) {
      await existing.close();
    }
  }

  /// Executes a read-only SQL query against the live paged state.
  Future<QueryResult> query(String sql,
          [List<Object?> parameters = const []]) =>
      _serialize(() async {
        final reader = await _reader();
        return reader.query(sql, parameters);
      });

  /// Executes a bounded single-table browse window directly on disk pages.
  Future<QueryResult> browse(String sql,
          [List<Object?> parameters = const []]) =>
      _serialize(() async {
        final reader = await _reader();
        return reader.browse(sql, parameters);
      });

  /// Streams rows from a query without materializing the full result set.
  Stream<List<Object?>> queryCursor(String sql,
      [List<Object?> parameters = const []]) async* {
    if (_closed) throw StateError('PagedSqliteDatabase is closed');
    final reader = await _reader();
    yield* reader.queryCursor(sql, parameters);
  }

  /// Plans a read-only SELECT statement against the live paged catalog.
  Future<QueryPlan> explain(String sql,
          [List<Object?> parameters = const []]) =>
      _serialize(() async {
        final reader = await _reader();
        return reader.explain(sql, parameters);
      });

  /// Profiles a read-only SELECT statement with diagnostic counters.
  Future<SqlQueryDiagnostics> diagnoseQuery(
    String sql, {
    List<Object?> parameters = const [],
    SqlDiagnosticOptions options = const SqlDiagnosticOptions(),
  }) =>
      _serialize(() async {
        final reader = await _reader();
        return reader.diagnoseQuery(sql,
            parameters: parameters, options: options);
      });

  /// Executes a DML, DDL, or transaction-control statement page-by-page.
  Future<MutationResult> execute(String sql,
          [List<Object?> parameters = const []]) =>
      _serialize(() => _execute(sql, parameters));

  Future<MutationResult> _execute(String sql, List<Object?> parameters) async {
    final tokens = SqlTokenizer.tokenize(sql);
    final words = [
      for (final t in tokens)
        if (t.kind != SqlTokenKind.end &&
            !(t.kind == SqlTokenKind.symbol && t.text == ';'))
          t
    ];
    if (words.isEmpty) {
      return MutationResult(_lastChanges, _lastInsertRowid);
    }
    final first = words.first.text.toUpperCase();

    if (first == 'BEGIN') {
      if (_explicitTransaction) {
        throw const SqlException(
            'cannot start a transaction within a transaction');
      }
      if (!_pager.inTransaction) _pager.beginTransaction();
      _explicitTransaction = true;
      return const MutationResult(0, null);
    }
    if (first == 'COMMIT' || first == 'END') {
      if (!_explicitTransaction) {
        throw const SqlException('cannot commit - no transaction is active');
      }
      await _pager.commit();
      _explicitTransaction = false;
      await _invalidateReader();
      return const MutationResult(0, null);
    }
    if (first == 'ROLLBACK') {
      if (words.length >= 2 &&
          (words[1].text.toUpperCase() == 'TO' ||
              (words.length >= 3 &&
                  words[1].text.toUpperCase() == 'TRANSACTION' &&
                  words[2].text.toUpperCase() == 'TO'))) {
        final toIdx = words[1].text.toUpperCase() == 'TO' ? 1 : 2;
        var nameIdx = toIdx + 1;
        if (nameIdx < words.length &&
            words[nameIdx].text.toUpperCase() == 'SAVEPOINT') {
          nameIdx++;
        }
        if (nameIdx >= words.length) {
          throw const SqlException('Expected savepoint name');
        }
        _pager.rollbackToSavepoint(words[nameIdx].text);
        await _invalidateReader();
        return const MutationResult(0, null);
      }
      if (!_explicitTransaction && !_pager.inTransaction) {
        throw const SqlException('cannot rollback - no transaction is active');
      }
      _pager.rollback();
      _explicitTransaction = false;
      await _invalidateReader();
      return const MutationResult(0, null);
    }
    if (first == 'SAVEPOINT') {
      if (words.length < 2) throw const SqlException('Expected savepoint name');
      if (!_pager.inTransaction) _pager.beginTransaction();
      _pager.savepoint(words[1].text);
      return const MutationResult(0, null);
    }
    if (first == 'RELEASE') {
      var idx = 1;
      if (idx < words.length && words[idx].text.toUpperCase() == 'SAVEPOINT') {
        idx++;
      }
      if (idx >= words.length) {
        throw const SqlException('Expected savepoint name');
      }
      _pager.releaseSavepoint(words[idx].text);
      if (!_explicitTransaction && _pager.inTransaction) {
        await _pager.commit();
        await _invalidateReader();
      }
      return const MutationResult(0, null);
    }

    // Wrap single autocommit statements in a transaction automatically.
    final autocommit = !_explicitTransaction && !_pager.inTransaction;
    if (autocommit) {
      _pager.beginTransaction();
    } else {
      _pager.savepoint('__paged_stmt');
    }
    try {
      final MutationResult result;
      if (first == 'INSERT' || first == 'REPLACE') {
        result = await _executeInsert(sql, parameters);
      } else if (first == 'UPDATE') {
        result = await _executeUpdate(sql, parameters);
      } else if (first == 'DELETE') {
        result = await _executeDelete(sql, parameters);
      } else if (first == 'CREATE') {
        result = await _executeCreate(sql, words);
      } else if (first == 'DROP') {
        result = await _executeDrop(words);
      } else {
        throw SqlException('Unsupported paged mutation statement: $first');
      }
      if (autocommit) {
        await _pager.commit();
      } else {
        _pager.releaseSavepoint('__paged_stmt');
      }
      await _invalidateReader();
      _lastChanges = result.changes;
      if (result.lastInsertRowid != null) {
        _lastInsertRowid = result.lastInsertRowid;
      }
      return result;
    } catch (_) {
      if (autocommit) {
        _pager.rollback();
      } else {
        try {
          _pager.rollbackToSavepoint('__paged_stmt');
          _pager.releaseSavepoint('__paged_stmt');
        } catch (_) {}
      }
      await _invalidateReader();
      rethrow;
    }
  }

  Future<MutationResult> _executeInsert(
      String sql, List<Object?> parameters) async {
    final p = SqlParser(sql);
    var conflict = 'ABORT';
    if (p.take('REPLACE')) {
      conflict = 'REPLACE';
    } else {
      p.require('INSERT');
      if (p.take('OR')) {
        conflict = p.identifier().toUpperCase();
      }
    }
    p.require('INTO');
    final tableName = p.identifier();
    final reader = await _reader();
    final table = reader.catalog.table(tableName);
    if (table.withoutRowid || table.virtual) {
      throw SqlException(
          'PagedSqliteDatabase INSERT requires an ordinary rowid table: ${table.name}');
    }
    final targetColumns = <CatalogColumn>[];
    if (p.take('(')) {
      do {
        final colName = p.identifier();
        final found = table.columns.firstWhere(
          (c) => asciiLower(c.name) == asciiLower(colName),
          orElse: () => throw SqlException('No such column: $colName'),
        );
        targetColumns.add(found);
      } while (p.take(','));
      p.require(')');
    } else {
      targetColumns.addAll(table.storageColumns);
    }

    final rowsToInsert = <List<Object?>>[];
    final bound = parameters.map(sqlValue).toList();
    final emptyCtx =
        EvalContext({}, const {}, bound, _pager.header.textEncoding);
    if (p.take('DEFAULT')) {
      p.require('VALUES');
      rowsToInsert.add(const []);
      targetColumns.clear();
    } else {
      p.require('VALUES');
      do {
        p.require('(');
        final vals = <Object?>[];
        if (!(p.current.kind == SqlTokenKind.symbol && p.current.text == ')')) {
          do {
            vals.add(p.expression().evaluate(emptyCtx));
          } while (p.take(','));
        }
        p.require(')');
        if (vals.length != targetColumns.length) {
          throw const SqlException('INSERT column/value width mismatch');
        }
        rowsToInsert.add(vals);
      } while (p.take(','));
    }

    final indexes = _tableIndexes(reader.catalog, table);
    var nextRowid =
        (await _writer.maxRowid(table.rootPage) ?? BigInt.zero) + BigInt.one;
    var changes = 0;
    BigInt? lastId;

    for (final rawRow in rowsToInsert) {
      final storageCols = table.storageColumns;
      final byName = <String, Object?>{};
      for (final col in storageCols) {
        byName[asciiLower(col.name)] = col.defaultValue;
      }
      for (var i = 0; i < targetColumns.length; i++) {
        byName[asciiLower(targetColumns[i].name)] = rawRow[i];
      }

      BigInt rowid;
      final alias = table.rowidAlias;
      if (alias != null) {
        final supplied = byName[asciiLower(alias)];
        if (supplied == null) {
          rowid = nextRowid;
          nextRowid += BigInt.one;
        } else if (supplied is BigInt) {
          rowid = supplied;
          if (rowid >= nextRowid) nextRowid = rowid + BigInt.one;
        } else {
          final coerced = applyAffinity(supplied, 'integer');
          if (coerced is! BigInt) {
            throw const SqlException('datatype mismatch');
          }
          rowid = coerced;
          if (rowid >= nextRowid) nextRowid = rowid + BigInt.one;
        }
      } else {
        rowid = nextRowid;
        nextRowid += BigInt.one;
      }

      final recordValues = <Object?>[];
      final rowMap = <String, Object?>{'rowid': rowid};
      for (final col in storageCols) {
        final key = asciiLower(col.name);
        if (alias != null && key == asciiLower(alias)) {
          recordValues.add(null);
          rowMap[key] = rowid;
        } else {
          final v = applyAffinity(byName[key], col.affinity);
          if (v == null && col.notNull) {
            if (conflict == 'IGNORE') {
              recordValues.clear();
              break;
            }
            throw SqlException(
                'NOT NULL constraint failed: ${table.name}.${col.name}');
          }
          recordValues.add(v);
          rowMap[key] = v;
        }
      }
      if (recordValues.isEmpty && storageCols.isNotEmpty) continue;

      final existing = await _writer.findTableRow(table.rootPage, rowid);
      if (existing != null) {
        if (conflict == 'IGNORE') continue;
        if (conflict != 'REPLACE') {
          throw const SqlException('UNIQUE constraint failed: rowid');
        }
        await _removeIndexEntries(indexes, table, rowid, existing);
      }

      final inserted = await _writer.insertTableRow(
        table.rootPage,
        rowid,
        recordValues,
        replace: conflict == 'REPLACE',
      );
      if (inserted) {
        await _addIndexEntries(indexes, table, rowid, rowMap);
        changes++;
        lastId = rowid;
      }
    }
    return MutationResult(changes, lastId);
  }

  Future<MutationResult> _executeUpdate(
      String sql, List<Object?> parameters) async {
    final p = SqlParser(sql);
    p.require('UPDATE');
    if (p.take('OR')) p.identifier();
    final tableName = p.identifier();
    final reader = await _reader();
    final table = reader.catalog.table(tableName);
    if (table.withoutRowid || table.virtual) {
      throw SqlException(
          'PagedSqliteDatabase UPDATE requires an ordinary rowid table: ${table.name}');
    }
    p.require('SET');
    final assignments = <(CatalogColumn, Expr)>[];
    do {
      final colName = p.identifier();
      final col = table.columns.firstWhere(
        (c) => asciiLower(c.name) == asciiLower(colName),
        orElse: () => throw SqlException('No such column: $colName'),
      );
      p.require('=');
      assignments.add((col, p.expression()));
    } while (p.take(','));

    final setParamCount = p.parameterCount;
    final whereStart = p.take('WHERE')
        ? sql
            .substring(p.current.offset)
            .trim()
            .replaceFirst(RegExp(r';\s*$'), '')
        : null;
    final quoted = '"${table.name.replaceAll('"', '""')}"';
    final selectSql = whereStart == null
        ? 'SELECT rowid, * FROM $quoted'
        : 'SELECT rowid, * FROM $quoted WHERE $whereStart';

    // Collect matching rowids using the query planner (O(log N) when WHERE uses rowid/index!).
    final bound = parameters.map(sqlValue).toList();
    final whereParams = parameters.length > setParamCount
        ? parameters.sublist(setParamCount)
        : const <Object?>[];
    final matched = await reader.query(selectSql, whereParams);
    if (matched.rows.isEmpty) return const MutationResult(0, null);

    final indexes = _tableIndexes(reader.catalog, table);
    final storageCols = table.storageColumns;
    final alias = table.rowidAlias;
    final affinities = {
      for (final c in table.columns) asciiLower(c.name): c.affinity
    };
    var changes = 0;

    for (final row in matched.rows) {
      final oldRowid = row[0]! as BigInt;
      final oldValues = await _writer.findTableRow(table.rootPage, oldRowid);
      if (oldValues == null) continue;
      final rowMap = <String, Object?>{'rowid': oldRowid};
      for (var i = 0; i < storageCols.length; i++) {
        final col = storageCols[i];
        final key = asciiLower(col.name);
        rowMap[key] = (alias != null && key == asciiLower(alias))
            ? oldRowid
            : (i < oldValues.length ? oldValues[i] : null);
      }

      final ctx =
          EvalContext(rowMap, affinities, bound, _pager.header.textEncoding);
      final updatedMap = Map<String, Object?>.of(rowMap);
      var newRowid = oldRowid;
      for (final (col, expr) in assignments) {
        final evaluated = expr.evaluate(ctx);
        final key = asciiLower(col.name);
        if (alias != null && key == asciiLower(alias)) {
          final coerced = applyAffinity(evaluated, 'integer');
          if (coerced is! BigInt) {
            throw const SqlException('datatype mismatch');
          }
          newRowid = coerced;
          updatedMap[key] = newRowid;
        } else {
          final coerced = applyAffinity(evaluated, col.affinity);
          if (coerced == null && col.notNull) {
            throw SqlException(
                'NOT NULL constraint failed: ${table.name}.${col.name}');
          }
          updatedMap[key] = coerced;
        }
      }

      final newRecord = <Object?>[];
      for (final col in storageCols) {
        final key = asciiLower(col.name);
        newRecord.add(
            alias != null && key == asciiLower(alias) ? null : updatedMap[key]);
      }

      await _removeIndexEntries(indexes, table, oldRowid, oldValues);
      if (newRowid != oldRowid) {
        await _writer.deleteTableRow(table.rootPage, oldRowid);
        final ok = await _writer.insertTableRow(
            table.rootPage, newRowid, newRecord,
            replace: false);
        if (!ok) {
          throw const SqlException('UNIQUE constraint failed: rowid');
        }
      } else {
        await _writer.updateTableRow(table.rootPage, oldRowid, newRecord);
      }
      await _addIndexEntries(indexes, table, newRowid, updatedMap);
      changes++;
    }
    return MutationResult(changes, null);
  }

  Future<MutationResult> _executeDelete(
      String sql, List<Object?> parameters) async {
    final p = SqlParser(sql);
    p.require('DELETE');
    p.require('FROM');
    final tableName = p.identifier();
    final reader = await _reader();
    final table = reader.catalog.table(tableName);
    if (table.withoutRowid || table.virtual) {
      throw SqlException(
          'PagedSqliteDatabase DELETE requires an ordinary rowid table: ${table.name}');
    }
    final whereStart = p.take('WHERE')
        ? sql
            .substring(p.current.offset)
            .trim()
            .replaceFirst(RegExp(r';\s*$'), '')
        : null;
    final quoted = '"${table.name.replaceAll('"', '""')}"';
    final selectSql = whereStart == null
        ? 'SELECT rowid FROM $quoted'
        : 'SELECT rowid FROM $quoted WHERE $whereStart';
    final matched = await reader.query(selectSql, parameters);
    if (matched.rows.isEmpty) return const MutationResult(0, null);

    final indexes = _tableIndexes(reader.catalog, table);
    var changes = 0;
    for (final row in matched.rows) {
      final rowid = row[0]! as BigInt;
      final deleted = await _writer.deleteTableRow(table.rootPage, rowid);
      if (deleted != null) {
        await _removeIndexEntries(indexes, table, rowid, deleted);
        changes++;
      }
    }
    return MutationResult(changes, null);
  }

  Future<MutationResult> _executeCreate(
      String sql, List<SqlToken> words) async {
    final reader = await _reader();
    final second = words.length > 1 ? words[1].text.toUpperCase() : '';
    final cleanSql = sql.trim().replaceFirst(RegExp(r';\s*$'), '');
    if (second == 'TABLE') {
      final p = SqlParser(cleanSql);
      p.require('CREATE');
      p.require('TABLE');
      final ifNotExists = p.take('IF');
      if (ifNotExists) {
        p.require('NOT');
        p.require('EXISTS');
      }
      final name = p.identifier();
      final exists = reader.catalog.entries
          .any((e) => asciiLower(e.name) == asciiLower(name));
      if (exists) {
        if (ifNotExists) return const MutationResult(0, null);
        throw SqlException('table $name already exists');
      }
      final rootPage = await _writer.createEmptyBtree(isTable: true);
      final schemaRowid =
          (await _writer.maxRowid(1) ?? BigInt.zero) + BigInt.one;
      await _writer.insertTableRow(
        1,
        schemaRowid,
        ['table', name, name, BigInt.from(rootPage), cleanSql],
      );
      _pager.bumpSchemaCookie();
      return const MutationResult(0, null);
    }
    if (second == 'INDEX' ||
        (second == 'UNIQUE' &&
            words.length > 2 &&
            words[2].text.toUpperCase() == 'INDEX')) {
      final p = SqlParser(cleanSql);
      p.require('CREATE');
      p.take('UNIQUE');
      p.require('INDEX');
      final ifNotExists = p.take('IF');
      if (ifNotExists) {
        p.require('NOT');
        p.require('EXISTS');
      }
      final indexName = p.identifier();
      p.require('ON');
      final tableName = p.identifier();
      final exists = reader.catalog.entries
          .any((e) => asciiLower(e.name) == asciiLower(indexName));
      if (exists) {
        if (ifNotExists) return const MutationResult(0, null);
        throw SqlException('index $indexName already exists');
      }
      final table = reader.catalog.table(tableName);
      final def = IndexDefinition.parse(cleanSql, table);
      final indexRoot = await _writer.createEmptyBtree(isTable: false);

      // Stream-populate index directly from table B-tree without materializing all rows!
      final roPager =
          await ReadOnlyPager.open(_pager.asStorageView(), maxCachedPages: 0);
      try {
        final btree = BtreeReader(roPager);
        final storageCols = table.storageColumns;
        final alias = table.rowidAlias;
        final cmp = _indexComparator(def);
        await for (final rec in btree.scanTable(table.rootPage)) {
          final rowid = rec.rowId!;
          final rowMap = _recordToMap(storageCols, alias, rowid, rec.values);
          final entry = _evalIndexEntry(def, table, rowid, rowMap);
          if (entry != null) {
            await _writer.insertIndexRecord(indexRoot, entry, cmp);
          }
        }
      } finally {
        await roPager.close();
      }

      final schemaRowid =
          (await _writer.maxRowid(1) ?? BigInt.zero) + BigInt.one;
      await _writer.insertTableRow(
        1,
        schemaRowid,
        ['index', indexName, table.name, BigInt.from(indexRoot), cleanSql],
      );
      _pager.bumpSchemaCookie();
      return const MutationResult(0, null);
    }
    throw SqlException('Unsupported paged CREATE statement: $second');
  }

  Future<MutationResult> _executeDrop(List<SqlToken> words) async {
    if (words.length < 3) throw const SqlException('Incomplete DROP statement');
    final kind = words[1].text.toLowerCase();
    var idx = 2;
    var ifExists = false;
    if (idx + 1 < words.length &&
        words[idx].text.toUpperCase() == 'IF' &&
        words[idx + 1].text.toUpperCase() == 'EXISTS') {
      ifExists = true;
      idx += 2;
    }
    if (idx >= words.length) throw const SqlException('Missing object name');
    final name = words[idx].text;
    final reader = await _reader();
    final matches = await reader.query(
      'SELECT rowid, type, name, tbl_name, rootpage FROM sqlite_schema '
      'WHERE lower(type) = ? AND lower(name) = ?',
      [kind, asciiLower(name)],
    );
    if (matches.rows.isEmpty) {
      if (ifExists) return const MutationResult(0, null);
      throw SqlException('No such $kind: $name');
    }
    // If dropping a table, also drop all indexes belonging to it.
    if (kind == 'table') {
      final depIndexes = await reader.query(
        "SELECT rowid, rootpage FROM sqlite_schema WHERE type = 'index' AND lower(tbl_name) = ?",
        [asciiLower(name)],
      );
      for (final row in depIndexes.rows) {
        final idxRowid = row[0]! as BigInt;
        final idxRoot = (row[1]! as BigInt).toInt();
        if (idxRoot > 1) await _writer.dropBtree(idxRoot);
        await _writer.deleteTableRow(1, idxRowid);
      }
    }
    for (final row in matches.rows) {
      final schemaRowid = row[0]! as BigInt;
      final root = (row[4]! as BigInt).toInt();
      if (root > 1) await _writer.dropBtree(root);
      await _writer.deleteTableRow(1, schemaRowid);
    }
    _pager.bumpSchemaCookie();
    return const MutationResult(0, null);
  }

  // ---------- Secondary index maintenance ----------

  List<(int, IndexDefinition)> _tableIndexes(
      DatabaseCatalog catalog, CatalogTable table) {
    final result = <(int, IndexDefinition)>[];
    for (final entry in catalog.entries) {
      if (entry.type == 'index' &&
          entry.rootPage > 1 &&
          entry.sql != null &&
          asciiLower(entry.tableName) == asciiLower(table.name)) {
        result.add((entry.rootPage, IndexDefinition.parse(entry.sql!, table)));
      }
    }
    return result;
  }

  Map<String, Object?> _recordToMap(List<CatalogColumn> storageCols,
      String? alias, BigInt rowid, List<Object?> values) {
    final map = <String, Object?>{'rowid': rowid};
    for (var i = 0; i < storageCols.length; i++) {
      final key = asciiLower(storageCols[i].name);
      map[key] = (alias != null && key == asciiLower(alias))
          ? rowid
          : (i < values.length ? values[i] : null);
    }
    return map;
  }

  List<Object?>? _evalIndexEntry(IndexDefinition def, CatalogTable table,
      BigInt rowid, Map<String, Object?> rowMap) {
    final affinities = {
      for (final c in table.columns) asciiLower(c.name): c.affinity
    };
    final ctx =
        EvalContext(rowMap, affinities, const [], _pager.header.textEncoding);
    if (def.predicate != null) {
      if (truth(def.predicate!.evaluate(ctx)) != true) return null;
    }
    return [
      for (final term in def.terms) term.expression.evaluate(ctx),
      rowid,
    ];
  }

  int Function(List<Object?>, List<Object?>) _indexComparator(
      IndexDefinition def) {
    final encoding = _pager.header.textEncoding;
    return (a, b) {
      for (var i = 0; i < def.terms.length; i++) {
        final term = def.terms[i];
        var cmp = compareValues(a[i], b[i], encoding, term.collation);
        if (term.descending) cmp = -cmp;
        if (cmp != 0) return cmp;
      }
      return compareValues(a.last, b.last, encoding, 'binary');
    };
  }

  Future<void> _addIndexEntries(List<(int, IndexDefinition)> indexes,
      CatalogTable table, BigInt rowid, Map<String, Object?> rowMap) async {
    for (final (rootPage, def) in indexes) {
      final entry = _evalIndexEntry(def, table, rowid, rowMap);
      if (entry != null) {
        await _writer.insertIndexRecord(rootPage, entry, _indexComparator(def));
      }
    }
  }

  Future<void> _removeIndexEntries(List<(int, IndexDefinition)> indexes,
      CatalogTable table, BigInt rowid, List<Object?> oldRecord) async {
    if (indexes.isEmpty) return;
    final rowMap =
        _recordToMap(table.storageColumns, table.rowidAlias, rowid, oldRecord);
    for (final (rootPage, def) in indexes) {
      final entry = _evalIndexEntry(def, table, rowid, rowMap);
      if (entry != null) {
        await _writer.deleteIndexRecord(rootPage, entry, _indexComparator(def));
      }
    }
  }

  /// Evicts clean cached pages to reclaim memory immediately.
  void clearCleanCache() => _pager.clearCleanCache();

  /// Closes the database and underlying pager cleanly.
  Future<void> close() => _serialize(() async {
        _closed = true;
        await _invalidateReader();
        await _pager.close();
      });
}
