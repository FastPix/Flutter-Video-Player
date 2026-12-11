import 'package:better_player_plus/better_player_plus.dart';

import '../models/fastpix_custom_ui_event.dart';
import '../models/fastpix_player_event.dart';
import 'fastpix_engine_accessor.dart';

/// Owns playback-speed control for the custom-UI API.
///
/// The speed is always one of [supportedRates]: a requested speed is set to
/// the closest supported one, as the FastPix Android player's
/// `setPlaybackSpeed` does (1.1 plays at 1.0, 1.2 at 1.25, 5.0 at 2.0). So a
/// speed menu always has the current speed to mark, and the engine
/// (`better_player_plus`), which throws outside `(0, 2]`, is never handed a
/// value it rejects.
///
/// The speed belongs to the controller, not to a source: it is kept when the
/// source changes and applied to the next one once it is ready, as the FastPix
/// native players do.
class FastPixPlaybackRateManager {
  final FastPixEngineAccessor _engine;
  final FastPixPlayerEventManager _eventManager;

  /// Called after every speed change, so the controller can publish a new
  /// playback state. Without it a speed menu driven by `playbackStateStream`
  /// stays on the old speed while paused, when nothing else publishes one.
  final void Function()? _onChanged;

  FastPixPlaybackRateManager(
    this._engine,
    this._eventManager, {
    void Function()? onChanged,
  }) : _onChanged = onChanged;

  /// Speeds a menu should offer. The engine's hard ceiling is 2.0; 0.25 is the
  /// slowest that stays intelligible.
  static const List<double> supportedRates = <double>[
    0.25,
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
  ];

  static const double _normalRate = 1.0;

  double _rate = _normalRate;

  /// The last speed applied, defaulting to normal. Always one of
  /// [supportedRates].
  double get rate => _rate;

  /// Apply the supported speed closest to [requested].
  ///
  /// Halfway between two speeds the lower one is used, as Android does; below
  /// 0.25 (zero and negatives included) is 0.25 and above 2.0 is 2.0. Returns
  /// the speed applied. With no live engine the speed is stored and applied to
  /// the next source, so the reported rate stays consistent.
  ///
  /// The speed is recorded before the engine is called, so a quick second
  /// step builds on this one instead of repeating it.
  Future<double> setRate(double requested) async {
    final applied = _closestSupported(requested);
    if (applied != _rate) {
      _rate = applied;
      _eventManager.emit(
        FastPixPlaybackRateChangedEvent(
          timestamp: DateTime.now(),
          rate: applied,
        ),
      );
      _onChanged?.call();
    }
    final controller = _engine();
    if (controller?.videoPlayerController != null) {
      await controller!.setSpeed(applied);
    }
    return applied;
  }

  /// The supported speed nearest [requested]; the first (lower) one on a tie.
  static double _closestSupported(double requested) {
    if (requested.isNaN) return _normalRate;
    var closest = supportedRates.first;
    for (final r in supportedRates) {
      if ((r - requested).abs() < (closest - requested).abs()) closest = r;
    }
    return closest;
  }

  /// Step to the next supported speed. Stops at 2.0x, as the iOS player does.
  /// Returns the speed applied.
  Future<double> increment() {
    final next = supportedRates.firstWhere(
      (r) => r > _rate,
      orElse: () => _rate,
    );
    return setRate(next);
  }

  /// Step to the previous supported speed. Stops at 0.25x, as the iOS player
  /// does. Returns the speed applied.
  Future<double> decrement() {
    final previous = supportedRates.lastWhere(
      (r) => r < _rate,
      orElse: () => _rate,
    );
    return setRate(previous);
  }

  /// Back to normal speed, 1.0x.
  Future<void> reset() => setRate(_normalRate);

  /// Apply the stored speed to [player], a new source that is ready to play.
  ///
  /// Emits nothing: the speed the viewer chose has not changed, as the iOS
  /// player's `applyStoredRate()`.
  Future<void> applyTo(BetterPlayerController player) async {
    if (player.videoPlayerController == null) return;
    await player.setSpeed(_rate);
  }

  /// Called on every source change.
  ///
  /// The speed is deliberately kept: a playlist next or previous, an automatic
  /// advance or a new `setDataSource` plays at the speed the viewer chose.
  void resetForNewSource() {}
}
