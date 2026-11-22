# Child-count query optimization

Status: Complete

## Goal and scope

Implement [ADR 0004](../adrs/0004-child-count-query-optimization.md) in `lib/core/spatial_hashing.dart`. Commit `82c3b07` is an ancestor of `main`, and the current spatial index source matches that revision. The controller’s `_childrenWithinBuildArea` is the only production caller of `SpatialHashing.query` and sorts the returned IDs by `paintOrder`. Leave that call and the rest of the canvas behavior unchanged.

## Implementation

1. Keep the existing query validation and empty-bounds normalization. Derive the inclusive start and end cell coordinates with the same floor-based calculation used for indexing. Reuse that range for cell iteration if selected.
2. Determine whether the cell count exceeds `_boundsById.length` without enumerating cells or multiplying potentially large integer spans. On the fallback path, iterate stored ID and bounds entries directly. On the cell path, continue deduplicating candidate IDs. Use one inclusive intersection predicate in both paths and return a mutable list for the controller to sort in place.
3. In `test/core/spatial_hashing_test.dart`, start with more covered cells than indexed children to select the fallback. Add out-of-range entries until the counts are equal, then repeat the same query to exercise cell lookup. Assert exact results without relying on list order or converting the results to a set, so duplicates fail the test. Cover negative cell coordinates, boundary contact, point bounds, multi-cell children, and misses that share a cell with the query. Add a large finite query over a tiny index to guard against overflow in the count comparison.

## Verification

- Run the focused spatial tests, then `flutter test` and `flutter analyze`. The full suite includes controller culling and paint-order coverage.
- Use a temporary Flutter test harness to compare the baseline and candidate in the same local runtime. Use 100×100 cells, the same deterministic set of 94 bounds, and repeated pan positions with world-space query extents of 48,960×30,600 at 10% zoom and 9,792×6,120 at 50%. Also run a narrow query spanning a few cells in a 10,000-object index, with matching and nonmatching candidates.
- Check that both versions return the same IDs for each workload. Warm up both, alternate timing order over repeated batches, and report median time per query, batch size, and runtime. Keep setup and result checks outside timed loops. Use the narrow workload to check for fast-path regression; report any measured slowdown and its size. These timings cover the spatial index, not rendering or application FPS.

## Results

All 107 tests passed, and `flutter analyze` reported no issues. The benchmark returned matching IDs at every sampled pan position. Results are medians of seven timed batches on Linux with Flutter 3.47.6 (`flutter test`, Dart 3.13.5).

| Query workload | Queries per batch | Baseline µs/query | Candidate µs/query |
| --- | ---: | ---: | ---: |
| 10% zoom, 94 objects | 90 | 5,504.48 | 1.46 |
| 50% zoom, 94 objects | 90 | 204.28 | 1.08 |
| Narrow query, 10,000 objects | 90,000 | 0.613 | 0.589 |

The narrow query showed no slowdown in this local run. No frame timing or other runtimes were measured.
