import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:infinite_lazy_grid/core/background.dart';

import '../../utils/measure_size.dart';
import '../spatial_hashing.dart';
import '../../utils/conversions.dart';
import '../render.dart';

import 'package:uuid/uuid.dart';

part 'types.dart';

/// Controller for [LazyCanvas]
class LazyCanvasController with ChangeNotifier {
  final Uuid _uuid = Uuid();
  Offset _gsTopLeftOffset = Offset.zero;
  double _baseScale = 1, _scale = 1;
  late Size _canvasSize;
  final Map<CanvasChildId, _ChildInfo> _children = {}; // CanvasChildId for IDs
  var _nextPaintOrder = 0;
  bool _init = false;
  final SpatialHashing<CanvasChildId> _spatialHash;
  TickerProvider? _ticker;
  AnimationController? _activeAnimation;
  bool _scaledDuringGesture = false;
  late BuildContext _context;
  CanvasChildId?
  _focusChildOnBuild; // if set, will focus on this child on the next render
  CanvasBackground _background;
  // these are used to cache result of widgetsWithScreenPositions
  List<ChildInfo> _lastRenderedWidgets = [];
  Offset? _lastProcessedOffset;
  double? _lastProcessedScale;
  bool _markDirty =
      false; // do any of the non scale or offset changes require a rebuild?
  bool _childMeasurementNotificationPending = false;
  bool _disposed = false;
  final bool useIdsFromArgs;
  OnWidgetEnteredRender? onWidgetEnteredRender;
  OnWidgetExitedRender? onWidgetExitedRender;
  Map<CanvasChildId, _ChildInfo> _renderedWidgets = {};
  PointerDownEventListener? rawPointerDownListener;
  PointerMoveEventListener? rawPointerMoveListener;
  PointerUpEventListener? rawPointerUpListener;
  PointerCancelEventListener? rawPointerCancelListener;
  PointerSignalEventListener? rawPointerSignalListener;

  bool debug;
  final Duration defaultAnimationDuration;
  final bool inertiaEnabled;
  final double inertiaFrictionCoefficient;
  final double buildExtentMultiplier;

  /// Minimum horizontal culling padding in logical screen pixels per side.
  final double minHorizontalBuildPadding;

  /// Extra logical screen pixels per side before a mounted child is culled.
  /// Zero uses the same bounds for mounting and unmounting.
  final double unmountPadding;

  /// Minimum zoom scale, or null for no lower limit.
  final double? minScale;

  /// Maximum zoom scale, or null for no upper limit.
  final double? maxScale;

  /// Supplied zoom limits must be finite, positive, and ordered.
  /// The initial scale of 1 is clamped to these limits.
  LazyCanvasController({
    this.minScale,
    this.maxScale,
    this.debug = false,
    this.buildExtentMultiplier = 2,
    this.minHorizontalBuildPadding = 200,
    this.unmountPadding = 0,
    Size hashCellSize = const Size(100, 100),
    this.defaultAnimationDuration = const Duration(milliseconds: 300),
    this.inertiaEnabled = true,
    this.inertiaFrictionCoefficient = 0.0000135,
    CanvasBackground background = const DotGridBackground(),
    this.useIdsFromArgs = false,
    this.onWidgetEnteredRender,
    this.onWidgetExitedRender,
    this.rawPointerSignalListener,
    this.rawPointerDownListener,
    this.rawPointerMoveListener,
    this.rawPointerUpListener,
    this.rawPointerCancelListener,
  }) : assert(buildExtentMultiplier >= 1),
       assert(inertiaFrictionCoefficient > 0 && inertiaFrictionCoefficient < 1),
       _background = background,
       _spatialHash = SpatialHashing<CanvasChildId>(cellSize: hashCellSize) {
    if (!minHorizontalBuildPadding.isFinite || minHorizontalBuildPadding < 0) {
      throw ArgumentError.value(
        minHorizontalBuildPadding,
        'minHorizontalBuildPadding',
        'Must be finite and nonnegative',
      );
    }
    if (!unmountPadding.isFinite || unmountPadding < 0) {
      throw ArgumentError.value(
        unmountPadding,
        'unmountPadding',
        'Must be finite and nonnegative',
      );
    }
    if (minScale != null && (!minScale!.isFinite || minScale! <= 0)) {
      throw ArgumentError.value(
        minScale,
        'minScale',
        'Must be finite and positive',
      );
    }
    if (maxScale != null && (!maxScale!.isFinite || maxScale! <= 0)) {
      throw ArgumentError.value(
        maxScale,
        'maxScale',
        'Must be finite and positive',
      );
    }
    if (minScale != null && maxScale != null && minScale! > maxScale!) {
      throw ArgumentError.value(
        maxScale,
        'maxScale',
        'Must be at least minScale',
      );
    }
    _baseScale = _scale = _clampScale(1);
  }
  // ==================== Getters ====================
  Offset get offset => _gsTopLeftOffset;
  double get scale => _scale;
  Size get canvasSize => _canvasSize;
  Offset get _ssCenter => Offset(_canvasSize.width / 2, _canvasSize.height / 2);
  Offset get _gsCenter => ssToGs(_ssCenter, _gsTopLeftOffset, _scale);
  bool get _renderCacheDirty =>
      _lastProcessedOffset != _gsTopLeftOffset ||
      _lastProcessedScale != _scale ||
      _markDirty;
  Offset get buildExtent {
    final horizontalPadding = max(
      _canvasSize.width * (buildExtentMultiplier - 1) / 2,
      minHorizontalBuildPadding,
    );
    return Offset(
          _canvasSize.width + 2 * horizontalPadding,
          _canvasSize.height * buildExtentMultiplier,
        ) /
        _scale;
  }

  CanvasBackground get background => _background;

  /// Immutable back-to-front snapshot of all children, including culled children.
  List<CanvasChildId> get childOrder => List.unmodifiable(
    _children.keys.toList()..sort(
      (a, b) => _children[a]!.paintOrder.compareTo(_children[b]!.paintOrder),
    ),
  );

  set background(CanvasBackground value) {
    if (identical(_background, value)) return;
    _background = value;
    markDirty();
  }

  // ==================== Callback Functions ====================

  /// Update the canvas size when the widget size changes.
  void onCanvasSizeChange(Size size) {
    if (size == Size.zero) {
      return; // ignore the zero side, linux first build pass error
    }
    if (_init && size == _canvasSize) return;

    _canvasSize = size; // allow resize due to canvas resize
    _init = true;
    Future.microtask(() {
      if (!_disposed) markDirty();
    });
  }

  /// Called when a child widget's size changes.
  void onChildSizeChange(CanvasChildId id, Size size) {
    final child = _children[id];
    if (child == null || child.lastRenderedSize == size) return;
    final bounds = _childBounds(child.gsPosition, size, child.rotation);
    _spatialHash.set(id, bounds);
    child.lastRenderedSize = size;
    if (_childMeasurementNotificationPending) return;
    _childMeasurementNotificationPending = true;
    Future.microtask(() {
      _childMeasurementNotificationPending = false;
      if (!_disposed) markDirty();
    });
  }

  /// Set the ticker provider for animations.
  void setTickerProvider(TickerProvider? ticker) {
    if (ticker == null) stopAnimation();
    _ticker = ticker;
  }

  void setBuildContext(BuildContext context) {
    _context = context;
  }

  // ==================== Utils ====================

  double _clampScale(double value) {
    if (minScale != null && value < minScale!) return minScale!;
    if (maxScale != null && value > maxScale!) return maxScale!;
    return value;
  }

  void markDirty() {
    _markDirty = true;
    // this is done instead of just notifyListeners() so as to differentiate
    // betweena adhoc calls to widgetsWithScreenPositions
    // if you need to call notifyListeners() from within this class,
    // it should always be with markDirty()
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  // ==================== Child Management ====================

  /// Add a child at a given position with a widget. Returns the child ID.
  /// You need the child size for optimising the focus on child
  /// [rotation] is clockwise radians around the layout center.
  CanvasChildId addChild(
    Offset position,
    Widget widget, {
    Size? childSize,
    double rotation = 0,
    CanvasChildId? id,
  }) {
    final bounds = _childBounds(position, childSize, rotation);
    final childId = _addChildInternal(
      position,
      widget,
      childSize: childSize,
      rotation: rotation,
      id: id,
      bounds: bounds,
    );
    markDirty();
    return childId;
  }

  CanvasChildId _addChildInternal(
    Offset position,
    Widget widget, {
    Size? childSize,
    double rotation = 0,
    CanvasChildId? id,
    required Rect bounds,
  }) {
    assert(!useIdsFromArgs || useIdsFromArgs && id != null);
    id ??= _uuid.v4();
    final child = _ChildInfo(
      gsPosition: position,
      rotation: rotation,
      widget: widget,
      lastRenderedSize: childSize,
      paintOrder: _nextPaintOrder,
    );
    _spatialHash.set(id, bounds);
    _children[id] = child;
    _nextPaintOrder++;
    return id;
  }

  List<CanvasChildId> addChildren(
    List<CanvasChildArgs> children, {
    CanvasChildId? focusOnBuild,
  }) {
    final childBounds = <Rect>[];
    for (final child in children) {
      childBounds.add(
        _childBounds(child.position, child.childSize, child.rotation),
      );
    }
    final ids = <CanvasChildId>[];
    for (var index = 0; index < children.length; index++) {
      final child = children[index];
      ids.add(
        _addChildInternal(
          child.position,
          child.widget,
          childSize: child.childSize,
          rotation: child.rotation,
          id: child.id,
          bounds: childBounds[index],
        ),
      );
    }
    _focusChildOnBuild = focusOnBuild;
    markDirty();
    return ids;
  }

  /// Remove a child by its ID.
  void removeChild(CanvasChildId id) {
    final child = _children[id];
    if (child == null) {
      throw _ChildNotFoundException;
    }
    _spatialHash.remove(id);
    _children.remove(id);
    markDirty();
  }

  /// Remove all children. Does not change where you are on the canvas.
  void clear() {
    _children.clear();
    _spatialHash.clear();
    _nextPaintOrder = 0;
    markDirty();
  }

  // ==================== Child Ordering ====================

  /// Sets the complete back-to-front paint and hit-test order atomically.
  /// Every existing ID, including culled children, must appear exactly once.
  /// Throws [ArgumentError] for missing, duplicate, unknown, or excess IDs,
  /// leaving order unchanged without notifying. Changed orders notify once;
  /// unchanged orders (including an empty stack) do not notify.
  void setChildOrder(List<CanvasChildId> ids) {
    if (ids.length != _children.length ||
        ids.toSet().length != ids.length ||
        ids.any((id) => !_children.containsKey(id))) {
      throw ArgumentError.value(ids, 'ids', 'Expected every existing ID once');
    }
    if (listEquals(childOrder, ids)) return;
    for (var index = 0; index < ids.length; index++) {
      _children[ids[index]]!.paintOrder = index;
    }
    _nextPaintOrder = ids.length;
    markDirty();
  }

  /// Checks whether [action] would change order, without notifying or mutating.
  /// Targets are deduplicated and all IDs are validated, as in the commands.
  /// Forward/backward throw [StateError] if a required layout size is unknown.
  bool canArrange(Iterable<CanvasChildId> ids, CanvasArrange action) =>
      arrangedOrder(ids, action) != null;

  /// Moves the bundle above the nearest overlapping unselected child above it.
  /// Preserves target and non-target relative order; see [canArrange] for errors.
  bool bringForward(Iterable<CanvasChildId> ids) =>
      _arrange(ids, CanvasArrange.forward);

  /// Moves the bundle below the nearest overlapping unselected child below it.
  /// Preserves target and non-target relative order; see [canArrange] for errors.
  bool sendBackward(Iterable<CanvasChildId> ids) =>
      _arrange(ids, CanvasArrange.backward);

  /// Paints and hit tests the ordered bundle above all other children.
  /// Returns whether order changed; changed commands notify exactly once.
  bool bringToFront(Iterable<CanvasChildId> ids) =>
      _arrange(ids, CanvasArrange.front);

  /// Paints and hit tests the ordered bundle below all other children.
  /// Returns whether order changed; changed commands notify exactly once.
  bool sendToBack(Iterable<CanvasChildId> ids) =>
      _arrange(ids, CanvasArrange.back);

  bool _arrange(Iterable<CanvasChildId> ids, CanvasArrange action) {
    final order = arrangedOrder(ids, action);
    if (order == null) return false;
    for (var index = 0; index < order.length; index++) {
      _children[order[index]]!.paintOrder = index;
    }
    _nextPaintOrder = order.length;
    markDirty();
    return true;
  }

  /// Proposes the complete back-to-front order without changing the canvas.
  /// Returns null for no change; validation matches [canArrange].
  List<CanvasChildId>? arrangedOrder(
    Iterable<CanvasChildId> ids,
    CanvasArrange action,
  ) {
    final targets = ids.toSet();
    for (final id in targets) {
      _requireChild(id);
    }
    if (targets.isEmpty) return null;
    final order = childOrder;
    final bundle = order.where(targets.contains).toList();
    final others = order.where((id) => !targets.contains(id)).toList();
    var insertion = action == CanvasArrange.front ? others.length : 0;
    if (action == CanvasArrange.forward || action == CanvasArrange.backward) {
      final forward = action == CanvasArrange.forward;
      final step = forward ? 1 : -1;
      final boundary = order.indexOf(forward ? bundle.last : bundle.first);
      if (boundary + step < 0 || boundary + step >= order.length) return null;
      final footprints = bundle.map(_childFootprint).toList();
      CanvasChildId? crossed;
      for (
        var index = boundary + step;
        index >= 0 && index < order.length;
        index += step
      ) {
        final candidate = order[index];
        if (targets.contains(candidate)) continue;
        final footprint = _childFootprint(candidate);
        if (footprints.any((path) => _footprintsOverlap(path, footprint))) {
          crossed = candidate;
          break;
        }
      }
      if (crossed == null) return null;
      insertion = others.indexOf(crossed) + (forward ? 1 : 0);
    }
    final result = others..insertAll(insertion, bundle);
    return listEquals(order, result) ? null : result;
  }

  /// Finds children intersecting [canvasRect] in canvas/grid coordinates.
  /// Returns an immutable back-to-front snapshot without building or notifying.
  /// Uses rotated layout rectangles, including cached sizes of culled children;
  /// unknown or empty sizes and edge-only contact do not count as overlap.
  /// Throws [ArgumentError] for nonfinite bounds; empty rectangles return no IDs.
  List<CanvasChildId> overlappingChildren(Rect canvasRect) {
    if (!canvasRect.isFinite) {
      throw ArgumentError.value(canvasRect, 'canvasRect', 'Must be finite');
    }
    if (canvasRect.isEmpty) return const [];
    final footprint = Path()..addRect(canvasRect);
    return List.unmodifiable(
      childOrder.where((id) {
        final size = _children[id]!.lastRenderedSize;
        return size != null &&
            !size.isEmpty &&
            _footprintsOverlap(footprint, _childFootprint(id));
      }),
    );
  }

  bool _footprintsOverlap(Path first, Path second) =>
      first.getBounds().overlaps(second.getBounds()) &&
      !Path.combine(PathOperation.intersect, first, second).getBounds().isEmpty;

  Path _childFootprint(CanvasChildId id) {
    final child = _children[id]!;
    final size = child.lastRenderedSize;
    if (size == null) {
      throw StateError('Layout size is unknown for child "$id"');
    }
    return (Path()..addRect(Offset.zero & size)).transform(
      childTransform(child.gsPosition, size, child.rotation).storage,
    );
  }

  // ==================== Child Updates ====================

  /// Read a snapshot without building or laying out the child.
  ChildInfo getInfo(CanvasChildId id) {
    final child = _requireChild(id);
    return ChildInfo(
      id: id,
      gsPosition: child.gsPosition,
      ssPosition: gsToSs(child.gsPosition, _gsTopLeftOffset, _scale),
      rotation: child.rotation,
      childSize: child.lastRenderedSize,
      child: child.widget,
    );
  }

  /// Apply supplied fields atomically. Null fields leave existing values unchanged.
  /// Returns whether anything changed; changed updates notify exactly once.
  /// [rotation] is clockwise radians around the layout center.
  bool update(
    CanvasChildId id, {
    Offset? position,
    double? rotation,
    Size? childSize,
    Widget? widget,
  }) {
    final child = _requireChild(id);
    _validateGeometry(
      position: position,
      rotation: rotation,
      childSize: childSize,
    );
    final changed = _updateChild(
      child,
      id,
      position: position,
      rotation: rotation,
      childSize: childSize,
      widget: widget,
    );
    if (changed) markDirty();
    return changed;
  }

  /// Move a child by [gridDelta] in canvas coordinates. Returns the child ID.
  CanvasChildId moveChildBy(CanvasChildId id, Offset gridDelta) {
    update(id, position: _requireChild(id).gsPosition + gridDelta);
    return id;
  }

  /// Move unique children together, validating every resulting position first.
  void moveChildrenBy(Iterable<CanvasChildId> ids, Offset gridDelta) {
    _validateGeometry(position: gridDelta);
    final positions = <CanvasChildId, Offset>{};
    final bounds = <CanvasChildId, Rect>{};
    for (final id in ids.toSet()) {
      final child = _requireChild(id);
      final position = child.gsPosition + gridDelta;
      _validateGeometry(position: position);
      positions[id] = position;
      if (position != child.gsPosition) {
        bounds[id] = _childBounds(
          position,
          child.lastRenderedSize,
          child.rotation,
        );
      }
    }
    var changed = false;
    for (final entry in positions.entries) {
      changed =
          _updateChild(
            _children[entry.key]!,
            entry.key,
            position: entry.value,
            bounds: bounds[entry.key],
          ) ||
          changed;
    }
    if (changed) markDirty();
  }

  _ChildInfo _requireChild(CanvasChildId id) =>
      _children[id] ?? (throw _ChildNotFoundException);

  void _validateGeometry({
    Offset? position,
    double? rotation,
    Size? childSize,
  }) {
    if (position != null && (!position.dx.isFinite || !position.dy.isFinite)) {
      throw ArgumentError.value(position, 'position', 'Must be finite');
    }
    if (rotation != null && !rotation.isFinite) {
      throw ArgumentError.value(rotation, 'rotation', 'Must be finite');
    }
    if (childSize != null &&
        (!childSize.width.isFinite ||
            !childSize.height.isFinite ||
            childSize.width < 0 ||
            childSize.height < 0)) {
      throw ArgumentError.value(
        childSize,
        'childSize',
        'Must be finite and nonnegative',
      );
    }
  }

  bool _updateChild(
    _ChildInfo child,
    CanvasChildId id, {
    Offset? position,
    double? rotation,
    Size? childSize,
    Widget? widget,
    Rect? bounds,
  }) {
    final positionChanged = position != null && position != child.gsPosition;
    final sizeChanged =
        childSize != null && childSize != child.lastRenderedSize;
    final rotationChanged = rotation != null && rotation != child.rotation;
    final widgetChanged = widget != null && widget != child.widget;
    if (!positionChanged &&
        !sizeChanged &&
        !rotationChanged &&
        !widgetChanged) {
      return false;
    }
    final geometryChanged = positionChanged || sizeChanged || rotationChanged;
    final newBounds = geometryChanged
        ? bounds ??
              _childBounds(
                position ?? child.gsPosition,
                childSize ?? child.lastRenderedSize,
                rotation ?? child.rotation,
              )
        : null;
    if (newBounds != null) _spatialHash.set(id, newBounds);
    if (positionChanged) {
      child.gsPosition = position;
    }
    child.lastRenderedSize = childSize ?? child.lastRenderedSize;
    child.rotation = rotation ?? child.rotation;
    child.widget = widget ?? child.widget;
    return true;
  }

  Rect _childBounds(Offset position, Size? size, double rotation) {
    _validateGeometry(position: position, rotation: rotation, childSize: size);
    if (size == null || size.isEmpty) {
      return Rect.fromLTWH(position.dx, position.dy, 0, 0);
    }
    final bounds = MatrixUtils.transformRect(
      childTransform(position, size, rotation),
      Offset.zero & size,
    );
    if (!bounds.left.isFinite ||
        !bounds.top.isFinite ||
        !bounds.right.isFinite ||
        !bounds.bottom.isFinite ||
        bounds.left > bounds.right ||
        bounds.top > bounds.bottom) {
      throw ArgumentError.value(bounds, 'bounds', 'Must be finite and ordered');
    }
    return bounds;
  }

  /// Called when a scale gesture starts.
  void onScaleStart(ScaleStartDetails details) {
    stopAnimation();
    _baseScale = _scale;
    _scaledDuringGesture = false;
  }

  /// Called when a scale gesture updates.
  /// Usually you would not want to override this
  void onScaleUpdate(ScaleUpdateDetails details) {
    // uses usual display conventions and final vector postion - initial vector position
    // convention is that if I drag from right to left, dx is negative
    // for top to bottom, dy is postive

    // scale + offset => scale then offset

    if (details.scale != 1) _scaledDuringGesture = true;
    final newScale = _clampScale(_baseScale * details.scale);
    if (newScale != _scale) {
      _scaledDuringGesture = true;
      _gsTopLeftOffset = newGsTopLeftOnScaling(
        _gsTopLeftOffset,
        details.localFocalPoint - details.focalPointDelta,
        _scale,
        newScale,
      );
      _scale = newScale;
    }

    if (details.focalPointDelta != Offset.zero) {
      // if ss distnace is x, and zoom is 2x, gs only moves by x/2
      _gsTopLeftOffset -= details.focalPointDelta / _scale;
    }

    markDirty();
  }

  /// Called when a scale gesture ends.
  void onScaleEnd(ScaleEndDetails details) {
    if (!inertiaEnabled || _scaledDuringGesture || _ticker == null) return;

    final velocity = details.velocity.pixelsPerSecond;
    final speed = velocity.distance;
    if (speed < kMinFlingVelocity) return;

    stopAnimation();
    final direction = velocity / speed;
    var lastPosition = 0.0;
    final animation = AnimationController.unbounded(vsync: _ticker!);
    _activeAnimation = animation;
    animation.addListener(() {
      final delta = animation.value - lastPosition;
      lastPosition = animation.value;
      _gsTopLeftOffset -= direction * delta / _scale;
      markDirty();
    });
    animation
        .animateWith(FrictionSimulation(inertiaFrictionCoefficient, 0, speed))
        .whenCompleteOrCancel(() => _disposeAnimation(animation));
  }

  /// Scroll the viewport by a screen-space pointer delta.
  void scrollBy(Offset screenDelta) {
    stopAnimation();
    _gsTopLeftOffset += screenDelta / _scale;
    markDirty();
  }

  /// Increment or decrement the scale by an additive delta value.
  /// Clamps to the zoom limits while preserving the focal point.
  void updateScalebyDelta(double delta, {Offset? focalPoint}) {
    stopAnimation();
    // added focalPoint param
    focalPoint ??= Offset(canvasSize.width / 2, canvasSize.height / 2);
    final newScale = _clampScale(_scale + delta);
    _gsTopLeftOffset = newGsTopLeftOnScaling(
      _gsTopLeftOffset,
      focalPoint,
      _scale,
      newScale,
    );
    _scale = newScale;
    markDirty();
  }

  /// Returns true if the child exists, false otherwise.
  bool hasChild(CanvasChildId id) {
    return _children.containsKey(id);
  }

  // ==================== Positioning Logic ====================

  /// Currently rendered widgets with their position info
  List<ChildInfo> widgetsWithScreenPositions({bool forceRebuild = false}) {
    if (!_init) return [];

    if (_focusChildOnBuild != null) {
      // if this is the first build, focus on the child if set
      focusOnChild(_focusChildOnBuild!, animate: false);
      _focusChildOnBuild = null;
    }

    // _renderCacheDirty depends on _markDirty + other stuff
    if (!_renderCacheDirty && !forceRebuild) {
      // if the render cache is not dirty, we can use the cached result
      return _lastRenderedWidgets;
    }

    _lastProcessedOffset = _gsTopLeftOffset;
    _lastProcessedScale = _scale;
    _markDirty = false;

    final next = _childrenWithinBuildArea(_gsCenter, buildExtent);

    // do the needed callbacks
    if (onWidgetEnteredRender != null || onWidgetExitedRender != null) {
      final exitedWidgets = [
        for (final id in _renderedWidgets.keys)
          if (!next.containsKey(id)) id,
      ];
      final enteredWidgets = [
        for (final id in next.keys)
          if (!_renderedWidgets.containsKey(id)) id,
      ];

      Future.microtask(() {
        if (_disposed) return;
        // so that the build is not blocked
        for (final id in exitedWidgets) {
          onWidgetExitedRender?.call(id);
        }
        for (final id in enteredWidgets) {
          onWidgetEnteredRender?.call(id);
        }
      });
    }
    _renderedWidgets = next;

    return _lastRenderedWidgets = next.keys.map(getInfo).toList();
  }

  Map<CanvasChildId, _ChildInfo> _childrenWithinBuildArea(
    Offset center,
    Offset extent,
  ) {
    Offset halfExtent = Offset(
      (extent.dx / 2).ceilToDouble(),
      (extent.dy / 2).ceilToDouble(),
    );
    final bounds = Rect.fromLTRB(
      center.dx - halfExtent.dx,
      center.dy - halfExtent.dy,
      center.dx + halfExtent.dx,
      center.dy + halfExtent.dy,
    );
    final ids = _spatialHash.query(bounds);
    if (unmountPadding > 0 && _renderedWidgets.isNotEmpty) {
      final outerBounds = bounds.inflate(unmountPadding / _scale);
      final discovered = ids.toSet();
      for (final entry in _renderedWidgets.entries) {
        final id = entry.key;
        if (identical(_children[id], entry.value) &&
            !discovered.contains(id) &&
            _spatialHash.intersects(id, outerBounds)) {
          ids.add(id);
        }
      }
    }
    ids.sort(
      (a, b) => _children[a]!.paintOrder.compareTo(_children[b]!.paintOrder),
    );
    return {for (final id in ids) id: _children[id]!};
  }

  // ==================== Centering & Focus Functions ====================

  /// Center the canvas so that the given screen-space offset is at the center of the viewport.
  void centerOnScreenOffset(
    Offset ssOffset, {
    Duration? duration,
    bool animate = true,
  }) {
    centerOnGridOffset(
      ssToGs(ssOffset, _gsTopLeftOffset, _scale),
      animate: animate,
    );
  }

  /// Center the canvas so that the given grid-space offset is at the center of the viewport.
  void centerOnGridOffset(
    Offset gsOffset, {
    Duration? duration,
    bool animate = true,
  }) {
    final newGsTopLeft = gsOffset - _ssCenter / _scale;
    if (animate) {
      animateToOffsetAndScale(
        offset: newGsTopLeft,
        duration: duration,
        scale: _scale,
      );
    } else {
      stopAnimation();
      _gsTopLeftOffset = newGsTopLeft;
      markDirty();
    }
  }

  /// Focus the viewport on a child by its ID, with a margin in screen-space.
  /// If it's already rendered, size will be picked up from the child widget. If not
  /// an offstage rendering will be used ( double render )
  /// Preferred horizontal margin used for [ScalingMode.fitInViewport].
  /// Fits rotated bounds in both viewport dimensions and centers using the resulting scale.
  /// Zoom limits take precedence over fitting; the child remains centered.
  void focusOnChild(
    CanvasChildId id, {
    ScalingMode scalingMode = ScalingMode.keepScale,
    bool animate = true,
    double preferredHorizontalMargin = 16,
    Duration? duration,
    Size? childSize,
    forceRedraw = false,
  }) {
    final childInfo = _requireChild(id);

    // try to figure out the size, take from render cache if available
    // else do an offstage render
    childSize ??= childInfo.lastRenderedSize != null && !forceRedraw
        ? childInfo.lastRenderedSize
        : measureWidgetSize(_context, childInfo.widget);

    _validateGeometry(childSize: childSize);
    _updateChild(childInfo, id, childSize: childSize);
    _markDirty = true;

    final bounds = MatrixUtils.transformRect(
      childTransform(childInfo.gsPosition, childSize!, childInfo.rotation),
      Offset.zero & childSize,
    );

    /*
    margin is symmetric on ltrb so
    2mx + cx = screenWidth
    2my + cy = screenHeight
    where c is rotated bounds size in screen space at newScale and m is margin
    centering in grid space is childCenter - screenCenter / newScale
    */

    double newScale = _scale;

    switch (scalingMode) {
      case ScalingMode.keepScale:
        // do nothing
        break;
      case ScalingMode.resetScale:
        newScale = 1;
      case ScalingMode.fitInViewport:
        // the scale needs to be determined in this case
        // the horizontal margin constrains x, viewport height constrains y; use the smaller scale
        final horizontalScale = bounds.width == 0
            ? double.infinity
            : (canvasSize.width - 2 * preferredHorizontalMargin) / bounds.width;
        final verticalScale = bounds.height == 0
            ? double.infinity
            : canvasSize.height / bounds.height;
        final fitScale = min(horizontalScale, verticalScale);
        if (fitScale.isFinite && fitScale > 0) newScale = fitScale;
        break;
    }

    newScale = _clampScale(newScale);
    final newGsTopLeft = bounds.center - _ssCenter / newScale;

    if (animate) {
      animateToOffsetAndScale(
        offset: newGsTopLeft,
        duration: duration,
        scale: newScale,
      );
    } else {
      stopAnimation();
      _gsTopLeftOffset = newGsTopLeft;
      _scale = newScale;
      markDirty();
    }
  }

  // ==================== Animation ====================

  /// Animate the canvas to a new offset and scale
  /// Clamps the target and animated scale to the zoom limits.
  Future<void> animateToOffsetAndScale({
    required Offset offset,
    required double scale,
    Duration? duration,
    Curve curve = Curves.easeInOut,
  }) async {
    stopAnimation();
    final anim = AnimationController(
      vsync: _ticker!,
      duration: duration ?? defaultAnimationDuration,
    );
    _activeAnimation = anim;
    final offsetTween = Tween<Offset>(begin: _gsTopLeftOffset, end: offset);
    final scaleTween = Tween<double>(begin: _scale, end: _clampScale(scale));

    final curvedAnimation = CurvedAnimation(parent: anim, curve: curve);
    final offsetAnimation = offsetTween.animate(curvedAnimation);
    final scaleAnimation = scaleTween.animate(curvedAnimation);

    anim.addListener(() {
      _gsTopLeftOffset = offsetAnimation.value;
      _scale = _clampScale(scaleAnimation.value);
      markDirty();
    });

    try {
      await anim.forward().orCancel;
    } on TickerCanceled {
      // A new interaction replaced this animation.
    } finally {
      curvedAnimation.dispose();
      _disposeAnimation(anim);
    }
  }

  /// Stops inertia or an animated viewport transition at its current position.
  void stopAnimation() {
    final animation = _activeAnimation;
    _activeAnimation = null;
    animation?.dispose();
  }

  void _disposeAnimation(AnimationController animation) {
    if (_activeAnimation == animation) stopAnimation();
  }
}
