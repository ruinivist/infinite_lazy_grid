# 0004: Child-count query optimization

- Status: Accepted
- Date: 2026-11-22

## Context

[ADR 0001](0001-bounds-aware-spatial-hashing.md) uses a spatial hash to avoid checking every canvas child on each pan or zoom. At low zoom, the build area can cover far more cells than there are indexed children. A 1440×900 viewport with a 3.4× build extent and 100×100 world-space cells covers about 150,000 cells at 10% zoom and about 6,200 at 50%, even on a canvas with only 94 children.

## Decision

Before visiting any cells, `SpatialHashing.query` will compare the number of cells covered by the query with the number of entries in `_boundsById`. If the query covers strictly more cells than there are entries, check the stored bounds directly. Otherwise, keep the cell lookup and candidate deduplication. Both paths use the same inclusive intersection rules: edge and corner contact count, and empty bounds are treated as points at their top-left origins.

This qualifies ADR 0001's query strategy: the fallback stays inside the index and does not walk the controller's child collection or measure widgets. The controller still sorts returned IDs by paint order. Overscan, rendering, gestures, and index updates are unchanged.

## Trade-offs

Cell count is a rough estimate of query cost: it ignores bucket occupancy and the different costs of a cell lookup and a bounds check. A hard zoom cutoff would miss the role of viewport size, cell size, and child count. Comparing the two counts uses data the index already has and avoids maintaining another index. Large child bounds can still be expensive to insert or update.
