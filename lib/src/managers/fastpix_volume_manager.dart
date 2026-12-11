import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';

import '../models/fastpix_player_event.dart';
import '../utils/fastpix_volume_channel.dart';
import 'fastpix_engine_accessor.dart';

/// Owns the player volume, the volume remembered before muting, and the mute
/// state, and reports every change as a [FastPixVolumeDidChangeEvent].
///
/// Muted means the player volume is 0, so [isMuted] and [volume] never
/// disagree. Only the player volume is ever changed, never the device volume,
/// and the volume is kept when the source changes.
///
/// Device volume changes (the hardware buttons, Control Center, the system
/// slider) are reported with `isSystemChange: true` while
/// [observeDeviceVolume] is on. They never change the player volume or the
/// mute state.
class FastPixVolumeManager {
  final FastPixEngineAccessor _engine;
  final FastPixPlayerEventManager _eventManager;
  final Stream<double> Function() _deviceVolumeChanges;

  FastPixVolumeManager(
    this._engine,
    this._eventManager, {
    Stream<double> Function()? deviceVolumeChanges,
  }) : _deviceVolumeChanges =
           deviceVolumeChanges ??
           (() => FastPixVolumeChannel.deviceVolumeChanges);

  /// Restored by an unmute when no volume was remembered — after
  /// `setVolume(0)`, for one.
  static const double _defaultVolume = 1.0;

  /// Share of the viewer's volume the engine plays at while ducked.
  static const double duckFactor = 0.2;

  double _volume = _defaultVolume;
  double? _volumeBeforeMute;
  bool _ducked = false;

  /// Levels handed to the engine by this manager and not yet reported back,
  /// so the engine's own report of them is not mistaken for a change made
  /// elsewhere — including an earlier one arriving after a quick second call.
  final List<_PendingLevel> _pendingLevels = <_PendingLevel>[];
  StreamSubscription<double>? _deviceSubscription;

  /// The player volume, 0.0 to 1.0.
  double get volume => _volume;

  /// Whether the player volume is 0.
  bool get isMuted => _volume == 0;

  /// The level the engine plays [volume] at: lowered while ducked.
  double _levelFor(double volume) => _ducked ? volume * duckFactor : volume;

  /// Set the player volume, from `setVolume()`.
  ///
  /// 0 is muted and anything above it unmuted. A later unmute restores 1.0,
  /// since the volume before this call was not chosen as the one to return to.
  /// The state changes before the engine is called, so a second call while
  /// the first is under way builds on it.
  Future<void> setVolume(double volume) async {
    _volumeBeforeMute = null;
    _update(volume.clamp(0.0, 1.0).toDouble());
    await _applyToEngine();
  }

  /// Mute when unmuted, remembering the volume; unmute when muted, restoring
  /// the remembered volume, or 1.0 when there is none.
  ///
  /// The state changes before the engine is called, so a quick second tap
  /// unmutes rather than muting again. Before a source is loaded the state is
  /// stored and applied on load.
  Future<void> toggleMute() async {
    final double target;
    if (isMuted) {
      target = _volumeBeforeMute ?? _defaultVolume;
      _volumeBeforeMute = null;
    } else {
      _volumeBeforeMute = _volume;
      target = 0;
    }
    _update(target);
    await _applyToEngine();
  }

  /// Lower the engine's level while another app speaks briefly (Android audio
  /// focus "may duck"), and restore it afterwards.
  ///
  /// Not a volume change: the viewer's volume, the mute state and the volume
  /// remembered for unmute are untouched and nothing is emitted. A mute or
  /// `setVolume()` while ducked is kept, and the engine returns to the
  /// viewer's volume at that moment when the duck ends.
  Future<void> setDucked(bool ducked) async {
    if (ducked == _ducked) return;
    _ducked = ducked;
    await _applyToEngine();
  }

  /// The engine reported a volume (`better_player`'s `setVolume` event).
  ///
  /// A level this manager set is ignored. Any other comes from outside it —
  /// the default controls' mute button or volume slider — and is taken as the
  /// viewer's: 0 mutes, remembering the volume, and above 0 sets the volume.
  /// So the state, the event and the next source all follow those controls.
  void onEngineVolume(double level) {
    final own = _pendingLevels.indexWhere(
      (p) => (p.level - level).abs() < 0.0001,
    );
    if (own >= 0) {
      _pendingLevels.removeAt(own);
      return;
    }
    if (level <= 0) {
      if (isMuted) return;
      _volumeBeforeMute = _volume;
      _update(0);
    } else {
      final volume = (_ducked ? level / duckFactor : level).clamp(0.0, 1.0);
      if (volume == _volume) return;
      _volumeBeforeMute = null;
      _update(volume.toDouble());
    }
  }

  /// Apply the stored volume to [player], a new source. Emits nothing: the
  /// volume has not changed. Still lowered if a duck is under way.
  Future<void> applyTo(BetterPlayerController player) async {
    if (player.videoPlayerController == null) return;
    await _send(player, _levelFor(_volume));
  }

  Future<void> _applyToEngine() async {
    final player = _engine();
    if (player?.videoPlayerController == null) return;
    await _send(player!, _levelFor(_volume));
  }

  /// Hand [level] to [player], expecting its report of it back.
  Future<void> _send(BetterPlayerController player, double level) async {
    final pending = _PendingLevel(level);
    _pendingLevels.add(pending);
    try {
      await player.setVolume(level);
    } finally {
      // Reported by now if it was going to be; a failed call reports nothing,
      // and must not leave an expectation behind.
      _pendingLevels.remove(pending);
    }
  }

  /// Report device volume changes while [observe] is true.
  ///
  /// The native observer behind them runs only while some controller observes,
  /// so this is on only while this controller has a listener for them.
  void observeDeviceVolume(bool observe) {
    if (observe) {
      _deviceSubscription ??= _deviceVolumeChanges().listen(
        _onDeviceVolume,
        onError: (Object _) {},
      );
    } else {
      final subscription = _deviceSubscription;
      _deviceSubscription = null;
      if (subscription != null) unawaited(subscription.cancel());
    }
  }

  /// Stop observing the device volume. The stored volume is kept, for a
  /// controller initialized again.
  void dispose() => observeDeviceVolume(false);

  void _update(double volume) {
    _volume = volume;
    _eventManager.emit(
      FastPixVolumeDidChangeEvent(
        timestamp: DateTime.now(),
        volume: volume,
        isMuted: isMuted,
        isSystemChange: false,
      ),
    );
  }

  void _onDeviceVolume(double deviceVolume) {
    _eventManager.emit(
      FastPixVolumeDidChangeEvent(
        timestamp: DateTime.now(),
        volume: deviceVolume,
        isMuted: deviceVolume == 0,
        isSystemChange: true,
      ),
    );
  }
}

/// One level handed to the engine, matched by identity so two calls with the
/// same level are tracked apart.
class _PendingLevel {
  _PendingLevel(this.level);

  final double level;
}
