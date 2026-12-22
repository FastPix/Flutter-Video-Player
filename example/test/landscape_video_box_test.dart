import 'package:fastpix_player_example/src/widgets/landscape_video_box.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lays out [ratio]-shaped content inside a [LandscapeVideoBox] under the loose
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
              child: LandscapeVideoBox(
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
  Rect box(WidgetTester tester) => tester.getRect(find.byKey(const Key('box')));
  Rect video(WidgetTester tester) =>
      tester.getRect(find.byKey(const Key('video')));

  testWidgets('a 16:9 video fills a 16:9 box, uncropped', (tester) async {
    await pump(tester, ratio: 16 / 9);

    expect(box(tester).size, const Size(400, 225));
    expect(video(tester), box(tester));
  });

  for (final (name, ratio) in [('wider', 2.4), ('narrower', 4 / 3)]) {
    testWidgets('a landscape video $name than 16:9 is whole and centred in it',
        (tester) async {
      await pump(tester, ratio: ratio);

      expect(box(tester).size, const Size(400, 225));
      final shown = video(tester);
      expect(shown.width / shown.height, closeTo(ratio, 0.01));
      expect(shown.width, lessThanOrEqualTo(400));
      expect(shown.height, lessThanOrEqualTo(225));
      expect(shown.center, box(tester).center);
    });
  }

  testWidgets('a vertical video keeps its natural size', (tester) async {
    await pump(tester, ratio: 9 / 16);

    // Height capped at 600, width from the shape.
    expect(box(tester).size, video(tester).size);
    expect(video(tester).height, 600);
  });

  testWidgets('the box stays 16:9 under the max-height cap', (tester) async {
    await pump(tester, ratio: 16 / 9, maxHeight: 180);

    expect(box(tester).size, const Size(320, 180));
    expect(video(tester), box(tester));
  });

  testWidgets('taps reach the video', (tester) async {
    var taps = 0;
    await pump(tester, ratio: 16 / 9, onTap: () => taps++);

    await tester.tapAt(box(tester).center);
    expect(taps, 1);
  });
}
