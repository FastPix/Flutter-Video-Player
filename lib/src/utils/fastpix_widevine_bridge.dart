import 'dart:async';
import 'dart:io';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/fastpix_player_data_source.dart';
import '../models/fastpix_player_drm_configuration.dart';

/// What the Android device can do with Widevine, as the native side measured it.
///
/// See `android/.../FastPixWidevineSupport.kt`, which produces it.
@immutable
class FastPixWidevineCapabilities {
  const FastPixWidevineCapabilities({
    required this.level,
    required this.secureDecoders,
    required this.patchSupported,
  });

  /// The answer whenever the native side cannot be asked: an older plugin
  /// build, a platform error, a malformed reply. Never L1, so the patches
  /// stay off and playback is the engine's own.
  static const FastPixWidevineCapabilities unavailable =
      FastPixWidevineCapabilities(
        level: 'unknown',
        secureDecoders: 0,
        patchSupported: false,
      );

  /// Read defensively: a platform payload, where a missing or mistyped field
  /// must answer "not L1" rather than throw.
  factory FastPixWidevineCapabilities.fromMap(Object? map) {
    if (map is! Map) return unavailable;
    final level = map['level'];
    final decoders = map['secureDecoders'];
    return FastPixWidevineCapabilities(
      level: level is String && level.isNotEmpty ? level : 'unknown',
      secureDecoders: decoders is num ? decoders.toInt() : 0,
      patchSupported: map['patchSupported'] == true,
    );
  }

  /// `L1`, `L2`, `L3`, `none` (no Widevine) or `unknown`.
  final String level;

  /// How many secure video decoders can run at once, as the device reports it.
  final int secureDecoders;

  /// Whether the L1 patches can run on this device: Android 6.0 or later, and
  /// every engine field they reach is present.
  final bool patchSupported;

  /// Whether Widevine on this device plays through the L1 patches.
  bool get l1Active => level == 'L1' && patchSupported;

  /// Whether a parked Widevine player must hold back its decoder until it is
  /// adopted: always, at L1.
  ///
  /// L1 playback decodes on a secure decoder from a small pool of secure
  /// memory. On a moto g71 that reports three secure decoders, a warm player
  /// configuring its decoder alongside the visible one failed the visible one
  /// with `DECODER_INIT_FAILED` (QC2 err -12, out of secure memory), and the
  /// reverse also happened. [secureDecoders] is therefore not a safe guard.
  /// Such a player is gated instead: it fetches its licence and buffers, but
  /// creates no decoder until adoption. See [FastPixWidevineBridge.gatesWarm].
  bool get gatesWarmDrmPlayers => l1Active;

  @override
  bool operator ==(Object other) =>
      other is FastPixWidevineCapabilities &&
      other.level == level &&
      other.secureDecoders == secureDecoders &&
      other.patchSupported == patchSupported;

  @override
  int get hashCode => Object.hash(level, secureDecoders, patchSupported);

  @override
  String toString() =>
      'FastPixWidevineCapabilities(level: $level, '
      'secureDecoders: $secureDecoders, patchSupported: $patchSupported)';
}

/// A gated Widevine warm player's progress, as the native side reports it.
///
/// See `android/.../FastPixDrmGates.kt`, which produces it.
@immutable
class FastPixWidevineGateStatus {
  const FastPixWidevineGateStatus({
    required this.gated,
    this.open = false,
    this.keysLoaded = false,
    this.bufferedMs = 0,
    this.loading = false,
    this.error,
  });

  /// The answer whenever the native side cannot be asked, or the player is not
  /// a gated warm.
  static const FastPixWidevineGateStatus notGated = FastPixWidevineGateStatus(
    gated: false,
  );

  /// Read defensively: a missing or mistyped field answers "not gated".
  factory FastPixWidevineGateStatus.fromMap(Object? map) {
    if (map is! Map || map['gated'] != true) return notGated;
    final buffered = map['bufferedMs'];
    final error = map['error'];
    return FastPixWidevineGateStatus(
      gated: true,
      open: map['open'] == true,
      keysLoaded: map['keysLoaded'] == true,
      bufferedMs: buffered is num ? buffered.toInt() : 0,
      loading: map['loading'] == true,
      error: error is String && error.isNotEmpty ? error : null,
    );
  }

  /// Whether the player's decoder is held back until adoption.
  final bool gated;

  /// Whether the gate has opened: the decoder may start.
  final bool open;

  /// Whether the licence has been acquired.
  final bool keysLoaded;

  /// Media buffered ahead of the play position.
  final int bufferedMs;

  /// Whether the player is still downloading media.
  final bool loading;

  /// The licence or playback failure, if any.
  final String? error;

  /// Whether adoption would now skip the licence and start from buffered
  /// media: the licence is in, and [target] is buffered or nothing more is
  /// being loaded.
  bool isReady(Duration target) =>
      gated &&
      error == null &&
      keysLoaded &&
      (bufferedMs >= target.inMilliseconds || !loading);

  @override
  String toString() =>
      'FastPixWidevineGateStatus(gated: $gated, open: $open, '
      'keysLoaded: $keysLoaded, bufferedMs: $bufferedMs, loading: $loading, '
      'error: $error)';
}

/// The Dart side of Widevine L1 playback on Android.
///
/// ## Why this exists
///
/// `better_player_plus` 1.2.1 forces every Widevine session to L3 and draws
/// video on a Flutter texture, which cannot show L1 output. This package lifts
/// both at runtime on devices that support L1, the way
/// `FastPixFairPlayBridge` makes FairPlay work on iOS. This class decides,
/// per source, whether that applies.
///
/// ## Best effort, always
///
/// Every failure — an older plugin build, a platform error, a device that is
/// not L1 — answers "not L1", and playback is exactly the engine's own:
/// Widevine at L3 on a texture, as in 1.2.0. Nothing here can prevent or delay
/// playback beyond the one capability query, and nothing here runs on iOS or
/// for a source without Widevine.
class FastPixWidevineBridge {
  const FastPixWidevineBridge._();

  static const MethodChannel _channel = MethodChannel(
    'fastpix_video_player/precache',
  );

  static Future<FastPixWidevineCapabilities>? _pending;
  static FastPixWidevineCapabilities? _capabilities;
  static bool _patchInstalled = false;

  /// The device's capabilities once measured, or null before the first
  /// Widevine source. Synchronous, for widgets deciding how to draw.
  static FastPixWidevineCapabilities? get capabilitiesOrNull => _capabilities;

  /// Whether Widevine on this device plays through the L1 patches: the device
  /// supports them *and* the native session patch reported itself installed
  /// for the latest Widevine source. False until the first Widevine source has
  /// been configured.
  ///
  /// Both halves matter. The SurfaceView that shows L1 video is drawn only
  /// when this is true, so it must not be true while the session is still
  /// the engine's forced L3 — and must be true whenever the session is L1.
  static bool get l1Active =>
      (_capabilities?.l1Active ?? false) && _patchInstalled;

  /// Lifts the Android-only check so a test can exercise the rest; the host
  /// platform under `flutter test` is never Android.
  @visibleForTesting
  static bool debugApplyOnEveryPlatform = false;

  /// Whether [source] is a Widevine source on Android.
  static bool applies(FastPixPlayerDataSource source) =>
      (Platform.isAndroid || debugApplyOnEveryPlatform) &&
      source.drmEnabled &&
      source.drmConfiguration!.resolvedDrmType == FastPixDrmType.widevine;

  /// The device's capabilities, measured natively on first call and cached
  /// for the life of the process. Never throws.
  static Future<FastPixWidevineCapabilities> capabilities() =>
      _pending ??= _measure();

  static Future<FastPixWidevineCapabilities> _measure() async {
    FastPixWidevineCapabilities result;
    try {
      result = FastPixWidevineCapabilities.fromMap(
        await _channel.invokeMethod<Object?>('widevineCapabilities'),
      );
    } on MissingPluginException {
      // An app on an older build of this package's native side.
      result = FastPixWidevineCapabilities.unavailable;
    } on PlatformException {
      result = FastPixWidevineCapabilities.unavailable;
    }
    _capabilities = result;
    if (kDebugMode) {
      debugPrint(
        'FastPixWidevine $result → '
        '${result.l1Active ? 'L1 patches on' : 'engine default (L3)'}',
      );
    }
    return result;
  }

  /// Prepare playback of [source], before the engine is given it.
  ///
  /// Returns whether [source] will play through the L1 patches — false for
  /// every source that is not Widevine, on every platform but Android, and on
  /// every device that is not L1. Never throws.
  static Future<bool> configure(FastPixPlayerDataSource source) async {
    if (!applies(source)) return false;
    final capabilities = await FastPixWidevineBridge.capabilities();
    if (!capabilities.l1Active) return false;
    // Before every Widevine source, not once: installing is idempotent, and
    // it takes the engine's channel back if the engine re-registered it.
    _patchInstalled = await _ensurePatch();
    if (!_patchInstalled && kDebugMode) {
      debugPrint(
        'FastPixWidevine session patch NOT installed — '
        '${source.playbackId} plays at the engine\'s forced L3',
      );
    }
    return _patchInstalled;
  }

  static Future<bool> _ensurePatch() async {
    try {
      return await _channel.invokeMethod<bool>('ensureWidevinePatch') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  // MARK: - Gated warm players

  /// Ends the URL of a warm player whose decoder waits for adoption. Matched
  /// and stripped natively before the engine sees it
  /// (`FastPixWidevineArgs.GATED_WARM_MARKER`).
  static const String gatedWarmMarker = '#fastpix-gated-warm';

  /// Whether a warm player for [source] must be gated: a Widevine source on a
  /// device whose L1 session patch is installed. Read after [configure].
  static bool gatesWarm(FastPixPlayerDataSource source) =>
      applies(source) && l1Active;

  /// The textureId of each gated warm player whose gate is still closed.
  static final Expando<int> _gated = Expando<int>('fastpix gated warm');

  /// Records [controller] as a gated warm player known natively as
  /// [textureId].
  static void markGated(BetterPlayerController controller, int textureId) =>
      _gated[controller] = textureId;

  /// Whether [controller] is a gated warm player not yet opened.
  static bool isGated(BetterPlayerController controller) =>
      _gated[controller] != null;

  /// [textureId]'s gate status. Never throws.
  static Future<FastPixWidevineGateStatus> gateStatus(int textureId) async {
    try {
      return FastPixWidevineGateStatus.fromMap(
        await _channel.invokeMethod<Object?>('widevineGateStatus', {
          'textureId': textureId,
        }),
      );
    } on MissingPluginException {
      return FastPixWidevineGateStatus.notGated;
    } on PlatformException {
      return FastPixWidevineGateStatus.notGated;
    }
  }

  /// Lets an adopted gated warm player start its decoder. The native side
  /// opens the gate once the player's SurfaceView has bound, so the secure
  /// decoder is configured on the view that shows it. A no-op for any other
  /// player. Never throws.
  static Future<void> openGate(BetterPlayerController controller) async {
    final textureId = _gated[controller];
    if (textureId == null) return;
    _gated[controller] = null;
    try {
      await _channel.invokeMethod<bool>('openWidevineGate', {
        'textureId': textureId,
      });
    } on MissingPluginException {
      // No native side, so nothing was gated.
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('FastPixWidevine openWidevineGate: $error');
    }
  }

  /// Forget the measured capabilities and the patch state. Tests only.
  @visibleForTesting
  static void debugReset() {
    _pending = null;
    _capabilities = null;
    _patchInstalled = false;
  }
}
