import 'package:better_player_plus/better_player_plus.dart';

import '../enums/fastpix_track_error.dart';
import '../models/fastpix_audio_track.dart';
import '../models/fastpix_custom_ui_event.dart';
import '../models/fastpix_player_event.dart';
import 'fastpix_engine_accessor.dart';

/// Owns audio-track listing and switching for the custom-UI API.
class FastPixAudioTrackManager {
  final FastPixEngineAccessor _engine;
  final FastPixPlayerEventManager _eventManager;

  FastPixAudioTrackManager(this._engine, this._eventManager);

  /// Audio tracks the engine has parsed, in stream order, the playing one
  /// marked [FastPixAudioTrack.isSelected]. One audio declared at several
  /// qualities is one entry. Empty until the engine has parsed the manifest;
  /// single-audio streams have one entry (or none, which a menu should treat
  /// as "no choice").
  List<FastPixAudioTrack> getTracks() {
    final raw = _distinctTracks();
    if (raw.isEmpty) return const <FastPixAudioTrack>[];
    final playing = current;
    return List<FastPixAudioTrack>.unmodifiable([
      for (int i = 0; i < raw.length; i++)
        _marked(
          FastPixAudioTrack.fromAsmsAudioTrack(raw[i], i),
          selected: FastPixAudioTrack.fromAsmsAudioTrack(raw[i], i) == playing,
        ),
    ]);
  }

  /// The active audio track, marked selected, or null before one is known.
  FastPixAudioTrack? get current {
    final raw = _distinctTracks();
    final active = _engine()?.betterPlayerAsmsAudioTrack;
    if (active == null || raw.isEmpty) return null;
    for (int i = 0; i < raw.length; i++) {
      if (_sameAudio(raw[i], active)) {
        return _marked(
          FastPixAudioTrack.fromAsmsAudioTrack(raw[i], i),
          selected: true,
        );
      }
    }
    return null;
  }

  /// Switch to [track]. Returns null when switched, or why it was not, as
  /// iOS's and Android's audio track errors: no player yet, a video with no
  /// audio tracks, a track this video does not have, or the engine refusing
  /// the switch.
  ///
  /// The switch is bracketed by `audioTrackSwitching` true and false, with
  /// `audioTrackChanged` between them, as on iOS and Android.
  Future<FastPixTrackError?> setTrack(FastPixAudioTrack track) async {
    final controller = _engine();
    if (controller == null) return FastPixTrackError.playerNotReady;

    final raw = _distinctTracks();
    if (raw.isEmpty) return FastPixTrackError.noTracksAvailable;
    for (int i = 0; i < raw.length; i++) {
      final candidate = FastPixAudioTrack.fromAsmsAudioTrack(raw[i], i);
      if (candidate != track) continue;
      _emitSwitching(true);
      try {
        controller.setAudioTrack(_atPosition(raw[i], i));
        _eventManager.emit(
          FastPixAudioTrackChangedEvent(
            timestamp: DateTime.now(),
            track: _marked(candidate, selected: true),
          ),
        );
        return null;
      } on StateError {
        // The engine has no platform player yet.
        return FastPixTrackError.playerNotReady;
      } catch (_) {
        return FastPixTrackError.switchingFailed;
      } finally {
        _emitSwitching(false);
      }
    }
    return FastPixTrackError.trackNotFound;
  }

  /// [track] with [FastPixAudioTrack.isSelected] set to [selected].
  static FastPixAudioTrack _marked(
    FastPixAudioTrack track, {
    required bool selected,
  }) =>
      track.isSelected == selected
          ? track
          : FastPixAudioTrack(
            id: track.id,
            label: track.label,
            language: track.language,
            isSelected: selected,
            isDefault: track.isDefault,
          );

  void _emitSwitching(bool isSwitching) => _eventManager.emit(
    FastPixAudioTrackSwitchingEvent(
      timestamp: DateTime.now(),
      isSwitching: isSwitching,
    ),
  );

  /// Whether the engine has parsed any audio tracks yet.
  bool get hasTracks => _rawTracks().isNotEmpty;

  List<BetterPlayerAsmsAudioTrack> _rawTracks() =>
      _engine()?.betterPlayerAsmsAudioTracks ??
      const <BetterPlayerAsmsAudioTrack>[];

  /// The engine's tracks with each audio listed once, as its first entry.
  ///
  /// The engine lists every audio line of the manifest, and FastPix streams
  /// can declare one audio at several qualities (`audio-hi-0`, `audio-med-0`,
  /// `audio-lo-0`) under the same name and language. Those are not a choice
  /// for the viewer; Android merges them the same way, and AVPlayer itself.
  /// Always the first entry, so a track's id does not change during a video.
  List<BetterPlayerAsmsAudioTrack> _distinctTracks() {
    final seen = <(String?, String?)>{};
    return [
      for (final track in _rawTracks())
        if (seen.add((track.label, track.language))) track,
    ];
  }

  /// [track] as the platform player numbers it.
  ///
  /// The engine selects by name and by position (its `id`) among the platform
  /// player's audio tracks. ExoPlayer and AVPlayer have merged the qualities of
  /// one audio, so that is the position in [_distinctTracks], not the line in
  /// the manifest; with the latter, nothing matched and the old audio kept
  /// playing.
  static BetterPlayerAsmsAudioTrack _atPosition(
    BetterPlayerAsmsAudioTrack track,
    int position,
  ) => track.id == position
      ? track
      : BetterPlayerAsmsAudioTrack(
          id: position,
          segmentAlignment: track.segmentAlignment,
          label: track.label,
          language: track.language,
          url: track.url,
          mimeType: track.mimeType,
          isDefault: track.isDefault,
        );

  /// Whether [a] and [b] are the same audio, at whatever quality.
  static bool _sameAudio(
    BetterPlayerAsmsAudioTrack a,
    BetterPlayerAsmsAudioTrack b,
  ) => a.label == b.label && a.language == b.language;
}
