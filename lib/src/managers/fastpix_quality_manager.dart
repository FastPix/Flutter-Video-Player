import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/foundation.dart';

import '../enums/fastpix_video_codec.dart';
import '../models/fastpix_custom_ui_event.dart';
import '../models/fastpix_player_event.dart';
import '../models/fastpix_quality_level.dart';
import '../utils/fastpix_codec_names.dart';
import 'fastpix_engine_accessor.dart';

/// Owns video-quality listing and switching for the custom-UI API.
///
/// A selection is a **ceiling, not an exact pin**, on both platforms: the
/// engine caps the adaptive ladder and the player keeps adapting below it.
/// Android's cap is a hard ExoPlayer track-selector constraint (so it lands on
/// the selected rendition whenever bandwidth permits); iOS's is an AVFoundation
/// preference, which is looser. Not a failure
/// ([FastPixCustomUIErrorCode.qualitySelectionUnsupported] names it), so this
/// reports the *requested* level and lets the engine's automatic-switch events
/// describe what is actually shown.
///
/// On iOS a picked quality's cap is set again every [reapplyInterval] while it
/// is picked, as the native FastPix iOS player does (`reapplyQualityIfNeeded`
/// on a 2 s timer), so nothing that resets the engine item's preferences
/// leaves the pick undone. Only the cap is set again — not `setTrack`, whose
/// `changedTrack` event would report a quality change and an analytics
/// `variantChanged` every time.
class FastPixQualityManager {
  final FastPixEngineAccessor _engine;
  final FastPixPlayerEventManager _eventManager;

  /// Whether a pick is set again periodically. iOS only by default.
  final bool Function() _reappliesPick;

  /// Starts the periodic re-apply; a seam for tests.
  final Timer Function(Duration, void Function(Timer)) _periodic;

  /// Sets [track]'s cap on the engine without reporting a change; a seam for
  /// tests.
  final Future<void> Function(BetterPlayerAsmsTrack track) _applyCap;

  FastPixQualityManager(
    this._engine,
    this._eventManager, {
    bool Function()? reappliesPick,
    Timer Function(Duration, void Function(Timer))? periodic,
    Future<void> Function(BetterPlayerAsmsTrack track)? applyCap,
  }) : _reappliesPick =
           reappliesPick ??
           (() => defaultTargetPlatform == TargetPlatform.iOS),
       _periodic = periodic ?? Timer.periodic,
       _applyCap = applyCap ?? _engineCap(_engine);

  /// How often a picked quality is set again, as on the native iOS player.
  static const Duration reapplyInterval = Duration(seconds: 2);

  static Future<void> Function(BetterPlayerAsmsTrack) _engineCap(
    FastPixEngineAccessor engine,
  ) =>
      (track) async {
        final video = engine()?.videoPlayerController;
        if (video == null || !video.value.initialized) return;
        await video.setTrackParameters(
          track.width,
          track.height,
          track.bitrate,
        );
      };

  Timer? _reapplyTimer;

  bool _isAuto = true;
  FastPixQualityLevel? _current;
  FastPixVideoCodec? _codec;

  /// Whether quality selection is currently automatic.
  bool get isAuto => _isAuto;

  /// The active quality, or null before any track is known. [FastPixQualityLevel.automatic]
  /// while automatic.
  FastPixQualityLevel? get current =>
      _isAuto ? FastPixQualityLevel.automatic : _current;

  /// Renditions the engine has parsed, newest list each call. Always leads with
  /// [FastPixQualityLevel.automatic] so a menu can offer "Auto" as the first
  /// entry. Empty (not even Auto) until the engine has parsed the manifest, so
  /// a menu can tell "no tracks yet" from "single rendition".
  List<FastPixQualityLevel> getLevels() {
    final raw = _rawTracks();
    if (raw.isEmpty) return const <FastPixQualityLevel>[];

    final levels = <FastPixQualityLevel>[FastPixQualityLevel.automatic];
    for (final track in raw) {
      final level = FastPixQualityLevel.fromAsmsTrack(track);
      // Skip the engine's own "default/auto" sentinel track — Auto is already
      // the leading entry, and adding it again would double the row.
      if (level.isAuto) continue;
      if (!levels.contains(level)) levels.add(level);
    }
    return List<FastPixQualityLevel>.unmodifiable(levels);
  }

  /// List only [codec]'s renditions, for every source that has any; null lists
  /// them all.
  ///
  /// A chosen level of another codec is replaced by this codec's level of the
  /// same size, or by automatic when it has none.
  Future<void> setCodec(FastPixVideoCodec? codec) async {
    if (codec == _codec) return;
    _codec = codec;
    final current = _current;
    if (_isAuto || current == null) return;
    final levels = getLevels();
    if (levels.isEmpty || levels.contains(current)) return;
    await setLevel(
      levels.firstWhere(
        (level) =>
            level.width == current.width && level.height == current.height,
        orElse: () => FastPixQualityLevel.automatic,
      ),
    );
  }

  /// Switch to [level]. Selecting [FastPixQualityLevel.automatic] is equivalent
  /// to [setAuto].
  Future<void> setLevel(FastPixQualityLevel level) async {
    if (level.isAuto) {
      await setAuto();
      return;
    }

    final controller = _engine();
    if (controller == null) return;

    // Find the engine track that maps to this level.
    BetterPlayerAsmsTrack? match;
    for (final track in _rawTracks()) {
      if (FastPixQualityLevel.fromAsmsTrack(track) == level) {
        match = track;
        break;
      }
    }
    if (match == null) return; // Track no longer present; caller may report.

    controller.setTrack(match);
    _isAuto = false;
    _current = level;
    _emitChanged(level, isAutomatic: false);
    startReapplying(match);
  }

  /// Set [track]'s cap again every [reapplyInterval] until the pick changes,
  /// Auto is chosen, the source changes or the manager is disposed.
  @visibleForTesting
  void startReapplying(BetterPlayerAsmsTrack track) {
    _stopReapplying();
    if (!_reappliesPick()) return;
    _reapplyTimer = _periodic(reapplyInterval, (_) {
      // A failed call changes nothing: the next tick tries again.
      unawaited(_applyCap(track).catchError((Object _) {}));
    });
  }

  void _stopReapplying() {
    _reapplyTimer?.cancel();
    _reapplyTimer = null;
  }

  /// Stop setting the pick again, for the controller's disposal.
  void dispose() => _stopReapplying();

  /// Reset quality selection to automatic.
  Future<void> setAuto() async {
    _stopReapplying();
    final controller = _engine();
    if (controller != null) {
      controller.setTrack(BetterPlayerAsmsTrack.defaultTrack());
    }
    _isAuto = true;
    _current = FastPixQualityLevel.automatic;
    _emitChanged(FastPixQualityLevel.automatic, isAutomatic: true);
  }

  /// Report an automatic (player-driven) quality change, so a UI can show the
  /// rendition the player switched to on its own while still in Auto mode. Does
  /// not change [isAuto].
  void reportAutomaticChange(FastPixQualityLevel? level) {
    if (!_isAuto) return;
    _emitChanged(level, isAutomatic: true);
  }

  /// Whether the engine has parsed any renditions yet.
  bool get hasTracks => _rawTracks().isNotEmpty;

  void resetForNewSource() {
    _stopReapplying();
    _isAuto = true;
    _current = null;
  }

  /// The engine's renditions, only [_codec]'s when the source has any.
  List<BetterPlayerAsmsTrack> _rawTracks() {
    final tracks =
        _engine()?.betterPlayerAsmsTracks ?? const <BetterPlayerAsmsTrack>[];
    final codec = _codec;
    if (codec == null) return tracks;
    final matching = [
      for (final track in tracks)
        if (codec.isIn(track.codecs)) track,
    ];
    return matching.isEmpty ? tracks : matching;
  }

  void _emitChanged(FastPixQualityLevel? level, {required bool isAutomatic}) {
    _eventManager.emit(
      FastPixQualityLevelChangedEvent(
        timestamp: DateTime.now(),
        level: level,
        isAutomatic: isAutomatic,
      ),
    );
  }
}
