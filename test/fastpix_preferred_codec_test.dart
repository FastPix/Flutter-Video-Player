import 'dart:async';
import 'dart:io';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_codec_bridge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_routed_http.dart';
import 'support/player_test_harness.dart';

const _avcMime = 'video/avc';
const _hevcMime = 'video/hevc';

String _variant(String codec, int width, int height, int bandwidth) =>
    '#EXT-X-STREAM-INF:BANDWIDTH=$bandwidth,'
    'CODECS="$codec,mp4a.40.2",RESOLUTION=${width}x$height\n'
    '${codec.split('.').first}_$height.m3u8\n';

final _h264 = [
  _variant('avc1.640028', 1920, 1080, 18000000),
  _variant('avc1.64001f', 1280, 720, 10000000),
  _variant('avc1.64000d', 256, 144, 560000),
];
final _h265 = [
  _variant('hvc1.1.2.L123.80', 1920, 1080, 12000000),
  _variant('hvc1.1.2.L60.80', 256, 144, 400000),
];

List<(String, int)> _levels(FastPixPlayerController controller) => [
  for (final level in controller.getQualityLevels())
    if (!level.isAuto) (level.label, level.bitrate),
];

FastPixPlayerErrorEvent? _codecError(FastPixPlayerController c) =>
    FastPixCodecErrorCode.values.any((e) => e.code == c.lastError?.code)
    ? c.lastError
    : null;

/// Android: the codec is ExoPlayer's preference, strict when one is set.
void main() {
  PlayerTestHarness.install();

  const channel = MethodChannel('fastpix_video_player/precache');
  late Map<String, FutureOr<FakeReply?>> replies;
  late List<(int, String, bool)> sent;
  late bool decodable;
  // MIME types without a decoder, when [decodable].
  late Set<String> undecodable;
  late bool hardwareHevc;
  late Object? playing;
  late int codecReads;
  // Read by the route on every request. The engine keeps one HttpClient for
  // manifests, made under the overrides of the first test, so a test routes
  // through this rather than replacing the overrides.
  late FakeReply? Function(Uri uri)? route;
  HttpOverrides? previous;

  setUp(() {
    replies = {};
    sent = [];
    decodable = true;
    undecodable = {};
    hardwareHevc = true;
    playing = null;
    codecReads = 0;
    route = null;
    FastPixCodecBridge.resetForTesting();
    previous = HttpOverrides.current;
    HttpOverrides.global = FakeRoutedHttpOverrides(
      (uri) => route?.call(uri) ?? replies[uri.path.split('/').last],
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'canDecodeHevc':
              return hardwareHevc;
            case 'getCurrentVideoCodec':
              codecReads++;
              return playing;
            case 'setPreferredVideoCodec':
              final arguments = call.arguments as Map;
              sent.add((
                arguments['textureId'] as int,
                arguments['mimeType'] as String,
                arguments['strict'] as bool,
              ));
              return decodable &&
                  !undecodable.contains(arguments['mimeType']);
          }
          return null;
        });
  });

  tearDown(() {
    HttpOverrides.global = previous;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  String master(List<String> variants) => '#EXTM3U\n${variants.join()}';

  Future<void> open(
    FastPixPlayerController controller,
    String id,
    List<String> variants,
  ) async {
    replies['$id.m3u8'] = FakeReply.text(200, master(variants));
    await PlayerTestHarness.load(
      controller,
      FastPixPlayerDataSource.hls(playbackId: id, title: id),
    );
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.progressTick(controller);
  }

  const h264Levels = [('1080p', 18000000), ('720p', 10000000), ('144p', 560000)];
  const h265Levels = [('1080p', 12000000), ('144p', 400000)];

  group('automatic', () {
    test('a device decoding H.265 in hardware plays and lists only H.265',
        () async {
      final controller = FastPixPlayerController();
      await open(controller, 'auto-hevc', [..._h264, ..._h265]);
      expect(sent, [
        (PlayerTestHarness.platform.created.last, _hevcMime, false),
      ]);
      expect(controller.getQualityLevels().first.isAuto, isTrue);
      expect(_levels(controller), h265Levels);
      await controller.dispose();
    });

    test('a device without it plays and lists only H.264', () async {
      hardwareHevc = false;
      final controller = FastPixPlayerController();
      await open(controller, 'auto-avc', [..._h264, ..._h265]);
      expect(sent.single.$2, _avcMime);
      expect(_levels(controller), h264Levels);
      await controller.dispose();
    });

    test('a video in H.264 only lists its levels, with no error', () async {
      final controller = FastPixPlayerController();
      await open(controller, 'auto-single', _h264);
      expect(_levels(controller), h264Levels);
      expect(controller.lastError, isNull);
      await controller.dispose();
    });
  });

  for (final (codec, mime, expected) in [
    (FastPixVideoCodec.h264, _avcMime, h264Levels),
    (FastPixVideoCodec.h265, _hevcMime, h265Levels),
  ]) {
    test('${codec.name} is sent strict and only it lists', () async {
      final controller = FastPixPlayerController()..setPreferredCodec(codec);
      await open(controller, 'codec-${codec.name}', [..._h264, ..._h265]);
      expect(sent, [(PlayerTestHarness.platform.created.last, mime, true)]);
      expect(_levels(controller), expected);
      await controller.dispose();
    });
  }

  test('H.264 is played even where H.265 would be picked', () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'codec-forced-avc', [..._h264, ..._h265]);
    expect(sent.single.$2, _avcMime);
    expect(_levels(controller), h264Levels);
    await controller.dispose();
  });

  test('every later video gets the codec too', () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'codec-first', [..._h264, ..._h265]);
    await open(controller, 'codec-second', [..._h265, ..._h264]);
    expect(sent.map((call) => call.$2), [_avcMime, _avcMime]);
    expect(sent.last.$1, PlayerTestHarness.platform.created.last);
    expect(_levels(controller), h264Levels);
    await controller.dispose();
  });

  List<FastPixCodecFallbackEvent> fallbacks(FastPixPlayerController c) {
    final events = <FastPixCodecFallbackEvent>[];
    c.addEventListener(
      FastPixPlayerEventTypes.codecFallback,
      (e) => events.add(e as FastPixCodecFallbackEvent),
    );
    return events;
  }

  group('a video without the codec', () {
    test('plays the other, with a warning', () async {
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h265);
      final warnings = fallbacks(controller);
      await open(controller, 'codec-missing', _h264);

      expect(sent, [(PlayerTestHarness.platform.created.last, _avcMime, true)]);
      expect(_levels(controller), h264Levels);
      expect(controller.lastError, isNull);
      final warning = warnings.single;
      expect(warning.type, FastPixPlayerEventTypes.codecFallback);
      expect(warning.requestedCodec, FastPixVideoCodec.h265);
      expect(warning.codec, FastPixVideoCodec.h264);
      expect(warning.reason, FastPixCodecErrorCode.codecUnavailable);
      expect(
        warning.message,
        "H.265 isn't available for this video, so it's playing in Auto (H.264).",
      );
      await controller.dispose();
    });

    test('falls back once listed when its master could not be read first',
        () async {
      var requests = 0;
      route = (uri) {
        if (!uri.path.endsWith('codec-late.m3u8')) return null;
        // The check before loading fails; the engine's own read succeeds.
        return requests++ == 0
            ? FakeReply.text(503, '')
            : FakeReply.text(200, master(_h264));
      };
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h265);
      final warnings = fallbacks(controller);
      final announced = <int>[];
      controller.addEventListener(
        FastPixPlayerEventTypes.qualityLevelsReady,
        (e) =>
            announced.add((e as FastPixQualityLevelsReadyEvent).levels.length),
      );
      await PlayerTestHarness.load(
        controller,
        PlayerTestHarness.source('codec-late'),
      );
      await PlayerTestHarness.settle(8);
      await PlayerTestHarness.progressTick(controller);
      await PlayerTestHarness.settle();

      expect(warnings.single.reason, FastPixCodecErrorCode.codecUnavailable);
      expect(sent.last.$2, _avcMime);
      expect(_levels(controller), h264Levels);
      expect(announced, isNotEmpty);
      expect(controller.lastError, isNull);
      await controller.dispose();
    });

    test('going back to automatic warns no more', () async {
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h265);
      final warnings = fallbacks(controller);
      await open(controller, 'codec-back', _h264);
      controller.setPreferredCodec(null);
      await PlayerTestHarness.settle(8);
      expect(warnings, hasLength(1));
      expect(_levels(controller), h264Levels);
      await controller.dispose();
    });
  });

  test('changed to automatic while a video without the codec loads, the '
      'video plays', () async {
    final held = Completer<FakeReply?>();
    replies['codec-race.m3u8'] = held.future;
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h265);
    final load = controller.initialize(
      dataSource: PlayerTestHarness.source('codec-race'),
      configuration: PlayerTestHarness.configuration(),
    );
    await PlayerTestHarness.settle();
    controller.setPreferredCodec(null);
    held.complete(FakeReply.text(200, master(_h264)));
    await load;
    expect(controller.betterPlayerController, isNotNull);
    expect(controller.lastError, isNull);
    await controller.dispose();
  });

  group('a device without a decoder for the codec', () {
    test('plays the other, with a warning', () async {
      undecodable = {_hevcMime};
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h265);
      final warnings = fallbacks(controller);
      await open(controller, 'codec-undecodable', [..._h264, ..._h265]);
      expect(sent.map((call) => call.$2), [_hevcMime, _avcMime]);
      expect(_levels(controller), h264Levels);
      expect(controller.lastError, isNull);
      final warning = warnings.single;
      expect(warning.codec, FastPixVideoCodec.h264);
      expect(warning.reason, FastPixCodecErrorCode.decoderUnavailable);
      expect(
        warning.message,
        "This device can't play H.265, so the video is playing in Auto (H.264).",
      );
      await controller.dispose();
    });

    for (final (name, variants, calls) in [
      ('a video in that codec only', _h265, [_hevcMime]),
      // Neither decodes: restricted to the codec set again.
      (
        'a device decoding neither',
        [..._h264, ..._h265],
        [_hevcMime, _avcMime, _hevcMime],
      ),
    ]) {
      test('$name has nothing to play: its player error is reported as '
          'decoderUnavailable', () async {
        decodable = false;
        final controller = FastPixPlayerController()
          ..setPreferredCodec(FastPixVideoCodec.h265);
        final warnings = fallbacks(controller);
        await open(controller, 'codec-nothing-${calls.length}', variants);
        expect(sent.map((call) => call.$2), calls);
        expect(sent.last.$3, isTrue);
        expect(warnings, isEmpty);

        const raw = 'MediaCodecVideoRenderer error, decoder init failed';
        await PlayerTestHarness.platform.emitError(
          PlayerTestHarness.platform.created.last,
          raw,
        );
        await PlayerTestHarness.settle();
        final error = _codecError(controller)!;
        expect(error.code, FastPixCodecErrorCode.decoderUnavailable.code);
        expect(error.message, "This device can't play H.265 video");
        expect(error.data?['underlyingError'], contains(raw));
        await controller.dispose();
      });
    }
  });

  test('a player error with no codec set is not a codec error', () async {
    decodable = false;
    final controller = FastPixPlayerController();
    await open(controller, 'codec-plain-error', [..._h264, ..._h265]);
    await PlayerTestHarness.platform.emitError(
      PlayerTestHarness.platform.created.last,
      'Source error',
    );
    await PlayerTestHarness.settle();
    expect(controller.lastError, isNotNull);
    expect(_codecError(controller), isNull);
    await controller.dispose();
  });

  test('changing it mid-video announces the new list, and null goes back '
      'to automatic', () async {
    final controller = FastPixPlayerController();
    final announced = <int>[];
    controller.addEventListener(
      FastPixPlayerEventTypes.qualityLevelsReady,
      (e) => announced.add((e as FastPixQualityLevelsReadyEvent).levels.length),
    );
    await open(controller, 'codec-live', [..._h264, ..._h265]);
    controller.setPreferredCodec(FastPixVideoCodec.h264);
    await PlayerTestHarness.settle();
    expect(_levels(controller), h264Levels);
    controller.setPreferredCodec(null);
    await PlayerTestHarness.settle();
    expect(_levels(controller), h265Levels);
    expect(sent.map((call) => (call.$2, call.$3)), [
      (_hevcMime, false),
      (_avcMime, true),
      (_hevcMime, false),
    ]);
    // Auto first, then each codec's levels: 2 H.265 or 3 H.264, plus Auto.
    expect(announced, [3, 4, 3]);
    await controller.dispose();
  });

  test('a chosen level moves to the same size, or to automatic', () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'codec-chosen', [..._h264, ..._h265]);
    FastPixQualityLevel level(String label) =>
        controller.getQualityLevels().firstWhere((l) => l.label == label);

    await controller.setQualityLevel(level('1080p'));
    controller.setPreferredCodec(FastPixVideoCodec.h265);
    await PlayerTestHarness.settle();
    expect(controller.getCurrentQualityLevel()?.bitrate, 12000000);

    controller.setPreferredCodec(FastPixVideoCodec.h264);
    await PlayerTestHarness.settle();
    await controller.setQualityLevel(level('720p'));
    controller.setPreferredCodec(FastPixVideoCodec.h265);
    await PlayerTestHarness.settle();
    expect(controller.isQualityAuto, isTrue);
    await controller.dispose();
  });

  group('getCurrentCodec', () {
    test('reads the format the player decodes', () async {
      final controller = FastPixPlayerController();
      expect(await controller.getCurrentCodec(), isNull);
      await open(controller, 'current-android', [..._h264, ..._h265]);
      playing = _hevcMime;
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h265);
      playing = _avcMime;
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h264);
      playing = null;
      expect(await controller.getCurrentCodec(), isNull);
      await controller.dispose();
    });
  });

  group('codecChanged', () {
    List<FastPixVideoCodec> listen(FastPixPlayerController controller) {
      final codecs = <FastPixVideoCodec>[];
      controller.addEventListener(
        FastPixPlayerEventTypes.codecChanged,
        (e) => codecs.add((e as FastPixCodecChangedEvent).codec),
      );
      return codecs;
    }

    test('fires once the codec is known, then only when it changes', () async {
      final controller = FastPixPlayerController();
      final codecs = listen(controller);
      await open(controller, 'changed-live', [..._h264, ..._h265]);
      expect(codecs, isEmpty, reason: 'nothing is decoded yet');

      playing = _hevcMime;
      await PlayerTestHarness.progressTick(controller);
      await PlayerTestHarness.progressTick(controller);
      expect(codecs, [FastPixVideoCodec.h265]);

      // Set, but the player has not switched yet: what plays is unchanged.
      controller.setPreferredCodec(FastPixVideoCodec.h264);
      await PlayerTestHarness.progressTick(controller);
      expect(codecs, [FastPixVideoCodec.h265]);
      playing = _avcMime;
      await PlayerTestHarness.progressTick(controller);
      expect(codecs, [FastPixVideoCodec.h265, FastPixVideoCodec.h264]);
      await controller.dispose();
    });

    test('fires again for the next video, in the same codec too', () async {
      playing = _hevcMime;
      final controller = FastPixPlayerController();
      final codecs = listen(controller);
      await open(controller, 'changed-first', [..._h264, ..._h265]);
      await open(controller, 'changed-second', [..._h264, ..._h265]);
      expect(codecs, [FastPixVideoCodec.h265, FastPixVideoCodec.h265]);
      await controller.dispose();
    });

    test('reports the codec played in place of one the video lacks',
        () async {
      playing = _avcMime;
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h265);
      final codecs = listen(controller);
      await open(controller, 'changed-missing', _h264);
      await PlayerTestHarness.progressTick(controller);
      expect(codecs, [FastPixVideoCodec.h264]);
      await controller.dispose();
    });

    test('the platform is not asked while nothing listens', () async {
      playing = _hevcMime;
      final controller = FastPixPlayerController();
      await open(controller, 'changed-unheard', [..._h264, ..._h265]);
      await PlayerTestHarness.progressTick(controller);
      expect(codecReads, 0);
      await controller.dispose();
    });
  });

  // iOS filters the master instead: see fastpix_preferred_codec_ios_test.dart.
  test('iOS is never sent the Android preference', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'codec-ios', [..._h264, ..._h265]);
    expect(sent, isEmpty);
    await controller.dispose();
  });
}
