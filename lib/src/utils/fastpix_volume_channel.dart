import 'dart:async';

import 'package:flutter/services.dart';

/// Device media volume changes from the hardware buttons, Control Center and
/// the system volume slider, reported by the native plugin.
///
/// Android observes `STREAM_MUSIC` through a `ContentObserver`
/// (`FastPixVolumeObserver.kt`); iOS observes `AVAudioSession.outputVolume`
/// (`FastPixVolumeObserver.swift`). Each sends the device volume, 0.0 to 1.0,
/// only when it changed.
///
/// One stream for every controller. The native observer runs only while at
/// least one controller is subscribed: it is started on the first subscription
/// and stopped when the last one is cancelled.
///
/// Speaks the event channel protocol (`listen` / `cancel`, then events on the
/// channel name) itself rather than through [EventChannel], whose failure to
/// start is reported to [FlutterError]. A missing or failing observer must
/// never surface: hardware changes are simply not reported, and playback is
/// never affected.
class FastPixVolumeChannel {
  FastPixVolumeChannel._();

  static const String _name = 'fastpix_video_player/volume_events';
  static const MethodCodec _codec = StandardMethodCodec();
  static const MethodChannel _control = MethodChannel(_name);

  /// A held volume button repeats quickly; at most one change per this window
  /// is delivered, and the last one is never dropped.
  static const Duration _throttle = Duration(milliseconds: 100);

  static StreamController<double>? _output;
  static Timer? _window;
  static double? _pending;

  /// Device volume changes, 0.0 to 1.0.
  static Stream<double> get deviceVolumeChanges =>
      (_output ??= StreamController<double>.broadcast(
        onListen: _start,
        onCancel: _stop,
      )).stream;

  static BinaryMessenger get _messenger =>
      ServicesBinding.instance.defaultBinaryMessenger;

  static Future<void> _start() async {
    _messenger.setMessageHandler(_name, (ByteData? message) async {
      if (message == null) return null;
      try {
        final value = _codec.decodeEnvelope(message);
        if (value is num) _deliver(value.toDouble().clamp(0.0, 1.0));
      } catch (_) {
        // An error event from native: nothing to report.
      }
      return null;
    });
    try {
      await _control.invokeMethod<void>('listen');
    } catch (_) {
      // No observer on this platform or build.
      _messenger.setMessageHandler(_name, null);
    }
  }

  static Future<void> _stop() async {
    _window?.cancel();
    _window = null;
    _pending = null;
    _messenger.setMessageHandler(_name, null);
    try {
      await _control.invokeMethod<void>('cancel');
    } catch (_) {}
  }

  static void _deliver(double value) {
    _pending = value;
    if (_window == null) _flush();
  }

  static void _flush() {
    final value = _pending;
    if (value == null) {
      _window = null;
      return;
    }
    _pending = null;
    _output?.add(value);
    _window = Timer(_throttle, _flush);
  }
}
