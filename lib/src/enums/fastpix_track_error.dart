/// Why an audio or subtitle track could not be selected, as iOS's
/// `AudioTrackError` / `SubtitleTrackError` name it (Android:
/// `AudioTrackError` / `SubtitleTrackError`).
///
/// Carried by `audioTrackFailed` and `subtitlesLoadedFailed`. Never a
/// playback failure: the video plays on with the track it had.
enum FastPixTrackError {
  /// No video is loaded yet. Android: `PlayerNotReady`.
  playerNotReady,

  /// The video has no tracks of this kind to select from.
  noTracksAvailable,

  /// The requested track is not in this video. Android: `TrackNotFound`.
  trackNotFound,

  /// The player could not switch to the track. Android: `SelectionFailed`.
  switchingFailed,
}
