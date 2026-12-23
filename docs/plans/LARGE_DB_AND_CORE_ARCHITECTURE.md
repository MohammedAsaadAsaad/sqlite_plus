# Large-Database & Core Architecture Improvement Plan

**Status:** Executed & Verified on `feat/large-db-paged-engine` (pending review/merge)  
**Baseline:** `main` (`90d9327`, `sqlite_plus` `0.1.14`, Dart `3.14.0` / pinned SQLite `3.53.1`)  
**Scope:** Core engine (`sqlite_plus`), Flutter DB Browser (`browser/`), and dependent workspace packages. Pure Dart production runtime throughout (no FFI, native SQLite, WASM SQLite, or platform-channel DB execution).

---

## 1. Problem Statement & Root-Cause Diagnosis

Opening a 1 GB SQLite database on mobile in `browser/` crashes the process immediately due to two stacked bottlenecks:

1. **Application layer (`browser/`):**
   - `browser/lib/src/browser_page.dart`: `FilePicker.platform.pickFiles(withData: true)` loads the entire 1 GB file into RAM before `sqlite_plus` is invoked.
   - `browser/lib/src/session.dart` and `recent_files.dart`: only support `openBytes(Uint8List)` (`MutableSqliteDatabase.fromImage(bytes)`) and copy full file bytes into recent-file caches.
   - Grid browsing uses linear `OFFSET` pagination and synchronous UI-isolate work.
2. **Core engine (`sqlite_plus`):**
   - Read-only path (`OfficialFileStorage` + `ReadOnlyPager`): supports page-by-page disk reads when no sidecars exist, **but** lacks an LRU page cache, falls back to `_readFully` with a 64 MiB hard cap whenever `-wal` or hot `-journal` exists, and caps `PRAGMA integrity_check` at 64 MiB.
   - Read-write path (`ImagePager`, `MutableSqliteDatabase`, `ImageMutations`, `RollbackJournalPager`, `WalPager`, `SqlCipherDatabase`): holds the full database image in a contiguous `Uint8List` capped at 64 MiB, duplicates the entire `Uint8List` on `BEGIN`/`SAVEPOINT`, and deserializes all tables into RAM on mutation.
   - `DatabaseOwner` / `openDatabase` binds a loopback `ServerSocket` (`20000–60000`), which Android release builds reject without `INTERNET` permission and Windows intermittently rejects (`WSAEACCES` errno 10013).

---

## 2. Non-Negotiable Engineering & Performance Gates

- **Pure Dart production runtime:** zero `dart:ffi`, WASM, or platform-channel DB execution.
- **No performance regression on small/in-memory workloads:** keep zero-copy fast paths for `MemoryStorageBackend`; verify with paired fresh-process AOT benchmarks before/after.
- **Constant bounded memory ($O(1)$ RAM) on huge files:** opening, inspecting schema, browsing, querying with indexes, and mutating a 1 GB file must run under bounded page-cache memory (target Peak RSS well below mobile limits).
- **Differential & cross-open verification:** all format, WAL, rollback journal, B-tree, SQL, and SQLCipher changes verified against pinned SQLite 3.53.1 (`integrity_check = ok` and matching rows/types).
- **Crash recovery & corruption testing:** every storage/pager/journal change includes fault-injection and corruption tests.
- **Honest documentation:** update `COMPATIBILITY_MATRIX.md`, `DEVELOPMENT_LOG.md`, and package docs with measured evidence and explicit limits.

---

## 3. Phased Execution Plan

### Phase 0 — Stabilization & Mobile/CI Blockers
- [x] **0.1** Fix Windows CI failure in `packages/sqlite_plus_branch/lib/sqlite_plus_branch_io.dart` (`FileBranchStore.open` path-separator canonicalization, wrap OS lock errors in `BranchException`, `try/finally` in `close`).
- [x] **0.2** Fix Web storage bugs in `packages/sqlite_plus/lib/src/storage/browser_store_web.dart` (`_OpfsStore.read` uses `create: false` and returns `null` on `NotFoundError`; abort OPFS writer in `finally`; await `IDBTransaction.oncomplete`/`onerror`/`onabort` in `_IndexedDbStore.write`).
- [x] **0.3** Fix formatting in `tool/optimizer_benchmark/early_stop_probe.dart`.
- [x] **0.4** Add `loopbackLease` option (defaults to `false` on Android and Windows) plus in-isolate `_openPaths` duplicate-open guard in `DatabaseOwner` / `openDatabase` and socket-free `openPagedDatabase`.

### Phase 1 — Page-Based Read Engine & 1 GB+ Browser Support
- [x] **1.1** Add bounded **LRU Page Cache** (`defaultMaxCachedPages = 2048`, decoded `BtreePageHeader` + `CachedPageMeta` validation cache) to `ReadOnlyPager`, with zero-copy `sublistView` + mutation-versioned caching for `MemoryStorageBackend` and immutable `ByteImageStorage`, plus hit/miss/disk-read counters.
- [x] **1.2** Replace `_readFully` in `OfficialFileStorage` with **Page-Level Sidecar Overlay** (`Map<int, int>` page → file offset) for both `-wal` and hot `-journal`, removing the 64 MiB default cap.
- [x] **1.3** Upgrade `BtreeReader`: O(log K) binary search on validated cached pages in `findRowid`, cached header decode, and constant-memory streaming `PRAGMA integrity_check` / `quick_check` for `> 64 MiB` DBs.
- [x] **1.4** Upgrade `browser/` for 1 GB+ files:
  - Replace `FilePicker.platform.pickFiles(withData: true)` with `withData: false` and stream Android `content://` URIs in 64 KiB chunks in `MainActivity.kt` instead of `readBytes()`.
  - Add file-backed paged mode (`openFile(path, {pagedWritable})`) to `BrowserSession` using `openReadOnlyFile` / `openPagedDatabase`, plus zero-copy `RecentStore.rememberPath`.
  - Add O(log N) keyset `afterRowid` paging in `BrowserSession.slice()`, skip `exportImage()` in `_loadSchema` for paged sessions, and avoid `readAsBytes()` for CLI files `> 16 MiB`.

### Phase 2 — Page-Level Read/Write Engine (`MutablePagePager` + `PagedBtreeWriter`)
- [x] **2.1** Implement `MutablePagePager` (bounded LRU clean cache, dirty page map, O(dirty) savepoints, official SQLite 3.53.1 rollback journal commit, streaming hot-journal recovery, freelist allocate/free, crash-injection hooks) and `PagedMemoryStorage`. *(Follow-up: incremental page-level WAL writer remains future work; WAL files open read-only via page-level overlay.)*
- [x] **2.2** Implement `PagedBtreeWriter` (O(log N) rowid table insert/update/delete, leaf & interior splits, root splits, empty-leaf/interior pruning back to freelist, overflow chains, secondary index insert/delete/splits, `createEmptyBtree`, `dropBtree`).
- [x] **2.3** Expose `PagedSqliteDatabase` and `openPagedDatabase(path, ...)` enabling in-place transactional `INSERT`/`UPDATE`/`DELETE`/`CREATE`/`DROP` directly on multi-GB SQLite files with $O(\log N)$ I/O and bounded RAM.
- [x] **2.4** Isolate all new page-level pager, B-tree writer, SQL engine, and SQLCipher storage code into focused, modular files (`page_pager.dart`, `paged_btree_writer.dart`, `paged_database.dart`, `sqlcipher_storage.dart`).

### Phase 3 — Streaming Query Cursors & Memory-Bounded Execution
- [x] **3.1** Expose `queryCursor` (`Stream<List<Object?>>`) on `SqliteDatabase`, `MutableSqliteDatabase`, and `PagedSqliteDatabase` for $O(1)$-RAM streaming scans.
- [x] **3.2** Add configurable `SqliteDatabase.maxQueryRows` memory guard to fail cleanly instead of triggering OOM kills.
- [x] **3.3** Collect paired AOT measurements showing zero regressions and 1.08×–6.06× speedups across all 5 memory/file/mutable workloads (`benchmark_results/paged_engine/paired_aot_benchmark.json`).

### Phase 4 — Ecosystem Integration & Page-Level SQLCipher
- [x] **4.1** Implement page-level streaming `SqlCipherStorage` + `openReadOnlySqlCipherFile`, `SqlCipherKeys.zeroize()`, `SqlCipherDatabase.close()`, and atomic temp-file-rename `saveSqlCipher`. *(Follow-up: page-level dirty-page SQLCipher writer remains future work.)*
- [x] **4.2** Add lazy `Stream<T> stream()` to `TypedQuery<T>` in `sqlite_plus_orm`.
- [x] **4.3** Expose `InspectedConnection.paged(...)` and optional `InspectorPagerStats` in `sqlite_plus_inspector`, and verify full test suites across all 12 add-on packages (`orm`, `generator`, `search`, `changes`, `sync`, `branch`, `inspector`, `jobs`, `reactive`, `geo`, `vec`, `arabic`).

### Phase 5 — Real 1 GB Verification, AOT Benchmarks, CI & Docs
- [x] **5.1** Verified on a real **1.018 GiB** (266,871-page) official SQLite 3.53.1 DB in fresh AOT processes: read-only open **1.33 ms** (1 disk page), WAL overlay open **2.66 ms** at **11.45 MiB Peak RSS**, and in-place transactional `UPDATE` + `INSERT` + `DELETE` + `COMMIT` in **27.26 ms** writing **9 pages** at **11.66 MiB Peak RSS**, verified `PRAGMA quick_check = ok` by pinned SQLite 3.53.1 (`benchmark_results/paged_engine/large_1gb_experiment.json`).
- [x] **5.2** Collected 5-pair alternating fresh-process AOT benchmarks (`90d9327` vs `feat/large-db-paged-engine`) showing **3.01×** faster memory point lookups, **6.06×** faster file point lookups, **1.44×** faster file index seeks, **1.08×** faster memory range scans, and **1.08×** faster mutable batch insert+query (`benchmark_results/paged_engine/paired_aot_benchmark.json`).
- [x] **5.3** Verified `dart format` (0 diffs), `dart analyze --fatal-infos packages tool` (0 issues), all 26 fixture checksums, Web JS compilation + Node optimizer assertions, **10,823** core tests (1 skipped: missing `sqlcipher` CLI), **746** tests across all 12 add-on packages, and **58** Flutter browser tests (1 unrun: missing `desktop-file-validate` CLI).
- [x] **5.4** Updated `COMPATIBILITY_MATRIX.md`, `DEVELOPMENT_LOG.md`, `README.md`, `docs/ENGINE_SUPPORT.md`, `benchmark_results/paged_engine/README.md`, and `.github/workflows/dart.yml`.

