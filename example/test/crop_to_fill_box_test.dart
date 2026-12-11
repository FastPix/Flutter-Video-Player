import 'package:fastpix_player_example/src/widgets/crop_to_fill_box.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lays out [ratio]-shaped content inside a [CropToFillBox] under the loose
/// width-[width], max-height-[maxHeight] constraints the watch page gives it.
Future<void> pump(
  WidgetTester tester, {
  required double ratio,
  double width = 400,
  double maxHeight = 600,
  VoidCallback? onTap,
}) {
  return tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: CropToFillBox(
                key: const Key('box'),
                child: GestureDetector(
                  onTap: onTap,
                  child: AspectRatio(
                    key: const Key('video'),
                    aspectRatio: ratio,
                    child: const ColoredBox(color: Colors.black),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('a 16:9 video fills a 4:3 box with its sides cropped',
      (tester) async {
    await pump(tester, ratio: 16 / 9);

    expect(tester.getSize(find.byKey(const Key('box'))), const Size(400, 300));
    final video = tester.getRect(find.byKey(const Key('video')));
    expect(video.height, 300);
    expect(video.width, closeTo(533.3, 0.1));
    // Centred: equal overflow either side.
    expect(video.left, closeTo(-66.7, 0.1));
    expect(find.byType(ClipRect), findsNothing,
        reason: 'clipped in the render object, not with a widget');
  });

  testWidgets('a vertical video keeps its natural size', (tester) async {
    await pump(tester, ratio: 9 / 16);

    // Height capped at 600, width from the shape — unchanged from before.
    expect(
      tester.getSize(find.byKey(const Key('box'))),
      tester.getSize(find.byKey(const Key('video'))),
    );
    expect(tester.getSize(find.byKey(const Key('video'))).height, 600);
  });

  testWidgets('the box height respects the max-height cap', (tester) async {
    await pump(tester, ratio: 16 / 9, maxHeight: 260);

    expect(tester.getSize(find.byKey(const Key('box'))), const Size(400, 260));
    expect(tester.getSize(find.byKey(const Key('video'))).height, 260);
  });

  testWidgets('a video already taller than the box is not cropped',
      (tester) async {
    await pump(tester, ratio: 1.2);

    expect(tester.getSize(find.byKey(const Key('box'))),
        tester.getSize(find.byKey(const Key('video'))));
  });

  testWidgets('taps reach the cropped child inside the box', (tester) async {
    var taps = 0;
    await pump(tester, ratio: 16 / 9, onTap: () => taps++);

    final box = tester.getRect(find.byKey(const Key('box')));
    await tester.tapAt(box.center);
    expect(taps, 1);
    // Just right of the box the child still extends (cropped overflow), but
    // it is not drawn there, so it must not take the tap either.
    await tester.tapAt(box.centerRight + const Offset(30, 0));
    expect(taps, 1);
  });
}
