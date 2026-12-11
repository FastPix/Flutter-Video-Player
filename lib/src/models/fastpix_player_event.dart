import 'package:flutter/foundation.dart';

import 'fastpix_player_drm_error.dart';

/// Base class for all FastPix player events
abstract class FastPixPlayerEvent {
  /// Event type identifier
  final String type;

  /// Timestamp when the event occurred
  final DateTime timestamp;

  /// Additional event data.
  ///
  /// Carries the item this event describes once it has been emitted: every
  /// event the player emits gains a `playbackId`, and, while a playlist is
  /// set, the `playlistIndex` of the item — see [attachAttribution]. Without
  /// it a playlist's event log cannot say which video a `pause` or an `error`
  /// belongs to.
  Map<String, dynamic>? data;

  FastPixPlayerEvent({
    required this.type,
    required this.timestamp,
    this.data,
  });

  /// Merge item attribution into [data], as the event is emitted.
  ///
  /// Called once, from the single emission point, rather than at each of the
  /// several dozen construction sites: one place to get right, one to test.
  /// Existing keys win, so an event that already said something about itself
  /// is never overwritten.
  void attachAttribution(Map<String, dynamic> attribution) {
    if (attribution.isEmpty) return;
    data = <String, dynamic>{...attribution, ...?data};
  }

  @override
  String toString() =>
      'FastPixPlayerEvent(type: $type, timestamp: $timestamp, data: $data)';
}

/// Play event - fired when video starts playing
class FastPixPlayerPlayEvent extends FastPixPlayerEvent {
  FastPixPlayerPlayEvent({required super.timestamp, super.data})
    : super(type: 'play');
}

/// Pause event - fired when video is paused
class FastPixPlayerPauseEvent extends FastPixPlayerEvent {
  FastPixPlayerPauseEvent({required super.timestamp, super.data})
    : super(type: 'pause');
}

/// Playing event - fired during video playback
class FastPixPlayerPlayingEvent extends FastPixPlayerEvent {
  FastPixPlayerPlayingEvent({required super.timestamp, super.data})
    : super(type: 'playing');
}

/// Buffering event - fired when video is buffering
class FastPixPlayerBufferingEvent extends FastPixPlayerEvent {
  FastPixPlayerBufferingEvent({required super.timestamp, super.data})
    : super(type: 'buffering');
}

/// Buffered event - fired when buffering is complete
class FastPixPlayerBufferedEvent extends FastPixPlayerEvent {
  FastPixPlayerBufferedEvent({required super.timestamp, super.data})
    : super(type: 'buffered');
}

/// Seeking event - fired when seeking starts
class FastPixPlayerSeekingEvent extends FastPixPlayerEvent {
  FastPixPlayerSeekingEvent({required super.timestamp, super.data})
    : super(type: 'seeking');
}

/// Seeked event - fired when seeking is complete
class FastPixPlayerSeekedEvent extends FastPixPlayerEvent {
  FastPixPlayerSeekedEvent({required super.timestamp, super.data})
    : super(type: 'seeked');
}

/// Finished event - fired when video playback is complete
class FastPixPlayerFinishedEvent extends FastPixPlayerEvent {
  FastPixPlayerFinishedEvent({required super.timestamp, super.data})
    : super(type: 'finished');
}

/// Error event - fired when an error occurs
class FastPixPlayerErrorEvent extends FastPixPlayerEvent {
  /// Error message
  final String message;

  /// Error code
  final String? code;

  FastPixPlayerErrorEvent({
    required super.timestamp,
    required this.message,
    this.code,
    super.data,
  }) : super(type: 'error');
}

/// DRM error event - fired when playback of DRM protected media fails.
///
/// Dispatched to `error` listeners like any other error, with the DRM specific
/// cause attached so callers can react (refresh the DRM token, fall back to an
/// unprotected stream, show a device-not-supported message).
class FastPixPlayerDrmErrorEvent extends FastPixPlayerErrorEvent {
  /// Normalised DRM failure cause
  final FastPixDrmErrorCode drmErrorCode;

  /// Playback ID the failure relates to, when known
  final String? playbackId;

  /// Raw platform error, when the failure came from the player
  final String? underlyingError;

  FastPixPlayerDrmErrorEvent({
    required super.timestamp,
    required super.message,
    required FastPixDrmErrorCode drmErrorCode,
    this.playbackId,
    this.underlyingError,
    super.data,
  }) : drmErrorCode = drmErrorCode,
       super(code: drmErrorCode.code);

  /// Build an event from a [FastPixDrmException]
  factory FastPixPlayerDrmErrorEvent.fromException(
    FastPixDrmException exception, {
    required DateTime timestamp,
  }) {
    return FastPixPlayerDrmErrorEvent(
      timestamp: timestamp,
      message: exception.message,
      drmErrorCode: exception.errorCode,
      playbackId: exception.playbackId,
      underlyingError: exception.underlyingError,
      data: exception.toMap(),
    );
  }

  /// Whether retrying with a freshly issued DRM token is likely to help
  bool get isTokenRelated => drmErrorCode.isTokenRelated;

  /// Whether a plain retry may succeed
  bool get isRetryable => drmErrorCode.isRetryable;

  @override
  String toString() =>
      'FastPixPlayerDrmErrorEvent(code: $code, message: $message, '
      'playbackId: $playbackId)';
}

/// Quality changed event - fired when video quality changes
class FastPixPlayerQualityChangedEvent extends FastPixPlayerEvent {
  /// New quality attributes
  final Map<String, String> qualityAttributes;

  FastPixPlayerQualityChangedEvent({
    required super.timestamp,
    required this.qualityAttributes,
    super.data,
  }) : super(type: 'qualityChanged');
}

/// Duration changed event - fired when video duration is available
class FastPixPlayerDurationChangedEvent extends FastPixPlayerEvent {
  /// Video duration in milliseconds
  final int duration;

  FastPixPlayerDurationChangedEvent({
    required super.timestamp,
    required this.duration,
    super.data,
  }) : super(type: 'durationChanged');
}

/// Position changed event - fired when playback position changes
class FastPixPlayerPositionChangedEvent extends FastPixPlayerEvent {
  /// Current position in milliseconds
  final int position;

  /// Total duration in milliseconds
  final int duration;

  FastPixPlayerPositionChangedEvent({
    required super.timestamp,
    required this.position,
    required this.duration,
    super.data,
  }) : super(type: 'positionChanged');
}

/// Volume changed event - fired when volume changes
class FastPixPlayerVolumeChangedEvent extends FastPixPlayerEvent {
  /// New volume level (0.0 to 1.0)
  final double volume;

  FastPixPlayerVolumeChangedEvent({
    required super.timestamp,
    required this.volume,
    super.data,
  }) : super(type: 'volumeChanged');
}

/// Fired when the volume or mute state changes.
///
/// [isSystemChange] tells the two sources apart:
/// * `false` — `toggleMute()` or `setVolume()`; [volume] is the player volume.
/// * `true` — the hardware buttons, Control Center or the system volume
///   slider; [volume] is the device media volume. The player volume and mute
///   state are not changed by it.
class FastPixVolumeDidChangeEvent extends FastPixPlayerEvent {
  /// Volume, 0.0 to 1.0.
  final double volume;

  /// Whether the player is muted, or, for a system change, whether the device
  /// volume is 0.
  final bool isMuted;

  /// Whether the change came from the device rather than from the app.
  final bool isSystemChange;

  FastPixVolumeDidChangeEvent({
    required super.timestamp,
    required this.volume,
    required this.isMuted,
    required this.isSystemChange,
    super.data,
  }) : super(type: 'fastPixVolumeDidChange');
}

/// Fullscreen changed event - fired when fullscreen state changes
class FastPixPlayerFullscreenChangedEvent extends FastPixPlayerEvent {
  /// Whether fullscreen is enabled
  final bool isFullscreen;

  FastPixPlayerFullscreenChangedEvent({
    required super.timestamp,
    required this.isFullscreen,
    super.data,
  }) : super(type: 'fullscreenChanged');
}

/// Ready event - fired when player is ready to play
class FastPixPlayerReadyEvent extends FastPixPlayerEvent {
  FastPixPlayerReadyEvent({required super.timestamp, super.data})
    : super(type: 'ready');
}

/// State changed event - fired when player state changes
class FastPixPlayerStateChangedEvent extends FastPixPlayerEvent {
  /// Previous state
  final String previousState;

  /// New state
  final String newState;

  FastPixPlayerStateChangedEvent({
    required super.timestamp,
    required this.previousState,
    required this.newState,
    super.data,
  }) : super(type: 'stateChanged');
}

/// Event listener interface
typedef FastPixPlayerEventListener = void Function(FastPixPlayerEvent event);

/// Event listener manager
class FastPixPlayerEventManager {
  final Map<String, List<FastPixPlayerEventListener>> _listeners = {};
  final List<FastPixPlayerEventListener> _globalListeners = [];

  /// Add a listener for a specific event type
  void addEventListener(String eventType, FastPixPlayerEventListener listener) {
    _listeners.putIfAbsent(eventType, () => []).add(listener);
  }

  /// Add a listener for all events
  void addGlobalListener(FastPixPlayerEventListener listener) {
    _globalListeners.add(listener);
  }

  /// Remove a listener for a specific event type
  void removeEventListener(
    String eventType,
    FastPixPlayerEventListener listener,
  ) {
    _listeners[eventType]?.remove(listener);
  }

  /// Remove a global listener
  void removeGlobalListener(FastPixPlayerEventListener listener) {
    _globalListeners.remove(listener);
  }

  /// Remove all listeners for a specific event type
  void removeAllEventListeners(String eventType) {
    _listeners.remove(eventType);
  }

  /// Remove all listeners
  void removeAllListeners() {
    _listeners.clear();
    _globalListeners.clear();
  }

  /// Supplies the item attribution attached to every emitted event.
  ///
  /// Set by [FastPixPlayerController] so that events raised by the managers —
  /// which hold no playlist of their own — are attributed exactly like the
  /// ones the controller raises itself.
  Map<String, dynamic>? Function()? attributionProvider;

  /// Emit an event to all registered listeners
  void emit(FastPixPlayerEvent event) {
    final attribution = attributionProvider?.call();
    if (attribution != null) event.attachAttribution(attribution);

    // Emit to specific event listeners
    final eventListeners = _listeners[event.type];
    if (eventListeners != null) {
      for (final listener in eventListeners) {
        try {
          listener(event);
        } catch (e, stackTrace) {
          debugPrint(
            'Error in event listener for ${event.type}: $e\n$stackTrace',
          );
        }
      }
    }

    // Emit to global listeners
    for (final listener in _globalListeners) {
      try {
        listener(event);
      } catch (e, stackTrace) {
        debugPrint('Error in global event listener: $e\n$stackTrace');
      }
    }
  }

  /// Get the number of listeners for a specific event type
  int getListenerCount(String eventType) {
    return _listeners[eventType]?.length ?? 0;
  }

  /// Get the total number of global listeners
  int getGlobalListenerCount() {
    return _globalListeners.length;
  }

  /// Check if there are any listeners for a specific event type
  bool hasListeners(String eventType) {
    return _listeners.containsKey(eventType) &&
        _listeners[eventType]!.isNotEmpty;
  }

  /// Check if there are any global listeners
  bool hasGlobalListeners() {
    return _globalListeners.isNotEmpty;
  }
}
