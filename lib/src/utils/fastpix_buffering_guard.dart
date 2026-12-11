/// Stops a stale "buffering" flag from outliving the stall it reported.
///
/// On iOS the engine raises buffering when the item's buffer runs empty
/// (`BetterPlayer.swift`, `playbackBufferEmpty`) but lowers it only when
/// `playbackLikelyToKeepUp` turns true or the buffer fills. AVPlayer can carry
/// on playing without either happening, so the flag stayed raised and a bound
/// loader spun over a video that was playing.
///
/// A playhead that has moved since the stall began is the evidence the flag
/// is stale: a stalled player's position does not change. Pure logic; the
/// controller feeds it the engine's state.
class FastPixBufferingGuard {
  Duration? _stalledAt;

  /// The engine reported a stall with the playhead at [position].
  void onBufferingStart(Duration position) => _stalledAt = position;

  /// Forget the stall: a seek moves the playhead without playing, and a new
  /// player starts clean.
  void reset() => _stalledAt = null;

  /// Whether to report buffering, given the engine's flag, whether it is
  /// playing and the playhead [position].
  bool isBuffering({
    required bool engineBuffering,
    required bool isPlaying,
    required Duration position,
  }) {
    if (!engineBuffering) {
      _stalledAt = null;
      return false;
    }
    final stalledAt = _stalledAt;
    if (stalledAt == null) {
      // A stall seen before its event, or after a seek: measure from here.
      _stalledAt = position;
      return true;
    }
    return !(isPlaying && position != stalledAt);
  }
}
