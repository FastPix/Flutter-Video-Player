import 'package:better_player_plus/better_player_plus.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/managers/fastpix_manifest_subtitle_prefetcher.dart';
import 'package:fastpix_video_player/src/managers/fastpix_manifest_subtitle_recovery.dart';
import 'package:fastpix_video_player/src/utils/fastpix_subtitle_track_store.dart';
import 'package:flutter_test/flutter_test.dart';

const int _segmentCount = 7;

BetterPlayerSubtitlesSource _segmented(String name) =>
    BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.network,
      name: name,
      asmsIsSegmented: true,
      asmsSegmentsTime: 5000,
      asmsSegments: [
        for (var i = 0; i < _segmentCount; i++)
          BetterPlayerAsmsSubtitleSegment(
            Duration(seconds: i * 5),
            Duration(seconds: i * 5 + 5),
            'https://cdn.example.com/$name/$i.vtt',
          ),
      ],
    );

String _vtt(int i) {
  String t(int s) => '00:00:${s.toString().padLeft(2, '0')}.000';
  return 'WEBVTT\n\n$i\n${t(i * 5 + 1)} --> ${t(i * 5 + 2)}\nCue $i\n';
}

int _indexOf(String url) =>
    int.parse(url.split('/').last.replaceAll('.vtt', ''));

/// An engine with an in-manifest segmented English track and a fake network.
class _Rig {
  _Rig() {
    engine.betterPlayerSubtitlesSourceList
      ..add(english)
      ..add(BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.none,
      ));
    prefetcher = FastPixManifestSubtitlePrefetcher(
      () => engine,
      fetcher: (url, headers) async {
        requested.add(url);
        if (offline) return null;
        return _vtt(_indexOf(url));
      },
      now: () => clock,
      dataSourceOf: (_) => dataSource,
    );
  }

  final BetterPlayerController engine =
      BetterPlayerController(const BetterPlayerConfiguration());
  final BetterPlayerSubtitlesSource english = _segmented('English');
  late final FastPixManifestSubtitlePrefetcher prefetcher;
  final List<String> requested = <String>[];
  bool offline = false;
  BetterPlayerDataSource dataSource = BetterPlayerDataSource(
    BetterPlayerDataSourceType.network,
    'https://stream.fastpix.com/abc.m3u8?token=one',
  );
  DateTime clock = DateTime(2026);

  Future<void> select(BetterPlayerSubtitlesSource source) async {
    await engine.setupSubtitleSource(source);
    await _settle();
  }

  Future<void> tick() async {
    prefetcher.reconcile();
    await _settle();
  }

  List<String> get cueTexts => [
    for (final cue in engine.subtitlesLines)
      for (final text in cue.texts ?? const <String>[])
        if (text.isNotEmpty) text,
  ];
}

Future<void> _settle() async {
  for (var i = 0; i < 50; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  setUp(FastPixSubtitleTrackStore.instance.debugClear);
  test('fetches every segment and keeps all the cues', () async {
    final rig = _Rig();
    await rig.select(rig.english);
    await rig.tick();

    expect(rig.requested.toSet().length, _segmentCount);
    for (var i = 0; i < _segmentCount; i++) {
      expect(rig.cueTexts, contains('Cue $i'));
    }
    rig.prefetcher.dispose();
  });

  test('once complete, the engine has nothing left to fetch', () async {
    final rig = _Rig();
    await rig.select(rig.english);
    await rig.tick();

    final selected = rig.engine.betterPlayerSubtitlesSource!;
    expect(identical(selected, rig.english), isFalse);
    expect(selected.name, 'English');
    expect(selected.asmsIsSegmented, isTrue);
    expect(selected.asmsSegments, isEmpty);
    // The menu offers the completed copy in the same place.
    expect(
      identical(rig.engine.betterPlayerSubtitlesSourceList.first, selected),
      isTrue,
    );
    // Still reported as an in-manifest track.
    expect(FastPixSubtitleTrack.fromSource(selected, 0).isEmbedded, isTrue);
    expect(rig.cueTexts.toSet().length, _segmentCount);

    // No further requests.
    rig.requested.clear();
    await rig.tick();
    expect(rig.requested, isEmpty);
    rig.prefetcher.dispose();
  });

  test('switching away and back puts the whole track back offline', () async {
    final rig = _Rig();
    await rig.select(rig.english);
    await rig.tick();
    final completed = rig.engine.betterPlayerSubtitlesSource!;

    rig.offline = true;
    await rig.select(rig.engine.betterPlayerSubtitlesSourceList.last);
    expect(rig.engine.subtitlesLines, isEmpty);

    await rig.select(completed);
    await rig.tick();
    expect(rig.cueTexts.toSet().length, _segmentCount);
    rig.prefetcher.dispose();
  });

  test('a failed batch is retried after a pause, not on every tick', () async {
    final rig = _Rig();
    rig.offline = true;
    await rig.select(rig.english);
    await rig.tick();
    final firstAttempt = rig.requested.length;
    expect(firstAttempt, greaterThan(0));

    await rig.tick();
    expect(rig.requested.length, firstAttempt, reason: 'still pausing');

    rig.offline = false;
    rig.clock = rig.clock.add(const Duration(seconds: 4));
    await rig.tick();
    expect(rig.cueTexts.toSet().length, _segmentCount);
    expect(rig.engine.betterPlayerSubtitlesSource!.asmsSegments, isEmpty);
    rig.prefetcher.dispose();
  });

  test('a track switched mid-download is not completed', () async {
    final rig = _Rig();
    final off = rig.engine.betterPlayerSubtitlesSourceList.last;
    await rig.select(rig.english);
    rig.prefetcher.reconcile();
    await rig.engine.setupSubtitleSource(off);
    await _settle();

    expect(identical(rig.engine.betterPlayerSubtitlesSourceList.first,
        rig.english), isTrue);
    expect(identical(rig.engine.betterPlayerSubtitlesSource, off), isTrue);
    rig.prefetcher.dispose();
  });

  test('leaves subtitles-off alone', () async {
    final rig = _Rig();
    await rig.select(rig.engine.betterPlayerSubtitlesSourceList.last);
    await rig.tick();
    expect(rig.requested, isEmpty);
    rig.prefetcher.dispose();
  });

  test('does nothing after dispose', () async {
    final rig = _Rig();
    await rig.select(rig.english);
    rig.prefetcher.dispose();
    await rig.tick();
    expect(rig.requested, isEmpty);
  });

  test('recovery leaves a completed track alone', () async {
    final rig = _Rig();
    await rig.select(rig.english);
    await rig.tick();
    final completed = rig.engine.betterPlayerSubtitlesSource!;

    final recovery = FastPixManifestSubtitleRecovery(() => rig.engine);
    recovery.debugRefresh();
    await _settle();
    expect(identical(rig.engine.betterPlayerSubtitlesSource, completed),
        isTrue);
    recovery.dispose();
    rig.prefetcher.dispose();
  });

  test('a stream played before completes at once, with no network', () async {
    final first = _Rig();
    await first.select(first.english);
    await first.tick();
    first.prefetcher.dispose();

    // A new player of the same stream, offline, with a rotated token.
    final rig = _Rig()
      ..offline = true
      ..dataSource = BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://stream.fastpix.com/abc.m3u8?token=two',
      );
    await rig.select(rig.english);
    await rig.tick();

    expect(rig.requested, isEmpty);
    expect(rig.engine.betterPlayerSubtitlesSource!.asmsSegments, isEmpty);
    expect(rig.cueTexts.toSet().length, _segmentCount);
    rig.prefetcher.dispose();
  });

  test('a completed track put back in an offline menu shows its cues',
      () async {
    final first = _Rig();
    await first.select(first.english);
    await first.tick();
    first.prefetcher.dispose();

    final rig = _Rig()..offline = true;
    // As the list check puts it back: a completed copy, made elsewhere.
    final restored = FastPixSubtitleTrackStore.completedCopyOf(rig.english);
    rig.engine.betterPlayerSubtitlesSourceList[0] = restored;
    await rig.select(restored);
    await rig.tick();

    expect(rig.requested, isEmpty);
    expect(rig.cueTexts.toSet().length, _segmentCount);
    rig.prefetcher.dispose();
  });
}
