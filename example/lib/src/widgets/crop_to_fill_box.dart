import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Gives a landscape video a taller box on a portrait screen by cropping its
/// sides, the way most video apps fill the top of a watch page.
///
/// The child is a surface that sizes itself to the video's shape
/// (`matchVideoAspectRatio`). It is laid out once at its natural size to learn
/// that shape:
///
/// * Landscape (wider than tall): the box becomes [aspectRatio] across the
///   full width, the child is laid out again at the box's height, centred,
///   and the sides that overflow are clipped.
/// * Portrait or square: the child keeps its natural size, so a vertical video
///   looks the same as before.
///
/// The crop is done here, in layout, rather than with the player's
/// `videoFit`, because that is fixed when the engine is created and would
/// crop fullscreen too.
class CropToFillBox extends SingleChildRenderObjectWidget {
  const CropToFillBox({super.key, this.aspectRatio = 4 / 3, super.child});

  /// Width divided by height of the box a landscape video fills.
  final double aspectRatio;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCropToFillBox(aspectRatio);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderCropToFillBox).aspectRatio = aspectRatio;
  }
}

class _RenderCropToFillBox extends RenderProxyBox {
  _RenderCropToFillBox(this._aspectRatio);

  double _aspectRatio;
  set aspectRatio(double value) {
    if (value == _aspectRatio) return;
    _aspectRatio = value;
    markNeedsLayout();
  }

  /// Where the (possibly oversized) child sits inside this box.
  Offset _childOffset = Offset.zero;

  final LayerHandle<ClipRectLayer> _clipLayer = LayerHandle<ClipRectLayer>();

  /// The box height for a landscape child of [natural] size, or null when the
  /// child keeps its natural size.
  double? _croppedHeight(BoxConstraints constraints, Size natural) {
    final isLandscape = natural.height > 0 && natural.width > natural.height;
    if (!isLandscape || !constraints.hasBoundedWidth) return null;
    final height = constraints.constrainHeight(
      constraints.maxWidth / _aspectRatio,
    );
    // Already as tall as the target box: nothing to gain by cropping.
    return height > natural.height ? height : null;
  }

  /// The child's constraints at [height]: that height, and room to be as wide
  /// as its shape needs. Bounded, because the engine's video needs a real box.
  static BoxConstraints _croppedConstraints(double height) =>
      BoxConstraints(maxWidth: height * 4, maxHeight: height);

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    final natural = child.getDryLayout(constraints.loosen());
    final height = _croppedHeight(constraints, natural);
    if (height == null) return constraints.constrain(natural);
    return Size(constraints.maxWidth, height);
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    final height = _croppedHeight(constraints, child.size);
    if (height == null) {
      size = constraints.constrain(child.size);
      _childOffset = Offset.zero;
      return;
    }
    child.layout(_croppedConstraints(height), parentUsesSize: true);
    size = Size(constraints.maxWidth, height);
    _childOffset = Offset(
      (size.width - child.size.width) / 2,
      (size.height - child.size.height) / 2,
    );
  }

  bool get _overflows =>
      child != null &&
      (_childOffset.dx < 0 ||
          _childOffset.dy < 0 ||
          child!.size.width > size.width ||
          child!.size.height > size.height);

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    if (!_overflows) {
      _clipLayer.layer = null;
      context.paintChild(child, offset + _childOffset);
      return;
    }
    _clipLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      (context, offset) => context.paintChild(child, offset + _childOffset),
      oldLayer: _clipLayer.layer,
    );
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _overflows ? Offset.zero & size : null;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null || !size.contains(position)) return false;
    return result.addWithPaintOffset(
      offset: _childOffset,
      position: position,
      hitTest: (result, transformed) =>
          child.hitTest(result, position: transformed),
    );
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    transform.translateByDouble(_childOffset.dx, _childOffset.dy, 0, 1);
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }
}
