# 0006: Oversized spatial index entries

- Status: Accepted
- Date: 2026-11-28

## Context

[ADR 0001](0001-bounds-aware-spatial-hashing.md) indexes a child in every cell its bounds touch. With the default 100 × 100 cells, a grid-aligned 2000 × 2000 child touches 441 cells under the inclusive edge rules. Moving it means removing and reinserting hundreds of bucket entries.

## Decision

Index a child in the grid if its bounds touch at most 64 cells. Above 64, store its ID in a separate set instead of any cell. Count the cells touched by the indexed layout bounds, so rotation and alignment can affect the count but zoom cannot. Keep all bounds in the same map, whichever route the ID takes.

The cell lookup path checks the oversized set separately using the same inclusive bounds test. The direct scan from [ADR 0004](0004-child-count-query-optimization.md) is unchanged: if the query touches more cells than there are children, scan the bounds map once. The cutoff for choosing the query path still counts all children.

## Trade-offs

The cutoff caps bucket work for moving or resizing a single child, but every cell-based query must check every oversized entry. Start at 64 rather than 16 so ordinary cards are less likely to leave the grid. This is a starting policy, not a measured optimum or a size limit for children.
