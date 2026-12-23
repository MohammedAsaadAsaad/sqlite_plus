# SQLite compatibility matrix

Item 23 verified scope: two distinct ordinary main-schema rowid tables, a single-column secondary index and safe equality; 425 new native comparisons, complete core/ORM/Inspector regressions, VM/JS and scoped AOT/IO/RSS checks pass. Broader physical join coverage remains on existing fallbacks.

<!-- optimizer-repairs -->
The 12 optimizer correctness repairs passed final core/ORM/Inspector regressions and 374 independent semantic-reference comparisons. See `benchmark_results/optimizer_correctness/REPORT.md`. This is scoped correctness evidence, not full SQLite compatibility or acceptance of every roadmap performance gate. Item 23 now performs physical index seeks for the verified two-table/single-column rowid scope, with explicit fallbacks and measured control tradeoffs; see `benchmark_results/optimizer_item23/README.md`.

`sqlite_plus` 0.1.14 is the packaging boundary for that tree. On 12 November 2026 (Asia/Hebron), Linux x64 and Dart 3.13.7, the engine suite passed 10811 tests with one `sqlcipher` skip, and the workspace package suites named in the 0.1.14 changelog passed with it. The version is prepared and not uploaded. M9 and item 108 stay open. Native optimizer equivalence is not claimed.
<!-- /optimizer-repairs -->

Reference: **SQLite 3.53.1**, source ID
`2026-05-05 10:34:17 c88b22011a54b4f6fbd149e9f8e4de77658ce58143a1af0e3785e4e6475127e9`.
Exact compile options and fixture hashes are recorded in
`packages/sqlite_plus/test/fixtures/manifest.json`. Native SQLite is used only by
development reference tools. Production engine code is Pure Dart.

| Feature | Status | Verification / limits |
|---|---|---|
| Memory byte storage / format header | Implemented | Partial reads, isolation, 100-byte fields, signed metadata, page-size sentinel, stale size handling |
| Read-only paging / B-tree framing | Implemented for stable rollback-format copies | Bounds, cells/freeblocks, overlaps, four page types, page-one offset, cycles/separators; empty interiors allowed only on page one |
| Table/index/overflow record reads | Verified fixture subset | 2,244 physical records, three encodings, 512/4096/65536-byte pages; malformed text rejected |
| Rowid point planning | Implemented | Separator descent, residual WHERE evaluation, corruption regressions and AOT microbenchmark |
| Secondary-index/range planning | Verified subset | Multi-column/expression equality prefixes and ranges, proved partial predicates, descending keys, rowid ranges and NULL/inclusive bounds; page-read regressions and AOT measurements |
| SELECT expressions | Verified subset | 726 original plus 1,872 M6 pinned differential cases plus 1,298 row-value cases; IN/BETWEEN/CASE/CAST/LIKE/ESCAPE/GLOB/bitwise, VALUES rows/compounds/CTEs/subqueries; named/numbered/anonymous parameter indices and NULL/affinity behavior |
| Collations | BINARY/NOCASE/RTRIM, decimal, uint, plus one custom collation | Declared/explicit propagation, ASCII NOCASE, SQL filtering/grouping/distinct/sorting and index constraints. `createCollation` covers ORDER BY, UNIQUE, and an index on that collation. `decimal` and `uint` match `/tmp/sqlite-build/sqlite3` for the comparisons, `ORDER BY`, and `GROUP BY` in `db_browser_b3_collation_test.dart`. `PRAGMA collation_list` is `decimal`, `BINARY`, `NOCASE`, `RTRIM`, `uint`. This pin has no ICU library: `COLLATE ICU`, `COLLATE en_US`, and an empty name fail with `no such collation sequence:` plus the written name. `SELECT 'a' COLLATE ICU` returns `a`. REINDEX of a custom collation name has no separate oracle. Decimal text longer than 10,000,000 digits was not compared |
| Joins / derived sources | Verified subset | INNER/LEFT/RIGHT/FULL/CROSS/NATURAL, parenthesized joined units, ON/USING, ON output aliases/forward INNER references, aliases and qualified wildcards; 4,080 grouped query and 1,224 grouped metadata comparisons; merged-column affinity/collation and real-column precedence over implicit rowid aliases |
| Subqueries / compounds / CTEs | Verified subset | Scalar/correlated/EXISTS/IN, UNION/ALL/INTERSECT/EXCEPT, ordinary/forward/recursive CTEs; max 100,000 queued rows; stable priority ORDER BY, LIMIT/OFFSET and UNION duplicate suppression |
| Scalar / aggregate functions | Verified subset | Core/string/math/ROUND/variadic IF/IIF, PRINTF/FORMAT, UNISTR and aggregates; MEDIAN/PERCENTILE variants with 1,323 pinned aggregate/window cases; STRING_AGG, aggregate ORDER BY with FILTER/DISTINCT/collations; connection-local scalar/aggregate callbacks; DATE/TIME/DATETIME/JULIANDAY/UNIXEPOCH/STRFTIME/TIMEDIFF and dynamic defaults; broader edge cases remain |
| GROUP BY / HAVING | Verified subset | Expressions/ordinals/aliases, HAVING aliases, distinct aggregates, empty inputs and bare-column MIN/MAX selection in differential cases |
| Window functions | Verified bounded subset | Ranking, NTILE, LAG/LEAD, first/last/nth values, aggregate ROWS/GROUPS/RANGE frames/offsets, EXCLUDE, FILTER, named/inherited windows and NULLS FIRST/LAST; max 10,000 rows; grouped aggregates and HAVING feed windows |
| Schema creation / index maintenance | Verified subset | CREATE/DROP TABLE/INDEX/VIEW/TRIGGER, CREATE TABLE AS, ADD/RENAME/DROP COLUMN and table rename with resolved view/trigger references, ordinary and WITHOUT ROWID B-trees, auto/secondary indexes, overflow; 847 SQLite cross-open/integrity snapshots per encoding (2,541 total across UTF-8/UTF-16le/UTF-16be); ADD places columns before table constraints |
| Generated columns | Verified subset | VIRTUAL/STORED, deterministic expressions, dependency order/cycle rejection, affinity, constraints/indexes, ADD virtual and guarded rename/drop; native fixtures in all encodings |
| Constraints | Verified subset | Defaults, NOT NULL/UNIQUE/CHECK, STRICT, AUTOINCREMENT, FK enable state/actions/deferral, OR IGNORE/REPLACE/FAIL/ROLLBACK, partial/expression unique keys; schema PRIMARY KEY/UNIQUE/NOT NULL conflict policies and recursive REPLACE delete triggers; evaluation errors are not ignored as constraints; broader edge-case conformance pending |
| Views / row triggers | Verified subset | Read views; BEFORE/AFTER INSERT/UPDATE/DELETE, FK-action child row triggers, UPDATE OF, WHEN, OLD/NEW, DML/SELECT/WITH/VALUES bodies, WHEN subqueries, RAISE ABORT/FAIL/ROLLBACK/IGNORE, recursive_triggers state/1,000-depth bound, typed OLD/NEW and automatic rowid timing; INSTEAD OF INSERT/UPDATE/DELETE view triggers, zero direct change counts and RETURNING |
| DML | Verified subset | INSERT VALUES/multirow/DEFAULT VALUES/SELECT, REPLACE shorthand, UPDATE/DELETE, UPSERT target/DO NOTHING/DO UPDATE, RETURNING with owner RPC; expression/partial conflict targets; combined conflict policies verified; WITH/RECURSIVE DML, scalar/correlated subqueries, target aliases, UPDATE FROM, tuple SET/UPSERT assignments; broader syntax pending |
| PRAGMAs | Verified subset | Header/table/index/FK metadata, integrity_check/quick_check/foreign_key_check, mutable foreign_keys/recursive_triggers/user_version/application_id; table_list/collation_list/function_list/pragma_list/database_list and metadata-only scalar/CAST view types; bounded to supported images/schema |
| Row values | Verified subset | Per-field comparison/IN/BETWEEN/CASE affinity, NULLs, collations and callback order; wildcard-width preparation; 1,298 pinned cases |
| Maintenance | Verified subset | ANALYZE/sqlite_stat1, REINDEX, VACUUM main, and VACUUM INTO. `VACUUM INTO` writes a new file. The pinned CLI `integrity_check` is `ok` and the copied rows match. The source rows stay. A second write is `output file already exists`. Inside a transaction the error is `cannot VACUUM from within a transaction`. `VACUUM main INTO` writes the file. `VACUUM temp` and `VACUUM temp INTO` are no-ops, as on this pin. A crash before rename leaves the destination absent and the flushed temporary file readable. Page bytes of the output file were not compared. 285 native cross-open snapshots plus stale expression-index repair; STAT1 prefix ranking implemented; native cost-model equivalence was not compared |
| Schema qualifiers / index hints | Verified main subset | main qualification bypasses CTE shadows; INDEXED BY validates index/predicate and executes single-table index plan; NOT INDEXED retains rowid plans; joins still materialize inputs; 69 pinned cases across encodings |
| Connection counters | Verified subset | CHANGES/TOTAL_CHANGES/LAST_INSERT_ROWID, trigger-local restoration, transaction rollback/FAIL, FK actions and DROP implicit deletes; 48 pinned multi-statement sequences across encodings plus isolation/schema tests |
| Transactions / savepoints | Implemented for image writer | SQL snapshots, nested savepoints, deferred FK commit; pinned 14-step transaction sequence |
| Rollback journal | Conditional durable contract | PERSIST before-images of overwritten pages, including pages removed by a shrink; unchanged pages stay on disk. Every-operation and torn-write crash tests, recovery injection; native byte-exact hot-journal recovery |
| WAL writes / checkpoint / recovery | Exclusive-owner subset | Both checksum endians, three native cross-open commits, native continuation, torn frames/pages and every-operation growth/shrink checkpoint recovery |
| Isolate ownership / file lease | Single-owner architecture | Serialized SendPort requests, client-owned transactions, loopback duplicate-owner guard, native SQLite lock-byte exclusion and handoff |
| ORM runtime | Verified M7 baseline | Public engine APIs only; typed codecs/queries, BigInt keys, identity/snapshot tracking, atomic CRUD/revisions, immutable values, explicit batched relationships and safe reviewed migrations; Dart `MappedField` closures (`equalTo`, comparison operators, `oneOf`, null tests, `abs`/`upper`/`length` and the other expression calls) lower to bound SQL. `@DbScalar()` methods and getters are registered as `table_method` and invoked with the mapped fields they read. `@DbDocument()` stores one object as JSON text through `fromJson` and `toJson`. `row.card.path` binds `json_extract`. The model schema records `document: true` and the column type stays TEXT. `DbModules`, `DbTokenizers`, `DbVectorMetrics`, and `DbVectorLimits` are documented constants. `module`, `tokenizer`, and `metric` stay strings, so a name outside the list can still be written by hand. The ORM creates `fts5`, `rtree`, and `vec0`. An unknown module is rejected. An unknown tokenizer identifier is kept until the engine creates the table. `@DbVector` maps `List<double>` to little-endian float32. `TypedQuery.nearest` writes `column MATCH ? AND k = ?`. `sqlite_plus_arabic` and `sqlite_plus_vec` register the runtime. The ORM does not import them. A generated integer key named `rowid`, `oid`, or `_rowid_` on a table with no PRIMARY KEY, when that name is absent from `table_xinfo`, is the implicit SQLite row id. `plan()` does not ask to rebuild the table for that key. A declared primary key, `WITHOUT ROWID`, or any other missing column still requires a reviewed migration. This Linux run passed 191 ORM tests. |
| Metadata generator | Verified M7 baseline plus items 99–101 | Resolved conventions/annotations, constructors/aliases, mutable/immutable mappings, deterministic owned output and CLI. `@DbJson` emits `path` on the field helper. `@DbDocument()` emits `Codecs.document` and `DocumentField`. A `Map<String, dynamic>` `fromJson` is wrapped. A String field, a key, a version, a virtual table, and a missing `fromJson` or `toJson` are reported before a file is written. `@DbScalar()` emits `row.method()` and an `EntityScalar` whose arguments are the mapped fields the body reads. `@DbEntity(module: 'fts5')` emits a query `search` method and creates `USING fts5` without putting `rowid` in the argument list. `@DbEntity(module: 'rtree')` emits `Bounds` for `minX`, `maxX`, `minY`, and `maxY`. The checked-in example passes `--check`. `dart run sqlite_plus_generator` from a package root scans `lib/` for public `@DbEntity` classes, writes each `<file>.orm.g.dart`, adds a missing `part` directive, and writes `lib/sqlite_plus_migrations.g.dart`. That file's `generatedModel` is what `ensureCreated` and `plan` read. A class with only a conventional `id` is skipped by the scan. `--input` still selects that conventional class. A matching source stamp is left unchanged and is not resolved again. The command prints each step and a final summary. `@DbEntity(module: DbModules.fts5, tokenizer: ...)` emits `tokenizer` and `search`. The string `'arabic'` is accepted on FTS5. `@DbEntity(module: DbModules.vec0)` with `@DbVector(n)` emits `Codecs.vector(n)`, `vectorDimensions`, `vectorMetric`, and `nearest`. The generated part does not import `sqlite_plus_arabic` or `sqlite_plus_vec`. Unknown modules, a tokenizer off FTS5, a vector off `vec0`, dimensions outside 1 to 4096, and a reserved `distance` or `k` column are rejected before a file is written. This Linux run passed 78 generator tests. |
| Virtual table modules | Items 1–12 verified | Connection-local Dart modules and cursors. Equality and range constraints can be consumed; an unused predicate still scans and is checked by SQL. Hidden columns are omitted from `SELECT *`. Named `CREATE VIRTUAL TABLE` and eponymous `name(args)` both open, and calling a real table or a non-eponymous module as a function is rejected. `BEGIN`/`COMMIT`/`ROLLBACK` notify the module; rollback removes the virtual schema row with the ordinary insert. `DROP` leaves a neighbor table and its index. An unknown module does not write. `generate_series` follows the documented start/stop/step algorithm, including a zero step, NULL-as-zero, and int64 overflow. The pinned SQLite 3.53.1 library is not installed in this environment, so that oracle was not regenerated. A closed cursor or a bad column leaves the connection usable; a thrown `xCommit` poisons it. `FtsTokenizerRegistry.register` adds a tokenizer name and rejects the built-in names. `VirtualTableModule.storesRows` creates a shadow table and redirects `INSERT`, `UPDATE`, and `DELETE` onto it. `DROP` removes the shadows named by `ownedShadows`. `sqlite_plus_vec` registers `vec0` on that hook. `column MATCH ? AND k = ?` scans every stored float32 vector. `k` is required with `MATCH` and is an integer from 1 to 100000. The scan is not an approximate index and the image is not a sqlite-vec file |
| JSON / JSONB | Items 13–22 verified | `json`, `jsonb`, validity flags, type, error position, extract, `->`/`->>`, array/object/length, insert/replace/set/remove/patch, quote, both group functions, and `json_each`/`json_tree`. 714 cases across UTF-8, UTF-16le, and UTF-16be were generated by the SQLite 3.53.1 CLI whose `sqlite_source_id()` matches the pin. That CLI reports `COMPILER=gcc-13.3.0`; `manifest.json` records `COMPILER=clang-22.1.3`, so the generator does not rewrite the manifest. CI checks the checksum only. JSON text is capped at 1 MiB, the SQL tokenizer limit, while SQLite's default `SQLITE_MAX_LENGTH` is 1 GB. Depth 1000 is accepted and 1001 is rejected. Function output is capped at 16 MiB. A constant `json_each(...)` join matches the pinned rows. `json_each(other.column)` and `json_tree(other.column)` are evaluated per row and match the pinned CLI for comma joins, inner and left joins, a nested call, and a scalar subquery. `json_each(docs.label) RIGHT JOIN docs` returns 0 rows, matching the pinned CLI. A name that is not in the query still raises `No such column`. `generate_series` still rejects a non-constant argument. JSON subtype survives a scalar subquery and is cleared for a derived-table or CTE column. `MappedField.at` binds the path to `json_extract`. `json_pretty` matches the pinned CLI for the gap-ledger object. NULL, nested values, custom indents, and a NUL-truncated indent match. Malformed JSON is rejected. The arity wording differs. Output is capped at 16 MiB |
| FTS / R-tree | Items 23–50 verified subset | FTS5 unicode61/ascii read and write, including column `MATCH`, bound patterns, bm25 order, highlight/snippet, prefix indexes, content, contentless, contentless-delete, and external content. External `MATCH` stays stale until `rebuild`. unicode61 is not an Arabic stemmer. FTS3/FTS4 native images open, including parenthesized `MATCH`. A later `INSERT` into a native FTS4 image passes that CLI's `integrity_check`, and `MATCH` returns the original row and the inserted row. Tables created here answer `MATCH`, an empty insert, and a `MATCH` delete with the same rows as the pinned CLI. The exported image's `integrity_check` is `ok`, and that CLI's `MATCH 'hello'` returns the same row it returns for a file it wrote. A damaged root leaf is `malformed inverted index for FTS4 table main.f`. Contentless FTS4 `content=''` matches the pinned CLI for `MATCH`, the missing content table, `SQL logic error` on a content read or a scan without `MATCH`, `constraint failed` without a docid, and `unable to validate the inverted index for FTS4 table main.f: SQL logic error`. FTS3 `content=''` is a column named `content`. Byte-identical segment bytes were not compared. R-tree rectangles and auxiliary columns round-trip as float32, and a written image passes the pinned CLI `integrity_check` after insert, update, and delete. Geopoly area, json, overlap, and within match the pinned polygons. An unknown option still fails before a write. 42 replay cases and 6 FTS3/FTS4 images across three encodings come from the SQLite 3.53.1 CLI (`COMPILER=gcc-13.3.0`; `manifest.json` records clang-22.1.3). CI checks checksums only. Porter, trigram, `detail=none`, `detail=columns`, `tokendata=1`, and `locale=1` match that CLI's rows. The compared `f_data` blocks for porter `running`, trigram `abcdef`, `detail=none` `hello`, `detail=columns` `hello`, `tokendata=1` `hello`, `locale=1` `hello`, and a 2000-token `unicode61` insert match the pin, and each exported image's `integrity_check` is `ok`. `detail=none` stores no token positions. A porter token shorter than 3 bytes or longer than 64 bytes is not stemmed. The compared FTS3/FTS4 images pass that CLI's `integrity_check`. Byte-identical segment bytes were not compared. `MappedTable.search` and `Bounds.intersects` bind their arguments. ORM `ensureCreated` can create an `fts5` or `rtree` table. Those writers reject `RETURNING`, so a tracked save reads the row back. A later `plan()` is empty when the stored virtual SQL still matches. A connection can register another FTS tokenizer. `sqlite_plus_arabic` registers `arabic`: diacritics and tatweel are removed, one prefix and one suffix are removed when three letters remain, `الله` stays `الله`, and `حديقة` and `الحديقة` share a token. That tokenizer is not ICU. Its token text uses one code unit per UTF-8 byte, the same representation as `unicode61`, so the existing `مرحبا` match stays intact |
| Connection schema | Items 51–55 verified subset | TEMP tables, indexes, views, and triggers stay out of the exported image. Unqualified names resolve temp, then main, then one attached schema. `ATTACH ':memory:'` or `attachFile` accepts one database up to 64 MiB. Duplicate names, `main`, `temp`, a second attachment, a missing file, and a missing reader are rejected. `INSERT INTO aux.u SELECT v FROM t` returns no row. The same session then reads `count(*)` = 1 and `v` = `m` from `aux.u`, and main `t` still holds `m`. The gap case `cross-insert` matches. A file attachment opened with `openAttachedPager` commits through its own rollback journal, and reopening both files keeps those rows. A transaction that changes two rollback journals syncs one schema-commit record before either database page is published. A crash before that record leaves both files unchanged. A crash after it restores both. That record is not an official SQLite master journal, and those bytes were not compared. `UPDATE aux.u SET v = (SELECT v FROM t)`, `UPDATE ... FROM`, and `DELETE FROM aux.u WHERE v IN (SELECT v FROM t)` match `/tmp/sqlite-build/sqlite3`, including `changes()`. A file commit reopens both files. A crash between an update and a delete recovers both old or both new. Without the attachment, `UPDATE aux.u SET v = 1` and `DELETE FROM aux.u` are `no such table: aux.u`. `UPDATE AUX.U SET v = 1` is `no such table: AUX.U`. `INSERT INTO aux.u VALUES ((SELECT v FROM t))` inserts `m`. `changes()` is 1 and `last_insert_rowid()` is that row. An empty subquery inserts NULL. The copied table is dropped. A missing table is `No such table: missing`; the CLI says `no such table: missing`. Two subquery columns are `Scalar subquery must return one column`; the CLI says `sub-select returns 2 columns - expected 1`. A short VALUES list is `INSERT width mismatch`; the CLI says `table aux.u has 2 columns but 1 values were supplied`. A cross-schema SELECT uses a scratch image. A memory attachment is not a second journal. A transaction snapshots main, temp, and the attached image |
| Connection pragmas | Items 56–59 verified subset | A mutable in-memory connection's `journal_mode`, including assignments to `memory`, `off`, `delete`, `wal`, `persist`, `truncate`, `rollback`, and an unknown name, returns `memory`. The image bytes stay, and header byte 18 is still the rollback write version. A file connection starts at `delete`. `journal_mode=off` stays `delete`. `journal_mode=memory` returns `memory` and the row remains. Header bytes 18 and 19 stay 1, the same as the pin after `journal_mode=memory`. `journal_mode=delete` returns `delete`. File `wal` sets header bytes 18 and 19 to 2 and leaves no `-wal` file. `persist` leaves a journal whose first 28 bytes are 0. `truncate` leaves a 0-byte journal. A hot official journal rolls back. This is not a multi-frame WAL log. A read-only open still reports `rollback` or `wal` from header byte 18 and accepts write version 2 when it matches the read version. `MutableSqliteDatabase.fromImage` still rejects a write version other than 1. `cache_size` defaults to -2000, `busy_timeout` to 0, and `synchronous` to 2, and none of the three changes `exportImage`. A read-only `PRAGMA auto_vacuum` is 0, 1, or 2 from the header. A fresh in-memory connection's `PRAGMA auto_vacuum=FULL` returns no row and a later read is `1`. `INCREMENTAL` reads `2`. `NONE` and `auto_vacuum=3` read `0`. `incremental_vacuum` adds no row on that empty database. An opened NONE image stays `0`. `fromImage` accepts a complete auto-vacuum image whose largest root page is inside the file and still rejects a largest root past the file and a write version other than 1. `incremental_vacuum` does not move pages: after an incremental `zeroblob(5000)` delete this writer has page_count 3 and freelist 0, while the pin keeps page_count 4 and freelist 1. |
| Plans, DQS, and errors | Items 60–68 verified subset | One custom collation. `EXPLAIN QUERY PLAN` matches `/tmp/sqlite-build/sqlite3` for `SELECT a FROM t WHERE a=1` (`2,0,33,'SEARCH t USING INTEGER PRIMARY KEY (rowid=?)'`), a full scan (`2,0,216,'SCAN t'`), `WHERE a>1` (`2,0,196,'SEARCH t USING INTEGER PRIMARY KEY (rowid>?)'`), `WHERE a>=1`, `WHERE a<1`, `WHERE a<=1`, `WHERE a>1 AND a<9`, an aliased scan, a covering index, a non-covering index, and `SELECT *` when the only extra column is an INTEGER PRIMARY KEY. `EXPLAIN QUERY PLAN SELECT 1` is `1,0,0,'SCAN CONSTANT ROW'`. `EXPLAIN QUERY PLAN SELECT * FROM missing` is `no such table: missing`. The gap case `explain-query-plan` matches. Multi-table addresses and stat1-adjusted costs were not compared. That `SELECT *` covering label does not change the read path. `EXPLAIN SELECT 1`, constant arithmetic and concatenation, a constant `WHERE`, one ordinary table scan, and one constant `INSERT` or `REPLACE` match the pinned opcode rows in `db_browser_b3_explain_test.dart`. `EXPLAIN SELECT 1+1` is `Add`. A constant subquery, an `INTEGER PRIMARY KEY` scan, `WITHOUT ROWID`, a virtual generated column, a typed `INSERT`, and a multi-row `VALUES` insert match the pinned opcode rows. An `INTEGER PRIMARY KEY` insert and a join of two subqueries still throw `EXPLAIN bytecode is not implemented`. `EXPLAIN SELECT title` is `no such column: title` on the CLI. This is not a VDBE. A 2–3 table comma join with ORDER BY and stat1 can be reordered; the test compares rows. A covering index reads fewer pages than a query that needs the table. `sqlite_stat4` opens and is not read for planning. A stat1 plan and its query page-read count stayed the same with an opposite stat4 sample. No wall-clock timing was run. Double quotes stay identifiers unless `doubleQuotedStrings` is set on that connection. The default is off, so the gap-ledger case `dqs-fallback` stays rejected and the CLI result remains `'missing'`. With the flag on, `db_browser_b3_dqs_test.dart` matches the pinned CLI. The engine says `Ambiguous column: title`; the CLI says `ambiguous column name: title`. Unquoted `a.title` beside a column named `a.title` returns the `title` column, matching the pinned CLI. `"a.title"` still returns the dotted column. The gap ledger has 25 UTF-8 cases from the SQLite 3.53.1 CLI (`COMPILER=gcc-13.3.0`; `manifest.json` records clang-22.1.3). CI checks the checksum only. `json_pretty` matches the pinned CLI for the gap-ledger object and for NULL, nested values, custom indents, and a NUL-truncated indent. Malformed JSON is rejected. The arity wording differs from the CLI. Output is capped at 16 MiB. Recorded differences include the default-off DQS case, EXPLAIN bytecode, and file `journal_mode=wal`/`persist`/`truncate`. The gap cases `auto-vacuum-full` and `cross-insert` match. `SqlErrorCode` is `constraint`, `syntax`, or `missingTable`. Record decoding rejects UTF-8 0xFF, an unpaired UTF-16 surrogate, and an odd UTF-16 length |
| Incremental page writes | Items 69–76 verified subset | A splitting insert, an emptying delete, and a same-length overflow update pass the pinned CLI `integrity_check`. The file does not shrink; freelist pages are reused, so page count stays level after a same-size delete and insert. A non-key update leaves an expression index and a partial index byte-identical. A key change uses the compact rebuild. Journal and WAL crash recovery match the current contract for those steps. WITHOUT ROWID, views, and triggers keep their existing writers. A valid auto-vacuum image opens for writing. NONE images still use the freelist fast path and do not consult pointer maps. A NONE delete does not shrink: this writer and the pinned CLI both reported page_count 4 freelist 0, then 4 and 2 after DELETE, then 2 and 0 after VACUUM, with `integrity_check` ok. Compared FULL images match the pin's page_count, freelist_count, integrity_check, and the recorded pointer-map bytes. An incremental overflow delete leaves the pin's freelist page, and `incremental_vacuum` truncates it, moving a live end page first when the last page is still in use. `benchmark_results/page_writes_linux_x64.json` is this revision's AOT sample only: batch inserts of 10,000 rows took 268581, 275709, and 288941 microseconds; one batch of 100,000 rows took 2686614 microseconds; 200 single-row inserts took 296606 microseconds; peak RSS was 214040576 bytes. No earlier binary was measured, so no delta is claimed. 100,000 single-row inserts were not run |
| SQLCipher 4 file codec | Default schedule, rollback images | AES-256-CBC and HMAC-SHA512. PBKDF2-HMAC-SHA512 uses 256000 iterations unless the caller passes another count. The HMAC key is PBKDF2 of the encryption key over the salt XOR `0x3a` for 2 iterations. The reserve is 80 bytes. Page 1 stores a 16-byte salt. `SqlCipherDatabase.open` of `test/fixtures/sqlcipher4-default.db` and `sqlcipher4-kdf2.db` returns `kept` and a 3000-byte value. Those files were written by SQLCipher 4.5.6 community. A file written here opens in that CLI, `integrity_check` is `ok`, and a raw `x'` key opens. A wrong passphrase, a flipped byte, and a swapped page fail authentication. `saveSqlCipher` replaces the whole file and is not the rollback journal. WAL files, SQLCipher 1–3, rekey, a plaintext header, and auto-vacuum with the reserve are unsupported. `exportImage` on the inner database is the decrypted image. `openInMemory` and `openDatabase` do not call the codec. The CLI comparison skips when `sqlcipher` is not on `PATH` |
| Familiar open names | File open creates a missing database | `openInMemory` in `sqlite_plus.dart` calls `MutableSqliteDatabase.create` with the same `pageSize` and `encoding`. `openDatabase` writes a missing database file as an empty image and a missing `-journal` as an empty file, then calls `DatabaseOwner.open`. An existing database file is not replaced. A zero-length existing file is left untouched and the open fails with `StateError`. `directoryEntriesDurable` defaults to true. Passing false writes nothing and throws `UnsupportedError` before an isolate starts. `wal: true` does not create a database or a `-wal` file. A missing `-wal` beside an existing database is `StateError`. A missing database opened with `wal: true` is `FileSystemException`. `DatabaseOwner.open` still requires the files to exist. `insert`, `query`, `update`, `delete`, `transaction`, and `batch` are on the owner. `query` reads one table into maps. `rawQuery` runs SQL and returns maps. Integers in those maps and insert ids are `BigInt`. An `int` argument is stored as an integer. `version` runs `onCreate` when the stored version is 0, `onUpgrade` when it is older, and `onDowngrade` when it is newer, then stores `user_version` in that same transaction. `client.query` still returns a `QueryResult`. `execute` on the owner still returns a `MutationResult`. A rejected page size or encoding throws `ArgumentError` from both memory names. `directoryEntriesDurable` remains a caller attestation, not a power-loss result |
| Browser storage | Items 77–82 verified subset | `openBrowserStorage` tries OPFS, then IndexedDB database `sqlite_plus` version 1 object store `files`, through `dart:js_interop`. Production dependencies include neither WASM nor native SQLite. The caller reads `canRead`, `canWrite`, `durabilityPromised`, and `placement`. Memory and browser placements both set `durabilityPromised` to false, and a browser flag with that field true is rejected. A missing interface, including the Linux stub and a null probe, returns a new empty `MemoryStorageBackend`. A throwing probe propagates. The round trip is `MemoryBrowserByteStore`: close then open returns the saved row. That store is an in-process map, not OPFS, and power loss is not claimed. `dart compile js tool/browser_storage_compile.dart` compiles the web file and does not execute it. The Chrome page is a separate row. `BrowserDatabaseConnection` saves through the public ORM API, and `where(MappedField.equalTo(...))` returns the row after close and reopen |
| Linux x64 | Executed | Dart 3.13.7. Format and fatal-info analysis passed for the `0.1.3` package runs. The engine suite passed 10596 tests with the pinned SQLite CLI present. The ORM suite passed 185 tests. The generator suite passed 58 tests for `0.1.3`. A later generator-only run passed 60 tests. The engine and ORM suites were not re-run for the package scan. The SQLCipher 4 revision passed 10607 engine tests on Dart 3.13.7, Linux x64, and `dart analyze --fatal-infos` passed. The ORM and generator suites were not re-run for that codec. The example projects were not re-run for `0.1.3`. These counts are Linux x64 only. The pub.dev API lists `sqlite_plus` and `sqlite_plus_orm` `0.1.3` as latest, and `sqlite_plus_generator` `0.1.4` as latest. A package page can take up to 10 minutes to show that version. The Arabic and vec revision passed 10609 engine tests, 188 ORM tests, 70 generator tests, 3 Arabic tests, and 4 vec tests on Dart 3.13.7, Linux x64. The combined documents, Arabic, and vec tree passed 190 ORM tests, 78 generator tests, 3 Arabic tests, and 4 vec tests on Dart 3.13.7, Linux x64. `dart format` and `dart analyze --fatal-infos` passed for those packages. The engine sources match the revision that passed 10609 tests, and that suite was not re-run. macOS, Windows, Android, iOS, and pub.dev were not run for this revision. This tree has not been uploaded |
| 10,000-row scenarios | Linux x64 AOT | `benchmark_results/scenarios_10k_linux_x64.json`. Rows 10000, samples 3, ceiling 10000. `sizes_not_run` is `[100000,1000000]`. SDK `3.13.7 (stable) (Thu Oct 22 14:28:57 2026 -0700) on "linux_x64"`. Hostname `cursor`. OS `Linux 6.12.94+ #1 SMP PREEMPT_DYNAMIC Mon Oct 19 22:12:29 UTC 2026`. Runtime `AOT executable`. Cold is the first measured SQL query after the fill in the same process. Warm is the next repetition of that query. Population variance is the integer floor of `sum((sample - mean)^2) / sample_count`. Rows per second is `(rows_touched * 1000000) ~/ microseconds`. Memory SQL insert microseconds `[2601012,2518356,2478439]`, rows per second `[3844,3970,4034]`, variance `2605502394`. Memory SQL point cold `[3699,846,594]`, point warm `[1111,437,418]`, range cold `[66375,50091,48456]`, range warm `[71440,53338,51313]`, update `[737057,663964,693884]`, delete `[790531,535159,515625]`, image bytes `[98304,98304,98304]`. Memory ORM track `[7784,5962,11470]`, save `[2934430751,3092578591,2700874993]` at 3 rows per second, point cold `[552,633,3074]`, point warm `[441,450,524]`, range cold `[151407,165494,221424]`, range warm `[140809,139628,147875]`, update `[713464555,644367619,642860919]` at `[0,0,0]` rows per second, delete `[639607004,680642252,602419455]` at `[0,0,0]` rows per second, image bytes `[102400,102400,102400]`. File SQL ran: insert `[1941990,1996109,2015981]`, point cold `[573,648,606]`, point warm `[586,521,404]`, file bytes `[98304,98304,98304]`, journal bytes `[8720,8720,8720]`. Peak RSS `220463104`. The ORM image includes `_sqlite_plus_orm_model`. `directoryEntriesDurable` true is an attestation, not a power-loss result. This is not macOS, Windows, Android, iOS, or a native SQLite comparison. No earlier binary was measured, so no delta is claimed. The ORM batch save row is a later measurement of one `saveChanges` |
| ORM batch save | Linux x64 AOT | `benchmark_results/orm_save_batch_linux_x64.json`. Generated-key notes with title, body, pinned, updated, and tint. Samples 3. Sizes 1000 and 10000. Ceiling 10000. SDK `3.13.7 (stable) (Thu Oct 22 14:28:57 2026 -0700) on "linux_x64"`. Hostname `cursor`. OS `Linux 6.12.94+ #1 SMP PREEMPT_DYNAMIC Mon Oct 19 22:12:29 UTC 2026`. Runtime `AOT executable`. Rows per second is `(rows_touched * 1000000) ~/ microseconds`. Population variance is the integer floor of `sum((sample - mean)^2) / sample_count`. For 1000 rows, ensureCreated microseconds `[4521,1691,1631]`, track `[1066,731,735]`, save `[116381,100751,102062]`, save rows per second `[8592,9925,9797]`, save variance `50116598`, image bytes `[65536,65536,65536]`. For 10000 rows, ensureCreated `[1670,1895,1928]`, track `[7677,7531,7788]`, save `[1296964,1305441,1291381]`, save rows per second `[7710,7660,7743]`, save variance `33412557`, image bytes `[557056,557056,557056]`. Peak RSS `120561664`. `scenarios_10k_linux_x64.json` is a different workload and is not a delta for these samples. This is not macOS, Windows, Android, iOS, a phone, or a native SQLite comparison. This file was measured again after resident rows. Linux `dart test` for `sqlite_plus` printed 10500 passed and for `sqlite_plus_orm` printed 176 passed. The generator suite was not re-run |
| Resident saves and deletes | Linux x64 AOT | `benchmark_results/resident_ops_linux_x64.json`. Generated-key notes with title, body, pinned, updated, and tint. Samples 3. Separate saves of 100 and 1000 call `saveChanges` once per note and reopen the context, then export once. Delete-one is one row among 1000. Delete-all is 1000 and 10000. Ceiling 10000. SDK `3.13.7 (stable) (Thu Oct 22 14:28:57 2026 -0700) on "linux_x64"`. Hostname `cursor`. OS `Linux 6.12.94+ #1 SMP PREEMPT_DYNAMIC Mon Oct 19 22:12:29 UTC 2026`. Runtime `AOT executable`. Separate 100 save microseconds `[29936,30029,26834]`, rows per second `[3340,3330,3726]`, variance `2204342`, export `[7741,7768,7903]`, image bytes `[20480,20480,20480]`. Separate 1000 save `[270601,273341,274021]`, rows per second `[3695,3658,3649]`, variance `2185155`, export `[75242,73071,73519]`, image bytes `[65536,65536,65536]`. One delete among 1000, save `[26700,25815,25780]`, export `[72327,73403,72295]`, image bytes `[65536,65536,65536]`. Delete-all of 1000, save `[51755,48187,50418]`, rows per second `[19321,20752,19834]`, variance `2166172`, export `[318,315,316]`, image bytes `[12288,12288,12288]`. Delete-all of 10000, save `[1662591,1682367,1700757]`, rows per second `[6014,5944,5879]`, variance `242880648`, export `[364,371,335]`, image bytes `[12288,12288,12288]`. Peak RSS `221724672`. `orm_save_batch_linux_x64.json` and `scenarios_10k_linux_x64.json` are different workloads. This is not macOS, Windows, Android, iOS, a phone, or a native SQLite comparison. One delete still rewrites the image when it is exported |
| macOS | CI succeeded for head 7afaaba | This environment is Linux. GitHub Actions run [40538509306](https://github.com/MohammedAsaadAsaad/sqlite_plus/actions/runs/40538509306) passed format, fatal-info analysis, and `dart test` for all three packages on `macos-latest` with Dart 3.13.7. That job's own counts are 10490 engine tests passed with 6 skipped, 169 ORM tests, and 53 generator tests. The six skips are the pinned CLI integrity tests. Those counts are macOS for commit `7afaaba` only. Run [40494640309](https://github.com/MohammedAsaadAsaad/sqlite_plus/actions/runs/40494640309) for commit `e320528` passed 10490 engine tests with 6 skipped, 167 ORM tests, and 53 generator tests. Heads after `7afaaba` do not have a macOS result yet |
| Windows | CI passed for head 7afaaba | Run [40494640309](https://github.com/MohammedAsaadAsaad/sqlite_plus/actions/runs/40494640309), head `e320528`, passed ORM (167) and the generator (53). The engine job printed 10489 passed, 1 failed, and 6 skipped. The failure was `database_owner_test.dart` tearDown `PathAccessException` errno 32. Run [40538509306](https://github.com/MohammedAsaadAsaad/sqlite_plus/actions/runs/40538509306), head `7afaaba`, passed all three packages on `windows-latest` with Dart 3.13.7. That job's own counts are 10490 engine tests passed with 6 skipped, 169 ORM tests, and 53 generator tests. The six skips are the pinned CLI integrity tests. `database_owner_test.dart` "stale shared-memory and missing sidecars fail without creation" passed. These counts are Windows for `7afaaba` only. Heads after `7afaaba` do not have a Windows result yet |
| Android | Executed on an API 35 x86_64 emulator | Flutter 3.47.8, Dart 3.13.7, debug APK, image `system-images;android-35;aosp_atd;x86_64`, emulator 37.2.12.0, `accel off`. `ro.build.version.release` is 15, ABI `x86_64`, model `Android ATD built for x86_64`, fingerprint `Android/sdk_slim_x86_64/emu64x:15/AE3A.240806.019/12368160:userdebug/test-keys`. Logcat at 2026-10-27 18:04:23.330: memory cards=1, title `Kept Garden`, pages 320, highlight `a garden [kept] in the margin`, finite bm25, R-tree place 1, user_version 7 after reopen, image 40960 bytes; ORM insert 2, update 1, idle 0, title `Kept Garden Revised`, revision 1; `DatabaseOwner` file version 7 and title `Kept Garden` under the app cache. The line is `packages/sqlite_plus/tool/android_probe_api35_x86_64.log`. Nested KVM hit `kvm_arch_vcpu_create`, so this run used software CPU. This is one debug APK on that image. It is not a release AOT run, not a physical device, and not iOS |
| Margin notes | Release APKs on the same API 35 x86_64 emulator | `examples/notes` is a Flutter application on the ORM. The first release package followed a Linux `flutter test` of 6 tests: four store tests, including a save that reopens from the image, and two widget tests. That package was a fat APK, sha256 `a09263e40b4b0053de152610b0ea15ca178b0371b315c698332d22508f930f15`, application id `dev.sqliteplus.margin_notes`, signed by the Android debug certificate. `adb install` succeeded. Logcat `Displayed dev.sqliteplus.margin_notes/.MainActivity` at 2026-10-28 04:11:48.895 on the emulator clock, which was UTC, so 06:11:48 Asia/Hebron. A note titled `Kept` with body `Garden` was saved from the editor and was still present after `am force-stop` and a new start. `flutter build apk --split-per-abi --release` then wrote three packages. The copies in `examples/notes/dist` now include resident rows, one `DELETE` for delete-all, and the live measurements page: `margin-notes-arm64-v8a.apk` 19932467 bytes, versionCode 2001, sha256 `d00defb81b1738895a6393ae09e312c1d5e1e3cade0b0927d5f4e735a6b28a3c`; `margin-notes-armeabi-v7a.apk` 17482893 bytes, versionCode 1001, sha256 `fa3af6ff193d6e39dc433b508e0353b083ee064d2f55743c71ae716c2b1383f8`; `margin-notes-x86_64.apk` 21489466 bytes, versionCode 4001, sha256 `23eac4b2e30a237116440ddaab14c6281369082809874a4a79254607f523fe1e`. The arm64 library contains `live-metrics`. These three packages were not installed on a device. An earlier x86_64 package was installed: `adb install -r` succeeded, and logcat `Displayed` at 2026-10-28 05:03:34.045 emulator UTC, so 07:03:34 Asia/Hebron. The tools screen showed the random-insert count, the transaction switch, delete-all, database details, and VACUUM. The details page showed `/data/user/0/dev.sqliteplus.margin_notes/app_flutter/margin.db`, 3 pages, the `notes` table, and the note `Kept`. Linux `flutter test` for the resident-row revision passed 14 tests, including one-transaction insert, separate saves, delete-all, VACUUM, the store isolate path, and the live measurements page while a job is marked running. Same image, emulator 37.2.12.0, `accel off`, fingerprint `Android/sdk_slim_x86_64/emu64x:15/AE3A.240806.019/12368160:userdebug/test-keys`. This is not a physical device and not iOS. A later English build, launcher Margin, was not installed: `margin-notes-arm64-v8a.apk` 19997995 bytes, versionCode 2002, sha256 `ae7a1dc46cc33476398fbdb80c6e5625440b8473e7fec8f478592e0471dbc73f`; `margin-notes-armeabi-v7a.apk` 17548421 bytes, versionCode 1002, sha256 `69b004720dc0d4041f28edaf2590ca0a5f224d857006d2eb5214ecbc994e7aae`; `margin-notes-x86_64.apk` 21489458 bytes, versionCode 4002, sha256 `49b46413b93f36362ba3c98875b7e68a70a4ba3ab7c9d85877825d8b0d8c8961`. Linux `flutter test` for that revision passed 14 tests. A later arm64 package from the changed-page engine, `margin-notes-arm64-v8a.apk` 19997995 bytes, versionCode 2003, sha256 `97569a908d994269899bf43d9f7f9d5c5d9856ab728fb67b65aa678329131aeb`, followed `flutter analyze` with no issues and `flutter test` with 14 tests. It was not installed here. A later build of the redo engine, after `flutter analyze` with no issues and `flutter test` with 14 tests, replaced the three Margin packages. They were not installed here. `margin-notes-arm64-v8a.apk` 19997995 bytes, versionCode 2004, sha256 `ba72c0265fcbcf827b5469f79afc73bb3c3c9e088898eaeca42cdcd0d18d6620`; `margin-notes-armeabi-v7a.apk` 17613957 bytes, versionCode 1004, sha256 `bc1934543c1bb01fb6bd06cfd09a42dba0f8133c7cd0a1533b4aee9364ae013c`; `margin-notes-x86_64.apk` 21554994 bytes, versionCode 4004, sha256 `c304e3766d0a93a31781612eb1f3a1bda98b44d8e6f8b08d247120807433ba00`. Margin still stores `margin.db` as an `exportImage` snapshot. |
| Spatial geometry | Pure Dart package on sqlite_plus 0.1.5 | `packages/sqlite_plus_geo` 0.1.0 registers spatial SQL and stores EWKB in ordinary BLOB columns. The spatial index is the engine `rtree` virtual table. Stored boxes are expanded to enclosing float32 so the index cannot drop a geometry the exact predicate would keep. `GeoSession.search`, `nearest`, and `join` read that index once and then apply the exact predicate. `EXPLAIN QUERY PLAN` does not mention the spatial index. `SpatialPlan.describe()` does. Dart 3.13.7, Linux x64: `dart format --output=none --set-exit-if-changed .` passed, `dart analyze --fatal-infos` reported no issues, and `dart test` passed 42 tests at 15:19 Asia/Hebron on 4 November 2026. The example analyzed clean, its one test passed, and `dart run bin/main.dart` printed Clinic, North, 2, 2.0, and true. One benchmark of 1,000 uniform points, seed 20261104, is `packages/sqlite_plus_geo/benchmark/results/linux_x64_1000.json`, measured at 15:16 Asia/Hebron. Indexed insert was 27899442 µs. Unindexed insert was 3416027 µs. Indexed query samples were 21524, 23053, 24984, 34426, and 36254 µs, median 24984, with 4 candidates. Unindexed query samples were 8341, 8967, 9898, 10398, and 10694 µs, median 9898, with 1000 candidates. Both returned 4 rows. RSS after the process was 365453312 bytes and is not a sampled peak. Sizes 10000, 100000, and 1000000 were not run. No speedup is claimed. EPSG:4326, EPSG:3857, and WGS84 UTM zones 32601–32660 and 32701–32760 are implemented. Another datum throws. This is not an OGC, PostGIS, SpatiaLite, or GeoPackage certification. Shapefile, KML, GPX, FlatGeobuf, and GeoPackage are not implemented. The engine sources were not changed. The arm64 browser package remains versionCode 20 and does not include this package. macOS, Windows, Android, and iOS were not run. M9 stays unchecked. B5 stays unchecked. Item 108 stays open. This is not a full SQLite claim This tree depends on sqlite_plus ^0.1.7 and sqlite_plus_orm ^0.1.7. |
| Product catalog | Linux Flutter tests and one debug run | `examples/product_catalog` embeds `arabic_products_10k.txt` and `english_products_10k.txt`, 10,000 names each. The first launch loads both lists, builds the keyword index, and saves the database image in the app's private files directory. Later launches open that file. Setup commands stay in the top menu. Load and index record elapsed time, the database image before and after, and process RSS. Search records its duration and pages twenty hits at a time. The resource sample is timed separately. Keyword search uses `SearchTextAnalyzer(stemArabic: true)`. There is no embedding model. Flutter 3.47.9, Dart 3.13.7, Linux x64: `flutter analyze --fatal-infos` reported no issues and `flutter test` passed 12 tests on 5 November 2026. Keyword hits are resolved with one primary-key `IN` list. On this machine, JIT and not a phone, 20,000 products and the query `بسكويت` returned 493 hits in 405 ms after `exportImage`, then 359 ms. Reopening that image took 296 ms and then 276 ms. The Arabic language filter took 295 ms and also returned 493 hits. `indexTable` in that process took 36558 ms and the image was 4993024 bytes. The same query on 1,000 Arabic names took 8869 ms and then 8437 ms before that mapping change. `packages/sqlite_plus` `dart test` passed 10611 tests. `packages/sqlite_plus_search` `dart test` passed 62 tests. These search times are not a phone sample. Load, index, search, and the resource sample run on a background isolate. Inserts commit every 1,000 products. `indexTable` reads an ordinary source 1,000 rows at a time and can report progress. `dart analyze --fatal-infos` and `dart test` in `packages/sqlite_plus_search` reported no issues and passed 62 tests, including a 1,001-row progress check. A debug `flutter run -d linux` compiled from the append-engine working tree loaded 20,000 rows and searched. The Arabic query showed 20 of 493 hits. That screen's search card read Time 673.840 ms, image 3.50 MB before and after, RSS 585.75 MB to 643.35 MB, and peak RSS 751.64 MB, at about 14:25 Asia/Hebron (UTC+2). That is one debug sample, not an AOT benchmark of this branch. Each result page loads 20 names. The line says how many this page loaded out of the full count, and the time of that page. Previous and next run the search again. `flutter test` passed 11 tests, including that page change. `flutter build apk --release --target-platform android-arm64` at 16:19 Asia/Hebron (UTC+2) on 5 November 2026 wrote `examples/product_catalog/dist/product-catalog-arm64-v8a.apk`, 19751513 bytes, sha256 `309313debceaab98d519ebc419b578996e5a8810592d68710b84d8196ddcab6e`. `aapt dump badging` reports package `dev.sqliteplus.product_catalog`, versionName `0.5.1`, versionCode `6`, minSdk `24`, targetSdk `36`, compileSdk `36`, application-label `Product catalog`, and native-code `arm64-v8a` only. Both product lists and the IBM Plex Sans Arabic fonts are in the archive. The release build is signed with the Android debug certificate, SHA-256 `f0cc4aecf5b1af9dbd2d0cae5d319fe4c00762a67fafdf8b8a5cee8e1d318b60`. The package was not installed on a device or an emulator. Those 405 ms and 359 ms samples, and the 472.000 ms page on the 0.5.1 phone build, are the locked baseline: one FTS leaf per product. Two or more documents are now packed by term into leaves of at most 4050 bytes, with the first term stored in the idx row and document lengths in one `${fts}_doclen` blob. A positive AND/OR of whole terms reads the covering leaves and ranks those hits. One document keeps the previous leaf bytes. An older catalog image with more than one empty idx term is rebuilt once on open and saved. A one-document image is left alone. On this machine, AOT and not a phone, `dart compile exe` of `packages/sqlite_plus_search/benchmark/catalog_lookup.dart` indexed 20,000 products in 46879988 µs. The image was 3387392 bytes and held 347 leaves. Query `بسكويت` returned 493 hits, 20 shown, in 26967 µs, then 20819 µs, and 25663 µs at offset 320. The raw `MATCH` took 18861 µs. `biscuit` took 19717 µs, 25481 µs, and 25621 µs, and its raw `MATCH` took 20249 µs. Insert took 819240 µs. Those AOT searches are under 50 ms. A JIT run of the same program had a first `بسكويت` search of 54429 µs, so this is not a claim that every JIT sample is under 50 ms, and the phone was not measured again. Pinned SQLite 3.53.1, source id `2026-05-05 10:34:17 c88b22011a54b4f6fbd149e9f8e4de77658ce58143a1af0e3785e4e6475127e9`, opened that image: `PRAGMA integrity_check` returned `ok`, the FTS5 `integrity-check` command completed, and `MATCH` of `"بسكويت"` and `"biscuit"` each returned 493 rows. `packages/sqlite_plus` `dart analyze --fatal-infos` reported no issues and `dart test` passed 10613 tests. `packages/sqlite_plus_search` `dart analyze --fatal-infos` reported no issues and `dart test` passed 62 tests, including the pinned external-content check. `flutter build apk --release --target-platform android-arm64` at 16:58 Asia/Hebron (UTC+2) on 5 November 2026 wrote `examples/product_catalog/dist/product-catalog-arm64-v8a.apk`, 19817049 bytes, sha256 `66e14efeebfd7e33a93c7f8c6b4cb504213deb1071a48e012958b2de6995f165`. `aapt dump badging` reports package `dev.sqliteplus.product_catalog`, versionName `0.5.2`, versionCode `7`, minSdk `24`, targetSdk `36`, compileSdk `36`, application-label `Product catalog`, and native-code `arm64-v8a` only. The release build is signed with the Android debug certificate. One arm64 phone, at 17:11 Asia/Hebron (UTC+2) on 5 November 2026, showed `20 of 493 matches · 47.236 ms` for `بسكويت` on page 1 of 25, with score 3.965. This environment did not install the package. After merging unique-key append into that packed index, the same Linux x64 AOT catalog program indexed 20,000 products in 12589506 µs. The image was 3391488 bytes and held 347 leaves. `بسكويت` returned 493 hits and 20 names in 27971 µs, then 28013 µs, and 25379 µs at offset 320. Raw `MATCH` took 15033 µs. `biscuit` took 20282 µs, 26254 µs, and 20635 µs. Raw `MATCH` took 16533 µs. A term-packed leaf is rebuilt as a whole on the next edit, so the idx term stays aligned with the leaf. iOS, macOS, Windows, and a browser build were not run. |
| Database browser | Linux tests plus one arm64 release APK | `browser/` is a Flutter program on `MutableSqliteDatabase`. It is not a workspace member. Open uses the picked file bytes and `fromImage`. Save writes `exportImage()`. A WAL image is rejected with `Writer requires a complete rollback-format database image`. The schema list omits `sqlite_%`. A table page is 50 rows. A cell edit and a delete use `rowid`. `WITHOUT ROWID` stays readable and is not edited from the cell dialog. One statement runs at a time. Flutter 3.47.9, Dart 3.13.7, Linux x64: `flutter analyze --fatal-infos` reported no issues and `flutter test` passed 59 tests at 15:35 Asia/Hebron on 4 November 2026, eighteen session tests, one completion test, two model export tests, five course tests, four Linux file tests, two graph-layout tests, and twenty-seven widget tests. The sample grid shows Kept Garden, 320 pages, and `Memory · unsaved`. Creating `books` reports `0 changed`, one insert reports `1 changed`, and the cell edit stores 321. `flutter build linux` was not run: this machine has CMake and Clang and does not have `gtk+-3.0` or Ninja. The structure tree is one column, with folders Tables, Indices, Views, and Triggers. A column shows a type symbol, the declared length such as `160` for `NVARCHAR(160)`, and PK when it is a key. A foreign key is a line under that column, `→ artists.ArtistId`, including ON UPDATE or ON DELETE when the action is not NO ACTION. An index row shows its columns, `IFK_AlbumArtistId (ArtistId)`. The rows page no longer shows those links. This placement is in the Linux tests. The versionCode `20` package shows those links in the schema list. The side list does not repeat the column definition. That definition is on the open table, from the create-statement button. This shorter list is in the Linux tests. The versionCode `20` package shows that shorter list. Each column header opens A to Z, Z to A, and a search of the whole table. Sort is `ORDER BY` with `COLLATE NOCASE`. Search is `instr(lower(CAST(column AS TEXT)), ?)`, and `lower()` folds A–Z only. Clear drops that column's search and its sort. The SQL result grid has no column menu. The pager has first, previous, next, last, and go to. Statements that run are listed on the Log tab, not on the SQL page. The list keeps the latest 12 statements. The Log tab is in the Linux tests. The versionCode `20` package still shows that list on the SQL page. A page uses `browse` and reads one extra row. A full page of 50 leaves the exact count unknown until `countRows`. That count is kept until a write. The grid builds rows as they scroll. The SQL editor is a JetBrains Mono code view that formats at a newline, a comma inside parentheses, a balanced `)` or `;`, and a space after a clause keyword. `SEL` stays unformatted. The popup lists only the tokens that can follow the written text, sits beside the caret, and closes on a tap outside it. A column suggestion shows its declared type, such as `INTEGER` or `TEXT`. Deleting a row asks first, and Cancel leaves the row. A statement whose first word is `DELETE` or `DROP` asks before it runs. These warnings and the type chip are in the Linux tests and in the versionCode `20` package. Dart classes writes one `@DbEntity` class per ordinary table, with `@DbColumn`, `@DbKey`, and a one-column `@DbReference`. Each class is its own card. How to use is closed until opened, and then the four steps say to save the file under `lib/` (for example `lib/models.dart`, with every related class in that one library), add `sqlite_plus_orm` and `sqlite_plus_generator`, run `dart run sqlite_plus_generator` from the package root, and open `lib/sqlite_plus_migrations.g.dart`. A virtual table, its internal tables, a view, a trigger, and a foreign key of several columns stay in comments. A table with no PRIMARY KEY becomes a class whose key is the SQLite rowid: `BigInt?` with `@DbKey(generated: true)`. If a column is already named `rowid`, the key name is `oid`, then `_rowid_`. A WITHOUT ROWID table with no detected primary key, and a table that already uses all three names, stay in comments. Adopting that table does not rebuild it. This rowid class is in the Linux tests. The versionCode `20` package still leaves a table with no primary key in a comment. The rest of this export is in the Linux tests and in the versionCode `20` package. Reopening the schema drawer scrolls so the selected object is in view. That scroll is in the Linux tests. The versionCode `20` package includes that scroll. The cell editor follows the declared type: an integer has a stepper, a real has a decimal field, text is multiline, a boolean stores 1 or 0, and a date or time can be picked. A `NOT NULL` column has no NULL switch. A blob value reports its length and is not edited in the dialog. The pages cell shows `INTEGER`, and the stepper changes 320 to 321. `SEL` offers `SELECT`. `SELECT title` offers `FROM` and `AS`. `FROM` offers tables, `books.` offers that table's columns, and text inside quotes offers nothing. A read with no outer `LIMIT` is fetched 50 rows at a time through `browse` with `LIMIT 51 OFFSET n`. A statement that already has an outer `LIMIT` keeps that bound, and the grid pages those rows. The create-statement dialog formats each column onto its own line and shows it in a JetBrains Mono code view with line numbers. A phone-width SQL page keeps the statement on a Query screen and the rows on a Result screen, and Run switches to the result. Create table and Create index open a form and apply the statement without opening the SQL editor. One marked key is a column primary key, and several keys become a table-level primary key. Graph pans across the whole board, zooms from 0.45 to 2.6 with a pinch, the plus and minus buttons, or Ctrl or Meta with the wheel, and a table can be dragged. The board does not show an instruction paragraph. Choosing a column disables every column that cannot be the parent key and highlights each key column on another table. A parent is the only primary key, a one-column unique index, or `UNIQUE` on that column. A primary key of several columns is not a single-column parent. A column that already references another table leaves no parent available. In the row grid, a column that references another table has a button in its header. The button loads the rows of that table which match the values on this page and shows that one table directly under the column. Opening another column replaces it. When the column references more than one column, the form asks which one the rows should use. This related table is in the Linux tests. The versionCode `20` package includes that related-rows button. Tapping the chosen column again clears it. The menu item Close database returns to the home screen. Unsaved changes ask first. These graph and close behaviors are in the Linux tests and in the versionCode `20` package. Card positions are written to `graphs.json` in the app data folder, keyed by the database path or content URI. Opening that file again restores them. A table that no longer exists is dropped, and a new table is placed beside the ones that remain. Column changes do not move a card. A memory database has no path, so its arrangement is not stored. The layout is not written into the database file. This file is in the Linux tests. The versionCode `20` package does not include it. On a wide window the schema rail starts at half the width and the divider can be dragged. This rail is in the Linux tests. The versionCode `20` package uses a fixed rail. Tapping a column, then a column on another table, asks for confirmation before writing. Confirming rewrites that table so the selected column references the parent when the parent column is a primary key or unique, copies the rows, and creates the indexes and triggers again. A failure rolls the transaction back. A parent that is not a key is refused, and nothing is written. An existing column is not rebuilt into a primary key. The SQL editor font does not inherit the theme letter spacing, so the caret and the selection sit on the highlighted glyphs. At `events` in `CREATE INDEX idx_name ON events (` the caret and the glyph share the same horizontal position. A running statement paints a white card titled Running on the root overlay, above the schema drawer, with the statement and an indeterminate progress bar, and waits until that card has been painted before the work starts. Add column opens a form on an existing table. The form groups the column, its rules, and an optional reference, and Cancel and Add stay in view. It takes the name, type, NOT NULL, a constant default, and an optional reference. Text with a length is `VARCHAR(n)`. An integer with a digit count is `INTEGER(n)`. Real and numeric take digits and decimal places, such as `REAL(10, 2)`. A size that is not a whole number cannot be saved. This form is in the Linux tests. The versionCode `20` package includes this sized form. A `NOT NULL` column without a default is refused, because the rows already stored need a value. A reference leaves those rows null. An index page counts every cell in that index, including a key promoted onto an interior page, and reports the pages that walk reaches times the page size. An empty index is 0 entries. Three hundred rows report 300 entries, and a partial index `WHERE value > 0` on that table reports 299. Create table, Add column, and Create index are plus buttons beside Tables, each table, and Indices. The new-table form puts each column on a card. The launcher label is `SQLite Browser`, and the open file is the line under that title. New, Open, and Save are in the more menu, with their icons, so the title keeps its width. On a 420-wide window the title `SQLite Browser` is fully visible. This menu is in the Linux tests. The versionCode `20` package keeps New, Open, and Save in the more menu. The launcher mark is a cream field, an emerald database cylinder, and a feather, and the adaptive background is `#FFF6F1E6`. A result is a colored card: red for an error, emerald for a saved change, and blue for a row count. Dismiss clears it. The texts `0 changed` and `1 changed` stay. With no database open, the first screen offers Open and the recent files. A readable path is opened from that path; a phone URI that cannot be read later uses a copy kept with the list. Android registers VIEW for sqlite mime types and for `.db`, `.sqlite`, `.sqlite3`, and `.db3`. `flutter build apk --release --target-platform android-arm64` replaced the package at 12:33 Asia/Hebron on 4 November 2026. `aapt dump badging` reports package `dev.sqliteplus.sqlite_plus_browser`, versionName `1.0.0`, versionCode `20`, minSdk `24`, targetSdk `36`, compileSdk `36`, application-label `SQLite Browser`, and `native-code: arm64-v8a`. The archive is 21118287 bytes, sha256 `d891c7e212d7aec9deebef12ec4d7b98cb3677663d422ce5de82356033f5f877`. `lib/arm64-v8a` contains `libapp.so` and `libflutter.so`. The release build is signed with the Android debug keystore. This package was not installed on a device or an emulator, so the file chooser was not observed. iOS, macOS, and Windows were not launched. Learn SQL is six chapters and sixteen lessons on this engine. A chapter lists its lessons under one icon, and its quiz opens after those lessons are passed. Each lesson part explains one idea, shows the example with `formatSql` and the SQL editor colors, and asks one question before the next part. The lesson then asks review questions, and the writing step uses the SQL editor, including its suggestions. Passing the first lesson opens Filtering rows and leaves the lesson after that locked. The next chapter stays locked until the chapter quiz is passed. An older `course.json` without version 2 is ignored. `SELECT ` suggests `title` with type TEXT. `flutter analyze --fatal-infos` reported no issues and `flutter test` passed 59 tests on 6 November 2026. A chosen answer is orange until Check answer, then green when it is right and red when it is wrong. The correct choice is also marked green after a wrong check. `flutter build apk --release --target-platform android-arm64` wrote the package at 15:43 Asia/Hebron on 6 November 2026. `aapt dump badging` reports versionName `1.0.0`, versionCode `22`, minSdk `24`, targetSdk `36`, compileSdk `36`, application-label `SQLite Browser`, and `native-code: arm64-v8a`. The archive is 21381387 bytes, sha256 `4c21deb88a1c0329e8d1783b5ec377028b159d7488ec0281d0076f7dca82ba04`. The release build is signed with the Android debug keystore. This package was not installed on a device or an emulator. The versionCode `20` package is the earlier archive. On Linux, starting the program writes a desktop entry and a MIME package under the user data directory. `application/vnd.sqlite3` and `application/x-sqlite3` open in SQLite Browser, including `.db`, `.sqlite`, `.sqlite3`, and `.db3`. A path on the command line opens that database. `desktop-file-validate` accepts the entry, and `update-mime-database` records those globs. This registration is in the Linux tests. The versionCode `20` archive was not rebuilt after it. `file_picker` 8.3.7 still declares compileSdk 34, and the browser Gradle file raises every Android library to 36 so the Flutter lifecycle library can link. This is not the notes CSV or plot work, so B5 stays unchecked. This is not a full SQLite file browser |
| Bench memory and file pairs | One arm64 phone sample, versionCode 2009, faster on every Bench operation | `examples/compare` runs every operation twice. Memory opens sqflite with `:memory:` and `singleInstance: false`, and sqlite_plus with `MutableSqliteDatabase`. File opens sqflite on `bench-native.db`. sqlite_plus file opens `bench-sqlite-plus.db` with `RollbackJournalPager` in the bench isolate. The bench flushes an empty image and an empty journal, then passes `directoryEntryIsDurable: true`. That flag is the caller attestation. It is not a power-loss result. VersionCode 2004 used `DatabaseOwner`, and a phone reported `SocketException` errno 1 on `127.0.0.1` port 44098 for every sqlite_plus file operation. Memory pairs on that phone still ran. VersionCode 2005 does not bind that socket. Its hot autocommit changes stayed in memory and `close()` did not write them. VersionCode 2006 writes an autocommit hot change through the rollback journal before the statement returns, and a transaction on `COMMIT`. VersionCode 2006 rewrote the whole image on every autocommit. VersionCode 2007 journals only overwritten pages, and a simple `UPDATE` or `DELETE` by rowid skips the planner. Those 2007 packages were not installed here. Linux `flutter analyze` reported no issues and `flutter test` passed 17 tests, including a reopen of the sqlite_plus file after separate insert and after bulk update. Those tests do not open `sqflite`. `packages/sqlite_plus`: `dart analyze --fatal-infos` passed and `dart test` passed 10514 tests. VersionCode 2006 was not installed here. `bench-arm64-v8a.apk` 19604515 bytes, versionCode 2006, sha256 `8277620f7fc8f46815bdcd2da2a657fd87f555746aa8e808ddc11b7c3d584b8e`; `bench-armeabi-v7a.apk` 17154941 bytes, versionCode 1006, sha256 `85ae690596a25e56e37404312adf106769f7ede0fe51003ef6d3e89fc961778b`; `bench-x86_64.apk` 21161514 bytes, versionCode 4006, sha256 `291c5d01040cb486ce43773d4dee0cf9b4d9e17324d24ca298f480b764815598`. The earlier 1000-row table remains native file against sqlite_plus memory. VersionCode 2007 journals only overwritten pages and syncs the journal, the database, and the journal invalidation. A phone log for that package, Asia/Hebron 12:17 on 2026-10-29, matched every checksum. File separate insert was 1.403 s against native 494.9 ms, separate update 1.671 s against 504.6 ms, bulk update 16.9 ms against 740 µs, separate delete 2.082 s against 541.4 ms, and delete all 4.6 ms against 1.6 ms. File transaction insert, search, point lookup, and VACUUM, and the memory pairs, were faster than native on that log. VersionCode 2008 appends a redo of the changed pages, syncs that log once, and writes those database pages before the statement returns. The database file is synced when the redo passes 256 KiB or the pager closes. A torn redo tail is ignored. The redo magic is not an official SQLite journal header. An in-place integer add rewrites only a leaf that does not fit. `DELETE FROM` on the bench table clears its root. An emptied non-root leaf is unlinked onto the freelist. Linux x64, Dart 3.13.7, JIT, not AOT and not a phone, one sample of 1000 `bench` rows: memory insert 26802 µs, update 28252 µs, bulk 422 µs, separate delete 13919 µs, delete all 929 µs. With `flushSync`, file insert 888231 µs, update 866649 µs, bulk 5235 µs, separate delete 812255 µs, delete all 432 µs. Without `flushSync`, file insert 69291 µs, update 85535 µs, bulk 3706 µs, separate delete 120562 µs, delete all 100 µs. After the bulk update the checksum was 1000 rows and sum 502500. After delete all it was 0 and 0. The file-sync sample counted 12031 writes and 4255 syncs. This is not a phone measurement. `packages/sqlite_plus`: `dart format --output=none --set-exit-if-changed .` passed, `dart analyze --fatal-infos` passed, and `dart test` passed 10517 tests. `examples/compare`: `flutter analyze` reported no issues and `flutter test` passed 17 tests. Those tests do not open `sqflite`. `bench-arm64-v8a.apk` 19670051 bytes, versionCode 2008, sha256 `85752b8b449977acbcfb241c8cb1833f041f624862a3094d34047429eaec83ca`. One phone sample of that arm64 package, Asia/Hebron 13:11 on 2026-10-29, matched every checksum. File separate insert was 434.3 ms against native 398.4 ms, ratio 1.09, size 108.3 KB against 36.0 KB. File separate update was 460.6 ms against 533.6 ms, ratio 0.86. File bulk update was 11.0 ms against 1.1 ms, ratio 10.41, size 88.3 KB. File separate delete was 537.1 ms against 491.3 ms, ratio 1.09. File delete all was 403 µs against 14.1 ms, ratio 0.03. File transaction insert was 101.6 ms against 128.5 ms. The memory pairs and file search, point lookup, and VACUUM were faster than native on that log. The file size includes the redo. This is one sample, and the phone model was not in the log. The same engine was then packaged for the other ABIs. `bench-armeabi-v7a.apk` 17253245 bytes, versionCode 1008, sha256 `0bfebdf11bf97c473a04a1b45067272db1985749073f70da82f1735563fbd4a7`; `bench-x86_64.apk` 21227050 bytes, versionCode 4008, sha256 `096d28b08b799ee3f730dfc8aaebdc458531886817d0dcfdd8b2b039e309547e`. Those two were not installed here. The compare tests were not re-run for this packaging step. VersionCode 2009 appends changed byte ranges, or one logical integer addend, and syncs that redo once. The database file is written when the redo passes 16 MiB or the pager closes. Restart applies the redo, so a commit is durable before the database pages are written. Opening the database bytes without the journal sees the pre-checkpoint image. The redo magic is SQREDO version 0x02 and is not an official SQLite journal header. A torn tail is ignored. A bad header throws and does not write. A bulk integer update journals the addend. A deleted cell stays in place as a freeblock. Linux x64, Dart 3.13.7, JIT, not AOT and not a phone, one sample of 1000 bench rows, each file operation on its own database: with flushSync, insert 636765 µs and 0 database writes, bulk 2330 µs and one 44-byte journal frame, delete 443518 µs. Checksums were insert 1000/500500, bulk 1000/501500, delete 0/0. Without flushSync: insert 90965 µs, bulk 222 µs, delete 115676 µs. This is not a phone measurement. packages/sqlite_plus dart analyze --fatal-infos passed and dart test passed 10519 tests. examples/compare flutter analyze reported no issues and flutter test passed 17 tests. Those tests do not open sqflite. bench-arm64-v8a.apk 19670051 bytes, versionCode 2009, sha256 `89b8c0f1d3742272f2fedd8e2dfcc2c3a4cebc7ff47084478b977bf8fe6dd611`. bench-armeabi-v7a.apk 17286013 bytes, versionCode 1009, sha256 `2ec2f0aee1e65875e01bc5b0fa477aa303b90701a664212647e92290932d9e6b`. bench-x86_64.apk 21227050 bytes, versionCode 4009, sha256 `293896d63ec03c81425b439dee4409d97864e42e777f77a975e5a1c338294b27`. The arm64 package, versionCode 2009, has one 1000-row phone sample, Asia/Hebron 14:00 on 2026-10-29. Every checksum matched. sqlite_plus was faster on every operation. Native is first. File separate insert 326.8 ms and 162.2 ms, ratio 0.50, size 36.0 KB and 115.0 KB, sum 500500. File transaction insert 81.0 ms and 72.6 ms, ratio 0.90, size 36.0 KB and 28.4 KB. File separate update 477.6 ms and 381.2 ms, ratio 0.80, size 36.0 KB and 82.9 KB, sum 501500. File bulk update 915 µs and 246 µs, ratio 0.27, size 36.0 KB and 28.5 KB. File search 129.4 ms and 11.7 ms, ratio 0.09, size 52.0 KB and 64.7 KB. File point lookup 105.9 ms and 7.6 ms, ratio 0.07, size 36.0 KB and 28.4 KB. File VACUUM 923 µs and 13 µs, ratio 0.01, hits 1, size 36.0 KB and 28.4 KB. File separate delete 413.8 ms and 345.5 ms, ratio 0.84, rows 0, sum 0, size 16.0 KB and 603.6 KB. File delete all 773 µs and 259 µs, ratio 0.34, rows 0, sum 0, size 16.0 KB and 28.5 KB. Memory separate insert 99.0 ms and 5.0 ms, ratio 0.05. Memory transaction insert 82.1 ms and 2.1 ms, ratio 0.03. Memory separate update 92.4 ms and 10.7 ms, ratio 0.12. Memory bulk update 336 µs and 106 µs, ratio 0.32. Memory search 108.0 ms and 6.5 ms, ratio 0.06. Memory point lookup 97.7 ms and 9.6 ms, ratio 0.10. Memory VACUUM 781 µs and 10 µs, ratio 0.01. Memory separate delete 93.7 ms and 7.3 ms, ratio 0.08. Memory delete all 195 µs and 97 µs, ratio 0.50. The file size is taken before close and includes the redo. Separate delete stays large because close has not truncated the redo. This is one sample. The phone model was not in the log. The armeabi-v7a and x86_64 packages were not part of this sample. |
| ميزان bench | One release run on the same API 35 x86_64 emulator | `examples/compare` runs the same SQL through `sqflite` and through `sqlite_plus`. Linux `flutter analyze` reported no issues and `flutter test` passed 13 tests. Those tests cover the sqlite_plus side at 1, 3, and 4 rows, including the isolate entry, and the screen for a rejected count, a matching pair, a different checksum, a failed engine, measurements that stay visible during a run, and a full pass of the nine operations. They do not open `sqflite`. `flutter build apk --split-per-abi --release` on 2026-10-28 wrote `bench-arm64-v8a.apk` 19473455 bytes, versionCode 2002, sha256 `ec881d9cc8982a42b672010106a237182a40c39570e00182bdbd653b663ebad6`; `bench-armeabi-v7a.apk` 16991109 bytes, versionCode 1002, sha256 `79db3b2c6bd671a00d39ba1b156dc856d279601c2a0b83be77617deeb23b2bf4`; `bench-x86_64.apk` 20964918 bytes, versionCode 4002, sha256 `21715d0753636f7444c5247de864cefed602c3faffa65a4a5bbdc4951f3c5233`. Application id `dev.sqliteplus.engine_bench`, launcher name ميزان, debug keystore. An earlier x86_64 package, versionCode 4001, was installed with `adb install -r` and that install succeeded. Logcat `Displayed dev.sqliteplus.engine_bench/.MainActivity` at 2026-10-28 08:21:28.549 on the emulator clock, which was UTC, so 10:21:28 Asia/Hebron. The screen showed `bench-native.db` under the app documents directory and the live RSS and CPU figures. One transaction insert of 20 rows then showed نتيجة متطابقة: both engines reported 20 rows, sum 210, and 20 hits. The screen showed 262.1 ms for Android SQLite and 975.4 ms for sqlite_plus, ratio 3.72, native file 16.0 KB, sqlite_plus image 8.0 KB, and sqlite_plus export 125 µs. The log lines were stamped 08:23:14 and 08:23:16 on the emulator clock, so 10:23:14 and 10:23:16 Asia/Hebron. That is one run on this image, fingerprint `Android/sdk_slim_x86_64/emu64x:15/AE3A.240806.019/12368160:userdebug/test-keys`. It is not a repeated sample, not a physical phone, and not iOS. The versionCode 2002, 1002, and 4002 packages were not installed on a phone or on that emulator. On Linux x64, Dart 3.13.7, a JIT process that is not AOT and not a phone ran 1000 rows of `bench` twice, with no secondary index. `UPDATE bench SET n = n + 1` took 55 ms and then 52 ms and left 1000 rows with sum 501500. One `UPDATE bench SET n = n + 1 WHERE id = ?` per row took 646 ms and then 625 ms and left sum 502500. `DELETE FROM bench` took 1 ms and then 1 ms. One `DELETE FROM bench WHERE id = ?` per row took 118 ms and then 136 ms. Both deletes left 0 rows and sum 0. The arm64 and armeabi-v7a packages were not installed. A later phone log, Bench versionCode 2002, Asia/Hebron 12:50 on 2026-10-28, matched checksums on a 1000-row shape. Separate insert was 306.9 ms native and 104.6 ms sqlite_plus. Transaction insert was 67.1 ms and 99.5 ms. Separate update was 309.5 ms and 133.8 ms. Bulk update was 662 µs and 46.8 ms. Search was 98.1 ms and 573.9 ms. Point lookup was 114.3 ms and 172.2 ms. VACUUM was 1.1 ms and 62.4 ms. Deletes were not in those screenshots. The English revision, launcher Bench, was built after that log and was not installed: `bench-arm64-v8a.apk` 19604515 bytes, versionCode 2003, sha256 `d59caf7a6e974feae0ace5e632aec1220a2758b694b34bb61093e4738803a1d9`; `bench-armeabi-v7a.apk` 17105789 bytes, versionCode 1003, sha256 `7c76a676f75ac2b65cb696f5a26db61182c5bb8c38bb3117519251b68789d639`; `bench-x86_64.apk` 21095978 bytes, versionCode 4003, sha256 `a8114ec97ea6a2162a0efa22ddebe11e72c6744da0a881a2ebe50524f27a8ca4`. Linux `flutter test` for that revision passed 14 tests, including the copied log. On Linux x64, Dart 3.13.7 JIT, not AOT and not a phone, two 1000-row samples gave transaction insert 23993 µs and 23542 µs; warmed bulk-update medians 13 µs and 13 µs with checksum 1000 rows and sum 521500 after 21 increments; point lookup 26557 µs and 26452 µs; search 11809 µs and 11566 µs; VACUUM 38 µs and 50 µs with checksum 1000 rows and sum 500500. `DELETE FROM bench` was 908 µs and 951 µs on the first call, then warmed repeats of 81, 54, 29, 112, 40 µs and 203, 45, 80, 77, 69 µs. The checksum read after that delete took 23697 µs and 22037 µs and returned 0 rows and sum 0; the bench table's NOT NULL columns leave the page rebuild to that read. The bulk statement stores an addend and the next read applies it. VACUUM of this table shape does not rebuild the image inside the measured statement. The arm64 package, versionCode 2003, has one 1000-row sample, and every pair matched. Native then sqlite_plus: separate insert 514.9 ms and 6.5 ms, ratio 0.01, sum 500500; transaction insert 104.6 ms and 3.5 ms, ratio 0.03, sum 500500; separate update 508.2 ms and 247.5 ms, ratio 0.49, sum 501500; bulk update 1.3 ms and 92 µs, ratio 0.07, sum 501500; search 126.3 ms and 7.6 ms, ratio 0.06, sum 500500; point lookup 116.2 ms and 9.6 ms, ratio 0.08, sum 500500; VACUUM 1.2 ms and 9 µs, ratio 0.01, sum 500500, hits 1; separate delete 352.7 ms and 168.0 ms, ratio 0.48, rows 0, sum 0; delete all 732 µs and 105 µs, ratio 0.14, rows 0, sum 0. The phone model was not in the log. The armeabi-v7a and x86_64 packages of this build were not part of this run. This is one sample. |
| iOS | Not executed | Flutter 3.47.8 on this Linux host has no `flutter build ios` subcommand. No Mac, Xcode, or simulator was available, so no iOS binary ran |
| Chrome | Executed on Linux x64 | Google Chrome 156.0.8078.47 loaded `tool/chrome_orm.html`. The page text is `packages/sqlite_plus_orm/tool/chrome_orm_linux_x64.log`: `placement=browser`, `durabilityPromised=false`, `saved=2`, `before=kept`, `reopenBody=kept`, `result=pass`. Power loss is not claimed. This is not a macOS, Windows, Android, or iOS result |

## Query and format limits

General SQLite conformance is not claimed. See README for the current grammar.
Unsupported SQL should fail explicitly. A mutable query reads its image through a shared read-only view and does not copy the database bytes before scanning. Query results are materialized and integer
values use BigInt to retain signed-64-bit precision. Malformed UTF text is
rejected rather than emulating native SQLite's permissive decoding. The default
record bound is 16 MiB. The parser limits SQL to 1 MiB and expression nesting to
128. Floating rendering/numeric coercion beyond the pinned cases is unverified.
Multiple MIN/MAX bare-column ambiguity and unspecified row ordering are not
portable guarantees. Window execution is materialized and is not a performance
claim. Index plans use safe equality prefixes/ranges and a constraint-count heuristic;
valid STAT1 prefix cardinalities now rank eligible indexes. Two or three comma
joins with ORDER BY and stat1 counts can be reordered. A covering read skips
the table only for columns stored in the index or a rowid alias. A complete
native cost model and STAT4 sample planning remain
unsupported. `EXPLAIN SELECT 1`, constant arithmetic, a constant `WHERE`, one ordinary table scan, and one constant `INSERT` match the pinned opcode rows. A constant subquery, an integer-primary-key scan, `WITHOUT ROWID`, a virtual generated column, a typed `INSERT`, and a multi-row `VALUES` insert match the pinned opcode rows. An integer-primary-key insert and a join of two subqueries still throw. This is not a VDBE. The gap case `explain-query-plan` matches `2,0,33,'SEARCH t USING INTEGER PRIMARY KEY (rowid=?)'`. A full scan of that table is `2,0,216,'SCAN t'`. `WHERE a>1` is `2,0,196,'SEARCH t USING INTEGER PRIMARY KEY (rowid>?)'`. `EXPLAIN QUERY PLAN SELECT 1` is `1,0,0,'SCAN CONSTANT ROW'`. `EXPLAIN QUERY PLAN SELECT * FROM missing` is `no such table: missing`. Costs and addresses that were not compared are not claimed. Multi-table addresses and stat1-adjusted costs were not compared.

Byte-image reads and `ReadOnlyFileStorageBackend` do not lock or recover a sidecar. `openReadOnlyFile` holds a shared lock on database byte 0x40000002 until close, recovers a hot `-journal` or a pending `-wal` in memory, and does not modify those files. If `-shm` exists it takes one shared lock among bytes 123–127 and does not create that file. A checkpointed or recovered write version 2 image opens. Mismatched read and write versions are rejected. `browse` reads a single-table `LIMIT`/`OFFSET` window, including a bound limit and ascending `rowid` order, and stops after that window. `query` still loads its input: `SELECT` and `SELECT ... LIMIT 100000` on an 80-row table read the same number of pages, and `browse` of `LIMIT 1` reads fewer. `LIMIT 0` adds no page reads. The window, an empty offset, and a join that still uses `query` match the pinned CLI. A stored `zeroblob(16777217)` makes `query` throw `FormatException`; `browse` returns that blob, and the pinned CLI reports length 16777217 with zero endpoints. A well-formed record larger than 1000000000 bytes was not created, so the CLI length-limit text was not compared. No wall-clock timing was run. A traversal/seek may yield rows before discovering later corruption;
unvisited seek branches are not validated. Raw BtreeRecord values are physical
records: rowid INTEGER PRIMARY KEY fields are NULL and the rowId is separate.
WITHOUT ROWID uses physical primary-key-first column order. Raw traversal provides no cross-tree/freelist integrity guarantee; the bounded
PRAGMA checks below use the validated image path. Media repair is not claimed.

## Writes and durability

The image writer checks B-tree/overflow ownership and freelist coverage before
reconstruction. A single changed rowid table can reuse its pages and the
freelist. Same-length overflow updates patch the overflow bytes. Other shapes,
including a key change to an expression or partial index, still use a compact
rebuild. Compact rebuilds maintain supported indexes and schema roots.
Complete images are required, with a 64 MiB bound. A reserve of 0 keeps the
previous page geometry. A nonzero reserve rebuilds when auto-vacuum is off.
Auto-vacuum together with a reserve is rejected. Fast page patches still
require a zero reserve.
Auto-vacuum images are rebuilt with pointer maps. NONE images keep the freelist
fast path. Image mutation favors a simple atomic boundary over in-place
splits; write scaling and all native schema edge cases remain open. Unsupported schema syntax or constraints may reject access; expression/partial
indexes support the documented deterministic grammar and predicate proofs.
ALTER supports ADD/RENAME/DROP COLUMN and table renaming. Resolved view and trigger references are rewritten. A rename is rejected when a view or trigger still names a missing table (`error in view v: no such table: main.t` on the pinned CLI). DROP COLUMN matches that CLI for a primary key, a column UNIQUE, the last column, a secondary index, a table UNIQUE, a table CHECK, a generated column, a column-level foreign key, a table foreign key, and an INSERT or UPDATE target that the CLI does not resolve. Virtual tables are left out of that reparse, so an edit beside FTS5 matches the CLI. A structure-dialog rebuild (copy, drop, rename, recreate the index) passes `integrity_check` on both sides. The engine image opens in the pinned CLI. A CLI image created with `auto_vacuum=NONE` opens here. A complete auto-vacuum image whose pointer map matches its pages also opens. An inconsistent pointer map is still rejected. These snapshots are not a universal schema claim, and schema changes are never silently destructive.
Schema/index comparisons are backed by native integrity_check for the
specified snapshots, not a universal conformance claim.

DurableStorageBackend requires distinct already durably provisioned main and
journal/WAL entries, durable ordered sync, and exclusive access. The optional
file adapter opens existing regular files; directoryEntryIsDurable is a caller
attestation, not a detected property. Automatic directory provisioning, mode
switching and physical power-loss filesystem certification are unsupported.
Failed commit/checkpoint I/O poisons the pager; reopen for recovery.

DatabaseOwner owns every file handle in one isolate. Logical clients share
SendPorts and receive busy errors during another client's transaction. A
canonical-path loopback-port lease excludes other owners before opening the
main descriptor; the port carries no SQL and collisions fail closed. An exclusive
SQLite lock-byte lease blocks external SQLite connections until close. Hard-link
aliases and extra direct descriptors are unsupported because POSIX locks are
process-scoped and descriptor closes can release them.

WAL appends full images and acknowledges after sync. Checkpoint syncs WAL,
copies/syncs main, then clears/syncs WAL; restart can replay a partial checkpoint.
Existing WAL-format main and durable sidecar entries are required. Existing
-shm or unresolved rollback journals are rejected rather than deleted. This
architecture excludes external concurrent readers/writers and does not implement
SQLite's shared wal-index. Raw pager users must provide equivalent ownership.
A transaction snapshots main, temp, and one attached image in memory. Those
extra images are not a second durable journal, and one statement cannot mutate
two schemas. The compared mutable `journal_mode` results match the pin. File
`wal`, `persist`, and `truncate` are not switched, and official journal-file
bytes were not compared.

## Remaining milestones / release gates

M6's bounded main-schema engine baseline is defined separately from the remaining
SQLite targets in [ENGINE_SUPPORT.md](docs/ENGINE_SUPPORT.md). Items 51–76 add
the connection-schema, pragma, plan, and page-write subset recorded above.
DQS stays off unless a connection sets `doubleQuotedStrings`. Literal `EXPLAIN SELECT 1` matches the pinned CLI. `VACUUM INTO` matches the pinned CLI for the compared rows and errors. Page bytes of that output file were not compared. EXPLAIN bytecode for an integer-primary-key insert and a join of two subqueries stays unsupported, as does STAT4 planning. A constant subquery, an integer-primary-key scan, `WITHOUT ROWID`, a virtual generated column, a typed `INSERT`, and a multi-row `VALUES` insert match the pinned opcode rows. Incremental auto-vacuum page movement matches the compared `zeroblob` deletes. Constant arithmetic, a constant `WHERE`, one ordinary table scan, and one constant `INSERT` match the pinned opcode rows. This is not a VDBE. The compared two-database `INSERT`, `UPDATE`, and `DELETE` commit through a schema-commit record. That record is not an official SQLite master journal. Reading an auto-vacuum image and ignoring `sqlite_stat4` are the B1 subset. M7's ORM/generator gate passes for
the documented runtime/generator contract. M8 passes for the verified JSON,
virtual-table, FTS, and R-tree subset recorded above. Contentful FTS3/FTS4 writes in that subset pass the pinned CLI `integrity_check`, and `MATCH 'hello'` returns the same row that CLI returns for a file it wrote. Contentless FTS4 `content=''` matches the pinned CLI for `MATCH`, the missing content table, `SQL logic error` on a content read or a scan without `MATCH`, `constraint failed` without a docid, and `unable to validate the inverted index for FTS4 table main.f: SQL logic error`. FTS3 `content=''` is a column named `content`. Byte-identical segment bytes were not compared. Porter, trigram, detail, tokendata, locale, and the compared 2000-token FTS5 leaf match the pin. Items
77–82 record an unpromised browser-storage subset above. The round trip is an
in-process simulation, the OPFS/IndexedDB file was compiled and not run, and
power loss is not claimed. That subset does not check M9. Items 83–90 record
the Linux reprint, the Chrome page, and separate macOS, Windows, Android, and
iOS rows above. They do not check M9. Items 91–98 are the Linux x64 AOT
file `benchmark_results/scenarios_10k_linux_x64.json`: 10000 rows, three
samples, and the SQL, ORM, file, cold, warm, point, range, insert, update,
and delete arrays quoted in the scenario row above. 100000 and 1000000 were
not run. That file does not check M9. The saved AOT samples for 10,000 and
100,000 row batch inserts are an earlier page-write sample only. They are not
a before/after delta and they are not this scenario file. Items 99–107 add
generated JSON, FTS, and R-tree helpers, the
root `LICENSE`, version `0.0.1-dev.1`, and this changelog boundary. The three packages are prepared for pub.dev at that pre-release and are not published. Publishing waits for an explicit request. That preparation does not check M9. The Linux
`packages` job runs `python3 tool/generate_*.py --verify`. A checksum mismatch
fails that job. Those steps compare hashes. They do not execute SQLite. The
macOS and Windows jobs do not run those scripts. Android, iOS, power loss,
the default-off DQS gap, EXPLAIN bytecode for an integer-primary-key insert and a join of two subqueries, and STAT4 planning remain open. File `journal_mode=wal` sets header bytes 18 and 19 to 2 and leaves no `-wal` file. `persist` leaves a journal whose first 28 bytes are 0. `truncate` leaves a 0-byte journal. A hot official journal rolls back. This is not a multi-frame WAL log, and the persist page order was not compared. The compared two-database commit is not an official SQLite master journal. Reading auto-vacuum and a present `sqlite_stat4` table does not close those gaps. Item 108 and M9 stay open. No release-ready or all-milestones completion
claim is made.

The master specification's full SQLite target is not marked implemented by
passing the bounded engine gate.

Table-rename verification includes qualified/wildcard/correlated views, aliases,
CTE shadows, trigger owners/WHEN/DML and the pinned trigger UPSERT EXCLUDED
rebinding quirk. Ambiguous alias/pseudo-row namespaces reject; arbitrary schema
rewriting is not claimed. Column alterations resolve supported view/trigger fields
and validate the proposed schema. NATURAL join rewrites follow merged-column
origins, including RIGHT/FULL joins. Renaming USING keys rejects invalid joins,
matching the reference. Broader schema changes remain unverified. The opt-in double-quoted-string mode is verified in `db_browser_b3_dqs_test.dart`. Unquoted `a.title` beside a column named `a.title` returns the `title` column.

Constraint key collation/direction metadata and WITHOUT ROWID index suffixes are
verified against 837 native snapshots. Repeated primary-key terms reject.
Parent actions whose PK collation differs from its column declaration reject
atomically; pinned SQLite can leave orphan rows here. Views now prepare metadata
and defer rows without callbacks. Eligible INSERT SELECT inputs stream, while
target interaction and RETURNING retain materialization boundaries. Ordinary/
NOT MATERIALIZED relations substitute eligible expressions and MATERIALIZED
retains values in the pinned cases. Native optimizer equivalence is not claimed.

STAT1 planning ranks supported single-table index candidates using prefix row
estimates, preserving mandatory hints and partial-index proofs. Thirty native
plan/result comparisons and real Linux AOT samples verify the documented subset;
full table/index costing, join reordering and STAT4 are not claimed.

Further metadata verification covers 294 scalar-subquery operations and 504
UPDATE FROM/group ALTER snapshots. Defaults, lazy view preparation and skipped
branches have 165 native callback comparisons. TRUE/FALSE name binding has 1,515
pinned comparisons; materialized boolean labels use native columnN naming.
Qualified state PRAGMAs preserve reference parsing and preparation-time effects.
Native IN-table rename rejection is reproduced. A USING-key rename that native
SQLite accepts with a broken UPDATE FROM trigger is rejected atomically here.

SQL numeric separators and postfix NOT NULL are verified in the expanded query
oracle, including signed-64-bit/hex boundaries and malformed tokens. Row-valued
UPDATE/UPSERT assignments have 459 native operation comparisons across encodings;
subqueries compute a vector once and fields evaluate in native target-column
order. Generated columns named rowid/_rowid_/oid remain read-only.

Execution-order hardening adds 321 streaming scenarios (1,740 live operations and
321 native cross-open images), 1,053 CTE/scalar/EXISTS cases, 180 aggregate cases,
261 window cases and 306 generated-column read cases. Window inputs cache each
argument/filter and preserve tested lookahead/sorter/coroutine boundaries;
callback-bearing WHERE filtering can still buffer before window output.

Pattern function dispatch and stored view/trigger/default signature preparation
have 6,438 native operations. Numeric text coercion has 1,392 operations covering
ASCII/Unicode whitespace, NUL, integer prefixes and storage-class boundaries.
Table-valued metadata PRAGMAs have 576 comparisons including ALTER dependencies;
forward-source/reordered correlation, correlated RIGHT/FULL sources and hidden
argument IN subqueries remain explicit limits.

ORM native checks include 672 generated bound-query comparisons, 27 CRUD/schema
comparisons with three encoding cross-opens/native write continuations, and 123
migration operations with 21 cross-open snapshots and three continuations.
Migration plans bind exact approval and recheck schema inside an owned
transaction; unmanaged objects remain, destructive/ambiguous changes require
explicit operations, and indeterminate outcomes poison the affected context.
JavaScript compilation and a Node memory smoke cover codecs, full signed64 keys,
linked CRUD, tracking/revisions and relationship loads. This verifies browser-safe
runtime imports/execution. Items 77–82 add a separate unpromised image round
trip in an in-process store and a compiled `dart:js_interop` file. They do not
establish power-loss durability. The Chrome page on Linux is recorded on its
own row. Android and iOS are recorded on their own rows.

## Search package development

`sqlite_plus_search` implements persistent keyword/local-provider vector/RRF search,
Arabic/Unicode lexical processing, local feedback, explicit integrity diagnostics
and trigger-log replay. On Dart 3.13.7/Linux, **61 search tests pass**, including
pinned-native snapshot/FTS integrity checks. The full engine suite passes **10614**
tests with the pinned CLI installed and local socket permission available.

Format 3, checked on the same Dart SDK and Linux host, keeps that search count at
61. `sqlite_plus_arabic` 0.1.2 passes 4 tests, including `ArabicText.normalize`.
`sqlite_plus_vec` 0.1.2 passes 5 tests, including `rankVec0` over an eligible row
set and a shadow table larger than one page. Search calls those two functions.
It does not keep a second vector table or a second cosine loop. `open` does not
rebuild an index already stored in the database file. Format 2 and earlier
development indexes still require explicit `indexTable`. `embedding MATCH ? AND k = ?`
still applies `k` before a later SQL predicate; search does not use that query
for filtered ranking. Joining the FTS virtual table currently returns no rows,
so keyword `MATCH` is read on its own and only those ids are filtered.
Unfiltered ranking and source indexing use stopped rowid windows (`browse`).
`query` still materializes its input. A format 3 Linux x64 AOT pair is recorded
for 1000 and 10000 synthetic 2D documents in
`packages/sqlite_plus_search/benchmark/RESULTS.md`. A later run the same day,
after unique-key append and incremental sync, is recorded there too. At 10000
records that run measured indexing at 4.704192 s, source update alone at 35.599
ms, and synchronization at 1.699659 s. The image is 1216512 bytes after indexing
and 1118208 bytes at the end. Warm keyword time stayed in the earlier range.
That is one shared-host process per size, not a real model. 100000 completed in
75.807267 s of indexing. The 1,000,000 run exited 255 after 2914 seconds and wrote no result, so it has no timings. The full engine
suite was re-run for this edit and passed 10614 tests.
The FTS5 pin, FTS3/4 pin, search engine, page-write, vec, and search suites
that were run passed on this Linux host.

Hardening fixes original-error masking on failed commits, JavaScript FTS block-ID
truncation, invalid stored vectors and secondary-unique REPLACE displacement.
Shared VM/Node search assertions pass, including index/model round trips. 80
storage fault points verify modelled recovery. Held-out synthetic rank-feature
fixtures pass; no real-model semantic or cross-language quality claim is made.

Development format 3 requires an explicit rebuild of format 2 and earlier search
indexes. An integrity baseline older than version 2 also requires that rebuild.
Format 2 AOT 1000/10000 runs remain historical. Format 3 AOT 1000/10000
runs are recorded separately. Format 2 100000 indexing timed out at 120 s. The
earlier format 3 attempt at that size was stopped after 16 minutes while indexing.
The append run completed 100000. The 1,000,000 run exited 255 after 2914 seconds and wrote no result, so it has no timings. A one-row
external-content FTS replace edits that row's leaf when the new leaf fits. A new
unique key past the current maximum is appended. Other unique-key shapes still
rebuild the image. Real browser
IO, other OS runs, remote CI for this performance edit, real-device power-loss,
external-writer ownership and production local model integration remain open. See the package implementation
plan and benchmark report for exact evidence and limits. No new SQL compatibility
claim is implied.

## Optional search fuzzy fallback (2026-11-06)

`sqlite_plus_search` accepts opt-in `FuzzySearchConfig` for filtered-empty
keyword fallback, including the keyword side of hybrid search. Candidate discovery
scans derived text; final retrieval/ranking uses existing FTS5/BM25/RRF. No index
format change. Linux VM: 70 search tests passed, 1 native integration test skipped
because the pinned SQLite CLI is unavailable; static analysis passed. No new
native SQL compatibility, indexed fuzzy performance or device support claim.

## Product catalog fuzzy example (2026-11-06)

The Flutter catalog enables default `FuzzySearchConfig`: filtered keyword results
suppress nearby-word expansion. App user_version 1 marks a rebuilt derived index;
older saved catalogs retain products and rebuild once through prepare/save.
Package index format is unchanged. A Linux Dart VM check of actual CatalogSession
passed exact/fuzzy English and Arabic, scope, empty results, pagination, legacy
rebuild and current-image reopen. Flutter asset services were stubbed for that
check; UI/assets were not tested. Flutter SDK is unavailable: Flutter analysis,
widget tests and APK rebuilding are unrun.

## Catalog APK validation (2026-11-06)

Flutter 3.47.9/Dart 3.13.7 Linux tooling is now provisioned: product catalog
analysis and all 14 Flutter tests pass, superseding earlier unrun example notes.
Version 0.5.3+8 builds as an ARM64 release APK, minSdk 24/targetSdk 36; APK v2
signature verified. This verifies Android compilation, not a device install,
power-loss behavior or new fuzzy performance. No broader platform gate closes.

## Multiword fuzzy correction (2026-11-07)

Fuzzy-enabled queries require all lexical tokens in exact retrieval and AND
per-token OR alternative groups during fallback. Non-fuzzy behavior is unchanged.
Search: 71 tests pass, 1 pinned-native test skipped; catalog: 15 tests pass; both
analyses pass. ARM64 APK 0.5.4+9 builds and signature verifies. No storage change,
new native differential result, device install or fuzzy speed claim.

## Repeated typo learning (2026-11-07)

Opt-in successful-input threshold persists learned fuzzy candidate lists; rebuild
and autoUpdate replay invalidate them. Catalog threshold 5 excludes navigation and
saves image changes. Search 79 pass/1 pinned-native skip; app 16 pass; analyses
pass. Four new crash-recovery scenarios cover 20 learning-write fault points.
Linux AOT 20,000-name shared-host sample: median fuzzy 460.009 ms before learning
and 15.590 ms learned, same 12 hits, +8,192 image bytes. See benchmark raw data.
APK 0.5.5+10 ARM64 builds and signature verifies; no device latency guarantee,
native differential result, eviction policy or whole-metadata integrity claim.

## Match precision ordering (2026-11-07)

Opt-in keyword SearchRankingPolicy adds precision tiers and field coverage
weights before BM25/feedback ties, prior to pagination. Single-field derived text
is reused; multi-field source probes project text. No persistent precision index.
The workspace exports Unicode61Tokenizer; prepared same-rowid replacements refresh
row/value lookup caches (pinned SQLite 3.53.1 differential regression passes).
Final Linux: 86 search tests, 17 app tests, 32 targeted engine tests pass; analyses
pass. One timed-out concurrent search suite passes on isolated rerun. Full engine
suite is not rerun. AOT 20k-name baseline/precision median: 22.260/24.768 ms for
493 hits; 12.465/14.105 ms for 12 exact hits; 15.843/15.432 ms learned fuzzy.
See raw benchmark data; no phone guarantee. APK 0.5.6+11 builds and verifies.
Hybrid/semantic precision, publication of the engine API and device timing remain
open; no broad compatibility gate closes.


### sqlite_plus_changes — experimental optional package (2026-11-07)

`sqlite_plus_changes`, `sqlite_plus_sync`, `sqlite_plus_reactive`, and `sqlite_plus_inspector` are on pub.dev as `0.0.1-dev.1`. The limits below still apply.

Independent pure-Dart package using ordinary tables and SQL triggers. Explicit
writer transactions and recursive-trigger opt-in are required. Supports typed
composite keys, atomic change batches, independent durable consumers, checkpoints,
acknowledgement, pruning and explicit expiry/generation resets. Does not intercept
arbitrary existing SQL/ORM writes or replace search synchronization. Current app
is unchanged. Consumer output and acknowledgement are separate transactions.

35 tests pass, including 80 injected storage faults, native SQLite 3.53.1 image
integrity/trigger comparisons and existing-search coexistence. VM/compiled Node
assertions and 17 existing catalog tests pass. Browser persistence, WAL-specific
recovery, devices and remote CI remain unverified. Metadata layout includes
workarounds for observed existing TEXT-key lookup/deletion-publication behavior;
this does not close any general core compatibility gate.

Disabled AOT comparison: 97 existing runtime files unchanged; five paired runs
per 1k/10k dataset produce identical images, with no timing increase outside
sample-range overlap. Memory equivalence is not established. Enabled sample:
100 updates 465.668 → 8,676.980 ms; high-write performance gate remains open.
See packages/sqlite_plus_changes/benchmark/RESULTS.md and retained raw evidence.


### Changes performance follow-up (2026-11-07)

The unreleased core narrows simple trigger-read snapshots to their complete
ordinary unindexed rowid-table dependencies; more complex/schema/virtual/indexed
reads keep the previous full snapshot. The Changes API and on-disk log format
are unchanged, with no app activation or migration. This is an internal trigger
optimization, not transparent capture of arbitrary existing SQL transactions.

Full engine 10,630 pass, one optional SQLCipher CLI test skipped; 12 new pinned
SQLite 3.53.1 trigger/image comparisons included. Changes 35 (80 fault points),
search 86, catalog 17 and VM/Node assertions pass. Socket-dependent tests pass on
complete reruns with local networking. Remote CI/devices remain unverified.

Five alternating AOT pairs per size/workload: 1k-row/100-update tracked median
8,989.797 → 444.681 ms, with a 466.953 ms new untracked control. Disabled mixed
workload images match exactly at 1k/10k; no timing increase outside sample-range
overlap. Memory equivalence is not proved. Enabled image sizes match old/new.
This does not close persisted/device, high-write-volume or broader compatibility
gates. See packages/sqlite_plus_changes/benchmark/OPTIMIZATION.md for all samples
and the deliberately different update count used at 10k rows.


Changes development baseline accepted by the user (2026-11-07). Package README
now documents local workspace availability, runnable quick start, consumer
lifecycle and measured optimization. This is documentation/adoption of the
verified revision, not package publication or closure of production/device gates.


## sqlite_plus_sync development milestone 1 (2026-11-07)

Implemented opt-in state synchronization on Changes: typed keys/SQL wire values,
explicit bounded bootstrap, durable immutable outbox and retry identity,
server-assigned revisions/tombstones, atomic incoming cursor/origin application,
and durable blocking conflicts with explicit local/remote resolution. Production
transport/auth/server persistence is an application contract; the included server
is a development-only in-memory reference. Current apps remain unchanged.

Changes now supports scoped read/output/ack and pending event/source inspection
without a stored format migration. Sync owns ordinary metadata and one independent
consumer; inbound writes remain available to other consumers/search. Default
conflicts never silently overwrite unsent local data. Forced expiry, generation
mismatch, incomplete dirty scans and malformed replies fail closed.

Verification: full engine 10,634 pass/one optional SQLCipher CLI skip; four new
pinned 3.53.1 catalog tests. Sync 60 pass (24 recovery scenarios/380 injected
storage faults; native SQL/images and search coexistence), Changes 38/80 fault
points, search 86, catalog 17, VM and compiled Node pass. Core catalog traversal
supports multi-page/overflow schema roots; truncation remains restricted to its
previous safe shape. Exactly two of 97 recorded core/search runtime files change.

Disabled paired AOT at 1k/10k produces identical images and no timing increase
outside sample-range overlap; heap equivalence is not established. Activated
100-row/100-update sample: Changes-only capture 276.667 ms, Sync capture 292.635
ms, runOnce 178.515 ms using the reference transport. Ready Sync/Changes-only
images 90,112/36,864 bytes. See package benchmark report for complete evidence.

Unpublished/experimental: no real backend deployment, remote CI run, device,
real browser persistence, Sync WAL-specific recovery or production-scale gate.
Non-binary/custom key collations, arbitrary dependency resolution, automatic history
expiry recovery, server canonicalization and custom merge policies are outside
this milestone. This does not assert general SQLite or synchronization conformance.

### Reactive + ORM development implementation (2026-11-07)

Optional shared SQL result observation through typed ORM watch/watchFirst/
watchCount/watchAny. Ordinary ORM saves work on memory, file owner and simulated
browser adapters without capture metadata. Optional same-engine Changes adapter
captures a whole ORM save, observes external/Sync source transactions, serializes
reads/schema setup and does not replace dirty tracked entities. Generated mappings
need no regeneration. Changes gains optional connection-wide post-commit/reset
hints, stateless bounded reads and exclusive scopes; no stored format migration.

Verified Linux x64 Dart 3.13.7: combined ORM/Reactive/Changes/Sync suite 315 pass,
generator 78 pass; affected package analysis clean. The combined suite includes
existing Changes/Sync recovery tests (80/380 injected fault points), file reopen,
simulated browser reopen, rollback isolation, Sync inbound invalidation, sharing,
paused close, pagination, composite/64-bit keys and BLOB isolation. Differential
snapshots use pinned SQLite 3.53.1 source id from the existing native reference.
Raw SQL and typed ORM examples both passed VM and compiled JavaScript/Node
assertions. Existing engine/Sync runtime hashes match pre-feature versions; the
engine-wide suite was not rerun for this additive milestone. CI added, not run
remotely in this session.

AOT results and raw samples: `benchmark_results/reactive/README.md`. Default ORM
watch mode adds no stored index/cache; disabled images match baseline bytes and
hashes at 100 and 1000 rows (12288/24576 bytes). Performance is not certified as
zero-regression: shared-host disabled medians at 1000 rows were +1.1% reads,
+3.0% insert, +6.4% batch update and +5.8% counts. Source/binary fingerprints and
isolated-copy reproduction driver are included. Strict latency budgets still
need controlled hardware checks. No claim for real browser persistence, real
Android/iOS/desktop device performance, arbitrary cross-process changes,
incremental SQL computation, hard byte caps or published package availability.
The RPC file owner supports ordinary watches but cannot bind an unrelated
Changes engine handle. `sqlite_plus_reactive` and `sqlite_plus_changes` are published as `0.0.1-dev.1`.

### Integrated cursor pagination (2026-11-07)

Core mutable/read-only database, file-owner DatabaseClient and ORM TypedQuery
`.page()` share a
single keyset implementation. Forward/backward continuation, mixed ASC/DESC,
NULL placement, implicit mapped-key tie-breakers, declared/explicit collations,
composite keys and typed versioned scoped cursors. No new package, stored format,
automatic index, transaction boundary or existing query execution hook. Normal
ORM tracking/no-tracking and operation serialization apply; cursors use SQL row
values before identity-map materialization. Unsupported skip/take, rank/distance
and computed ordering combinations fail explicitly.

Linux x64 Dart 3.13.7: engine 10647 pass, one optional SQLCipher CLI test skipped;
ORM/Reactive/Changes/Sync regression run 317 pass plus two pagination storage
adapter tests; generator 78 pass. Final targeted pagination suite 18 pass, including direct file-client transaction
ownership and read-only-file cursor resume.
Analysis/format clean. Pinned official SQLite 3.53.1 comparisons cover forward/
backward order with/without indexes, NULLs, storage-class mixtures, collations
and signed 64-bit keys. File-owner resume after reopen and browser/Changes
adapter reads pass using simulated browser storage. Core and ORM examples pass
VM and compiled JavaScript/Node assertions. Full engine rerun initially hit local
socket sandbox restrictions; final full rerun with local network access passed.

AOT late-page integer rowid workload, three processes per size: 1000 rows OFFSET
3.616 ms versus cursor API 0.796 ms; 10000 rows 43.294 versus 3.578 ms. Warm
medians, bound LIMIT and 90% offset; matching result assertions and unchanged
image hashes (20480/98304 bytes). Actual plan uses INTEGER PRIMARY KEY rowid
range. See benchmark_results/pagination for all raw samples and limits. This is
not a general planner/large-scale/device speedup guarantee. No unused-path timing
comparison in this milestone. No actual browser persistence, device benchmarks,
remote CI result or package publication. Cursor flags include an opposite-side
navigation hint; traversals across separate writes are not a snapshot.

### Main integration — PR #40 (2026-11-07)

All workspace additions are combined with main 8d500a6, preserving its newer file
API, package versions and course updates. Final local checks: core 10664 pass
(one optional SQLCipher CLI skip), ORM/Reactive/Changes/Sync 319, Search 86,
generator 78, catalog 17 and ORM example 4. Package/example analyses and catalog
Flutter analysis are clean. VM and Node integration assertions pass. The 17
Linux pinned-reference cases pass after explicit Linux platform selection;
normal engine/ORM desktop tests remain enabled on Windows/macOS. Example
manifest dependencies and the per-test fuzzy stress budget were corrected using
actual GitHub check output. See PR #40 for remote workflow conclusions.

This is repository integration, not a package release or a production-readiness
promotion. Existing experimental/performance/persistence gates stay in force;
previous AOT artifacts retain their original measured source fingerprints.

### Optional sqlite_plus_inspector (2026-11-07)

Added unpublished opt-in diagnostic adapters for mutable/read-only engines, file
owner/client and ORM. No existing engine/ORM/Changes/Sync/Reactive/Search runtime
source changed (hash compared to b4b0b7f). Collects bounded statement records,
per-connection template aggregates, nested/concurrent named scopes, slow/error/
row counts and heuristic repeated reads. Default string/number/BLOB SQL literal
and parameter redaction, bounded opt-in scalar previews; no result-value/error
message/stack retention. In-flight/scope/history budgets and JSON reports expose
incomplete observation via skip/drop counters. Explicit SELECT plans use the
same-process engine's main-image planner, not automatic SQL replay.

Verified Linux x64 Dart 3.13.7: inspector 25 tests and full ORM 209 tests (234
combined) pass; final inspector-only rerun 25 pass. Includes public-API ownership,
rollback/dirty objects, Changes driver ordering, Reactive reads, file owner/client
and ORM reopen, simulated browser persistence, metadata failures, original
exceptions/stacks, scope isolation/lifecycle, privacy and bounds. Pinned SQLite
3.53.1 covering-index plan/results agree; image unchanged. VM engine/ORM examples
and compiled Node assertions pass (including integer metadata on JS). Analysis/
format clean. Native reference tests select Linux; added CI matrix has not been
run remotely for this milestone. Existing core/generator suites were not rerun:
their execution sources are unchanged and inspector introduces no hook there.

AOT, five fresh processes per mode/size, 270 statements: 1000-row direct/disabled/
enabled medians 7.881/7.143/8.134 ms; 10000-row 10.176/9.294/10.792 ms. Retained
enabled records 270 and groups 3; disabled/direct zero. Matching image hashes and
sizes 20480/110592 bytes. Disabled lower samples are variance, not a speedup claim.
See benchmark_results/inspector for raw data, fingerprints, conditions and limits.
No unused-package timing gate, general overhead bound, physical persistence/device
benchmark, graphical inspector, automatic internal SQL/trigger/Sync/Search tracing,
exact N+1 diagnosis or release publication is claimed. RPC file adapters lack
main-image plan access. Changes must be wrapped inside inspection, as documented.

## ORM direct writes (2026-11-08, local)

TypedQuery.update supports constants and numeric add/subtract; DbSet.upsert and
upsertMany use actual ordinary full unique indexes or primary keys. Parameters,
managed versions, trigger final state, atomic batches, clean identity tracking,
Changes, Reactive and Inspector are tested. Dirty contexts, caller-owned
transactions, virtual tables, NULL conflict keys, ambiguous collations, expression
and partial unique targets are rejected. Batch limits and returning semantics:
packages/sqlite_plus_orm/doc/DIRECT_WRITES.md.

VM and compiled JavaScript/Node assertion examples pass; real browser/device and
remote CI remain unverified. Pinned SQLite differential/cross-open integrity pass
for UTF-8, UTF-16LE and UTF-16BE. NOCASE/RTRIM now compare UTF-8 as native SQLite
does; existing incorrectly ordered UTF-16 indexes are not automatically rebuilt.
AOT evidence covers 100/1000-row in-memory writes only; no unused-feature latency
guarantee or file/large-data performance claim.

## Optional sqlite_plus_branch (2026-11-08)

Full-copy isolated main-schema database branches; net row diffs and three-way
field/row conflicts; explicit main/branch/custom-field choices; stale-preview
validation. Atomic merge verifies complete expected logical state and final FKs,
rejecting silent SQL REPLACE/IGNORE side effects. Same-transaction merge receipts
support retry from a pre-commit checkpoint after a source restart. FK actions are
temporarily disabled/restored on the exclusively loaned source. Immediate unique
constraints can reject valid swaps; keys are never automatically remapped.

Portable checksummed archive and two-slot flushed IO checkpoint restore, explicit
ORM connection adapter. Ordinary tables require non-null BINARY-collation INTEGER,
TEXT or BLOB primary-key values; composite/WITHOUT ROWID supported. Exact schema
and user_version/application_id/encoding must match base. Triggers, virtual and
generated columns are rejected, including Changes capture/virtual Search tables.
No existing engine/ORM runtime edits; no unused-feature latency gate claimed.

Linux VM and compiled JS/Node examples, simulated browser byte store, pinned
SQLite 3.53.1 row comparison/cross-open integrity on all three encodings, injected
atomic pager failures and checkpoint corruption/process-exit coverage. IO has no
portable directory-fsync/power-loss or multi-isolate guarantee. Real browser,
physical crash, Windows/macOS and remote CI remain unverified for this milestone.
Default budgets and measured 1k/10k phase times/storage:
packages/sqlite_plus_branch/README.md and benchmark_results/branch/README.md.

## Branch/ORM/Inspector workflows (2026-11-08, workspace)

Branch callback preview runs once, retains actual reviewed differences/conflicts,
rejects stale source/escaped-draft edits and cleans up failures. Generic callback
values are not deep-copied. Existing branch ordinary-schema/ownership limits apply.
ORM prepared imports encode inputs before asynchronous work, report per-index
validation/deduplication, group duplicate keys using actual SQL NOCASE/RTRIM/BLOB
identity, and apply through atomic upsertMany. Explicit keepExisting handles SQL
NULL/zero-length text, including correct NUL-prefixed text distinction. Source
values are resolved at apply, not a cached estimate; input counts are not insertion
promises. Clean tracking/Changes/Reactive/Inspector integration is tested. Dirty
contexts, metadata drift and unresolved errors reject application.

Inspector index advice accepts a bounded single-table token grammar and evaluates
one candidate only on a disposable snapshot, comparing plans/results/timing/size.
No automatic index or production query experiment. Write overhead is unmeasured.
Optional replay entry point explicitly captures raw SQL/bindings and initial/final
images; ordinary records stay redacted. Replay targets fresh memory only, validates
outcomes and logical final state (with a separate physical-image flag), and rejects
incomplete/oversized/unsupported sessions. Non-deterministic SQL, external actions,
registries and connection counters are not guaranteed reproducible. Logical proof
requires ordinary non-generated tables. Defaults and plaintext/checksum limits are
specified in packages/sqlite_plus_inspector/doc/DIAGNOSTICS.md.

Linux VM/pinned SQLite 3.53.1 and compiled JS/Node examples pass; actual browser,
remote CI and macOS/Windows remain unverified for this milestone. Core runtime
sources are unchanged. See benchmark_results/workflows for raw performance data:
initial/follow-up ordinary update samples overlap broadly but do not establish a
zero-effect guarantee; 1000-row import apply remains ~13s and needs performance
work before production bulk use. No public release readiness claim is made.


## UPSERT/import performance follow-up (2026-11-08, local)

Supersedes the earlier ~13s/1000 import limitation for the measured workload.
Core preparation flag repair avoids per-row whole-database validation; SQL
comparator conflict trees and lazy row slots optimize ordinary UPSERT shapes.
FK pragma ON is eligible only when no actual FK metadata exists; triggers,
generated/complex indexes and key changes retain conservative fallbacks.
No persistent tables/indexes or file-format changes; no public API change.

AOT three-process medians: same 1000-row apply 13971.559 -> 119.110ms (117.3x),
prepare+apply 14024.795 -> 171.626ms. Logical and physical SQLite hashes match;
file remains 28672 bytes. SKU 1000 apply 348–434ms across insert/update/mixed
candidate medians. 10k existing-row total median 6004.646ms; nonlinear growth and
255–273MB peak RSS remain limits. Ordinary read/insert samples do not show a
material slowdown, but update follow-up shows 3475 -> 3858us/1000 statements
(+11.02%, +0.383ms); overlapping ranges do not prove zero overhead.

Final full core 10673 pass/one optional SQLCipher CLI skip; affected add-ons 459
pass. Search 86/generator 78 passed before final no-FK eligibility widening.
Native three-encoding/collation/rollback/trigger/FK/counters/RETURNING/cross-open
checks and VM+compiled JS/Node examples pass. Fatal-info affected analysis and
329-file format checks pass. Workspace-wide dry-format flags seven pre-existing
Flutter-example differences/missing flutter_lints; no unrelated rewrites.

Raw 54 AOT samples + 24 ordinary-update follow-up samples, source/binary hashes,
JIT profiling, reproduction and honest limits: benchmark_results/import_performance.
No remote CI, device/browser, Windows/macOS or file-backed performance claim;
no publication/push/main merge performed for this follow-up.


## sqlite_plus_jobs — opt-in embedded queue (2026-11-08, local)

Added experimental unpublished package using public engine SQL only. Queue-scoped
BINARY dedup, priority/delay, lease tokens/expiry/renewal, bounded attempts/retry,
cancellation, explicit retry/prune and optional registered-handler runOne worker.
Application DML+enqueue and result+lease-fenced completion are atomic. Connection
coordination covers handles sharing the same MutableSqliteDatabase only. No ORM,
Changes/Sync transaction-driver integration, OS scheduling or engine hooks.

Schema uses two reserved ordinary tables, three implicit immutable indexes and
transactional monotonic IDs (no reuse after pruning). Batch dedup loads retained
keys once per transaction; bounds/valid Unicode and full SQL constraints remain.
Commit/rollback uncertainty rejects later jobs operations until a fresh recovered
connection is opened. Unknown schema/version is rejected without automatic repair.

Final jobs 52 cases pass; existing add-ons 459 passed in combined 510-case regression
before the final package-only batch cache refinement, followed by complete jobs
rechecks. Tests include DELETE/PERSIST fault injection with both persistence
models, atomic app data+job state, counter corruption/exhaustion, actual file
reopen, native SQLite 3.53.1 three-encoding differential/cross-open integrity.
VM and compiled JS/Node example, fatal-info analysis and affected format pass.
Core runtime source unchanged from preceding import optimization. Full engine
suite was not repeated for this package-only milestone. Remote CI/device/browser
storage/Windows/macOS acceptance is unverified; CI definition added, not executed.

AOT nine fresh processes, 100/1000 batch and 100 individual: 100 batch enqueue median
68.685ms; 1000 batch median 674.666ms. Large queue processing remains an OPEN gate:
10 claim+complete pairs at depth 1000 median 3937.680ms. No high-throughput or
production publication readiness claim. File size after explicit install 24576
bytes (empty 4096); 1000 synthetic jobs 180224 bytes. Memory/storage follow backend
limits; no zero-overhead timing claim. Raw data, hashes, ranges and two style-only
post-timing brace changes are recorded in benchmark_results/jobs. Scope/status:
docs/plans/JOBS.md. No publication, push or main merge performed.


## Jobs processing performance follow-up (local)

Optimized Jobs scheduling through a temporary metadata-only queue equality read,
inside the same exclusive transaction, preserving priority/creation/ID order and
SQL lease fences. Generic core improvements narrow safe integer rowid AND
predicates, skip unchanged shared index records, and resolve the union of index
column offsets once per comparison. Fix stale live equality-read indexes after
prepared plain INSERT; preserve the existing append-order cache. No schema/API/
file-format migration or package-specific core hooks.

76 fresh AOT samples, rotating matched variant order and excluding seeding from
processing timers. Original depth 1000/ten-job memory median 4016.599 -> 34.278ms
(117.2x). Separate phase driver: 4026.429 -> 32.083ms; file fixture 5173.096
-> 1753.273ms. Full 1000-job memory drain 3139.026ms; depth 10000/ten pairs 179.613ms
(candidate-only scaling measurements). File fixture is rollback-journal-backed
existing tmpfs files, not physical-device or OS power-loss throughput acceptance.
Queue-depth and file image/storage work remain costs.

Ordinary read/insert/update medians +0.44%/+1.21%/+4.76%, with overlapping ranges;
no zero-overhead guarantee. Guarded updates 13525.313 -> 179.696ms/1000 statements.
Prior ORM import apply remains fast: 132.853 -> 118.695ms/1000 rows, with identical
logical/physical hashes and 28672-byte file. Historical samples are preserved.

Full core 10681 pass/one optional SQLCipher CLI skip; add-ons 514 (Jobs 55) and
Search 86 pass. Final 77 targeted Jobs/point/pagination checks pass after removing
only a redundant append-order cache reset. Expanded native SET/WHERE subquery,
coercion/BLOB/NULL/alias/int64 comparisons pass in three text encodings. VM and
compiled JS/Node Jobs+ORM examples, affected fatal-info analysis and format pass.
Generator source is unchanged and its suite was not repeated. Native targeted CI
cases added; remote CI, actual browsers/devices, Windows/macOS and independent
connection/process/isolate ownership remain unverified/out of scope.

Raw medians/ranges/RSS, reproducible copied-baseline patches, source/binary hashes,
profiling, archived intermediate runs and limits: benchmark_results/jobs_performance.
The jobs dependency floor in this tree is `sqlite_plus` ^0.1.14. `sqlite_plus_jobs`
0.0.1-dev.1 is prepared for pub.dev and is not uploaded. Upload `sqlite_plus`
0.1.14 first. pub.dev cannot resolve the jobs package until that version exists.
The historical counts above describe the workspace that produced them.

## Optional preparation and ORM binding

Ordinary simple SELECT syntax and positional DML expression/token reuse are
implemented. Schema/search-scope changes and rollback invalidate preparation;
rows/values/physical plans are never cached. Complex SELECT shapes remain on
normal APIs (ORM adapter fallback). Typed prepared reads/updates preserve tracking,
versions, capture and notifications. Automatic ORM cache defaults to 0 and is
bounded to 128 entries. No file-format/schema change. See
[scope and evidence](benchmark_results/prepared/README.md).

## Optimizer follow-up: bounded selection

Eligible explicit-LIMIT/non-DISTINCT ordering retains the existing K candidates
with an in-place max-heap for K>=32 rather than repeated linear worst-row search.
Small K/unsupported/unlimited paths remain. Stable tie retention and scalar
projection decisions verified; no access-plan/schema/page-read reduction claim.
300 pinned native comparisons across encodings, full regressions and VM/JS
assertions; repeated AOT/control/memory/IO costs and limits:
[initial optimizer evidence](benchmark_results/optimizer/README.md).
This is one measured milestone; the 42-item roadmap is not complete.

## Explicit query diagnostics (2026-11-11, measured local scope)

Read-only/mutable diagnoseQuery and Inspector/ORM profile support ordinary scalar
single-source/constant SELECT with filter/order/limit/optional DISTINCT. Reuse
actual planner/evaluator once; unsupported relational/aggregate/window/virtual/
generated sources reject before callbacks. Mutable temp/attached routing and
connection exclusion, ORM leases, metadata privacy and bounded traces are tested.
No schema/file-format change, permanent observer or normal per-row counter.
Final core10719/optional skip1, Inspector55, 144 pinned result comparisons and
VM/JS assertions pass. Actual counters distinguish loaded/visited/matched/returned;
unavailable keys/projection/comparison/allocation metrics are null. Phase timing
limits, enabled cost, source/binary evidence and disabled Inspector control
tradeoff (paired ratio1.0108) are documented in
benchmark_results/optimizer_diagnostics/README.md. Not zero-overhead, device/
file-durability, complete optimizer or release certification; CI remains separate.

## Optimizer OR/COLLATE reference difference

SQLite 3.53.1 can drop an uppercase match when its indexed OR-to-IN rewrite loses a RHS `COLLATE NOCASE`; the same query with `NOT INDEXED` returns it. The repaired planner preserves the comparison/scan results rather than reproducing that native indexed mismatch. Exact SQL and both native outputs are in `benchmark_results/optimizer_correctness/native_or_collation.json`. Native optimizer equivalence is not claimed.

## Paged engine, 1 GB+ file support & mobile/CI hardening (branch `feat/large-db-paged-engine`)

- **Paged read engine (`ReadOnlyPager` + `OfficialFileStorage` + `BtreeReader`):** Bounded LRU page cache (`defaultMaxCachedPages = 2048` ≈ 8 MiB) with cached decoded `BtreePageHeader` and `CachedPageMeta` validation state; zero-copy `sublistView` + mutation-versioned caching for `MemoryStorageBackend` and immutable `ByteImageStorage`; O(log K) binary search on validated cached pages in `findRowid`; streaming page-level byte-offset overlays for both `-wal` and hot `-journal` (removing the 64 MiB default cap); constant-memory streaming `PRAGMA integrity_check` / `quick_check` for `> 64 MiB` DBs; `queryCursor` (`Stream<List<Object?>>`) and `maxQueryRows` memory guard.
- **Page-level read/write engine (`MutablePagePager` + `PagedBtreeWriter` + `PagedSqliteDatabase` + `openPagedDatabase`):** Bounded LRU clean cache, dirty-page map, O(dirty) savepoints, official SQLite 3.53.1 rollback-journal commit and streaming hot-journal recovery, freelist allocate/free, O(log N) rowid table insert/update/delete, leaf/interior/root splits, empty-leaf/interior pruning, overflow chains, and secondary index maintenance. Targets rollback-mode (`writeVersion=1`), non-auto-vacuum ordinary rowid tables; WAL writes, `WITHOUT ROWID`, virtual tables, and triggers remain on `MutableSqliteDatabase`.
- **Streaming SQLCipher 4 (`SqlCipherStorage` + `openReadOnlySqlCipherFile`):** Page-level on-demand AES-256-CBC + HMAC-SHA512 decryption into the bounded LRU cache, `SqlCipherKeys.zeroize()`, `SqlCipherDatabase.close()`, and atomic temp-file-rename `saveSqlCipher`. Page-level encrypted writes remain future work.
- **Ecosystem & mobile/Web/Windows hardening:** `DatabaseOwner` / `openDatabase` `loopbackLease` option (defaults to `false` on Android & Windows) with in-isolate duplicate-open guard; `sqlite_plus_branch` Windows path-separator normalization and OS lock error wrapping; `browser_store_web.dart` OPFS/IndexedDB fixes; ORM `TypedQuery.stream()`; Inspector `InspectedConnection.paged` & `InspectorPagerStats`; Flutter `browser/` path-based `withData: false` picker, Android 64 KiB `content://` streaming, zero-copy `RecentStore.rememberPath`, keyset `afterRowid` paging, and `openFile(..., pagedWritable: ...)` support.
- **Real 1.018 GiB AOT verification (`benchmark_results/paged_engine/`):** On Linux x64 AOT (`Dart 3.14.0`, pinned SQLite 3.53.1) against a real **1.018 GiB** (1,093,099,520 bytes, 266,871 pages) database: `openReadOnlyFile` opened in **1.328 ms** (1 disk page), WAL overlay opened in **2.660 ms** at **11.45 MiB Peak RSS**, and in-place `openPagedDatabase` committed `UPDATE` + `INSERT` + `DELETE` in **27.263 ms** writing **9 pages** at **11.66 MiB Peak RSS** with pinned SQLite 3.53.1 `PRAGMA quick_check = ok`.
- **Paired AOT benchmarks (`90d9327` vs `feat/large-db-paged-engine`, 5 alternating fresh-process pairs):** `memory_point_lookup_2000` **3.01×** faster (946.1 → 313.9 ms), `memory_range_scan_200x100` **1.08×** faster (836.5 → 771.4 ms), `file_point_lookup_1000` **6.06×** faster (1,052.3 → 173.5 ms), `file_index_seek_500` **1.44×** faster (856.6 → 596.9 ms), `mutable_insert2k_query500` **1.08×** faster (443.9 → 410.5 ms).
- **Test counts & explicit gaps:** Linux x64 passed **10,823** core tests (1 skipped: `sqlcipher` CLI not installed), **746** tests across all 12 add-on packages (`orm` 260, `generator` 78, `search` 86, `changes` 41, `sync` 60, `branch` 50, `inspector` 56, `jobs` 55, `reactive` 9, `geo` 42, `vec` 5, `arabic` 4), **58** Flutter browser tests (1 unrun: `desktop-file-validate` CLI not installed in VM), all 26 fixture checksums, Web JS compilation, and VM + JS/Node optimizer assertions; `dart format` (0 diffs) and `dart analyze --fatal-infos packages tool` (0 issues). Physical Android/iOS devices, Windows/macOS runners, and real browser OPFS/IndexedDB execution remain unverified in this Linux VM.

