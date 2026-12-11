import 'dart:convert';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/foundation.dart';

import '../enums/fastpix_track_error.dart';
import '../models/fastpix_custom_ui_event.dart';
import '../models/fastpix_player_event.dart';
import '../models/fastpix_subtitle_track.dart';
import '../utils/fastpix_subtitle_track_store.dart';
import 'fastpix_engine_accessor.dart';

/// Owns subtitle listing, switching, and disabling for the custom-UI API.
///
/// The engine models "subtitles off" as a source of type
/// [BetterPlayerSubtitlesSourceType.none], which it appends to every source
/// list. That sentinel is hidden from [getTracks] — turning subtitles off is
/// [disable], and a null [current] means off — so a menu shows only real
/// tracks plus its own "Off" control.
class FastPixSubtitleTrackManager {
  final FastPixEngineAccessor _engine;
  final FastPixPlayerEventManager _eventManager;

  FastPixSubtitleTrackManager(this._engine, this._eventManager);

  /// Subtitle tracks the engine offers — both in-manifest tracks and external
  /// files — excluding the "off" sentinel, the showing one marked
  /// [FastPixSubtitleTrack.isSelected]. Empty until the engine has set the
  /// source up, and for streams with no captions.
  List<FastPixSubtitleTrack> getTracks() {
    final sources = _realSources();
    if (sources.isEmpty) return const <FastPixSubtitleTrack>[];
    final showing = current;
    return List<FastPixSubtitleTrack>.unmodifiable([
      for (int i = 0; i < sources.length; i++)
        _withFlags(
          _toTrack(sources[i], i),
          isSelected: _toTrack(sources[i], i) == showing,
        ),
    ]);
  }

  /// The active subtitle track, marked selected, or null when subtitles are
  /// off.
  FastPixSubtitleTrack? get current {
    final active = _engine()?.betterPlayerSubtitlesSource;
    if (active == null || active.type == BetterPlayerSubtitlesSourceType.none) {
      return null;
    }
    final sources = _realSources();
    for (int i = 0; i < sources.length; i++) {
      if (identical(sources[i], active) || _sameSource(sources[i], active)) {
        return _withFlags(_toTrack(sources[i], i), isSelected: true);
      }
    }
    return null;
  }

  /// Switch to [track]. Returns null when switched, or why it was not, as
  /// iOS's and Android's subtitle track errors: no player yet, a video with
  /// no subtitle tracks, a track this video does not have, or the engine
  /// failing to set it up.
  Future<FastPixTrackError?> setTrack(FastPixSubtitleTrack track) async {
    final controller = _engine();
    if (controller == null) return FastPixTrackError.playerNotReady;

    final sources = _realSources();
    if (sources.isEmpty) return FastPixTrackError.noTracksAvailable;
    for (int i = 0; i < sources.length; i++) {
      final candidate = _toTrack(sources[i], i);
      if (candidate != track) continue;
      try {
        await controller.setupSubtitleSource(sources[i]);
      } catch (_) {
        return FastPixTrackError.switchingFailed;
      }
      _eventManager.emit(
        FastPixSubtitleChangedEvent(
          timestamp: DateTime.now(),
          track: _withFlags(candidate, isSelected: true),
        ),
      );
      return null;
    }
    return FastPixTrackError.trackNotFound;
  }

  /// Turn subtitles off by selecting the engine's "none" source. Returns null
  /// when off, or why it could not be turned off.
  Future<FastPixTrackError?> disable() async {
    final controller = _engine();
    if (controller == null) return FastPixTrackError.playerNotReady;

    final off = controller.betterPlayerSubtitlesSourceList.firstWhere(
      (source) => source.type == BetterPlayerSubtitlesSourceType.none,
      orElse:
          () => BetterPlayerSubtitlesSource(
            type: BetterPlayerSubtitlesSourceType.none,
          ),
    );
    try {
      await controller.setupSubtitleSource(off);
    } catch (_) {
      return FastPixTrackError.switchingFailed;
    }
    _eventManager.emit(
      FastPixSubtitleChangedEvent(timestamp: DateTime.now(), track: null),
    );
    return null;
  }

  /// Whether the engine has any real (non-"off") subtitle sources yet.
  bool get hasTracks => _realSources().isNotEmpty;

  /// The source list with the "off" sentinel removed.
  List<BetterPlayerSubtitlesSource> _realSources() {
    final all = _engine()?.betterPlayerSubtitlesSourceList ??
        const <BetterPlayerSubtitlesSource>[];
    return all
        .where((source) => source.type != BetterPlayerSubtitlesSourceType.none)
        .toList(growable: false);
  }

  /// [source] as a FastPix track.
  FastPixSubtitleTrack _toTrack(BetterPlayerSubtitlesSource source, int index) {
    final track = FastPixSubtitleTrack.fromSource(source, index);
    if (track.language != null || !track.isEmbedded) return track;
    // The engine drops an in-manifest track's language when it lists it, so
    // a saved language given as a code ("en") could never find it. The
    // manifest the SDK already read declares it beside the track's name.
    final language = _manifestLanguages()[source.name];
    if (language == null) return track;
    return _withFlags(track, language: language);
  }

  /// [track] with any of [language], [isSelected] and [isDefault] replaced.
  static FastPixSubtitleTrack _withFlags(
    FastPixSubtitleTrack track, {
    String? language,
    bool? isSelected,
    bool? isDefault,
  }) => FastPixSubtitleTrack(
    id: track.id,
    label: track.label,
    language: language ?? track.language,
    isEmbedded: track.isEmbedded,
    isSelected: isSelected ?? track.isSelected,
    isDefault: isDefault ?? track.isDefault,
  );

  String? _parsedMaster;
  Map<String, String> _parsedLanguages = const <String, String>{};

  /// Subtitle track name → language, from the current source's master
  /// playlist; empty until it has been read.
  Map<String, String> _manifestLanguages() {
    final key = FastPixSubtitleTrackStore.keyOf(
      _engine()?.betterPlayerDataSource,
    );
    final master =
        key == null ? null : FastPixSubtitleTrackStore.instance.masterFor(key);
    if (master == null) return const <String, String>{};
    if (!identical(master, _parsedMaster)) {
      _parsedMaster = master;
      _parsedLanguages = subtitleLanguagesIn(master);
    }
    return _parsedLanguages;
  }

  static final RegExp _nameAttribute = RegExp(r'NAME="([^"]*)"');
  static final RegExp _languageAttribute = RegExp(r'LANGUAGE="([^"]*)"');

  /// Each subtitle track's NAME → LANGUAGE, as an HLS master declares them.
  @visibleForTesting
  static Map<String, String> subtitleLanguagesIn(String master) => {
    for (final line in const LineSplitter().convert(master))
      if (_subtitleLanguageOf(line) case final entry?) entry.key: entry.value,
  };

  /// [line]'s NAME → LANGUAGE when it declares a subtitle track with a
  /// language, else null.
  static MapEntry<String, String>? _subtitleLanguageOf(String line) {
    if (!line.startsWith('#EXT-X-MEDIA:') || !line.contains('TYPE=SUBTITLES')) {
      return null;
    }
    final name = _nameAttribute.firstMatch(line)?.group(1);
    final language = _languageAttribute.firstMatch(line)?.group(1);
    if (name == null || language == null || language.isEmpty) return null;
    return MapEntry(name, language);
  }

  static bool _sameSource(
    BetterPlayerSubtitlesSource a,
    BetterPlayerSubtitlesSource b,
  ) =>
      a.name == b.name && a.type == b.type;
}
