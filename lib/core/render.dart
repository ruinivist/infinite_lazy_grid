import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'; // HardwareKeyboard, LogicalKeyboardKey
import 'package:flutter/gestures.dart'; // PointerScrollEvent

import '../utils/styles.dart';
import '../utils/conversions.dart';
import 'background.dart';
import 'controller/controller.dart';

part 'debug.dart';

/// An infinite canvas that places all the children at the specified positions.
/// Needs a [LazyCanvasController] to control the canvas and a [CanvasBackground] to draw the background.
class LazyCanvas extends StatefulWidget {
  final LazyCanvasController controller;
  final int mousePanButtons;

  /// Wraps each mounted child in a [RepaintBoundary].
  ///
  /// Set to false to manage boundaries yourself. Changing this on a mounted
  /// canvas can reset child state.
  final bool addRepaintBoundaries;

  /// Temporarily paints and targets this child above the document stack.
  /// Does not change controller order or remount keyed child state.
  final CanvasChildId? foregroundChildId;

  /// Composes the viewport and app overlays inside the canvas gesture region.
  /// Keep the supplied viewport at the region's origin and original size.
  final Widget Function(BuildContext context, Widget viewport)? viewportBuilder;
  final void Function(LazyCanvasController controller, Offset delta)?
  onPointerScroll;

  const LazyCanvas({
    required this.controller,
    this.mousePanButtons = kPrimaryMouseButton,
    this.addRepaintBoundaries = true,
    this.foregroundChildId,
    this.viewportBuilder,
    this.onPointerScroll,
    super.key,
  });

  @override
  State<LazyCanvas> createState() => _LazyCanvasState();
}

class _LazyCanvasState extends State<LazyCanvas>
    with TickerProviderStateMixin<LazyCanvas> {
  final _touchPointerIds = <int>{};

  @override
  void initState() {
    super.initState();
    widget.controller.setTickerProvider(this);
  }

  @override
  void didUpdateWidget(covariant LazyCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.setTickerProvider(null);
      widget.controller.setTickerProvider(this);
    }
  }

  @override
  void dispose() {
    widget.controller.setTickerProvider(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    widget.controller.setBuildContext(context);
    return Listener(
      behavior: HitTestBehavior
          .translucent, // ensure scroll signals are captured even on empty space
      onPointerSignal: (event) {
        if (event is PointerScaleEvent) {
          final delta = (event.scale - 1) * 0.25; // sensitivity
          widget.controller.updateScalebyDelta(
            delta,
            focalPoint: event.localPosition,
          );
        } else if (event is PointerScrollEvent) {
          final pressed = HardwareKeyboard.instance.logicalKeysPressed;
          if (pressed.contains(LogicalKeyboardKey.controlLeft) ||
              pressed.contains(LogicalKeyboardKey.controlRight)) {
            final delta = (-event.scrollDelta.dy) * 0.0015; // sensitivity
            if (delta != 0) {
              widget.controller.updateScalebyDelta(
                delta,
                focalPoint: event.localPosition,
              );
            }
          } else if (event.scrollDelta.dy != 0) {
            GestureBinding.instance.pointerSignalResolver.register(event, (
              event,
            ) {
              final delta = Offset(
                0,
                (event as PointerScrollEvent).scrollDelta.dy,
              );
              final handler = widget.onPointerScroll;
              if (handler == null) {
                widget.controller.scrollBy(delta);
              } else {
                handler(widget.controller, delta);
              }
            });
          }
        }
        // handle any other registered signal events
        widget.controller.rawPointerSignalListener?.call(event);
      },
      onPointerDown: (event) {
        _handleTouch(event);
        widget.controller.rawPointerDownListener?.call(event);
      },
      onPointerMove: (event) {
        _handleTouch(event);
        widget.controller.rawPointerMoveListener?.call(event);
      },
      onPointerUp: (event) {
        _handleTouch(event);
        widget.controller.rawPointerUpListener?.call(event);
      },
      onPointerCancel: (event) {
        _handleTouch(event);
        widget.controller.rawPointerCancelListener?.call(event);
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          _NonMouseScaleGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                _NonMouseScaleGestureRecognizer
              >(_NonMouseScaleGestureRecognizer.new, (recognizer) {
                _configureScaleRecognizer(recognizer);
              }),
          _MouseScaleGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                _MouseScaleGestureRecognizer
              >(_MouseScaleGestureRecognizer.new, (recognizer) {
                recognizer.mousePanButtons = widget.mousePanButtons;
                _configureScaleRecognizer(recognizer);
              }),
        },
        child: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final childrenWithPositions = List<ChildInfo>.of(
              widget.controller.widgetsWithScreenPositions(),
            );
            final foregroundIndex = childrenWithPositions.indexWhere(
              (info) => info.id == widget.foregroundChildId,
            );
            if (foregroundIndex >= 0) {
              childrenWithPositions.add(
                childrenWithPositions.removeAt(foregroundIndex),
              );
            }
            final children = childrenWithPositions.map((info) {
              Widget child = info.child;
              if (widget.controller.debug) {
                child = _Debug(
                  id: info.id,
                  gs: info.gsPosition,
                  ss: info.ssPosition,
                  child: child,
                );
              }
              final key = ValueKey<String>(info.id);
              return widget.addRepaintBoundaries
                  ? RepaintBoundary(key: key, child: child)
                  : KeyedSubtree(key: key, child: child);
            }).toList();
            Widget viewport = _CanvasRenderObject(
              childInfos: childrenWithPositions,
              canvasBackground: widget.controller.background,
              scale: widget.controller.scale,
              gridSpaceOffset: widget.controller.offset,
              onCanvasSizeChange: widget.controller.onCanvasSizeChange,
              onChildSizeChange: widget.controller.onChildSizeChange,
              children: children,
            );

            if (widget.controller.debug) {
              viewport = Stack(
                children: [
                  viewport,
                  Positioned(
                    top: 16,
                    left: 16,
                    child: Text(
                      'Offset: (${widget.controller.offset.dx.toStringAsFixed(2)}, '
                      '${widget.controller.offset.dy.toStringAsFixed(2)})\n'
                      'Scale: ${widget.controller.scale.toStringAsFixed(1)}',
                      style: monospaceStyle(context),
                    ),
                  ),
                ],
              );
            }
            return widget.viewportBuilder?.call(context, viewport) ?? viewport;
          },
        ),
      ),
    );
  }

  void _configureScaleRecognizer(ScaleGestureRecognizer recognizer) {
    recognizer
      ..onStart = widget.controller.onScaleStart
      ..onUpdate = widget.controller.onScaleUpdate
      ..onEnd = widget.controller.onScaleEnd;
  }

  void _handleTouch(PointerEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    if (event is PointerDownEvent) {
      if (!event.localPosition.isFinite) return;
      if (_touchPointerIds.isEmpty) {
        widget.controller.stopAnimation();
      }
      _touchPointerIds.add(event.pointer);
      return;
    }
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _touchPointerIds.remove(event.pointer);
    }
  }
}

class _NonMouseScaleGestureRecognizer extends ScaleGestureRecognizer {
  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      event.kind != PointerDeviceKind.mouse &&
      event.kind != PointerDeviceKind.stylus &&
      event.kind != PointerDeviceKind.invertedStylus &&
      super.isPointerAllowed(event);
}

class _MouseScaleGestureRecognizer extends ScaleGestureRecognizer {
  int mousePanButtons = kPrimaryMouseButton;

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) => false;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      event.kind == PointerDeviceKind.mouse &&
      event.buttons & mousePanButtons != 0 &&
      super.isPointerAllowed(event);
}

/// A combined widget for all the render object of the children + background.
/// Everything is in screen space here
class _CanvasRenderObject extends MultiChildRenderObjectWidget {
  final List<ChildInfo> childInfos;
  final double scale;
  final Offset gridSpaceOffset;
  final CanvasBackground canvasBackground;
  final Function onCanvasSizeChange;
  final Function onChildSizeChange;

  const _CanvasRenderObject({
    required this.childInfos,
    required this.scale,
    required this.gridSpaceOffset,
    required this.canvasBackground,
    required this.onCanvasSizeChange,
    required this.onChildSizeChange,
    required super.children, // children go to the MultiChildRenderObjectWidget
  }) : assert(
         childInfos.length == children.length,
         'Children and information must have the same length',
       ),
       assert(scale != 0);

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _CanvasRenderBox(
      childInfos: childInfos,
      scale: scale,
      gridSpaceOffset: gridSpaceOffset,
      canvasBackground: canvasBackground,
      onCanvasSizeChange: onCanvasSizeChange,
      onChildSizeChange: onChildSizeChange,
    );
  }

  @override
  void updateRenderObject(BuildContext context, _CanvasRenderBox renderObject) {
    renderObject
      ..childInfos = childInfos
      ..canvasBackground = canvasBackground
      ..gridSpaceOffset = gridSpaceOffset
      ..scale = scale
      ..updateSizeCallbacks(onCanvasSizeChange, onChildSizeChange);
  }
}

class _CanvasWidgetParentData extends ContainerBoxParentData<RenderBox> {
  // there is already an "offset" defined in BoxParentdata that is exactly what I want
  late CanvasChildId id;
  double rotation = 0;
}

class _CanvasRenderBox extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _CanvasWidgetParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _CanvasWidgetParentData> {
  CanvasBackground _canvasBackground;
  List<ChildInfo> _childInfos;
  Offset _gridSpaceOffset;
  double _scale;
  Function onCanvasSizeChange;
  Function onChildSizeChange;

  _CanvasRenderBox({
    required List<ChildInfo> childInfos,
    required double scale,
    required Offset gridSpaceOffset,
    required CanvasBackground canvasBackground,
    required this.onCanvasSizeChange,
    required this.onChildSizeChange,
  }) : _childInfos = childInfos,
       _scale = scale,
       _gridSpaceOffset = gridSpaceOffset,
       _canvasBackground = canvasBackground;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CanvasWidgetParentData) {
      child.parentData = _CanvasWidgetParentData();
    }
  }

  /// Records the next child list and applies position and rotation immediately
  /// when the mounted children still match it. Otherwise, layout applies them
  /// after Flutter updates the render children.
  set childInfos(List<ChildInfo> childInfos) {
    final previous = _childInfos;
    _childInfos = childInfos;

    // A different child count means we can't update the current list by index.
    if (childCount != childInfos.length ||
        previous.length != childInfos.length) {
      markNeedsLayout();
      return;
    }

    // Check the old order and actual sizes before writing any transforms.
    // The previous snapshot may still hold a size hint that layout corrected.
    var child = firstChild;
    for (var i = 0; i < childInfos.length; i++) {
      final renderChild = child!;
      if (previous[i].id != childInfos[i].id ||
          !renderChild.hasSize ||
          renderChild.size != childInfos[i].childSize) {
        markNeedsLayout();
        return;
      }
      child = childAfter(renderChild);
    }

    // With the same children in place, update the transforms without layout.
    child = firstChild;
    var transformChanged = false;
    for (final info in childInfos) {
      final data = child!.parentData! as _CanvasWidgetParentData;
      if (data.offset != info.ssPosition || data.rotation != info.rotation) {
        data.offset = info.ssPosition;
        data.rotation = info.rotation;
        transformChanged = true;
      }
      child = data.nextSibling;
    }
    if (transformChanged) _markNeedsTransformUpdate();
  }

  set scale(double scale) {
    if (_scale != scale) {
      _scale = scale;
      // Zoom changes the transform, not the child's layout constraints.
      _markNeedsTransformUpdate();
    }
  }

  void _markNeedsTransformUpdate() {
    markNeedsPaint();
    // Accessibility bounds use the same transform as paint.
    markNeedsSemanticsUpdate();
  }

  void updateSizeCallbacks(
    Function canvasSizeChange,
    Function childSizeChange,
  ) {
    if (onCanvasSizeChange != canvasSizeChange ||
        onChildSizeChange != childSizeChange) {
      onCanvasSizeChange = canvasSizeChange;
      onChildSizeChange = childSizeChange;
      // A replacement controller needs measurements even if nothing resized.
      markNeedsLayout();
    }
  }

  set gridSpaceOffset(Offset gridSpaceOffset) {
    if (_gridSpaceOffset != gridSpaceOffset) {
      _gridSpaceOffset = gridSpaceOffset;
      markNeedsPaint();
    }
  }

  set canvasBackground(CanvasBackground canvasBackground) {
    if (!identical(_canvasBackground, canvasBackground)) {
      if (attached) {
        _canvasBackground.repaint?.removeListener(_handleBackgroundRepaint);
      }
      _canvasBackground = canvasBackground;
      if (attached) {
        _canvasBackground.repaint?.addListener(_handleBackgroundRepaint);
      }
      markNeedsPaint();
    }
  }

  void _handleBackgroundRepaint() => markNeedsPaint();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _canvasBackground.repaint?.addListener(_handleBackgroundRepaint);
  }

  @override
  void detach() {
    _canvasBackground.repaint?.removeListener(_handleBackgroundRepaint);
    super.detach();
  }

  @override
  void performLayout() {
    assert(childCount == _childInfos.length);
    size = constraints.biggest; // expand as much as possible for the parent
    onCanvasSizeChange(size); // notify the controller about the size

    RenderBox? child = firstChild;

    int index = 0;
    while (child != null) {
      final _CanvasWidgetParentData childParentData =
          child.parentData! as _CanvasWidgetParentData;
      final info = _childInfos[index++];
      childParentData.offset = info.ssPosition;
      childParentData.id = info.id;
      childParentData.rotation = info.rotation;
      child.layout(constraints.loosen(), parentUsesSize: true);

      // notify the controller about the size of the child
      onChildSizeChange(childParentData.id, child.size);

      child = childParentData.nextSibling;
    }
  }

  @override
  void paint(PaintingContext context, Offset canvasStartOffset) {
    assert(childCount == _childInfos.length);

    // Clip composited child layers too, so they cannot paint outside the canvas viewport.
    context.pushClipRect(needsCompositing, canvasStartOffset, Offset.zero & size, (
      context,
      _,
    ) {
      // use the canvas background painter, pass it the canvas and that should handle drawing the background
      _canvasBackground.paint(
        context.canvas,
        canvasStartOffset,
        _gridSpaceOffset,
        _scale,
        size,
      );

      // though using ssPositionns here directly worked for me but docs using the parentData
      // to get this info is the convention as child can be reordered ( though this will always
      // change the offset as well so should work for me ) and this is the flutter way of implementation
      // on most other stuff ( single source of truth for paint & hit test etc )
      RenderBox? child = firstChild;
      while (child != null) {
        final _CanvasWidgetParentData childParentData =
            child.parentData! as _CanvasWidgetParentData;

        // Apply transformation using pushTransform for proper coordinate handling
        final transform = _transformFor(child);

        // Note: initially I was using context.canvas.translate and context.canvas.scale
        // but that doesn't work with say using a SingleChildScrollView inside a child
        // so using pushTransform is the way to go here

        // PaintingContext applies the canvas offset around the child transform.
        context.pushTransform(needsCompositing, canvasStartOffset, transform, (
          context,
          offset,
        ) {
          context.paintChild(child!, offset);
        });

        child = childParentData.nextSibling;
      }
    });
  }

  Matrix4 _transformFor(RenderBox child) {
    final data = child.parentData! as _CanvasWidgetParentData;
    return childTransform(
      data.offset,
      child.size,
      data.rotation,
      scale: _scale,
    );
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    transform.multiply(_transformFor(child as RenderBox));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    RenderBox? child = lastChild;
    while (child != null) {
      final _CanvasWidgetParentData childParentData =
          child.parentData! as _CanvasWidgetParentData;

      bool isHit;
      if (_scale == 1.0 && childParentData.rotation == 0) {
        // Fast path: only translated, no scale or rotation
        isHit = result.addWithPaintOffset(
          offset: childParentData.offset,
          position: position,
          hitTest: (BoxHitTestResult result, Offset transformed) {
            return child!.hitTest(result, position: transformed);
          },
        );
      } else {
        // same paint transform for hit testing when scaled or rotated
        isHit = result.addWithPaintTransform(
          transform: _transformFor(child),
          position: position,
          hitTest: (BoxHitTestResult result, Offset transformed) {
            return child!.hitTest(result, position: transformed);
          },
        );
      }

      if (isHit) {
        return true;
      }

      child = childParentData.previousSibling;
    }
    return false;
  }
}
