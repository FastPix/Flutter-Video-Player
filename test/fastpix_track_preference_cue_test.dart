import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_preferred_track.dart';
import 'package:flutter_test/flutter_test.dart';

/// Saved audio/subtitle language, `subtitleCueChange` and
/// `audioTrackSwitching`.
const String _enUS = 'en-US';
const String _subtitleNotReady = 'subtitle playerNotReady';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a saved language finds its track', () {
    const tracks = <FastPixAudioTrack>[
      FastPixAudioTrack(id: '0', label: 'English', language: _enUS),
      FastPixAudioTrack(id: '1', label: 'Hindi', language: 'hi'),
      FastPixAudioTrack(id: '2', label: 'Commentary'),
    ];

    FastPixAudioTrack? find(String preferred) => fastPixPreferredTrack(
      tracks,
      preferred,
      label: (t) => t.label,
      language: (t) => t.language,
    );

    test('by its language name, as on iOS', () {
      expect(find('Hindi'), tracks[1]);
    });

    test('by its language code, as on Android', () {
      expect(find('hi'), tracks[1]);
    });

    test('case and surrounding spaces are ignored', () {
      expect(find('  hINDI '), tracks[1]);
    });

    test('a code finds a more specific one, and the reverse', () {
      expect(find('en'), tracks[0]);
      expect(find('en-GB'), tracks[0]);
    });

    test('a track with no language, by its label', () {
      expect(find('commentary'), tracks[2]);
    });

    test('an exact code wins over a shared primary subtag', () {
      const regional = <FastPixAudioTrack>[
        FastPixAudioTrack(id: '0', label: 'UK', language: 'en-GB'),
        FastPixAudioTrack(id: '1', label: 'US', language: _enUS),
      ];
      expect(
        fastPixPreferredTrack(
          regional,
          _enUS,
          label: (t) => t.label,
          language: (t) => t.language,
        ),
        regional[1],
      );
    });

    test('a language the video does not have, or an empty one, finds none', () {
      expect(find('French'), isNull);
      expect(find(''), isNull);
    });
  });

  group('what Android also matches: a code and a language name', () {
    String? find(List<FastPixSubtitleTrack> tracks, String preferred) =>
        fastPixPreferredTrack(
          tracks,
          preferred,
          label: (t) => t.label,
          language: (t) => t.language,
        )?.id;

    test('a code finds a track that has only a name', () {
      const tracks = <FastPixSubtitleTrack>[
        FastPixSubtitleTrack(id: 'a', label: 'English'),
        FastPixSubtitleTrack(id: 'b', label: 'Hindi'),
      ];
      expect(find(tracks, 'hi'), 'b');
      expect(find(tracks, 'hin'), 'b');
    });

    test('a name finds a track that has only a code', () {
      const tracks = <FastPixSubtitleTrack>[
        FastPixSubtitleTrack(id: 'a', label: 'Track 1', language: 'en'),
        FastPixSubtitleTrack(id: 'b', label: 'Track 2', language: 'hi-IN'),
      ];
      expect(find(tracks, 'Hindi'), 'b');
    });
  });

  test('an HLS master gives each subtitle track its language', () {
    const master = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",DEFAULT=NO,URI="en.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",LANGUAGE="hi",NAME="Hindi",URI="hi.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Unknown",URI="x.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",LANGUAGE="en",URI="a.m3u8"
''';
    expect(FastPixSubtitleTrackManager.subtitleLanguagesIn(master), {
      'English': 'en',
      'Hindi': 'hi',
    });
  });

  group('the controller with no video loaded', () {
    test('saving a language on a player with no video changes nothing, '
        'and a disposed player accepts it quietly', () async {
      final events = <FastPixPlayerEvent>[];
      final player = FastPixPlayerController()..addGlobalListener(events.add);

      // Per player, as on iOS and Android, set before anything is loaded.
      player
        ..setPreferredAudioTrack('Hindi')
        ..setPreferredSubtitleTrack('English')
        ..setPreferredAudioTrack(null)
        ..setPreferredSubtitleTrack(null);

      final disposed = FastPixPlayerController();
      await disposed.dispose();
      disposed
        ..setPreferredAudioTrack('en')
        ..setPreferredSubtitleTrack('hi');

      expect(events.where((e) => e.type.startsWith('audio')), isEmpty);
      expect(events.where((e) => e.type.startsWith('subtitle')), isEmpty);
      await player.dispose();
    });

    test(
      'listening for cues reports nothing while no subtitle shows',
      () async {
        final controller = FastPixPlayerController();
        final cues = <FastPixPlayerEvent>[];
        void onCue(FastPixPlayerEvent e) => cues.add(e);

        controller.addEventListener(
          FastPixPlayerEventTypes.subtitleCueChange,
          onCue,
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));
        controller.removeEventListener(
          FastPixPlayerEventTypes.subtitleCueChange,
          onCue,
        );

        expect(cues, isEmpty);
      },
    );
  });

  test('no switching events when there is no player to switch', () async {
    final events = <FastPixPlayerEvent>[];
    final eventManager =
        FastPixPlayerEventManager()..addGlobalListener(events.add);
    final manager = FastPixAudioTrackManager(() => null, eventManager);

    await manager.setTrack(const FastPixAudioTrack(id: '0', language: 'en'));

    expect(events, isEmpty);
  });

  group('track fields iOS and Android have', () {
    test('languageName is the English name of the code', () {
      expect(
        const FastPixAudioTrack(id: '0', language: 'hi').languageName,
        'Hindi',
      );
      expect(
        const FastPixSubtitleTrack(id: 'a', language: _enUS).languageName,
        'English',
      );
      expect(
        const FastPixAudioTrack(id: '0', language: 'xx').languageName,
        isNull,
      );
      expect(const FastPixAudioTrack(id: '0').languageName, isNull);
    });

    test('languageName covers every two-letter code, as Android does', () {
      for (final (code, name) in const [
        ('sw', 'Swahili'),
        ('or', 'Odia'),
        ('kk', 'Kazakh'),
        ('zu', 'Zulu'),
        ('pt-BR', 'Portuguese'),
        ('tam', 'Tamil'),
      ]) {
        expect(
          FastPixSubtitleTrack(id: code, language: code).languageName,
          name,
        );
      }
    });

    test('isSelected and isDefault do not change which track it is', () {
      const read = FastPixAudioTrack(id: '1', label: 'Hindi', language: 'hi');
      const playing = FastPixAudioTrack(
        id: '1',
        label: 'Hindi',
        language: 'hi',
        isSelected: true,
        isDefault: true,
      );
      expect(playing, read);
      expect(playing.hashCode, read.hashCode);
      const sub = FastPixSubtitleTrack(id: 'English', label: 'English');
      expect(
        const FastPixSubtitleTrack(
          id: 'English',
          label: 'English',
          isSelected: true,
          isDefault: true,
        ),
        sub,
      );
    });
  });

  group('a track switch that cannot happen has its own failure event', () {
    Future<List<String>> failuresFrom(
      Future<void> Function(FastPixPlayerController c) action,
    ) async {
      final controller = FastPixPlayerController();
      final failures = <String>[];
      controller
        ..addEventListener(
          FastPixPlayerEventTypes.audioTrackFailed,
          (e) => failures.add(
            'audio ${(e as FastPixAudioTrackFailedEvent).error.name}',
          ),
        )
        ..addEventListener(
          FastPixPlayerEventTypes.subtitlesLoadedFailed,
          (e) => failures.add(
            'subtitle ${(e as FastPixSubtitlesLoadedFailedEvent).error.name}',
          ),
        )
        ..addEventListener(
          FastPixPlayerEventTypes.error,
          (e) => failures.add('error'),
        );
      await action(controller);
      await controller.dispose();
      return failures;
    }

    test('audio, before a video is loaded, as iOS\'s onAudioTrackFailed',
        () async {
      expect(
        await failuresFrom(
          (c) =>
              c.setAudioTrack(const FastPixAudioTrack(id: '0', language: 'en')),
        ),
        ['audio playerNotReady'],
      );
    });

    test(
      'subtitle by track, by id, and off, before a video is loaded, as '
      'onSubtitlesLoadedFailed; none on the error event',
      () async {
        expect(
          await failuresFrom((c) async {
            await c.setSubtitleTrack(const FastPixSubtitleTrack(id: 'English'));
            await c.setSubtitleTrackById('English');
            await c.disableSubtitles();
          }),
          [
            _subtitleNotReady,
            _subtitleNotReady,
            _subtitleNotReady,
          ],
        );
      },
    );
  });

  test('the new events carry their type and values', () {
    final now = DateTime.now();
    final switching = FastPixAudioTrackSwitchingEvent(
      timestamp: now,
      isSwitching: true,
    );
    final cue = FastPixSubtitleCueChangeEvent(
      timestamp: now,
      text: 'Hello\nworld',
      position: const Duration(seconds: 12),
      languageCode: 'en',
    );

    expect(switching.type, FastPixPlayerEventTypes.audioTrackSwitching);
    expect(switching.isSwitching, isTrue);
    expect(cue.type, FastPixPlayerEventTypes.subtitleCueChange);
    expect(cue.text, 'Hello\nworld');
    expect(cue.position, const Duration(seconds: 12));
    expect(cue.languageCode, 'en');

    final audioFailed = FastPixAudioTrackFailedEvent(
      timestamp: now,
      error: FastPixTrackError.switchingFailed,
    );
    final subtitleFailed = FastPixSubtitlesLoadedFailedEvent(
      timestamp: now,
      error: FastPixTrackError.noTracksAvailable,
    );
    expect(audioFailed.type, FastPixPlayerEventTypes.audioTrackFailed);
    expect(audioFailed.error, FastPixTrackError.switchingFailed);
    expect(subtitleFailed.type, FastPixPlayerEventTypes.subtitlesLoadedFailed);
    expect(subtitleFailed.error, FastPixTrackError.noTracksAvailable);
  });
}
