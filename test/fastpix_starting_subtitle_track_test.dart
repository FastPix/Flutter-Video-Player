import 'dart:async';
import 'dart:io';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_routed_http.dart';
import 'support/player_test_harness.dart';

const String _subsPlaylist = '#EXTM3U\n'
    '#EXT-X-VERSION:3\n'
    '#EXT-X-TARGETDURATION:600\n'
    '#EXT-X-MEDIA-SEQUENCE:0\n'
    '#EXT-X-PLAYLIST-TYPE:VOD\n'
    '#EXTINF:600.0,\n'
    'cues.vtt\n'
    '#EXT-X-ENDLIST\n';

const String _vtt = 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello';

/// A master with French, English and Hindi subtitles, in that order, as the
/// FastPix "Multiple tracks" stream lists them; [defaultName] is DEFAULT=YES.
String _master({String? defaultName}) {
  String sub(String name, String lang) =>
      '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="$name",'
      'LANGUAGE="$lang",DEFAULT=${name == defaultName ? 'YES' : 'NO'},'
      'AUTOSELECT=YES,URI="subs_$lang.m3u8"\n';
  return '#EXTM3U\n'
      '#EXT-X-VERSION:3\n'
      '${sub('French', 'fr')}'
      '${sub('English', 'en')}'
      '${sub('Hindi', 'hi')}'
      '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,SUBTITLES="subs"\n'
      '360p.m3u8\n';
}

/// The subtitle a video starts on when the viewer has not picked one: off
/// when set so, else the saved language, else the manifest's DEFAULT=YES
/// track, else the first.
void main() {
  PlayerTestHarness.install();

  late Map<String, FutureOr<FakeReply?>> replies;
  HttpOverrides? previous;

  setUp(() {
    replies = <String, FutureOr<FakeReply?>>{
      for (final lang in ['fr', 'en', 'hi'])
        'subs_$lang.m3u8': FakeReply.text(200, _subsPlaylist),
      'cues.vtt': FakeReply.text(200, _vtt),
      'ext.vtt': FakeReply.text(200, _vtt),
    };
    previous = HttpOverrides.current;
    HttpOverrides.global = FakeRoutedHttpOverrides(
      (uri) => replies[uri.path.split('/').last],
    );
  });

  tearDown(() => HttpOverrides.global = previous);

  Future<void> settleTracks(FastPixPlayerController controller) async {
    await PlayerTestHarness.settle(8);
    await PlayerTestHarness.progressTick(controller);
    await PlayerTestHarness.settle(8);
  }

  Future<FastPixPlayerController> load(
    String playbackId, {
    String? defaultName,
    String? saved,
    bool offByDefault = false,
    bool withSubtitles = true,
  }) async {
    if (withSubtitles) {
      replies['$playbackId.m3u8'] =
          FakeReply.text(200, _master(defaultName: defaultName));
    }
    final controller = FastPixPlayerController()
      ..setPreferredSubtitleTrack(saved)
      ..setSubtitlesOffByDefault(offByDefault);
    await PlayerTestHarness.load(
      controller,
      FastPixPlayerDataSource.hls(
        playbackId: playbackId,
        title: playbackId,
      ),
    );
    await settleTracks(controller);
    return controller;
  }

  test('nothing saved: the first track, as on web', () async {
    final controller = await load('sub-first');
    expect(controller.getCurrentSubtitleTrack()?.label, 'French');
    expect(
      controller.getSubtitleTracks().where((t) => t.isSelected).map((t) => t.label),
      ['French'],
    );
    await controller.dispose();
  });

  test('else the DEFAULT=YES track when the manifest marks one', () async {
    final controller = await load('sub-default', defaultName: 'Hindi');
    expect(controller.getCurrentSubtitleTrack()?.label, 'Hindi');
    await controller.dispose();
  });

  test('the saved language wins over DEFAULT=YES', () async {
    final controller =
        await load('sub-saved', defaultName: 'Hindi', saved: 'English');
    expect(controller.getCurrentSubtitleTrack()?.label, 'English');
    await controller.dispose();
  });

  test('a saved language the video lacks falls back the same way', () async {
    final controller = await load('sub-missing', saved: 'Tamil');
    expect(controller.getCurrentSubtitleTrack()?.label, 'French');
    await controller.dispose();
  });

  group('off by default', () {
    test('starts off, even over a DEFAULT=YES track and a saved language',
        () async {
      final controller = await load(
        'sub-off',
        defaultName: 'Hindi',
        saved: 'English',
        offByDefault: true,
      );
      expect(controller.getCurrentSubtitleTrack(), isNull);
      expect(controller.getSubtitleTracks(), hasLength(3));
      await controller.dispose();
    });

    test('the viewer can still turn subtitles on', () async {
      final controller = await load('sub-off-on', offByDefault: true);
      final english =
          controller.getSubtitleTracks().firstWhere((t) => t.label == 'English');
      await controller.setSubtitleTrack(english);
      await settleTracks(controller);
      expect(controller.getCurrentSubtitleTrack()?.label, 'English');
      await controller.dispose();
    });
  });

  test('a video with no subtitles stays off', () async {
    final controller = await load('sub-none', withSubtitles: false);
    expect(controller.getCurrentSubtitleTrack(), isNull);
    await controller.dispose();
  });

  test('the viewer\'s pick is not kept for the next video', () async {
    final controller = await load('sub-pick-a');
    final hindi =
        controller.getSubtitleTracks().firstWhere((t) => t.label == 'Hindi');
    await controller.setSubtitleTrack(hindi);
    await settleTracks(controller);
    expect(controller.getCurrentSubtitleTrack()?.label, 'Hindi');

    replies['sub-pick-b.m3u8'] = FakeReply.text(200, _master());
    await controller.loadPlaybackId(
      FastPixPlayerDataSource.hls(playbackId: 'sub-pick-b', title: 'b'),
    );
    await settleTracks(controller);
    expect(controller.getCurrentSubtitleTrack()?.label, 'French');
    await controller.dispose();
  });
}
