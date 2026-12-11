import 'package:better_player_plus/better_player_plus.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/managers/fastpix_manifest_subtitle_list_check.dart';
import 'package:fastpix_video_player/src/utils/fastpix_subtitle_track_store.dart';
import 'package:flutter_test/flutter_test.dart';

const String _url = 'https://stream.fastpix.com/abc.m3u8';

const String _master = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English audio",URI="a.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,URI="fr.m3u8",GROUP-ID="subtitles",LANGUAGE="fr",NAME="French",DEFAULT=NO
#EXT-X-MEDIA:TYPE=SUBTITLES,URI="en.m3u8",GROUP-ID="subtitles",LANGUAGE="en",NAME="English",DEFAULT=NO
#EXT-X-STREAM-INF:BANDWIDTH=800000,SUBTITLES="subtitles"
v.m3u8
''';

BetterPlayerAsmsSubtitle _parsed(String name) => BetterPlayerAsmsSubtitle(
  name: name,
  realUrls: ['https://cdn.example.com/$name/0.vtt'],
  isSegmented: true,
  segmentsTime: 5000,
  segments: [
    BetterPlayerAsmsSubtitleSegment(
      Duration.zero,
      const Duration(seconds: 5),
      'https://cdn.example.com/$name/0.vtt',
    ),
  ],
);

BetterPlayerSubtitlesSource _manifestSource(String name) =>
    BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.network,
      name: name,
      asmsIsSegmented: true,
    );

final BetterPlayerSubtitlesSource _off = BetterPlayerSubtitlesSource(
  type: BetterPlayerSubtitlesSourceType.none,
);

/// An engine player for an HLS source whose own manifest read has finished
/// with [listed] (the engine appends "off" last), and a list check whose
/// fetch and parse the test answers.
class _Rig {
  _Rig({
    List<BetterPlayerSubtitlesSource> listed = const [],
    List<Duration> retryDelays = const <Duration>[],
    bool finished = true,
  }) {
    engine.betterPlayerSubtitlesSourceList.addAll(listed);
    if (finished) engine.betterPlayerSubtitlesSourceList.add(_off);
    check = FastPixManifestSubtitleListCheck(
      () => engine,
      dataSourceOf: (_) => dataSource,
      fetch: (url, headers) async {
        fetched.add(url);
        return masters.isEmpty ? null : masters.removeAt(0);
      },
      parse: (data, url) async =>
          parses.isEmpty ? const [] : parses.removeAt(0),
      retryDelays: retryDelays,
    );
  }

  BetterPlayerController engine = BetterPlayerController(
    const BetterPlayerConfiguration(),
  );
  late final FastPixManifestSubtitleListCheck check;

  BetterPlayerDataSource dataSource = BetterPlayerDataSource(
    BetterPlayerDataSourceType.network,
    _url,
    videoFormat: BetterPlayerVideoFormat.hls,
  );

  /// Answers to each fetch, in order; null, or none left, is a failed read.
  final List<String?> masters = <String?>[];
  final List<List<BetterPlayerAsmsSubtitle>> parses =
      <List<BetterPlayerAsmsSubtitle>>[];
  final List<String> fetched = <String>[];

  List<String?> get names => [
    for (final source in engine.betterPlayerSubtitlesSourceList) source.name,
  ];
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

  test('reads the declared subtitle names from a master playlist', () {
    expect(
      FastPixManifestSubtitleListCheck.declaredSubtitleNames(_master),
      <String>['French', 'English'],
    );
  });

  test('a complete list costs one read and changes nothing', () async {
    final rig = _Rig(
      listed: [_manifestSource('French'), _manifestSource('English')],
    )..masters.add(_master);
    rig.check.check();
    await _settle();
    rig.check.check();
    await _settle();

    expect(rig.fetched, <String>[_url]);
    expect(rig.names, <String?>['French', 'English', _off.name]);
    rig.check.dispose();
  });

  test('puts back every track when the engine read nothing', () async {
    final rig = _Rig()
      ..masters.add(_master)
      ..parses.add([_parsed('French'), _parsed('English')]);
    rig.check.check();
    await _settle();

    final list = rig.engine.betterPlayerSubtitlesSourceList;
    expect(rig.names, <String?>['French', 'English', _off.name]);
    final french = list.first;
    expect(french.type, BetterPlayerSubtitlesSourceType.network);
    expect(french.asmsIsSegmented, isTrue);
    expect(french.asmsSegments, hasLength(1));
    rig.check.dispose();
  });

  test('puts back only the language the engine missed', () async {
    final rig = _Rig(listed: [_manifestSource('French')])
      ..masters.add(_master)
      ..parses.add([_parsed('French'), _parsed('English')]);
    rig.check.check();
    await _settle();

    expect(rig.names, <String?>['French', 'English', _off.name]);
    rig.check.dispose();
  });

  test('retries a failed read after the timed waits', () async {
    final rig = _Rig(retryDelays: const [Duration(milliseconds: 10)])
      ..masters.addAll([null, _master])
      ..parses.add([_parsed('French'), _parsed('English')]);
    rig.check.check();
    await _settle();
    expect(rig.names, <String?>[_off.name]);

    await Future<void>.delayed(const Duration(milliseconds: 30));
    await _settle();
    expect(rig.fetched, hasLength(2));
    expect(rig.names, <String?>['French', 'English', _off.name]);
    rig.check.dispose();
  });

  test('retries when the network comes back', () async {
    final rig = _Rig()
      ..masters.addAll([null, _master])
      ..parses.add([_parsed('French'), _parsed('English')]);
    rig.check.check();
    await _settle();

    network.debugSetNetwork(FastPixNetworkType.none);
    network.debugSetNetwork(FastPixNetworkType.wifi);
    await _settle();
    expect(rig.names, <String?>['French', 'English', _off.name]);
    rig.check.dispose();
  });

  test('waits until the engine has finished reading', () async {
    final rig = _Rig(finished: false)..masters.add(_master);
    rig.check.check();
    await _settle();
    expect(rig.fetched, isEmpty);
    rig.check.dispose();
  });

  test('leaves a source without in-manifest subtitles alone', () async {
    final rig = _Rig()..masters.add(_master);
    rig.dataSource = BetterPlayerDataSource(
      BetterPlayerDataSourceType.network,
      _url,
      videoFormat: BetterPlayerVideoFormat.hls,
      useAsmsSubtitles: false,
    );
    rig.check.check();
    await _settle();
    expect(rig.fetched, isEmpty);
    rig.check.dispose();
  });

  test('drops a read that lands after the player was replaced', () async {
    final rig = _Rig()
      ..masters.add(_master)
      ..parses.add([_parsed('French'), _parsed('English')]);
    final first = rig.engine;
    rig.check.check();
    rig.engine = BetterPlayerController(const BetterPlayerConfiguration());
    await _settle();

    expect(first.betterPlayerSubtitlesSourceList.map((s) => s.name),
        <String?>[_off.name]);
    rig.check.dispose();
  });

  group('offline', () {
    BetterPlayerSubtitlesSource segmentedSource(String name) =>
        BetterPlayerSubtitlesSource(
          type: BetterPlayerSubtitlesSourceType.network,
          name: name,
          asmsIsSegmented: true,
          asmsSegments: _parsed(name).segments,
        );

    /// A player of the stream that read its master while online.
    Future<void> playOnline() async {
      final rig = _Rig(
        listed: [segmentedSource('French'), segmentedSource('English')],
      )..masters.add(_master);
      rig.check.check();
      await _settle();
      rig.check.dispose();
    }

    test('a player set up offline lists the tracks played before', () async {
      await playOnline();

      // The engine could not read the master: nothing but "off".
      final rig = _Rig();
      rig.check.check();
      await _settle();

      expect(rig.names, <String?>['French', 'English', _off.name]);
      expect(rig.engine.betterPlayerSubtitlesSourceList.first.asmsSegments,
          isNotEmpty);
      rig.check.dispose();
    });

    test('keys by the stream, not its rotating token', () async {
      await playOnline();
      final rig = _Rig()
        ..dataSource = BetterPlayerDataSource(
          BetterPlayerDataSourceType.network,
          '$_url?token=rotated',
          videoFormat: BetterPlayerVideoFormat.hls,
        );
      rig.check.check();
      await _settle();
      expect(rig.names, <String?>['French', 'English', _off.name]);
      rig.check.dispose();
    });

    test('a track downloaded whole goes back with nothing to fetch', () async {
      await playOnline();
      FastPixSubtitleTrackStore.instance.rememberCues(
        FastPixSubtitleTrackStore.keyOf(
          BetterPlayerDataSource(BetterPlayerDataSourceType.network, _url),
        )!,
        'English',
        const [],
      );

      final rig = _Rig();
      rig.check.check();
      await _settle();

      final list = rig.engine.betterPlayerSubtitlesSourceList;
      expect(list[0].asmsSegments, isNotEmpty); // French
      expect(list[1].asmsSegments, isEmpty); // English, complete
      expect(list[1].asmsIsSegmented, isTrue);
      rig.check.dispose();
    });

    test('the network coming back swaps stale tracks for fresh ones',
        () async {
      await playOnline();
      final rig = _Rig(retryDelays: const [Duration(milliseconds: 10)]);
      rig.check.check();
      await _settle();
      final stale = rig.engine.betterPlayerSubtitlesSourceList.first;
      await rig.engine.setupSubtitleSource(stale);

      rig.masters.add(_master);
      rig.parses.add([_parsed('French'), _parsed('English')]);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _settle();

      expect(rig.names, <String?>['French', 'English', _off.name]);
      final fresh = rig.engine.betterPlayerSubtitlesSourceList.first;
      expect(identical(fresh, stale), isFalse);
      // The viewer's choice follows the replacement.
      expect(identical(rig.engine.betterPlayerSubtitlesSource, fresh), isTrue);
      rig.check.dispose();
    });

    test('nothing played before leaves the menu as it is', () async {
      final rig = _Rig();
      rig.check.check();
      await _settle();
      expect(rig.names, <String?>[_off.name]);
      rig.check.dispose();
    });
  });

  group('listed from the master, like resolutions', () {
    test('reads each declared track and its default flag', () {
      const master = '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=SUBTITLES,URI="fr.m3u8",GROUP-ID="s",NAME="French",DEFAULT=NO\n'
          '#EXT-X-MEDIA:TYPE=SUBTITLES,URI="en.m3u8",GROUP-ID="s",NAME="English",DEFAULT=YES\n';
      expect(
        FastPixManifestSubtitleListCheck.declaredSubtitles(master),
        [(name: 'French', isDefault: false), (name: 'English', isDefault: true)],
      );
    });

    test('offline before any subtitle playlist was read, every declared '
        'track is listed', () async {
      final rig = _Rig()..masters.add(_master);
      // As the controller does when the source loads, while still online.
      await rig.check.prime(rig.dataSource);
      // The network then drops: the engine listed nothing, the read fails.
      rig.check.check();
      await _settle();

      expect(rig.names, <String?>['French', 'English', _off.name]);
      for (final source in rig.engine.betterPlayerSubtitlesSourceList
          .where((s) => s.type == BetterPlayerSubtitlesSourceType.network)) {
        expect(FastPixSubtitleTrackStore.isListedOnly(source), isTrue);
        // Nothing for the engine to fetch, and reported as in-manifest.
        expect(source.asmsSegments, isEmpty);
        expect(FastPixSubtitleTrack.fromSource(source, 0).isEmbedded, isTrue);
      }
      rig.check.dispose();
    });

    test('a track whose playlist failed is still listed, and read on retry',
        () async {
      final rig = _Rig(
        listed: [_manifestSource('French')],
        retryDelays: const [Duration(milliseconds: 10)],
      )
        ..masters.addAll([_master, _master])
        // English's playlist fails the first time, reads the second.
        ..parses.addAll([
          <BetterPlayerAsmsSubtitle>[],
          [_parsed('English')],
        ]);
      rig.check.check();
      await _settle();

      expect(rig.names, <String?>['French', 'English', _off.name]);
      final listedOnly = rig.engine.betterPlayerSubtitlesSourceList[1];
      expect(FastPixSubtitleTrackStore.isListedOnly(listedOnly), isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _settle();
      final read = rig.engine.betterPlayerSubtitlesSourceList[1];
      expect(read.name, 'English');
      expect(FastPixSubtitleTrackStore.isListedOnly(read), isFalse);
      expect(read.asmsSegments, isNotEmpty);
      rig.check.dispose();
    });

    test('picking a listed-only track reads it at once', () async {
      // No timed retries: only the pick can trigger the read.
      final rig = _Rig()..masters.add(_master);
      await rig.check.prime(rig.dataSource);
      rig.check.check();
      await _settle();
      final picked = rig.engine.betterPlayerSubtitlesSourceList[1];
      await rig.engine.setupSubtitleSource(picked);

      rig.masters.add(_master);
      rig.parses.add([_parsed('French'), _parsed('English')]);
      rig.check.check(); // The next progress tick.
      await _settle();

      final read = rig.engine.betterPlayerSubtitlesSourceList[1];
      expect(read.name, 'English');
      expect(read.asmsSegments, isNotEmpty);
      // The viewer's pick follows the read track.
      expect(identical(rig.engine.betterPlayerSubtitlesSource, read), isTrue);

      // Further ticks do not read again for the same pick.
      final reads = rig.fetched.length;
      rig.check.check();
      await _settle();
      expect(rig.fetched.length, reads);
      rig.check.dispose();
    });

    test('prime skips a source without in-manifest subtitles', () async {
      final rig = _Rig()
        ..masters.add(_master)
        ..dataSource = BetterPlayerDataSource(
          BetterPlayerDataSourceType.network,
          _url,
          videoFormat: BetterPlayerVideoFormat.hls,
          useAsmsSubtitles: false,
        );
      await rig.check.prime(rig.dataSource);
      expect(rig.fetched, isEmpty);
      rig.check.dispose();
    });
  });
}
