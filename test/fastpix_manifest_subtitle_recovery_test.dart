import 'package:better_player_plus/better_player_plus.dart';
// The cue type is not exported from the engine's barrel.
// ignore: implementation_imports
import 'package:better_player_plus/src/subtitles/better_player_subtitle.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/managers/fastpix_manifest_subtitle_recovery.dart';
import 'package:fastpix_video_player/src/utils/fastpix_subtitle_track_store.dart';
import 'package:flutter_test/flutter_test.dart';

BetterPlayerSubtitlesSource _segmented(String name) =>
    BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.network,
      name: name,
      asmsIsSegmented: true,
      asmsSegmentsTime: 5000,
      asmsSegments: [
        for (var i = 0; i < 4; i++)
          BetterPlayerAsmsSubtitleSegment(
            Duration(seconds: i * 5),
            Duration(seconds: i * 5 + 5),
            'https://cdn.example.com/$name/$i.vtt',
          ),
      ],
    );

/// An engine with an in-manifest segmented English track, wired as the
/// controller wires it.
class _Rig {
  _Rig({List<Duration> retryDelays = const <Duration>[]}) {
    engine.betterPlayerSubtitlesSourceList
      ..add(english)
      ..add(BetterPlayerSubtitlesSource(type: BetterPlayerSubtitlesSourceType.none));
    recovery = FastPixManifestSubtitleRecovery(
      () => engine,
      retryDelays: retryDelays,
    )..reconcile(); // As the controller does when the tracks are listed.
    engine.addEventsListener((event) {
      if (event.betterPlayerEventType ==
          BetterPlayerEventType.changedSubtitles) {
        recovery.reconcile();
      }
    });
  }

  final BetterPlayerController engine =
      BetterPlayerController(const BetterPlayerConfiguration());
  final BetterPlayerSubtitlesSource english = _segmented('English');
  late final FastPixManifestSubtitleRecovery recovery;

  final BetterPlayerSubtitle cue = BetterPlayerSubtitle(
    '1\n00:00:01.000 --> 00:00:02.000\nHello',
    true,
  );

  Future<void> selectEnglish() async {
    await engine.setupSubtitleSource(english);
    engine.subtitlesLines.add(cue);
    await _settle();
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  setUp(FastPixSubtitleTrackStore.instance.debugClear);
  final network = FastPixNetworkMonitor.instance;

  tearDown(network.stop);

  test('the network coming back selects the track again, keeping its cues',
      () async {
    final rig = _Rig();
    await rig.selectEnglish();

    network.debugSetNetwork(FastPixNetworkType.none);
    network.debugSetNetwork(FastPixNetworkType.wifi);
    await _settle();

    final selected = rig.engine.betterPlayerSubtitlesSource!;
    // A new source object: the engine forgets the segments it asked for.
    expect(identical(selected, rig.english), isFalse);
    expect(selected.name, 'English');
    expect(selected.asmsSegments, rig.english.asmsSegments);
    // The engine's own menu offers the same entry, now the selected one.
    expect(identical(rig.engine.betterPlayerSubtitlesSourceList.first, selected),
        isTrue);
    expect(rig.engine.subtitlesLines, <BetterPlayerSubtitle>[rig.cue]);
    rig.recovery.dispose();
  });

  test('refreshes again after each timed wait', () async {
    final rig = _Rig(retryDelays: const [Duration(milliseconds: 10)]);
    await rig.selectEnglish();

    network.debugSetNetwork(FastPixNetworkType.none);
    network.debugSetNetwork(FastPixNetworkType.wifi);
    await _settle();
    final first = rig.engine.betterPlayerSubtitlesSource;

    await Future<void>.delayed(const Duration(milliseconds: 30));
    await _settle();
    expect(identical(rig.engine.betterPlayerSubtitlesSource, first), isFalse);
    expect(rig.engine.subtitlesLines, <BetterPlayerSubtitle>[rig.cue]);
    rig.recovery.dispose();
  });

  test('going offline again cancels the timed refreshes', () async {
    final rig = _Rig(retryDelays: const [Duration(milliseconds: 10)]);
    await rig.selectEnglish();

    network.debugSetNetwork(FastPixNetworkType.none);
    network.debugSetNetwork(FastPixNetworkType.wifi);
    await _settle();
    final afterReturn = rig.engine.betterPlayerSubtitlesSource;
    network.debugSetNetwork(FastPixNetworkType.none);

    await Future<void>.delayed(const Duration(milliseconds: 30));
    await _settle();
    expect(identical(rig.engine.betterPlayerSubtitlesSource, afterReturn),
        isTrue);
    rig.recovery.dispose();
  });

  test('does nothing while subtitles are off', () async {
    final rig = _Rig();
    await rig.selectEnglish();
    final off = rig.engine.betterPlayerSubtitlesSourceList.last;
    await rig.engine.setupSubtitleSource(off);
    await _settle();

    network.debugSetNetwork(FastPixNetworkType.none);
    network.debugSetNetwork(FastPixNetworkType.wifi);
    await _settle();
    expect(identical(rig.engine.betterPlayerSubtitlesSource, off), isTrue);
    rig.recovery.dispose();
  });

  test('does nothing after dispose', () async {
    final rig = _Rig();
    await rig.selectEnglish();
    rig.recovery.dispose();

    network.debugSetNetwork(FastPixNetworkType.none);
    network.debugSetNetwork(FastPixNetworkType.wifi);
    await _settle();
    expect(identical(rig.engine.betterPlayerSubtitlesSource, rig.english),
        isTrue);
  });
}
