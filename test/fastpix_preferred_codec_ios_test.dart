import 'dart:async';
import 'dart:io';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_codec_bridge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_routed_http.dart';
import 'support/player_test_harness.dart';

String _variant(String codec, int width, int height, int bandwidth) =>
    '#EXT-X-STREAM-INF:BANDWIDTH=$bandwidth,'
    'CODECS="$codec,mp4a.40.2",RESOLUTION=${width}x$height\n'
    '${codec.split('.').first}_$height.m3u8\n';

final _h264 = [
  _variant('avc1.640028', 1920, 1080, 18000000),
  _variant('avc1.64000d', 256, 144, 560000),
];
final _h265 = [
  _variant('hvc1.1.2.L123.80', 1920, 1080, 12000000),
  _variant('hvc1.1.2.L60.80', 256, 144, 400000),
];

String _master(List<String> variants) => '#EXTM3U\n${variants.join()}';

FastPixPlayerDataSource _source(String id, {required bool drm}) =>
    FastPixPlayerDataSource.hls(
      playbackId: id,
      title: id,
      token: drm ? 'playback-token' : null,
      drmConfiguration: drm
          ? const FastPixPlayerDrmConfiguration(drmToken: 'drm-token')
          : null,
    );

/// Answers the first request for [id]'s master with [failure], and later ones
/// with a master in both codecs.
FakeReply? Function(Uri uri) _failsOnce(String id, FakeReply failure) {
  var requests = 0;
  return (uri) {
    if (!uri.path.endsWith('$id.m3u8')) return null;
    return requests++ == 0
        ? failure
        : FakeReply.text(200, _master([..._h264, ..._h265]));
  };
}

List<String> _codecsIn(String manifest) => [
  for (final match in RegExp(r'CODECS="(\w+)').allMatches(manifest))
    match.group(1)!,
];

List<(String, int)> _levels(FastPixPlayerController controller) => [
  for (final level in controller.getQualityLevels())
    if (!level.isAuto) (level.label, level.bitrate),
];

void main() {
  PlayerTestHarness.install();

  const channel = MethodChannel('fastpix_video_player/precache');
  late Map<String, FutureOr<FakeReply?>> replies;
  late Map<String, String> registered;
  late List<String> cleared;
  late List<String> calls;
  late bool hevc;
  late Object? playing;
  HttpOverrides? previous;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    replies = {};
    registered = {};
    cleared = [];
    calls = [];
    hevc = true;
    playing = null;
    FastPixCodecBridge.resetForTesting();
    previous = HttpOverrides.current;
    HttpOverrides.global = FakeRoutedHttpOverrides(
      (uri) => replies[uri.path.split('/').last],
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          final arguments = call.arguments is Map ? call.arguments as Map : {};
          switch (call.method) {
            case 'canDecodeHevc':
              return hevc;
            case 'getCurrentVideoCodec':
              return playing;
            case 'registerCodecManifest':
              registered[arguments['url'] as String] =
                  arguments['text'] as String;
              return true;
            case 'clearCodecManifest':
              final url = arguments['url'] as String;
              cleared.add(url);
              registered.remove(url);
              return null;
          }
          return null;
        });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    HttpOverrides.global = previous;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> open(
    FastPixPlayerController controller,
    String id,
    List<String> variants, {
    int status = 200,
    bool drm = false,
  }) async {
    replies['$id.m3u8'] = FakeReply.text(status, _master(variants));
    await PlayerTestHarness.load(controller, _source(id, drm: drm));
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.progressTick(controller);
  }

  const h264Levels = [('1080p', 18000000), ('144p', 560000)];
  const h265Levels = [('1080p', 12000000), ('144p', 400000)];

  for (final (codec, kept, expected) in [
    (FastPixVideoCodec.h264, 'avc1', h264Levels),
    (FastPixVideoCodec.h265, 'hvc1', h265Levels),
  ]) {
    test('${codec.name}: the source opens from a master with only it',
        () async {
      final controller = FastPixPlayerController()..setPreferredCodec(codec);
      await open(controller, 'ios-${codec.name}', [..._h264, ..._h265]);
      expect(registered.keys.single, contains('ios-${codec.name}.m3u8'));
      expect(_codecsIn(registered.values.single), [kept, kept]);
      expect(_levels(controller), expected);
      // The Android preference is never sent.
      expect(calls, isNot(contains('setPreferredVideoCodec')));
      await controller.dispose();
    });
  }

  group('a DRM video in both codecs', () {
    for (final (codec, kept, expected) in [
      (FastPixVideoCodec.h264, 'avc1', h264Levels),
      (FastPixVideoCodec.h265, 'hvc1', h265Levels),
    ]) {
      test('${codec.name}: opens from a master with only it', () async {
        final controller = FastPixPlayerController()..setPreferredCodec(codec);
        await open(
          controller,
          'ios-drm-${codec.name}',
          [..._h264, ..._h265],
          drm: true,
        );
        expect(
          registered.keys.single,
          contains('ios-drm-${codec.name}.m3u8'),
        );
        expect(_codecsIn(registered.values.single), [kept, kept]);
        expect(_levels(controller), expected);
        expect(controller.lastError, isNull);
        await controller.dispose();
      });
    }

    test('a change during playback reloads it in the codec', () async {
      final controller = FastPixPlayerController();
      await open(
        controller,
        'ios-drm-live',
        [..._h264, ..._h265],
        drm: true,
      );
      expect(registered, isEmpty);
      final players = PlayerTestHarness.platform.created.length;

      controller.setPreferredCodec(FastPixVideoCodec.h264);
      await PlayerTestHarness.settle(8);
      await PlayerTestHarness.reportReady();
      await PlayerTestHarness.progressTick(controller);
      expect(PlayerTestHarness.platform.created.length, players + 1);
      expect(_codecsIn(registered.values.single), ['avc1', 'avc1']);
      expect(_levels(controller), h264Levels);
      await controller.dispose();
    });
  });

  test('automatic on a device decoding H.265 lists only H.265, with nothing '
      'fetched or registered', () async {
    final controller = FastPixPlayerController();
    await open(controller, 'ios-auto', [..._h264, ..._h265]);
    expect(calls, isNot(contains('registerCodecManifest')));
    expect(_levels(controller), h265Levels);
    await controller.dispose();
  });

  test('automatic on a device without it lists only H.264', () async {
    hevc = false;
    final controller = FastPixPlayerController();
    await open(controller, 'ios-auto-avc', [..._h264, ..._h265]);
    expect(registered, isEmpty);
    expect(_levels(controller), h264Levels);
    await controller.dispose();
  });

  test('a video already in only the codec is played as served', () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'ios-single', _h264);
    expect(registered, isEmpty);
    expect(_levels(controller), h264Levels);
    expect(controller.lastError, isNull);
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

  test('a video without the codec plays the other, with a warning', () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h265);
    final warnings = fallbacks(controller);
    await open(controller, 'ios-missing', _h264);
    expect(controller.betterPlayerController, isNotNull);
    expect(registered, isEmpty);
    expect(controller.lastError, isNull);
    expect(_levels(controller), h264Levels);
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

  test('H.265 on a device without an H.265 decoder opens only H.264, with a '
      'warning', () async {
    hevc = false;
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h265);
    final warnings = fallbacks(controller);
    await open(controller, 'ios-nohevc', [..._h264, ..._h265]);
    expect(_codecsIn(registered.values.single), ['avc1', 'avc1']);
    expect(_levels(controller), h264Levels);
    expect(controller.lastError, isNull);
    expect(warnings.single.reason, FastPixCodecErrorCode.decoderUnavailable);
    expect(
      warnings.single.message,
      "This device can't play H.265, so the video is playing in Auto (H.264).",
    );
    await controller.dispose();
  });

  test('a video in H.265 only, on a device without its decoder, reports '
      'its player error as decoderUnavailable', () async {
    hevc = false;
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h265);
    final warnings = fallbacks(controller);
    await open(controller, 'ios-hevc-only', _h265);
    expect(warnings, isEmpty);

    const raw = 'AVFoundationErrorDomain -11821 Cannot Decode';
    await PlayerTestHarness.platform.emitError(
      PlayerTestHarness.platform.created.last,
      raw,
    );
    await PlayerTestHarness.settle();
    final error = controller.lastError!;
    expect(error.code, FastPixCodecErrorCode.decoderUnavailable.code);
    expect(error.message, "This device can't play H.265 video");
    expect(error.data?['underlyingError'], contains(raw));
    await controller.dispose();
  });

  test('H.264 on a video in H.265 only, without an H.265 decoder, falls '
      "back, and its player error is reported as H.265's", () async {
    hevc = false;
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    final warnings = fallbacks(controller);
    await open(controller, 'ios-h264-on-hevc', _h265);
    expect(warnings.single.codec, FastPixVideoCodec.h265);
    await PlayerTestHarness.platform.emitError(
      PlayerTestHarness.platform.created.last,
      'Cannot Decode',
    );
    await PlayerTestHarness.settle();
    expect(controller.lastError?.message, "This device can't play H.265 video");
    await controller.dispose();
  });

  test('a master that fails to load is played as served', () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'ios-404', [..._h264, ..._h265], status: 404);
    expect(registered, isEmpty);
    await controller.dispose();
  });

  test('a change during playback reloads, and null goes back to the full '
      'master', () async {
    final controller = FastPixPlayerController();
    await open(controller, 'ios-live', [..._h264, ..._h265]);
    final players = PlayerTestHarness.platform.created.length;

    controller.setPreferredCodec(FastPixVideoCodec.h264);
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.reportReady();
    await PlayerTestHarness.progressTick(controller);
    expect(PlayerTestHarness.platform.created.length, players + 1);
    expect(_codecsIn(registered.values.single), ['avc1', 'avc1']);
    expect(_levels(controller), h264Levels);

    controller.setPreferredCodec(null);
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.reportReady();
    await PlayerTestHarness.progressTick(controller);
    expect(PlayerTestHarness.platform.created.length, players + 2);
    expect(registered, isEmpty);
    expect(cleared, hasLength(1));
    expect(_levels(controller), h265Levels);
    await controller.dispose();
  });

  test('a change on a single-codec video does not reload: its codec plays '
      'on, with a warning for the other', () async {
    final controller = FastPixPlayerController();
    final warnings = fallbacks(controller);
    await open(controller, 'ios-single-live', _h264);
    final players = PlayerTestHarness.platform.created.length;
    controller.setPreferredCodec(FastPixVideoCodec.h264);
    await PlayerTestHarness.settle(8);
    expect(warnings, isEmpty);
    controller.setPreferredCodec(FastPixVideoCodec.h265);
    await PlayerTestHarness.settle(8);
    expect(PlayerTestHarness.platform.created.length, players);
    expect(registered, isEmpty);
    expect(controller.lastError, isNull);
    expect(warnings.single.reason, FastPixCodecErrorCode.codecUnavailable);
    expect(_levels(controller), h264Levels);
    await controller.dispose();
  });

  test('the next video is filtered too, and the previous one cleared',
      () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'ios-first', [..._h264, ..._h265]);
    final first = registered.keys.single;
    await open(controller, 'ios-second', [..._h265, ..._h264]);
    expect(cleared, [first]);
    expect(registered.keys.single, contains('ios-second.m3u8'));
    expect(_codecsIn(registered.values.single), ['avc1', 'avc1']);
    await controller.dispose();
  });

  group('a change while a video loads', () {
    Future<void> finish(
      FastPixPlayerController controller,
      Future<void> load,
    ) async {
      await load;
      if (controller.betterPlayerController != null) {
        await PlayerTestHarness.reportReady();
      }
      await PlayerTestHarness.settle(8);
      await PlayerTestHarness.progressTick(controller);
    }

    test('is applied to that video', () async {
      replies['ios-race.m3u8'] = FakeReply.text(
        200,
        _master([..._h264, ..._h265]),
      );
      final controller = FastPixPlayerController();
      final load = controller.initialize(
        dataSource: PlayerTestHarness.source('ios-race'),
        configuration: PlayerTestHarness.configuration(),
      );
      controller.setPreferredCodec(FastPixVideoCodec.h264);
      await finish(controller, load);
      expect(_codecsIn(registered.values.single), ['avc1', 'avc1']);
      expect(_levels(controller), h264Levels);
      expect(controller.lastError, isNull);
      await controller.dispose();
    });

    test('does not bring the previous video back', () async {
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h264);
      await open(controller, 'ios-before', [..._h264, ..._h265]);
      final held = Completer<FakeReply?>();
      replies['ios-after.m3u8'] = held.future;
      final load = controller.loadPlaybackId(
        PlayerTestHarness.source('ios-after'),
      );
      await PlayerTestHarness.settle();
      controller.setPreferredCodec(FastPixVideoCodec.h265);
      await PlayerTestHarness.settle();
      held.complete(FakeReply.text(200, _master([..._h264, ..._h265])));
      await finish(controller, load);
      expect(registered.keys.single, contains('ios-after.m3u8'));
      expect(_codecsIn(registered.values.single), ['hvc1', 'hvc1']);
      expect(_levels(controller), h265Levels);
      await controller.dispose();
    });

    test('away from a codec the video lacks plays it, with no error',
        () async {
      final errors = <Object>[];
      final held = Completer<FakeReply?>();
      replies['ios-lacks.m3u8'] = held.future;
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h265)
        ..addEventListener(FastPixPlayerEventTypes.error, errors.add);
      final load = controller.initialize(
        dataSource: PlayerTestHarness.source('ios-lacks'),
        configuration: PlayerTestHarness.configuration(),
      );
      await PlayerTestHarness.settle();
      controller.setPreferredCodec(null);
      held.complete(FakeReply.text(200, _master(_h264)));
      await finish(controller, load);
      expect(controller.betterPlayerController, isNotNull);
      expect(errors, isEmpty);
      expect(_levels(controller), h264Levels);
      await controller.dispose();
    });
  });

  group('a master that fails to load', () {
    Future<FastPixPlayerController> openFailing(
      String id,
      FakeReply failure,
    ) async {
      HttpOverrides.global = FakeRoutedHttpOverrides(_failsOnce(id, failure));
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h264);
      await controller.initialize(
        dataSource: PlayerTestHarness.source(id),
        configuration: PlayerTestHarness.configuration(),
      );
      return controller;
    }

    test('for a passing reason is asked for once more, then filtered',
        () async {
      final controller = await openFailing(
        'ios-retry',
        FakeReply.text(503, ''),
      );
      expect(_codecsIn(registered.values.single), ['avc1', 'avc1']);
      await controller.dispose();
    });

    test('because it was refused is not asked for again', () async {
      final controller = await openFailing(
        'ios-refused',
        FakeReply.text(403, ''),
      );
      expect(registered, isEmpty);
      await controller.dispose();
    });
  });

  test('dispose clears what was registered', () async {
    final controller = FastPixPlayerController()
      ..setPreferredCodec(FastPixVideoCodec.h264);
    await open(controller, 'ios-dispose', [..._h264, ..._h265]);
    expect(registered, hasLength(1));
    await controller.dispose();
    await PlayerTestHarness.settle();
    expect(registered, isEmpty);
  });

  group('getCurrentCodec', () {
    test("reads the playing item's format", () async {
      final controller = FastPixPlayerController();
      await open(controller, 'ios-current-format', [..._h264, ..._h265]);
      playing = {'subtype': 'hvc1'};
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h265);
      playing = {'subtype': 'avc1'};
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h264);
      await controller.dispose();
    });

    test('matches the streamed bitrate to a rendition', () async {
      final controller = FastPixPlayerController();
      await open(controller, 'ios-current-bitrate', [..._h264, ..._h265]);
      playing = {'indicatedBitrate': 18000000.0};
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h264);
      playing = {'indicatedBitrate': 400000.0};
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h265);
      await controller.dispose();
    });

    test('without an answer, the codec the video was opened to play',
        () async {
      final controller = FastPixPlayerController()
        ..setPreferredCodec(FastPixVideoCodec.h264);
      await open(controller, 'ios-current-opened', [..._h264, ..._h265]);
      playing = <String, Object?>{};
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h264);
      controller.setPreferredCodec(null);
      await PlayerTestHarness.settle(8);
      await PlayerTestHarness.reportReady();
      await PlayerTestHarness.progressTick(controller);
      expect(await controller.getCurrentCodec(), FastPixVideoCodec.h265);
      await controller.dispose();
    });
  });
}
