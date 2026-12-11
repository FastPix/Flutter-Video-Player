import 'dart:async';
import 'dart:io';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_routed_http.dart';
import 'support/player_test_harness.dart';

const _english = ('English', 'en');
const _hindi = ('Hindi', 'hi');

String _audio(String quality, (String, String) audio) =>
    '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-$quality-0",NAME="${audio.$1}",'
    'LANGUAGE="${audio.$2}",AUTOSELECT=YES,DEFAULT=NO,CHANNELS="2",'
    'URI="${audio.$2}_$quality.m3u8"\n';

String _master(Iterable<String> audioLines) =>
    '#EXTM3U\n'
    '#EXT-X-VERSION:4\n'
    '${audioLines.join()}'
    '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="audio-hi-0"\n'
    '360p.m3u8\n';

const _qualities = ['hi', 'med', 'lo'];

/// FastPix streams can declare one audio at three qualities, each a manifest
/// line of its own. The viewer is offered it once, and a switch names it by
/// its position among the platform player's tracks, which are merged too.
void main() {
  PlayerTestHarness.install();

  late Map<String, FutureOr<FakeReply?>> replies;
  HttpOverrides? previous;

  setUp(() {
    replies = <String, FutureOr<FakeReply?>>{};
    previous = HttpOverrides.current;
    HttpOverrides.global = FakeRoutedHttpOverrides(
      (uri) => replies[uri.path.split('/').last],
    );
  });

  tearDown(() => HttpOverrides.global = previous);

  Future<FastPixPlayerController> load(
    String playbackId,
    Iterable<String> audioLines, {
    String? saved,
    void Function(FastPixPlayerEvent)? onReady,
  }) async {
    replies['$playbackId.m3u8'] = FakeReply.text(200, _master(audioLines));
    final controller = FastPixPlayerController()..setPreferredAudioTrack(saved);
    if (onReady != null) {
      controller.addEventListener(
        FastPixPlayerEventTypes.audioTracksReady,
        onReady,
      );
    }
    await PlayerTestHarness.load(
      controller,
      FastPixPlayerDataSource.hls(playbackId: playbackId, title: playbackId),
    );
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.progressTick(controller);
    return controller;
  }

  List<String?> labels(FastPixPlayerController controller) =>
      controller.getAudioTracks().map((t) => t.label).toList();

  List<String?> selected(FastPixPlayerController controller) => controller
      .getAudioTracks()
      .where((t) => t.isSelected)
      .map((t) => t.label)
      .toList();

  /// The name and position last sent to the platform player.
  (Object?, Object?) lastNativeSwitch() {
    final arguments =
        PlayerTestHarness.platform.calls
                .lastWhere((call) => call.method == 'setAudioTrack')
                .arguments
            as Map;
    return (arguments['name'], arguments['index']);
  }

  test('one audio at three qualities is one track', () async {
    final announced = <int>[];
    final controller = await load(
      'quality-one',
      _qualities.map((q) => _audio(q, ('default', 'und'))),
      onReady: (e) =>
          announced.add((e as FastPixAudioTracksReadyEvent).tracks.length),
    );
    expect(labels(controller), ['default']);
    expect(selected(controller), ['default']);
    expect(announced, [1]);
    await controller.dispose();
  });

  // The manifest may list all of one language first, or all of one quality.
  final orders = <String, List<String>>{
    'by-language': [
      for (final audio in [_english, _hindi])
        for (final quality in _qualities) _audio(quality, audio),
    ],
    'by-quality': [
      for (final quality in _qualities)
        for (final audio in [_english, _hindi]) _audio(quality, audio),
    ],
  };

  for (final MapEntry(key: order, value: lines) in orders.entries) {
    test('two languages listed $order: each once, and both switch', () async {
      final controller = await load('quality-$order', lines);
      expect(labels(controller), ['English', 'Hindi']);
      expect(selected(controller), ['English']);
      final [english, hindi] = controller.getAudioTracks();

      await controller.setAudioTrack(hindi);
      expect(lastNativeSwitch(), ('Hindi', 1));
      expect(controller.getCurrentAudioTrack(), hindi);
      expect(selected(controller), ['Hindi']);

      await controller.setAudioTrack(english);
      expect(lastNativeSwitch(), ('English', 0));
      expect(controller.getCurrentAudioTrack(), english);
      expect(controller.getAudioTracks(), [english, hindi]);
      await controller.dispose();
    });
  }

  test('a saved language starts on the right platform track', () async {
    final controller = await load(
      'quality-saved',
      orders['by-language']!,
      saved: 'Hindi',
    );
    expect(lastNativeSwitch(), ('Hindi', 1));
    expect(selected(controller), ['Hindi']);
    await controller.dispose();
  });

  test('tracks sharing only a name or only a language stay apart', () async {
    final controller = await load('quality-distinct', [
      _audio('hi', _english),
      _audio('hi', ('Commentary', 'en')),
      _audio('hi', ('Commentary', 'hi')),
    ]);
    expect(labels(controller), ['English', 'Commentary', 'Commentary']);
    expect(controller.getAudioTracks().map((t) => t.id), ['0', '1', '2']);
    await controller.dispose();
  });
}
