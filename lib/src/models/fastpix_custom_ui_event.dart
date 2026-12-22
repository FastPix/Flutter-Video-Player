import '../enums/fastpix_codec_error_code.dart';
import '../enums/fastpix_track_error.dart';
import '../enums/fastpix_video_codec.dart';
import 'fastpix_audio_track.dart';
import 'fastpix_player_event.dart';
import 'fastpix_quality_level.dart';
import 'fastpix_subtitle_track.dart';

/// Events emitted by the custom-UI functionality API.
///
/// Every class here extends [FastPixPlayerEvent] and is dispatched through the
/// same [FastPixPlayerEventManager] as playback and cast events, so a custom UI
/// binds to one event system. These are additive: the existing events
/// (including [FastPixPlayerFullscreenChangedEvent] for fullscreen and
/// [FastPixPlayerQualityChangedEvent] for the raw engine attributes) are left
/// untouched, and the new quality event below is a distinct type carrying the
/// FastPix-owned model.

/// Emitted when the playback speed changes.
class FastPixPlaybackRateChangedEvent extends FastPixPlayerEvent {
  final double rate;

  FastPixPlaybackRateChangedEvent({
    required super.timestamp,
    required this.rate,
    super.data,
  }) : super(type: 'playbackRateChanged');
}

/// Emitted when a scrub interaction starts.
class FastPixScrubStartedEvent extends FastPixPlayerEvent {
  final Duration position;

  FastPixScrubStartedEvent({
    required super.timestamp,
    required this.position,
    super.data,
  }) : super(type: 'scrubStarted');
}

/// Emitted when a scrub interaction ends and a seek is issued.
class FastPixScrubEndedEvent extends FastPixPlayerEvent {
  final Duration position;

  FastPixScrubEndedEvent({
    required super.timestamp,
    required this.position,
    super.data,
  }) : super(type: 'scrubEnded');
}

/// Emitted when quality levels first become available for the loaded media,
/// and again when `setPreferredCodec` changes the list.
class FastPixQualityLevelsReadyEvent extends FastPixPlayerEvent {
  final List<FastPixQualityLevel> levels;

  FastPixQualityLevelsReadyEvent({
    required super.timestamp,
    required this.levels,
    super.data,
  }) : super(type: 'qualityLevelsReady');
}

/// Emitted when the active quality changes, including automatic switches made
/// by the player itself ([isAutomatic] is true for those).
class FastPixQualityLevelChangedEvent extends FastPixPlayerEvent {
  final FastPixQualityLevel? level;
  final bool isAutomatic;

  FastPixQualityLevelChangedEvent({
    required super.timestamp,
    required this.level,
    required this.isAutomatic,
    super.data,
  }) : super(type: 'qualityLevelChanged');
}

/// Emitted during playback when the codec of the video playing is known, once
/// for each video loaded, and again when it changes, as it does after
/// `setPreferredCodec`.
///
/// [codec] is what `getCurrentCodec()` returns: the codec playing, not the one
/// that was set. When the set codec cannot play and the other plays instead,
/// a `codecFallback` warning is emitted as well.
class FastPixCodecChangedEvent extends FastPixPlayerEvent {
  final FastPixVideoCodec codec;

  FastPixCodecChangedEvent({
    required super.timestamp,
    required this.codec,
    super.data,
  }) : super(type: 'codecChanged');
}

/// A warning, emitted once for each video loaded when the codec set with
/// `setPreferredCodec` cannot play it and the other codec plays instead.
///
/// [reason] says why: the video has no renditions in [requestedCodec]
/// (`codecUnavailable`), or this device cannot decode it
/// (`decoderUnavailable`). Playback goes on in [codec]. An `error` is emitted
/// only when nothing in the video can play.
class FastPixCodecFallbackEvent extends FastPixPlayerEvent {
  /// The codec that was set.
  final FastPixVideoCodec requestedCodec;

  /// The codec playing instead.
  final FastPixVideoCodec codec;

  final FastPixCodecErrorCode reason;

  /// For example "H.265 isn't available for this video, so it's playing in
  /// Auto (H.264)."
  final String message;

  FastPixCodecFallbackEvent({
    required super.timestamp,
    required this.requestedCodec,
    required this.codec,
    required this.reason,
    required this.message,
    super.data,
  }) : super(type: 'codecFallback');
}

/// Emitted when audio tracks become available, and again whenever the list
/// changes, as iOS's `onAudioTracksUpdated`.
class FastPixAudioTracksReadyEvent extends FastPixPlayerEvent {
  final List<FastPixAudioTrack> tracks;

  FastPixAudioTracksReadyEvent({
    required super.timestamp,
    required this.tracks,
    super.data,
  }) : super(type: 'audioTracksReady');
}

/// Emitted when the active audio track changes.
class FastPixAudioTrackChangedEvent extends FastPixPlayerEvent {
  final FastPixAudioTrack track;

  FastPixAudioTrackChangedEvent({
    required super.timestamp,
    required this.track,
    super.data,
  }) : super(type: 'audioTrackChanged');
}

/// Emitted when an audio track switch starts ([isSwitching] true) and when it
/// has finished ([isSwitching] false). Mirrors the iOS SDK's
/// `onAudioTrackSwitching(isSwitching:)`.
class FastPixAudioTrackSwitchingEvent extends FastPixPlayerEvent {
  final bool isSwitching;

  FastPixAudioTrackSwitchingEvent({
    required super.timestamp,
    required this.isSwitching,
    super.data,
  }) : super(type: 'audioTrackSwitching');
}

/// Emitted when an audio track could not be selected. Mirrors the iOS SDK's
/// `onAudioTrackFailed(error:)` (Android: `onAudioTracksLoadedFailed`).
class FastPixAudioTrackFailedEvent extends FastPixPlayerEvent {
  final FastPixTrackError error;

  FastPixAudioTrackFailedEvent({
    required super.timestamp,
    required this.error,
    super.data,
  }) : super(type: 'audioTrackFailed');
}

/// Emitted when a subtitle track could not be selected or turned off.
/// Mirrors the iOS and Android SDKs' `onSubtitlesLoadedFailed(error:)`. An
/// external subtitle file that fails to download is reported separately, by
/// `externalSubtitleLoadFailed`.
class FastPixSubtitlesLoadedFailedEvent extends FastPixPlayerEvent {
  final FastPixTrackError error;

  FastPixSubtitlesLoadedFailedEvent({
    required super.timestamp,
    required this.error,
    super.data,
  }) : super(type: 'subtitlesLoadedFailed');
}

/// Emitted when the subtitle text on screen changes. Mirrors the iOS SDK's
/// `onSubtitleCueChange(information:)`.
///
/// [text] is empty when no subtitle is showing: between cues, and when
/// subtitles are turned off.
class FastPixSubtitleCueChangeEvent extends FastPixPlayerEvent {
  /// The cue's text, its lines joined by `\n`, exactly as the subtitle file
  /// has it (formatting tags such as `<i>` included).
  final String text;

  /// The playback position at which the cue changed. iOS calls this
  /// `timestamp`; that name is taken here by the time the event was emitted.
  final Duration position;

  /// The showing track's language code, or null when the stream declared
  /// none.
  final String? languageCode;

  FastPixSubtitleCueChangeEvent({
    required super.timestamp,
    required this.text,
    required this.position,
    this.languageCode,
    super.data,
  }) : super(type: 'subtitleCueChange');
}

/// Emitted when subtitle tracks become available, and again whenever the
/// list changes. Empty for a video with no subtitles, as Android's
/// `onSubtitlesLoaded`.
class FastPixSubtitleTracksReadyEvent extends FastPixPlayerEvent {
  final List<FastPixSubtitleTrack> tracks;

  FastPixSubtitleTracksReadyEvent({
    required super.timestamp,
    required this.tracks,
    super.data,
  }) : super(type: 'subtitleTracksReady');
}

/// Emitted when the active subtitle track changes or is disabled ([track] is
/// null when subtitles were turned off).
class FastPixSubtitleChangedEvent extends FastPixPlayerEvent {
  final FastPixSubtitleTrack? track;

  FastPixSubtitleChangedEvent({
    required super.timestamp,
    required this.track,
    super.data,
  }) : super(type: 'subtitleChanged');
}

/// Emitted when Picture-in-Picture starts or stops (including PiP the system
/// started or dismissed on its own). Mirrors the iOS SDK's
/// `onPiPStateChanged(isActive:)`.
class FastPixPipChangedEvent extends FastPixPlayerEvent {
  final bool isActive;

  FastPixPipChangedEvent({
    required super.timestamp,
    required this.isActive,
    super.data,
  }) : super(type: 'pipChanged');
}
