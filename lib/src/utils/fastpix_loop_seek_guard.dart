/// Corrects the position better_player_plus reports after a seek on a looping
/// source.
///
/// The engine reports the seek target, not the playhead, until the playhead
/// passes the target (`video_player.dart`: set at `seekTo`, reported by
/// `_updatePosition`, cleared only once the real position is past it). On a
/// looping source the playhead wraps to the start before it passes a target
/// near the end, so the target stays reported: the position froze at the end
/// for most of a play-through, and for good after a seek to the very end,
/// whose target the playhead can never pass.
///
/// The engine's value cannot be cleared from outside, so this reports the real
/// position instead, read from the platform, once the video has visibly
/// looped. Pure logic; the controller feeds it the reported and real
/// positions.
class FastPixLoopSeekGuard {
  /// How far behind the target the real playhead must be before it counts as
  /// looped rather than as a seek still landing.
  static const Duration behindThreshold = Duration(seconds: 1);

  /// How far a read must be from the pre-seek position to be told apart from
  /// a stale read of it.
  static const Duration fromTolerance = Duration(seconds: 1);

  Duration? _target;
  Duration? _from;
  Duration? _lastBehind;
  Duration? _corrected;
  int _generation = 0;

  /// Bumped by every seek and reset, so a platform read started before one is
  /// ignored after it.
  int get generation => _generation;

  /// Whether the real position is being reported in place of the engine's.
  bool get isCorrecting => _corrected != null;

  /// A seek was asked for. [target] is the position the engine will report:
  /// the requested one, clamped to the media. [from] is the position before
  /// the seek, if known.
  void onSeek(Duration target, {required bool looping, Duration? from}) {
    _generation++;
    _target = looping ? target : null;
    _from = from;
    _lastBehind = null;
    _corrected = null;
  }

  /// Stop correcting: a new source, or a released player.
  void reset() {
    _generation++;
    _target = null;
    _from = null;
    _lastBehind = null;
    _corrected = null;
  }

  /// The position to report, given the one the engine [reported].
  Duration positionFor(Duration reported) {
    final corrected = _corrected;
    if (corrected != null && reported == _target) return corrected;
    return reported;
  }

  /// Whether the real position should be read, given the one the engine
  /// [reported]. Once the engine reports anything but the target it has let
  /// go of it — the playhead passed it, or another seek replaced it — and
  /// there is nothing left to correct.
  bool needsRealPosition(Duration reported) {
    final target = _target;
    if (target == null) return false;
    if (reported != target) {
      reset();
      return false;
    }
    return true;
  }

  /// A real position read from the platform, for the read started at
  /// [generation]. Returns whether [isCorrecting] changed.
  ///
  /// A read taken while a seek is still landing (iOS answers `seekTo` before
  /// the seek completes) is the pre-seek position, which is behind the target
  /// too. So a read behind the target counts as looped at once only when it is
  /// also away from the pre-seek position — the loop shows the start while it
  /// buffers, and the bar should be there already. Otherwise it takes two
  /// reads behind the target with the second further along: a stale read is
  /// not advancing.
  bool onRealPosition(Duration real, int generation) {
    final target = _target;
    if (generation != _generation || target == null) return false;
    final wasCorrecting = isCorrecting;
    if (_corrected != null) {
      _corrected = real;
    } else if (real > target - behindThreshold) {
      _lastBehind = null;
    } else if (_from != null && (real - _from!).abs() > fromTolerance) {
      _corrected = real;
    } else {
      final last = _lastBehind;
      if (last != null && real > last) {
        _corrected = real;
      } else {
        _lastBehind = real;
      }
    }
    return isCorrecting != wasCorrecting;
  }
}
