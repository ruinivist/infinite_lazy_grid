# 0005: Cull hysteresis

- Status: Accepted
- Date: 2026-11-28

## Context

When mounting and unmounting use the same boundary, panning back and forth across it repeatedly discards and recreates a child's widget state. A larger build extent would move the boundary without solving that problem, and would also mount new children farther from the viewport.

## Decision

Keep the existing build extent as the mount boundary. Add opt-in `unmountPadding` in logical screen pixels per side, defaulting to `0`. A child that was already mounted stays mounted until its indexed bounds no longer touch the padded boundary. As with discovery, these are rotated layout bounds for a known size and the origin otherwise. Removing a child does not keep it alive in the padding, and a new child with the same ID must meet the normal mount boundary.

The controller applies both boundaries in the same batched culling pass. It queries the spatial index for new mounts as before and checks only previously mounted children for retention, using their current indexed bounds. Paint order still applies to the combined result. Enter and exit callbacks continue to report changes to the mounted ID set.

## Consequences

With padding enabled, panning near the mount boundary can preserve widget state, while more offscreen children may stay mounted and exit callbacks may arrive later. The default preserves the existing boundary and callback behavior. `64` is a starting value to try, not a measured optimum.
