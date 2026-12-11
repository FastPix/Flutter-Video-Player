import 'dart:async';
import 'dart:io';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_routed_http.dart';
import 'support/player_test_harness.dart';

/// A master playlist with three audio tracks; [defaultName] is DEFAULT=YES.
String _master({String? defaultName}) {
  String audio(String name, String lang) =>
      '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="$name",LANGUAGE="$lang",'
      'DEFAULT=${name == defaultName ? 'YES' : 'NO'},AUTOSELECT=YES,'
      'URI="audio_$lang.m3u8"\n';
  return '#EXTM3U\n'
      '#EXT-X-VERSION:3\n'
      '${audio('English', 'en')}'
      '${audio('Hindi', 'hi')}'
      '${audio('French', 'fr')}'
      '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="aud"\n'
      '360p.m3u8\n';
}

/// The audio track a video starts on when the viewer has not picked one, as
/// Android's `decideAutoAudioSelection`: the saved language, else the
/// manifest's DEFAULT=YES track, else the first.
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
    String playbackId, {
    String? defaultName,
    String? saved,
  }) async {
    replies['$playbackId.m3u8'] =
        FakeReply.text(200, _master(defaultName: defaultName));
    final controller = FastPixPlayerController()
      ..setPreferredAudioTrack(saved);
    await PlayerTestHarness.load(
      controller,
      FastPixPlayerDataSource.hls(playbackId: playbackId, title: playbackId),
    );
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.progressTick(controller);
    return controller;
  }

  test('the saved language wins', () async {
    final controller =
        await load('audio-saved', defaultName: 'French', saved: 'Hindi');
    expect(controller.getCurrentAudioTrack()?.label, 'Hindi');
    await controller.dispose();
  });

  test('else the DEFAULT=YES track', () async {
    final controller = await load('audio-default', defaultName: 'French');
    expect(controller.getCurrentAudioTrack()?.label, 'French');
    expect(
      controller.getAudioTracks().where((t) => t.isSelected).map((t) => t.label),
      ['French'],
    );
    await controller.dispose();
  });

  test('else the first track, selected on the platform player too', () async {
    final switches = <bool>[];
    final controller = FastPixPlayerController()
      ..addEventListener(
        FastPixPlayerEventTypes.audioTrackSwitching,
        (e) => switches.add((e as FastPixAudioTrackSwitchingEvent).isSwitching),
      );
    replies['audio-first.m3u8'] = FakeReply.text(200, _master());
    await PlayerTestHarness.load(
      controller,
      FastPixPlayerDataSource.hls(playbackId: 'audio-first', title: 'first'),
    );
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.progressTick(controller);
    expect(controller.getCurrentAudioTrack()?.label, 'English');
    // The engine already named English before the player was prepared; the
    // SDK selects it again once it is, so the platform plays it.
    expect(switches, [true, false]);
    await controller.dispose();
  });

  test('a saved language the video lacks falls back the same way', () async {
    final controller =
        await load('audio-missing', defaultName: 'Hindi', saved: 'Tamil');
    expect(controller.getCurrentAudioTrack()?.label, 'Hindi');
    await controller.dispose();
  });

  test('clearing the saved language keeps the track playing', () async {
    final controller = await load('audio-clear', saved: 'Hindi');
    controller.setPreferredAudioTrack(null);
    await PlayerTestHarness.progressTick(controller);
    expect(controller.getCurrentAudioTrack()?.label, 'Hindi');
    await controller.dispose();
  });
}
