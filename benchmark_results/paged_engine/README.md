# Paged Engine & 1.0+ GiB Real-File Benchmarks

Reproducible Linux x64 AOT measurements collected on branch
`feat/large-db-paged-engine` against baseline `main` (`90d9327`) and pinned
official SQLite **3.53.1** (`2026-05-05 10:34:17 c88b22011a54b4f6fbd149e9f8e4de77658ce58143a1af0e3785e4e6475127e9`).

Raw JSON files:
- [`large_1gb_experiment.json`](large_1gb_experiment.json) — Real 1.018 GiB (1,093,099,520 bytes, 266,871 pages) official SQLite 3.53.1 database experiments (`readonly`, pending `-wal` overlay, and in-place `openPagedDatabase` read/write).
- [`paired_aot_benchmark.json`](paired_aot_benchmark.json) — 5-pair alternating fresh-process AOT medians comparing `90d9327` vs `feat/large-db-paged-engine`.

---

## 1. Real 1.018 GiB Database Experiments (Fresh AOT Processes)

Database: **265,000 rows × ~3.9 KiB payload + `idx_items_tag` secondary index** (`1,093,099,520 bytes`, `266,871` 4 KiB pages), created by pinned SQLite 3.53.1. Cache limit: `maxCachedPages: 1024` (~4 MiB).

| Workload | Time | Disk I/O | Peak RSS (`VmHWM`) | Verification |
|---|---:|---:|---:|---|
| `openReadOnlyFile` (open 1.018 GiB) | **1.328 ms** | 1 page read | — | Schema load 0.635 ms |
| Browse start (50 rows) / mid (`id > 132500`) / end (`id > 264950`) | **15.9 / 13.0 / 14.0 ms** | Keyset B-tree descent | — | Exact rowids & tags |
| Cold point lookup (`id = 200000`) | **1.904 ms** | 2 pages read | — | Exact match |
| Warm point lookup (`id = 200000`) | **0.297 ms** | **0 pages read** (4 cache hits) | — | Exact match |
| Secondary index seek (`tag = 'tag-199999'`) | **4.436 ms** | 3 pages read | — | `id = 199999` |
| Streaming `queryCursor` (10,000 × 3.9 KiB rows) | 2,119.68 ms | 10,188 total pages, cache capped at 1,024 | 82.56 MiB (`VmRSS` settled 54.18 MiB) | All 10,000 rows streamed |
| **WAL overlay open + 4 WAL-modified lookups** (20.6 KiB uncheckpointed `-wal`) | **2.660 ms** | 11 pages read | **11.45 MiB** | All 4 pending WAL rows visible |
| **In-place `openPagedDatabase`: `BEGIN; UPDATE + INSERT + DELETE; COMMIT`** | **27.263 ms** (open 7.574 ms) | **14 read / 9 written** (out of 266,871 pages) | **11.66 MiB** | Pinned SQLite 3.53.1 `PRAGMA quick_check = ok` & all 3 mutations verified |

---

## 2. Paired Before/After AOT Benchmarks (`90d9327` vs `feat/large-db-paged-engine`)

5 alternating sequential fresh AOT processes (`B1, C1, ..., B5, C5`) on a 25,000-row (~20 MiB) SQLite 3.53.1 database + in-memory workloads:

| Benchmark | Baseline `90d9327` median | Candidate median | Speedup | Delta |
|---|---:|---:|---:|---:|
| `memory_point_lookup_2000_ms` | 946.116 ms | **313.948 ms** | **3.01×** | **-66.82%** |
| `memory_range_scan_200x100_ms` | 836.478 ms | **771.391 ms** | **1.08×** | **-7.78%** |
| `file_point_lookup_1000_ms` | 1,052.304 ms | **173.534 ms** | **6.06×** | **-83.51%** |
| `file_index_seek_500_ms` | 856.627 ms | **596.866 ms** | **1.44×** | **-30.32%** |
| `mutable_insert2k_query500_ms` | 443.905 ms | **410.526 ms** | **1.08×** | **-7.52%** |

---

## Reproducing

```sh
# 1) Real 1.0+ GiB experiment
dart compile exe tool/paged_benchmark/large_1gb_experiment.dart -o /tmp/large_1gb_exp
# Seed a 1.0+ GiB DB with /tmp/sqlite-build/sqlite3 and run:
/tmp/large_1gb_exp readonly /path/to/huge_1gb.db
/tmp/large_1gb_exp wal /path/to/huge_1gb.db
/tmp/large_1gb_exp readwrite /path/to/huge_1gb.db

# 2) Paired before/after AOT benchmark
dart compile exe tool/paged_benchmark/paired_benchmark.dart -o /tmp/cand_bench
/tmp/cand_bench /path/to/bench_25k.db
```

## Explicit Limits

- Measurements were collected on Linux x64 AOT (`Dart 3.14.0`). Physical Android/iOS devices, macOS, and Windows runtimes were not directly benchmarked in this VM.
- `PagedSqliteDatabase` currently targets rollback-mode (`writeVersion=1`), non-auto-vacuum ordinary rowid tables and secondary indexes; WAL-mode writes, `WITHOUT ROWID`, virtual tables, and triggers remain on `MutableSqliteDatabase` (read-only paged WAL overlay supports arbitrary multi-GB WAL files).
- `SqlCipherStorage` provides streaming page-level read-only decryption; encrypted writes still use `SqlCipherDatabase` with atomic temp-file-rename `saveSqlCipher`.
