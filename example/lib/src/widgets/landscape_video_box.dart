import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Keeps the player at 16:9 for a landscape video, without cropping it.
///
/// The child is a surface that sizes itself to the video's shape
/// (`matchVideoAspectRatio`). It is laid out once at its natural size to learn
/// that shape:
///
/// * Landscape (wider than tall): the box is 16:9. A 16:9 video fills it; any
///   other landscape shape is centred in it, whole.
/// * Portrait or square: the box is the child's natural size.
class LandscapeVideoBox extends SingleChildRenderObjectWidget {
  const LandscapeVideoBox({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLandscapeVideoBox();
}

class _RenderLandscapeVideoBox extends RenderAligningShiftedBox {
  _RenderLandscapeVideoBox()
      : super(alignment: Alignment.center, textDirection: null);

  /// The 16:9 box for a landscape child of [natural] size, or null when the
  /// box is the child's own size.
  static Size? _landscapeBox(BoxConstraints constraints, Size natural) {
    final isLandscape = natural.height > 0 && natural.width > natural.height;
    if (!isLandscape || !constraints.hasBoundedWidth) return null;
    // Narrower, still 16:9, where the height is capped.
    return constraints.constrainSizeAndAttemptToPreserveAspectRatio(
      Size(constraints.maxWidth, constraints.maxWidth * 9 / 16),
    );
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    final natural = child.getDryLayout(constraints.loosen());
    return _landscapeBox(constraints, natural) ??
        constraints.constrain(natural);
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    final box = _landscapeBox(constraints, child.size);
    if (box == null) {
      size = constraints.constrain(child.size);
    } else {
      child.layout(BoxConstraints.loose(box), parentUsesSize: true);
      size = box;
    }
    alignChild();
  }
}
