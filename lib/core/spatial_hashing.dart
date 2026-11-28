import 'dart:math';
import 'dart:ui' show Rect, Size;

typedef _CellKey = Point<int>;
typedef _CellRange = ({int startX, int endX, int startY, int endY});

/// Data structure for spatial hashing to get widgets to be built quickly
/// based on their bounds in a 2D grid.
class SpatialHashing<T> {
  static const _maxCellsPerEntry = 64;

  final Size cellSize;
  final Map<_CellKey, Set<T>> _cellMap = {};
  final Map<T, Rect> _boundsById = {};
  final Set<T> _oversizedIds = {};

  SpatialHashing({required this.cellSize}) {
    if (!cellSize.width.isFinite ||
        !cellSize.height.isFinite ||
        cellSize.width <= 0 ||
        cellSize.height <= 0) {
      throw ArgumentError.value(
        cellSize,
        'cellSize',
        'Must be finite and positive',
      );
    }
  }

  Rect _validatedBounds(Rect bounds, String name) {
    if (!bounds.left.isFinite ||
        !bounds.top.isFinite ||
        !bounds.right.isFinite ||
        !bounds.bottom.isFinite ||
        bounds.left > bounds.right ||
        bounds.top > bounds.bottom) {
      throw ArgumentError.value(bounds, name, 'Must be finite and ordered');
    }
    return bounds.isEmpty
        ? Rect.fromLTWH(bounds.left, bounds.top, 0, 0)
        : bounds;
  }

  _CellRange _cellRange(Rect bounds) => (
    startX: (bounds.left / cellSize.width).floor(),
    endX: (bounds.right / cellSize.width).floor(),
    startY: (bounds.top / cellSize.height).floor(),
    endY: (bounds.bottom / cellSize.height).floor(),
  );

  Iterable<_CellKey> _cells(_CellRange range) sync* {
    final (:startX, :endX, :startY, :endY) = range;
    for (var x = startX; x <= endX; x++) {
      for (var y = startY; y <= endY; y++) {
        yield Point(x, y);
      }
    }
  }

  void set(T id, Rect bounds) {
    final newBounds = _validatedBounds(bounds, 'bounds');
    final oldBounds = _boundsById[id];
    if (oldBounds == newBounds) return;
    final range = _cellRange(newBounds);
    if (oldBounds != null) _unindex(id, oldBounds);

    _boundsById[id] = newBounds;
    if (_cellCountExceeds(range, _maxCellsPerEntry)) {
      _oversizedIds.add(id);
      return;
    }
    for (final key in _cells(range)) {
      _cellMap.putIfAbsent(key, () => <T>{}).add(id);
    }
  }

  void _unindex(T id, Rect bounds) {
    if (_oversizedIds.remove(id)) return;
    for (final key in _cells(_cellRange(bounds))) {
      final ids = _cellMap[key];
      ids?.remove(id);
      if (ids?.isEmpty ?? false) _cellMap.remove(key);
    }
  }

  void remove(T id) {
    final bounds = _boundsById.remove(id);
    if (bounds != null) _unindex(id, bounds);
  }

  // Compare the inclusive span without subtracting across the full int range.
  static bool _spanExceeds(int start, int end, int limit) =>
      start < 0 ? end >= start + limit : end - start >= limit;

  static bool _cellCountExceeds(_CellRange range, int limit) =>
      _spanExceeds(range.startX, range.endX, limit) ||
      _spanExceeds(
        range.startY,
        range.endY,
        limit ~/ (range.endX - range.startX + 1),
      );

  static bool _intersects(Rect bounds, Rect area) =>
      bounds.left <= area.right &&
      bounds.right >= area.left &&
      bounds.top <= area.bottom &&
      bounds.bottom >= area.top;

  /// Tests one indexed entry against an area, including edge contact.
  bool intersects(T id, Rect area) {
    final bounds = _boundsById[id];
    return bounds != null && _intersects(bounds, area);
  }

  List<T> query(Rect area) {
    final queryBounds = _validatedBounds(area, 'area');
    final range = _cellRange(queryBounds);
    if (_cellCountExceeds(range, _boundsById.length)) {
      return [
        for (final entry in _boundsById.entries)
          if (_intersects(entry.value, queryBounds)) entry.key,
      ];
    }

    final seen = <T>{};
    final results = <T>[];

    for (final key in _cells(range)) {
      final ids = _cellMap[key];
      if (ids == null) continue;
      for (final id in ids) {
        if (!seen.add(id)) continue;
        if (_intersects(_boundsById[id]!, queryBounds)) {
          results.add(id);
        }
      }
    }
    for (final id in _oversizedIds) {
      if (_intersects(_boundsById[id]!, queryBounds)) results.add(id);
    }

    return results;
  }

  void clear() {
    _cellMap.clear();
    _boundsById.clear();
    _oversizedIds.clear();
  }
}
