import 'package:better_player_plus/better_player_plus.dart';
// The cue type is not exported from the package barrel.
// ignore: implementation_imports
import 'package:better_player_plus/src/subtitles/better_player_subtitle.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_subtitles_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/player_test_harness.dart';

/// Captions in a portrait player were drawn at the engine's fullscreen sizes.
///
/// A fixed 14pt, 20pt above the bottom (50pt with the controls up): in a
/// portrait player ~220pt tall the text wrapped onto extra lines and stacked
/// up to the middle of the video. A portrait phone player now draws them
/// smaller and nearer the bottom; fullscreen keeps the engine's sizes.
void main() {
  PlayerTestHarness.install();

  test('unbound, it is the engine\'s own defaults', () {
    final subtitles = FastPixSubtitlesConfiguration();
    const engine = BetterPlayerSubtitlesConfiguration();
    expect(subtitles.fontSize, engine.fontSize);
    expect(subtitles.bottomPadding, engine.bottomPadding);
  });

  test('compact, it is smaller and nearer the bottom', () {
    final subtitles = FastPixSubtitlesConfiguration()..isCompact = () => true;
    expect(subtitles.fontSize, FastPixSubtitlesConfiguration.compactFontSize);
    expect(
      subtitles.bottomPadding,
      FastPixSubtitlesConfiguration.compactBottomPadding,
    );
  });

  Future<FastPixPlayerController> playerOn(
    WidgetTester tester,
    Size logicalScreen,
  ) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = logicalScreen * 3;
    addTearDown(tester.view.reset);
    final controller = FastPixPlayerController();
    await tester.runAsync(
      () => PlayerTestHarness.load(controller, PlayerTestHarness.source('a')),
    );
    return controller;
  }

  bool compactOf(FastPixPlayerController controller) {
    final subtitles = controller
        .betterPlayerController!
        .betterPlayerConfiguration
        .subtitlesConfiguration;
    return subtitles.fontSize == FastPixSubtitlesConfiguration.compactFontSize;
  }

  testWidgets('a phone in portrait draws them compact', (tester) async {
    final controller = await playerOn(tester, const Size(390, 844));
    expect(compactOf(controller), isTrue);
    await tester.runAsync(controller.dispose);
  });

  testWidgets('a phone in landscape keeps the engine\'s sizes', (tester) async {
    final controller = await playerOn(tester, const Size(844, 390));
    expect(compactOf(controller), isFalse);
    await tester.runAsync(controller.dispose);
  });

  testWidgets('a tablet in portrait keeps the engine\'s sizes', (tester) async {
    final controller = await playerOn(tester, const Size(820, 1180));
    expect(compactOf(controller), isFalse);
    await tester.runAsync(controller.dispose);
  });

  testWidgets('the engine\'s own drawer draws the cue at the compact size',
      (tester) async {
    final controller = await playerOn(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: FastPixPlayer(controller: controller),
          ),
        ),
      ),
    );
    final engine = controller.betterPlayerController!;
    engine.subtitlesLines.add(
      BetterPlayerSubtitle('1\n00:00:01.000 --> 00:00:03.000\nHello', true),
    );
    // Two position updates, as playback delivers many: the drawer only reads
    // the position from its next update, and may be rebuilt after the first.
    for (final ms in [2000, 2100]) {
      await tester.runAsync(
        () => engine.videoPlayerController!.seekTo(Duration(milliseconds: ms)),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }
    final drawn = find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains('Hello'),
    );
    expect(drawn, findsWidgets);
    final sizes = <double>{};
    for (final element in drawn.evaluate()) {
      (element.widget as RichText).text.visitChildren((span) {
        final size = span.style?.fontSize;
        if (size != null) sizes.add(size);
        return true;
      });
    }
    expect(sizes, {FastPixSubtitlesConfiguration.compactFontSize});
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(controller.dispose);
  });
}
