import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:fastpix_flutter_core_data/fastpix_flutter_core_data.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_windowmanager_plus/flutter_windowmanager_plus.dart';
import 'fastpix_prerender_manager.dart';
import 'managers/fastpix_lifecycle_manager.dart';
import 'managers/fastpix_manifest_subtitle_list_check.dart';
import 'managers/fastpix_manifest_subtitle_recovery.dart';
import 'managers/fastpix_manifest_subtitle_prefetcher.dart';
import 'managers/fastpix_now_playing_manager.dart';
import 'widgets/fastpix_player_slots.dart';
import 'managers/fastpix_spritesheet_manager.dart';
import 'managers/fastpix_volume_manager.dart';
import 'models/valid_events.dart';
import 'utils/fastpix_codec_bridge.dart';
import 'utils/fastpix_codec_error.dart';
import 'utils/fastpix_codec_names.dart';
import 'utils/fastpix_manifest_codec_filter.dart';
import 'utils/fastpix_fairplay_bridge.dart';
import 'utils/fastpix_widevine_bridge.dart';
import 'utils/fastpix_aspect_ratio.dart';
import 'utils/fastpix_preferred_track.dart';
import 'utils/fastpix_subtitles_layout.dart';
import 'utils/fastpix_sdk_version.dart';
import 'utils/fastpix_buffering_guard.dart';
import 'utils/fastpix_loop_seek_guard.dart';
import 'utils/fastpix_metrics_observer.dart';
import 'utils/fastpix_prerender_channel.dart';

// Custom-UI mechanism (additive). The managers, models, events, enum and cast
// controller these members use all reach this file through the package barrel
// (`package:fastpix_video_player/fastpix_video_player.dart`) already imported
// above, which now re-exports them. Nothing existing above is changed.

/// Controller for FastPix Player
class FastPixPlayerController {
  FastPixPlayerController() {
    // Every event this player emits says which item it describes, including
    // the ones the managers raise. One place to get right.
    _eventManager.attributionProvider = _eventAttribution;
    // A prerender never outlives the policy it was made under: PiP or a Cast
    // session starting releases it.
    // Cast reports on its own controller's bus; see [attachCastController].
    _eventManager.addEventListener(
      FastPixPlayerEventTypes.pipChanged,
      _reevaluatePrerenderPolicy,
    );
    // A PiP request that ends with no window opening announces no
    // [FastPixPipChangedEvent], yet it declined any prerender asked meanwhile.
    _pipManager.pendingChanges.addListener(() {
      if (!_pipManager.isPipActiveOrPending) {
        scheduleMicrotask(() {
          if (!_disposed) _retryAutoPrerender();
        });
      }
    });
    // Registered rather than exposed: the preview widget draws from the
    // manager's decoded image, which must never become public API.
    fastPixSpritesheetManagers[this] = _spritesheetManager;
    // And the hidden slot both of the SDK's surfaces build a prerender in.
    fastPixPrerenderEngines[this] = _prerenderEngine;
  }

  /// Fallback message used when the platform player reports a failure without
  /// an exception string.
  static const String _unknownErrorMessage = 'Unknown error';

  BetterPlayerController? _betterPlayerController;
  FastPixPlayerDataSource? _dataSource;
  FastPixPlayerConfiguration? _configuration;
  FastPixPlayerState _currentState = FastPixPlayerState.initialized;

  /// The configuration this controller was initialized with, or null before
  /// [initialize].
  ///
  /// Read-only: reconfiguring goes through [initialize], not through mutating
  /// what is returned here. Exposed so the widget layer can read presentation
  /// flags such as
  /// [FastPixPlayerControlsConfiguration.showPlaylistControls] without a
  /// second copy of the configuration being threaded through it.
  FastPixPlayerConfiguration? get configuration =>
      _withSpritesheetOverride(_configuration);

  /// Event manager for handling player events
  final FastPixPlayerEventManager _eventManager = FastPixPlayerEventManager();

  /// Get the event manager for adding/removing listeners
  FastPixPlayerEventManager get eventManager => _eventManager;

  /// Add a listener for a specific event type
  void addEventListener(String eventType, FastPixPlayerEventListener listener) {
    _eventManager.addEventListener(eventType, listener);
    _syncListenerWatchers();
  }

  /// Add a listener for all events
  void addGlobalListener(FastPixPlayerEventListener listener) {
    _eventManager.addGlobalListener(listener);
    _syncListenerWatchers();
  }

  /// Remove a listener for a specific event type
  void removeEventListener(
    String eventType,
    FastPixPlayerEventListener listener,
  ) {
    _eventManager.removeEventListener(eventType, listener);
    _syncListenerWatchers();
  }

  /// Remove a global listener
  void removeGlobalListener(FastPixPlayerEventListener listener) {
    _eventManager.removeGlobalListener(listener);
    _syncListenerWatchers();
  }

  /// Remove all listeners for a specific event type
  void removeAllEventListeners(String eventType) {
    _eventManager.removeAllEventListeners(eventType);
    _syncListenerWatchers();
  }

  /// Remove all listeners
  void removeAllListeners() {
    _eventManager.removeAllListeners();
    _syncListenerWatchers();
  }

  /// Run the watchers behind events that must be polled only while something
  /// listens for them, so a controller nobody listens to costs nothing.
  void _syncListenerWatchers() {
    _syncDeviceVolumeObserver();
    _syncSubtitleCueWatch();
  }

  bool _isListenedTo(String eventType) =>
      !_disposed &&
      (_eventManager.hasListeners(eventType) ||
          _eventManager.hasGlobalListeners());

  /// Observe the device volume only while something listens for its event.
  ///
  /// The native observer starts with the first listener of any controller and
  /// stops after the last.
  void _syncDeviceVolumeObserver() {
    _volumeManager.observeDeviceVolume(
      _isListenedTo(FastPixPlayerEventTypes.fastPixVolumeDidChange),
    );
  }

  // ---- Subtitle cue text (`subtitleCueChange`) ----

  /// How often the text on screen is checked, as on iOS. The engine draws its
  /// own captions from the same lines and position, so the two agree.
  static const Duration _subtitleCueInterval = Duration(milliseconds: 100);

  Timer? _subtitleCueTimer;

  /// The text last reported; empty when none is showing.
  String _lastSubtitleCue = '';

  /// Check the subtitle text only while something listens for its event.
  void _syncSubtitleCueWatch() {
    final wanted = _isListenedTo(FastPixPlayerEventTypes.subtitleCueChange);
    if (wanted == (_subtitleCueTimer != null)) return;
    if (wanted) {
      _subtitleCueTimer = Timer.periodic(
        _subtitleCueInterval,
        (_) => _checkSubtitleCue(),
      );
      _checkSubtitleCue();
    } else {
      _subtitleCueTimer?.cancel();
      _subtitleCueTimer = null;
      // A listener added later is told the text already showing.
      _lastSubtitleCue = '';
    }
  }

  /// Report the subtitle text at the current position when it has changed:
  /// a new cue, the gap after one, subtitles turned off, or a new source.
  void _checkSubtitleCue() {
    if (_disposed) return;
    final player = _betterPlayerController;
    final position = player?.videoPlayerController?.value.position;
    var text = '';
    // The engine empties its lines when subtitles are turned off, and loads
    // an in-manifest track's segments ahead of the position as it plays.
    if (player != null && position != null) {
      for (final line in player.subtitlesLines) {
        final start = line.start;
        final end = line.end;
        if (start != null && end != null && start <= position && end >= position) {
          text = (line.texts ?? const <String>[]).join('\n');
          break;
        }
      }
    }
    if (text == _lastSubtitleCue) return;
    _lastSubtitleCue = text;
    _eventManager.emit(
      FastPixSubtitleCueChangeEvent(
        timestamp: DateTime.now(),
        text: text,
        position: position ?? Duration.zero,
        languageCode: _subtitleManager.current?.language,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Custom-UI mechanism (additive)
  //
  // A headless, functionality-only API for apps that build their own player
  // interface. Playback control is separated from presentation: these members
  // never require the default skin, and the default skin is unaffected by them.
  // Each capability is delegated to an independent manager (Principle 3), and
  // every model returned is FastPix-owned so the engine never leaks (Principle
  // 4). All managers read the live engine through `() => _betterPlayerController`
  // so they always talk to whichever player this controller currently owns —
  // including one adopted from the preload manager.
  // -------------------------------------------------------------------------

  late final FastPixPlaybackRateManager _rateManager =
      FastPixPlaybackRateManager(
        () => _betterPlayerController,
        _eventManager,
        // A paused player publishes no state of its own, so a speed menu
        // reading playbackStateStream would show the old speed until resume.
        onChanged: () {
          if (!_disposed) _emitPlaybackState();
        },
      );
  late final FastPixVolumeManager _volumeManager = FastPixVolumeManager(
    () => _betterPlayerController,
    _eventManager,
  );

  /// Abandons the wait in [_applyStoredPlaybackSettings] for a source that
  /// has not loaded yet; null when nothing is waiting.
  void Function()? _cancelSettingsWait;
  late final FastPixScrubController _scrubController = FastPixScrubController(
    seekTo,
    _eventManager,
  );
  late final FastPixQualityManager _qualityManager = FastPixQualityManager(
    () => _betterPlayerController,
    _eventManager,
  );
  late final FastPixAudioTrackManager _audioManager = FastPixAudioTrackManager(
    () => _betterPlayerController,
    _eventManager,
  );
  late final FastPixSubtitleTrackManager _subtitleManager =
      FastPixSubtitleTrackManager(() => _betterPlayerController, _eventManager);
  // Fetches a segmented in-manifest subtitle again after a network drop.
  late final FastPixManifestSubtitleRecovery _manifestSubtitles =
      FastPixManifestSubtitleRecovery(() => _betterPlayerController);
  // Downloads the whole selected in-manifest subtitle while the video plays,
  // so captions keep showing after the network drops.
  late final FastPixManifestSubtitlePrefetcher _manifestSubtitlePrefetch =
      FastPixManifestSubtitlePrefetcher(() => _betterPlayerController);
  // Lists in-manifest subtitle tracks the engine failed to read.
  late final FastPixManifestSubtitleListCheck _manifestSubtitleList =
      FastPixManifestSubtitleListCheck(() => _betterPlayerController);
  // Takes only the event bus now. It used to take the engine accessor and the
  // surface key as well, because it drove the engine's PiP and needed a
  // laid-out widget to anchor an iOS window. PiP is owned natively now, so the
  // native side finds its own layer and there is nothing here to hand it.
  late final FastPixPipManager _pipManager = FastPixPipManager(
    _eventManager,
    hasPreparedSource: () => _betterPlayerController != null,
    onWindowTransport: _handleWindowTransport,
    // A window dismissed while the app stays in the background is a way of
    // leaving the app, so it gets the same pause rule.
    onWindowDismissed: () => _lifecycleManager.onPipDismissed(),
    // Native asked for a window on leaving and none opened: the pause rule it
    // held off is owed.
    onAutoPipRefused: () => _lifecycleManager.onAutoPipRefused(),
    // iOS: a locked screen hides the window, so its video gets the rule any
    // off-screen video gets, as Android's stop in the window does.
    onWindowScreenLock: (locked) =>
        _lifecycleManager.onPipWindowScreenLock(locked),
    // iOS kept refusing to play and native stopped the engine's retries. The
    // video is not playing, so the controller says so; the viewer's next play
    // tries again.
    onPlaybackRefused: () {
      if (_disposed) return;
      unawaited(pause());
    },
  );

  /// Substrings that mark an error as the device having no network, rather
  /// than anything about this stream.
  static const List<String> _offlineMarkers = [
    'internet connection appears to be offline',
    'failed host lookup',
    'nodename nor servname',
    'socketexception',
    'network connection was lost',
    'unable to resolve host',
    'no address associated',
  ];

  static bool _looksOffline(String? rawError) {
    if (rawError == null) return false;
    final text = rawError.toLowerCase();
    return _offlineMarkers.any(text.contains);
  }

  /// ExoPlayer's text for every load failure, offline included: the cause
  /// (`UnknownHostException`, a refused connection) stays native, so none of
  /// [_offlineMarkers] ever matches on Android and the retry never armed.
  static bool _isOpaqueSourceError(String? rawError) =>
      rawError != null && rawError.toLowerCase().contains('source error');

  /// Arm the offline retry for an error that does not say why it failed, when
  /// the device has no network at the moment it is reported.
  ///
  /// The network is what tells an offline failure from a missing playback ID
  /// or a rejected token, which ExoPlayer reports with the same text: those
  /// would fail again on reload, so they are left alone.
  Future<void> _armOfflineRetryIfOffline() async {
    final source = _dataSource;
    await FastPixNetworkMonitor.instance.start();
    if (_disposed || !identical(_dataSource, source)) return;
    if (FastPixNetworkMonitor.instance.current == FastPixNetworkType.none) {
      _armOfflineRetry();
    }
  }

  /// The source whose playback failed because the device had no network, held
  /// until the network comes back.
  String? _offlineFailureFor;
  StreamSubscription<FastPixNetworkType>? _networkRetry;

  /// Wait for the network, then load [_dataSource] again.
  ///
  /// A platform player that failed offline never recovers on its own: an
  /// `AVPlayerItem` that has failed is failed for good, and ExoPlayer's is the
  /// same, so the video sat stuck even once the WiFi was back — the viewer had
  /// to load a different source and come back to it, which built a new player
  /// and was the only reason it ever played again. A fresh load is the only
  /// cure, so it is done for them.
  ///
  /// The listener is started only here, so an app whose playback never fails
  /// offline never starts a connectivity listener at all.
  void _armOfflineRetry() {
    final source = _dataSource;
    if (source == null || _disposed) return;
    _offlineFailureFor = source.playbackId;
    unawaited(FastPixNetworkMonitor.instance.start());
    _networkRetry ??=
        FastPixNetworkMonitor.instance.changes.listen(_handleNetworkChange);
  }

  void _handleNetworkChange(FastPixNetworkType type) {
    if (_disposed) return;
    // `unknown` is "not established yet", not "connected".
    if (type == FastPixNetworkType.none ||
        type == FastPixNetworkType.unknown) {
      return;
    }
    final playbackId = _offlineFailureFor;
    if (playbackId == null) return;
    final source = _dataSource;
    // Cleared either way: a source that has since been replaced has a player
    // of its own and is not this failure's business any more.
    _offlineFailureFor = null;
    if (source == null || source.playbackId != playbackId) return;

    // Resumed where it stopped when it got anywhere at all, so a video that
    // failed an hour in does not restart from the beginning.
    final position = getCurrentPosition() ?? Duration.zero;
    final resume = position > Duration.zero ? source.copyWith(startAt: position)
                                            : source;
    debugPrint('FastPix: the network is back — reloading $playbackId'
        '${position > Duration.zero ? ' from $position' : ''}');
    // A retry that throws must say so: it runs unattended, so a swallowed
    // failure would look exactly like a video that simply never came back.
    unawaited(
      _reloadKeepingSubtitle(resume).catchError((Object error) {
        debugPrint('FastPix: reloading $playbackId after the network '
            'returned failed: $error');
      }),
    );
  }

  /// The subtitle choice a reload of the same source is to put back, held
  /// until the reloaded player has listed its tracks. A record so that "off"
  /// (a null id) is a choice, distinct from having nothing to restore.
  ({String? trackId})? _pendingSubtitleRestore;

  /// Load [source] again — the same video, recovering from a failure — with
  /// the subtitle the viewer had chosen.
  ///
  /// A reload builds a new engine player from the data source, which knows
  /// only the subtitle selected at the start. A track the viewer turned on
  /// afterwards lived in the failed player alone, so captions came back off
  /// after every network drop. Only taken when the old player had listed its
  /// tracks: before that there was no choice to keep, and the source's own
  /// default is the right start.
  Future<void> _reloadKeepingSubtitle(FastPixPlayerDataSource source) async {
    final choice =
        _subtitleTracksReady ? (trackId: getCurrentSubtitleTrack()?.id) : null;
    await loadPlaybackId(source);
    if (_disposed || choice == null) return;
    // Another source loaded meanwhile has defaults of its own.
    if (_dataSource?.playbackId != source.playbackId) return;
    _pendingSubtitleRestore = choice;
    // Tracks listed during the load are not announced again.
    if (_subtitleTracksReady) _applyPendingSubtitleRestore();
  }

  void _applyPendingSubtitleRestore() {
    final choice = _pendingSubtitleRestore;
    if (choice == null) return;
    final trackId = choice.trackId;
    // Not listed yet — a track can be announced after the first list — so
    // kept for the next announcement.
    if (trackId != null &&
        !_subtitleManager.getTracks().any((track) => track.id == trackId)) {
      return;
    }
    _pendingSubtitleRestore = null;
    // What the viewer had before the reload; a saved language must not
    // replace it.
    _subtitleChosenForSource = true;
    // Already showing it — the source's default matched — so nothing to do.
    if (getCurrentSubtitleTrack()?.id == trackId) return;
    if (trackId == null) {
      unawaited(disableSubtitles());
      return;
    }
    for (final track in getSubtitleTracks()) {
      if (track.id == trackId) {
        unawaited(setSubtitleTrack(track));
        return;
      }
    }
  }

  /// Whether [player]'s captions are drawn at their compact size: inline, on a
  /// phone held in portrait, where the player is a short strip across the top
  /// of the screen. Fullscreen keeps the engine's sizes. A PiP window scales
  /// the inline player down as it was drawn, captions included, so it keeps
  /// whatever the page had.
  bool _subtitlesCompact(BetterPlayerController player) {
    if (player.isFullScreen) return false;
    if (_pipManager.isPipActiveOrPending) return true;
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return false;
    final size = view.physicalSize / view.devicePixelRatio;
    return size.height > size.width && size.shortestSide < 600;
  }

  /// The viewer played or paused from inside the Picture-in-Picture window.
  ///
  /// Routed through the same transport machinery as any other play or pause,
  /// so the reported state, the playback-state stream and analytics all agree
  /// with what the window is doing. Without it the app believes the video is
  /// still playing: those taps never touch Dart, and the engine's own report of
  /// them came from a branch keyed on its PiP controller, which this SDK no
  /// longer builds.
  void _handleWindowTransport(bool playing) {
    if (_disposed) return;
    _handleTransportEvent(playing ? PlayerEvent.play : PlayerEvent.pause);
    _emitPlaybackState();
  }

  /// Keeps the engine's own layout box on the video's shape.
  ///
  /// Foreground/background pausing, owned here rather than by the engine so
  /// that a PiP window — which is what the viewer left the app to watch — is
  /// not paused by the very act of leaving.
  late final FastPixLifecycleManager _lifecycleManager =
      FastPixLifecycleManager(
        () => _betterPlayerController,
        // Pending, not just active: the pause rule runs on the way out of the
        // app, which is exactly when a PiP window is still opening.
        () => _pipManager.isPipActiveOrPending,
        pipWindowOpen: () => _pipManager.isPipActive,
        wantsAutoPip:
            () => _pipManager.enabled && _pipManager.autoEnterOnBackground,
        enterPip: () => _pipManager.enterPip(),
        markPipPending: () => _pipManager.markAutoPipPending(),
        reconcilePip: () => _pipManager.reconcileWithPlatform(),
        // Warm players are optional by contract, and each holds a decoder and
        // its buffers for a video that may never play — the first thing to
        // hand back before the OS starts killing processes.
        onMemoryPressure: () {
          // First, so the warm player it holds is not left to the window.
          FastPixPrerenderManager.instance.releaseFor(
            _prerenderOwner,
            'memoryPressure',
          );
          FastPixPreloadManager.instance.clearAll();
        },
        onBackgrounded: () {
          // Not configurable. The warm player stays, so a background
          // auto-advance still starts warm.
          FastPixPrerenderManager.instance.releaseFor(
            _prerenderOwner,
            'backgrounded',
            keepWarm: true,
          );
          // Status and lock screen reflect a pause the rule just made.
          _emitPlaybackState();
        },
        onForegrounded: () {
          // Prerendering is decided again from where the playlist is now.
          _autoPrerenderAskedFor = null;
          _maybeAutoPrerender();
          // The close that preceded this released every warm player as
          // memory pressure (Android reports any app close as one), and
          // nothing declared the window again until the next load finished.
          _declareWarmWindow();
          // Back on screen: controls withdrawn on the way out return.
          _publishNowPlaying();
        },
      );

  /// The [GlobalKey] of the on-screen video surface, used to anchor a PiP
  /// window (required on iOS). Registered by [FastPixVideoSurface] while it is
  /// mounted; the last surface to register wins, which is the right choice when
  /// several surfaces are bound to one controller.
  GlobalKey? _pipSurfaceKey;

  /// Called by [FastPixVideoSurface] when it mounts, so PiP can anchor to it.
  void registerPipSurfaceKey(GlobalKey key) => _pipSurfaceKey = key;

  /// Called by [FastPixVideoSurface] when it unmounts. Clears the key only if
  /// it is still the one registered, so a surface leaving does not steal a key
  /// a newer surface installed.
  void unregisterPipSurfaceKey(GlobalKey key) {
    if (identical(_pipSurfaceKey, key)) _pipSurfaceKey = null;
  }

  final StreamController<FastPixPlaybackState> _playbackStateController =
      StreamController<FastPixPlaybackState>.broadcast();

  /// Whether the *Ready event for quality and subtitles has already fired for
  /// the current source. Reset by [initialize]. Audio and subtitle lists are
  /// announced again whenever they change (see the lists below).
  bool _qualityTracksReady = false;
  bool _subtitleTracksReady = false;

  /// The subtitle tracks last announced for this source.
  List<FastPixSubtitleTrack>? _announcedSubtitleTracks;

  /// The audio tracks last announced for this source.
  List<FastPixAudioTrack>? _announcedAudioTracks;

  /// Continuous playback state for reactive UI binding (Feature 3).
  ///
  /// Emits on every progress tick with a fresh [FastPixPlaybackState]. Broadcast
  /// and non-replaying: seed a `StreamBuilder` with [playbackState] so it is not
  /// blank until the first tick. While a scrub is in progress the reported
  /// position follows the scrub target, not the live playhead, so a bound
  /// seekbar tracks the user's finger.
  Stream<FastPixPlaybackState> get playbackStateStream =>
      _playbackStateController.stream;

  // ---- Feature 2: Playback controls ----

  /// Toggle between play and pause.
  Future<void> togglePlayPause() async {
    if (isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  /// Seek forward by [offset] (default 10s), clamped to the media duration.
  ///
  /// Ignored while [isScrubbing]: the drag owns the position until release,
  /// and [endScrub] would overwrite this seek anyway — after the engine had
  /// already paused, fetched and resumed for a jump the viewer never saw.
  Future<void> seekForward([Duration offset = const Duration(seconds: 10)]) {
    if (isScrubbing) return Future<void>.value();
    final duration = getTotalDuration() ?? Duration.zero;
    var target = (getCurrentPosition() ?? Duration.zero) + offset;
    if (duration > Duration.zero && target > duration) target = duration;
    if (target < Duration.zero) target = Duration.zero;
    return seekTo(target);
  }

  /// Seek backward by [offset] (default 10s), clamped to the start.
  ///
  /// Ignored while [isScrubbing], as [seekForward].
  Future<void> seekBackward([Duration offset = const Duration(seconds: 10)]) {
    if (isScrubbing) return Future<void>.value();
    var target = (getCurrentPosition() ?? Duration.zero) - offset;
    if (target < Duration.zero) target = Duration.zero;
    return seekTo(target);
  }

  /// Set the playback speed to the closest of [supportedPlaybackRates], as the
  /// FastPix Android player does: 1.2 plays at 1.25, 1.1 at 1.0, and anything
  /// outside 0.25–2.0 at the nearest end.
  Future<void> setPlaybackRate(double rate) async {
    if (_betterPlayerController == null) {
      _emitCustomUiError(
        'Cannot set playback rate before the player is ready.',
        FastPixCustomUIErrorCode.playerNotReady,
      );
      return;
    }
    await _rateManager.setRate(rate);
  }

  /// The current playback speed, where `1.0` is normal.
  double get playbackRate => _rateManager.rate;

  /// The playback speeds a menu should offer.
  List<double> get supportedPlaybackRates =>
      FastPixPlaybackRateManager.supportedRates;

  /// Step to the next supported speed; stops at 2.0x.
  ///
  /// Returns the speed applied. Before a source is loaded the speed is stored
  /// and applied on load.
  Future<double> incrementPlaybackRate() => _rateManager.increment();

  /// Step to the previous supported speed; stops at 0.25x.
  ///
  /// Returns the speed applied. Before a source is loaded the speed is stored
  /// and applied on load.
  Future<double> decrementPlaybackRate() => _rateManager.decrement();

  /// Reset the speed to 1.0x.
  Future<void> resetPlaybackRate() => _rateManager.reset();

  /// Mute if unmuted; restore the previous volume if muted, or 1.0 when there
  /// is none.
  ///
  /// Changes the player volume only, never the device volume. Emits
  /// [FastPixVolumeDidChangeEvent] with `isSystemChange: false`.
  Future<void> toggleMute() => _volumeManager.toggleMute();

  /// Whether the player volume is 0.
  bool isMuted() => _volumeManager.isMuted;

  /// The current player volume, 0.0 to 1.0.
  double getCurrentVolume() => _volumeManager.volume;

  /// Enter fullscreen.
  void enterFullscreen() {
    _betterPlayerController?.enterFullScreen();
    _emitFullscreen(true);
  }

  /// Exit fullscreen.
  void exitFullscreen() {
    _betterPlayerController?.exitFullScreen();
    _emitFullscreen(false);
  }

  /// Toggle fullscreen.
  void toggleFullscreen() {
    final controller = _betterPlayerController;
    if (controller == null) return;
    controller.toggleFullScreen();
    _emitFullscreen(controller.isFullScreen);
  }

  /// Whether the player is currently in fullscreen.
  bool get isFullscreen => _betterPlayerController?.isFullScreen ?? false;

  /// Last fullscreen state broadcast. Two paths funnel through
  /// [_emitFullscreen] — the manual calls in [enterFullscreen]/[exitFullscreen]/
  /// [toggleFullscreen], and the engine's own `openFullscreen`/`hideFullscreen`
  /// events (which also fire for the system back button, a path the manual
  /// methods never see) — and either can arrive first. Deduping here means the
  /// event fires once per real change, and, crucially, that returning from
  /// fullscreen via the back button still emits `false` so a custom control's
  /// fullscreen button cannot keep a stale "exit" icon.
  bool? _lastFullscreenEmitted;

  void _emitFullscreen(bool isFullscreen) {
    if (_lastFullscreenEmitted == isFullscreen) return;
    _lastFullscreenEmitted = isFullscreen;
    // The fullscreen route holds only the active player, so the hidden slot
    // goes; its warm player stays adoptable.
    if (isFullscreen) {
      FastPixPrerenderManager.instance.releaseFor(
        _prerenderOwner,
        'policyChanged',
        keepWarm: true,
      );
    }
    _eventManager.emit(
      FastPixPlayerFullscreenChangedEvent(
        timestamp: DateTime.now(),
        isFullscreen: isFullscreen,
      ),
    );
  }

  // ---- Feature 3: Seekbar support ----

  /// Current playhead position.
  Duration get position => getCurrentPosition() ?? Duration.zero;

  /// Total media duration ([Duration.zero] when unknown / live).
  Duration get duration => getTotalDuration() ?? Duration.zero;

  /// How far the media has buffered ahead of the playhead.
  Duration get bufferedPosition => _bufferedPosition();

  /// Whether the engine is stalled waiting for data.
  ///
  /// On iOS a playing video whose playhead has moved since the stall began is
  /// not buffering, whatever the engine's flag says — see
  /// [FastPixBufferingGuard].
  bool get isBuffering {
    final value = _betterPlayerController?.videoPlayerController?.value;
    if (value == null) return false;
    if (defaultTargetPlatform != TargetPlatform.iOS) return value.isBuffering;
    return _bufferingGuard.isBuffering(
      engineBuffering: value.isBuffering,
      isPlaying: value.isPlaying,
      position: getCurrentPosition() ?? Duration.zero,
    );
  }

  final FastPixBufferingGuard _bufferingGuard = FastPixBufferingGuard();

  /// A one-shot snapshot of the current playback state.
  FastPixPlaybackState get playbackState => _buildPlaybackState();

  /// Whether a scrub interaction is in progress.
  bool get isScrubbing => _scrubController.isScrubbing;

  /// Begin a scrub interaction (Feature 3). While scrubbing, [playbackStateStream]
  /// reports the scrub position rather than the live playhead.
  void beginScrub([Duration? position]) {
    _scrubController.beginScrub(position ?? this.position);
    _emitPlaybackState();
  }

  /// Update the scrub position without seeking.
  void updateScrub(Duration position) {
    _scrubController.updateScrub(position);
    _emitPlaybackState();
  }

  /// End the scrub and seek once to [position].
  Future<void> endScrub(Duration position) async {
    await _scrubController.endScrub(position);
    _emitPlaybackState();
  }

  /// Abandon an in-progress scrub without seeking, so [playbackStateStream]
  /// reports the live playhead again. A no-op when no scrub is in progress.
  ///
  /// Call it when a seekbar is disposed mid-drag: a slider removed while the
  /// finger is down (fullscreen or PiP rebuilding the controls) gets neither
  /// its drag-end nor its drag-cancel callback, so [endScrub] never runs.
  void cancelScrub() {
    if (_scrubController.cancelScrub()) _emitPlaybackState();
  }

  // ---- Seek preview spritesheets ----

  /// Loads the active source's spritesheet after the source is ready, and
  /// releases it when the source changes. Failures are reported as
  /// [FastPixSpritesheetFailedEvent] only, never on the error channel.
  late final FastPixSpritesheetManager _spritesheetManager =
      FastPixSpritesheetManager(_eventManager);

  /// The active source's spritesheet, or null while none is loaded.
  FastPixSpritesheet? get spritesheet => _spritesheetManager.spritesheet;

  /// Emits the spritesheet when its metadata loads, again when its image is
  /// ready to draw, and null when a source change clears it.
  Stream<FastPixSpritesheet?> get spritesheetStream =>
      _spritesheetManager.changes;

  /// Where the active source's spritesheet metadata is in its lifecycle.
  FastPixSpritesheetStatus get spritesheetStatus => _spritesheetManager.status;

  /// The spritesheet tile covering [position], or null while none is loaded.
  FastPixSpritesheetTile? spritesheetTileAt(Duration position) =>
      _spritesheetManager.spritesheet?.tileAt(position);

  /// Replace the spritesheet settings, for the current source and every later
  /// one — a playlist advance included.
  ///
  /// When a source is ready its spritesheet is dropped and loaded again under
  /// the new settings, so a switch between normal and advanced, or a new
  /// interval, shows on the next scrub without reloading the video. Calling it
  /// again with the same settings still reloads, which is how an advanced
  /// sheet that outlasted the generation retries is asked for once more.
  ///
  /// The settings hold until [initialize] or [setPlaylist] is given a
  /// configuration of its own, which replaces them. Playback is untouched:
  /// spritesheet settings never reach the engine, so a preloaded player stays
  /// adoptable.
  void setSpritesheetConfiguration(
    FastPixPlayerSpritesheetConfiguration spritesheetConfiguration,
  ) {
    if (_disposed) return;
    _spritesheetOverride = spritesheetConfiguration;

    // A load still in flight applies the override when it reaches ready.
    final dataSource = _dataSource;
    if (_currentState != FastPixPlayerState.ready || dataSource == null) return;
    _spritesheetManager.resetForNewSource();
    unawaited(
      _spritesheetManager.load(
        dataSource,
        _withSpritesheetOverride(_configuration),
      ),
    );
  }

  /// Settings from [setSpritesheetConfiguration], or null when none are set.
  ///
  /// Kept apart from `_configuration` rather than written into it: every load
  /// replaces `_configuration` with the configuration it was handed — a
  /// playlist advance hands over the one captured when the playlist was set —
  /// so a change written there would be undone by the next item.
  FastPixPlayerSpritesheetConfiguration? _spritesheetOverride;

  FastPixPlayerConfiguration? _withSpritesheetOverride(
    FastPixPlayerConfiguration? configuration,
  ) {
    final override = _spritesheetOverride;
    if (configuration == null || override == null) return configuration;
    return configuration.copyWith(spritesheetConfiguration: override);
  }

  // ---- Feature 4: Track selection ----

  /// Available quality levels, leading with [FastPixQualityLevel.automatic].
  List<FastPixQualityLevel> getQualityLevels() => _qualityManager.getLevels();

  /// The active quality level, or null before tracks are known.
  FastPixQualityLevel? getCurrentQualityLevel() => _qualityManager.current;

  /// Switch to a specific quality level.
  Future<void> setQualityLevel(FastPixQualityLevel level) =>
      _qualityManager.setLevel(level);

  /// Reset quality selection to automatic.
  Future<void> setQualityAuto() => _qualityManager.setAuto();

  /// Whether quality selection is automatic.
  bool get isQualityAuto => _qualityManager.isAuto;

  FastPixVideoCodec? _preferredCodec;

  /// The URL registered on iOS to open from a master filtered to one codec,
  /// for the current source. See [FastPixCodecBridge.registerFiltered].
  String? _codecManifestUrl;

  /// The codec the current source's master was filtered to on iOS, or null
  /// when it plays the master as served.
  FastPixVideoCodec? _codecFilteredTo;

  /// Whether the current source was given only [_playedCodec]'s renditions
  /// on a device without a decoder for it, so that a playback error is the
  /// codec's.
  bool _codecDecoderMissing = false;

  /// The codec played instead of [_preferredCodec] for the current source,
  /// since that one cannot play it, or null.
  FastPixVideoCodec? _fallbackCodec;

  /// The codecs the current source's master offers, when it was read before
  /// loading.
  Set<FastPixVideoCodec> _codecsOffered = const {};

  /// The codec set, or the one played in its place.
  FastPixVideoCodec? get _playedCodec => _fallbackCodec ?? _preferredCodec;

  /// The codec played when none is set, once asked.
  FastPixVideoCodec? _automaticCodec;

  /// Whether a source is loading, and the codec that was set when it began.
  bool _loadRunning = false;
  FastPixVideoCodec? _codecAtLoad;

  bool get _codecChangedInLoad => _preferredCodec != _codecAtLoad;

  /// Play [codec] when it can, or with null, the best codec this device
  /// decodes.
  ///
  /// - **Null (automatic, the default):** H.265 when the device decodes it in
  ///   hardware and the video has it, otherwise H.264.
  /// - **[FastPixVideoCodec.h264] or [FastPixVideoCodec.h265]:** that codec,
  ///   when the video has it and the device decodes it. Otherwise the other
  ///   codec plays and a [FastPixCodecFallbackEvent] warning is emitted. Only
  ///   when nothing in the video can play is a [FastPixPlayerErrorEvent] with
  ///   a [FastPixCodecErrorCode] emitted.
  ///
  /// [getQualityLevels] lists only the levels of the codec that plays, so each
  /// resolution is listed once, and `qualityLevelsReady` is emitted again when
  /// a change alters the list. [getCurrentCodec] reads the codec playing, and
  /// `codecChanged` is emitted when it changes.
  ///
  /// Applies to every video this player loads, and at once to the current
  /// one. With a codec set the master playlist is read before each video
  /// loads, to know whether it has that codec. On iOS, where AVPlayer has no
  /// codec preference, a video in both codecs is opened from a master with
  /// only [codec]'s renditions, so a change during playback reloads it at its
  /// position. After a codec error, a change loads the
  /// video again.
  void setPreferredCodec(FastPixVideoCodec? codec) {
    if (_disposed || codec == _preferredCodec) return;
    _preferredCodec = codec;
    // Decided again for the new codec.
    _fallbackCodec = null;
    // The current source is about to be replaced: the load applies the codec
    // to the new one. See [_loadForCodec].
    if (_loadRunning) return;
    final source = _dataSource;
    if (fastPixIsCodecError(_lastError) && source != null) {
      unawaited(_reloadKeepingSubtitle(source));
      return;
    }
    final player = _betterPlayerController;
    if (player == null) return;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(_reloadForCodec(player));
    } else {
      unawaited(_applyPreferredCodec(player));
    }
  }

  /// The codec of the video playing now, as the platform player reports it:
  /// on Android the format being decoded, on iOS the playing item's format or
  /// the rendition it is streaming.
  ///
  /// Null before the video is ready, after a codec error,
  /// and when the platform cannot say. On iOS, when AVPlayer cannot say, the
  /// codec the video was opened to play.
  Future<FastPixVideoCodec?> getCurrentCodec() async {
    final player = _betterPlayerController;
    if (_disposed || player == null) return null;
    if (fastPixIsCodecError(_lastError)) return null;
    if (!(player.isVideoInitialized() ?? false)) return null;
    final playing = await FastPixCodecBridge.playing(player);
    if (playing != null || defaultTargetPlatform != TargetPlatform.iOS) {
      return playing;
    }
    if (_disposed || !identical(player, _betterPlayerController)) return null;
    return _openedCodec(player);
  }

  /// The codec last sent with `codecChanged` for the current source.
  FastPixVideoCodec? _announcedCodec;

  /// Emit `codecChanged` when the codec playing is not the one last sent.
  ///
  /// Run on the progress tick, since a codec is known only once the player
  /// decodes it, and only while something listens: reading it asks the
  /// platform.
  Future<void> _announceCodec() async {
    if (!_isListenedTo(FastPixPlayerEventTypes.codecChanged)) return;
    final player = _betterPlayerController;
    final codec = await getCurrentCodec();
    if (codec == null || codec == _announcedCodec) return;
    // Another source took over while the platform answered.
    if (_disposed || !identical(player, _betterPlayerController)) return;
    _announcedCodec = codec;
    _eventManager.emit(
      FastPixCodecChangedEvent(timestamp: DateTime.now(), codec: codec),
    );
  }

  /// On iOS, the codec [player] was opened to play: the only one its
  /// renditions are in, the one its master was filtered to, or with both the
  /// automatic one, which is the one AVPlayer picks.
  FastPixVideoCodec? _openedCodec(BetterPlayerController player) {
    final offered = _codecsOf(player);
    if (offered.length < 2) return offered.isEmpty ? null : offered.single;
    return _codecFilteredTo ?? _automaticCodec;
  }

  /// The video codecs [player]'s listed renditions declare.
  Set<FastPixVideoCodec> _codecsOf(BetterPlayerController player) => {
    for (final track in player.betterPlayerAsmsTracks)
      ...FastPixCodecNames.allIn(track.codecs),
  };

  /// On iOS, load the current video again at its position so it opens from a
  /// master filtered to the new codec. Skipped when it would open the same: a
  /// video not in both codecs.
  Future<void> _reloadForCodec(BetterPlayerController player) async {
    final source = _dataSource;
    if (source == null) return;
    if (!_opensDifferently(player)) {
      // Opened as it has to be: the list is brought in line, and a codec the
      // video lacks is reported.
      unawaited(_applyPreferredCodec(player));
      return;
    }
    final wasPlaying = isPlaying;
    final position = getCurrentPosition() ?? Duration.zero;
    await _reloadKeepingSubtitle(
      position > Duration.zero ? source.copyWith(startAt: position) : source,
    );
    if (_disposed || !wasPlaying) return;
    // Without autoplay the reload only prepares; the viewer was watching.
    if (!isPlayerAutoPlayOn()) await _betterPlayerController?.play();
  }

  /// Whether, on iOS, [player]'s source would now open from another master
  /// than the one it was opened from.
  bool _opensDifferently(BetterPlayerController player) {
    final codec = _preferredCodec;
    return codec == null
        ? _codecFilteredTo != null
        : codec != _codecFilteredTo && _offersBothCodecs(player);
  }

  /// Run [load], and again when the codec was changed meanwhile and the
  /// source has to be opened differently for it, for as long as [isCurrent].
  Future<void> _loadForCodec(
    Future<void> Function() load, {
    required bool Function() isCurrent,
  }) async {
    _loadRunning = true;
    try {
      do {
        _codecAtLoad = _preferredCodec;
        await load();
      } while (isCurrent() && _mustLoadAgainForCodec());
      final player = _betterPlayerController;
      if (player != null && _codecChangedInLoad) {
        unawaited(_applyPreferredCodec(player));
      }
    } finally {
      _loadRunning = false;
    }
  }

  bool _mustLoadAgainForCodec() {
    if (!_codecChangedInLoad) return false;
    final player = _betterPlayerController;
    // Nothing was played: the load runs again, for the new codec.
    if (player == null) return true;
    return defaultTargetPlatform == TargetPlatform.iOS &&
        _opensDifferently(player);
  }

  /// Whether [player]'s renditions, once listed, are in both H.264 and H.265.
  /// True while they are not listed yet, since that cannot be ruled out.
  bool _offersBothCodecs(BetterPlayerController player) {
    final tracks = player.betterPlayerAsmsTracks;
    if (tracks.isEmpty) return true;
    return _codecsOf(player).length == FastPixVideoCodec.values.length;
  }

  /// Before [dataSource] loads, with a codec set: read its master to learn
  /// which codec to play and, on iOS, register it filtered to that codec
  /// before the engine builds its player.
  ///
  /// The codec set plays when the video has it and, on iOS, the device
  /// decodes it; otherwise the other codec does, with a warning. Android
  /// answers whether it decodes it when the codec is applied.
  ///
  /// A master that cannot be read is not a failure: the load goes ahead and
  /// the renditions are checked once the engine has listed them.
  Future<void> _prepareCodec(FastPixPlayerDataSource dataSource) async {
    final previous = _codecManifestUrl;
    _codecManifestUrl = null;
    _codecFilteredTo = null;
    _codecDecoderMissing = false;
    _fallbackCodec = null;
    _codecsOffered = const {};
    final codec = _preferredCodec;
    FastPixVideoCodec? played = codec;
    String? url;
    if (codec != null) {
      final opened = await _openCodecFor(dataSource, codec);
      played = opened.played;
      url = opened.url;
    }
    // Re-registering the same URL replaced it; any other is stale.
    if (previous != null && previous != url) {
      unawaited(FastPixCodecBridge.clearManifest(previous));
    }
    if (url != null) _keepCodecManifest(url, played);
  }

  /// For [_prepareCodec], with [codec] set: the codec [dataSource] opens in,
  /// and the URL of its master filtered to it, when the master was read.
  Future<({FastPixVideoCodec played, String? url})> _openCodecFor(
    FastPixPlayerDataSource dataSource,
    FastPixVideoCodec codec,
  ) async {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final other = _otherCodec(codec);
    final manifest = await FastPixCodecBridge.fetchMaster(dataSource);
    final offered =
        manifest == null
            ? const <FastPixVideoCodec>{}
            : fastPixManifestCodecs(manifest);
    final reason = await _codecFallbackReason(codec, offered, ios: ios);
    final played = reason == null ? codec : other;
    final url =
        manifest == null
            ? null
            : await FastPixCodecBridge.registerFiltered(
              dataSource,
              played,
              manifest,
            );
    // Given only H.265, a device without its decoder fails on it: nothing
    // in the video can play.
    if (ios && played == FastPixVideoCodec.h265) {
      _codecDecoderMissing = !await FastPixCodecBridge.hardwareDecodesHevc();
    }
    // Changed meanwhile: the source is loaded again for the new codec.
    if (!_disposed && codec == _preferredCodec) {
      _codecsOffered = offered;
      if (reason != null) _fallBackTo(other, reason);
    }
    return (played: played, url: url);
  }

  /// Why [codec] cannot play a video whose master offers [offered], or null
  /// when it can.
  static Future<FastPixCodecErrorCode?> _codecFallbackReason(
    FastPixVideoCodec codec,
    Set<FastPixVideoCodec> offered, {
    required bool ios,
  }) async {
    if (offered.isNotEmpty && !offered.contains(codec)) {
      return FastPixCodecErrorCode.codecUnavailable;
    }
    if (ios &&
        codec == FastPixVideoCodec.h265 &&
        offered.contains(_otherCodec(codec)) &&
        !await FastPixCodecBridge.hardwareDecodesHevc()) {
      return FastPixCodecErrorCode.decoderUnavailable;
    }
    return null;
  }

  static FastPixVideoCodec _otherCodec(FastPixVideoCodec codec) =>
      codec == FastPixVideoCodec.h264
          ? FastPixVideoCodec.h265
          : FastPixVideoCodec.h264;

  /// Whether [player]'s source has renditions in [codec], as its master read
  /// before loading or its listed renditions say.
  bool _offersCodec(BetterPlayerController player, FastPixVideoCodec codec) =>
      _codecsOffered.contains(codec) || _codecsOf(player).contains(codec);

  /// Play [codec] in place of the one set, and warn once that it does, for
  /// [reason]. Going back to the codec set is no fallback.
  void _fallBackTo(FastPixVideoCodec codec, FastPixCodecErrorCode reason) {
    final requested = _preferredCodec;
    if (_disposed || requested == null) return;
    if (codec == requested) {
      _fallbackCodec = null;
      return;
    }
    if (_fallbackCodec == codec) return;
    _fallbackCodec = codec;
    _eventManager.emit(
      FastPixCodecFallbackEvent(
        timestamp: DateTime.now(),
        requestedCodec: requested,
        codec: codec,
        reason: reason,
        message: fastPixCodecFallbackMessage(reason, requested, codec),
      ),
    );
  }

  /// Hold the filtered master registered at [url] for the load under way, or
  /// clear it when the controller was disposed while it was being made.
  void _keepCodecManifest(String url, FastPixVideoCodec? codec) {
    if (_disposed) {
      unawaited(FastPixCodecBridge.clearManifest(url));
      return;
    }
    _codecManifestUrl = url;
    _codecFilteredTo = codec;
  }

  /// Whether a load has codec work to do first: a codec is set, or one set
  /// before has to be undone.
  bool get _needsCodecPreparation =>
      _preferredCodec != null ||
      _codecManifestUrl != null ||
      _codecDecoderMissing;

  /// Give [player] the codec to play, list that codec's levels, and fall
  /// back to the other codec when the one set cannot play.
  ///
  /// With [announce], `qualityLevelsReady` is emitted even when the list did
  /// not change.
  Future<void> _applyPreferredCodec(
    BetterPlayerController player, {
    bool announce = false,
  }) async {
    final codec = _preferredCodec;
    bool current() =>
        !_disposed &&
        identical(_betterPlayerController, player) &&
        codec == _preferredCodec;
    if (codec != null) _fallBackIfCodecMissing(player);
    var played =
        _playedCodec ??
        (_automaticCodec ??= await FastPixCodecBridge.automatic());
    if (!current()) return;
    // Android only: ExoPlayer's preference. On iOS the codec was decided when
    // the source was opened.
    final decodable = await FastPixCodecBridge.apply(
      player,
      played,
      strict: codec != null,
      isCurrent: current,
    );
    if (!current()) return;
    if (codec != null && decodable == false) {
      final next = await _fallBackForDecoder(player, played, current);
      if (next == null) return;
      played = next;
    }
    await _listLevelsFor(played, announce: announce, isCurrent: current);
  }

  /// For [_applyPreferredCodec], when this device does not decode [played]:
  /// the codec to list levels for, or null once [isCurrent] no longer holds.
  Future<FastPixVideoCodec?> _fallBackForDecoder(
    BetterPlayerController player,
    FastPixVideoCodec played,
    bool Function() isCurrent,
  ) async {
    // Not decoded here: the other codec plays when the video has it and
    // this device decodes it.
    final other = _otherCodec(played);
    final offered = _offersCodec(player, other);
    final usable =
        offered &&
        await FastPixCodecBridge.apply(
              player,
              other,
              strict: true,
              isCurrent: isCurrent,
            ) ==
            true;
    if (!isCurrent()) return null;
    if (usable) {
      _fallBackTo(other, FastPixCodecErrorCode.decoderUnavailable);
      return other;
    }
    // Nothing in the video can play: given [played] only, the player
    // fails on it, and that is reported as the codec's error.
    if (offered) {
      await FastPixCodecBridge.apply(
        player,
        played,
        strict: true,
        isCurrent: isCurrent,
      );
      if (!isCurrent()) return null;
    }
    _codecDecoderMissing = true;
    return played;
  }

  /// List [played]'s levels, and emit `qualityLevelsReady` when they changed
  /// or with [announce].
  Future<void> _listLevelsFor(
    FastPixVideoCodec played, {
    required bool announce,
    required bool Function() isCurrent,
  }) async {
    final before = _qualityManager.getLevels();
    await _qualityManager.setCodec(played);
    if (!isCurrent() || !_qualityTracksReady) return;
    final levels = _qualityManager.getLevels();
    if (!announce && listEquals(levels, before)) return;
    _eventManager.emit(
      FastPixQualityLevelsReadyEvent(timestamp: DateTime.now(), levels: levels),
    );
  }

  /// With a codec set, fall back to the other codec when [player]'s listed
  /// renditions have none in the one played but some in the other. Whether
  /// it did.
  ///
  /// The check made before loading covers this, unless the master could not
  /// be read then.
  bool _fallBackIfCodecMissing(BetterPlayerController player) {
    final played = _playedCodec;
    if (_preferredCodec == null || played == null) return false;
    final offered = _codecsOf(player);
    if (offered.isEmpty || offered.contains(played)) return false;
    final other = _otherCodec(played);
    if (!offered.contains(other)) return false;
    _fallBackTo(other, FastPixCodecErrorCode.codecUnavailable);
    return true;
  }

  /// Report that nothing in the video can play: the codec played failed to
  /// decode.
  void _failForCodec(
    FastPixCodecErrorCode code, {
    String? underlyingError,
    BetterPlayerEvent? event,
  }) {
    final codec = _playedCodec;
    // Reported once: a failed engine player repeats its error on every change
    // of its value, pausing it included.
    if (codec == null || fastPixIsCodecError(_lastError)) return;
    final error = fastPixCodecError(
      code,
      codec,
      underlyingError: underlyingError,
    );
    _tryDispatch(
      PlayerEvent.error,
      event: event,
      errorModel: ErrorModel(error.message, code.code),
      () => error,
    );
  }

  /// Available audio tracks.
  List<FastPixAudioTrack> getAudioTracks() => _audioManager.getTracks();

  /// The active audio track, or null before one is known.
  FastPixAudioTrack? getCurrentAudioTrack() => _audioManager.current;

  /// Switch to a specific audio track.
  ///
  /// When it cannot, `audioTrackFailed` is emitted with the reason, as iOS's
  /// `onAudioTrackFailed(error:)`: [FastPixTrackError.playerNotReady] before
  /// a video is loaded, [FastPixTrackError.noTracksAvailable] for a video
  /// with no audio tracks, [FastPixTrackError.trackNotFound] for a track this
  /// video does not have, [FastPixTrackError.switchingFailed] when the player
  /// refused it. Never a playback failure: the video plays on.
  Future<void> setAudioTrack(FastPixAudioTrack track) async {
    // The viewer's choice for this video: the saved language no longer
    // applies to it.
    _audioChosenForSource = true;
    _reportAudioFailure(await _audioManager.setTrack(track));
  }

  /// Available subtitle tracks (excluding the "off" entry).
  List<FastPixSubtitleTrack> getSubtitleTracks() =>
      _subtitleManager.getTracks();

  /// The active subtitle track, or null when subtitles are off.
  FastPixSubtitleTrack? getCurrentSubtitleTrack() => _subtitleManager.current;

  /// Switch to a specific subtitle track.
  ///
  /// When it cannot, `subtitlesLoadedFailed` is emitted with the reason, as
  /// iOS's and Android's `onSubtitlesLoadedFailed(error:)`, with the reasons
  /// of [setAudioTrack].
  Future<void> setSubtitleTrack(FastPixSubtitleTrack track) async {
    // The viewer's choice replaces one still waiting to be restored.
    _pendingSubtitleRestore = null;
    _subtitleChosenForSource = true;
    _reportSubtitleFailure(await _subtitleManager.setTrack(track));
  }

  /// Turn subtitles off. Before a video is loaded, `subtitlesLoadedFailed`
  /// is emitted with [FastPixTrackError.playerNotReady].
  Future<void> disableSubtitles() async {
    _pendingSubtitleRestore = null;
    _subtitleChosenForSource = true;
    _reportSubtitleFailure(await _subtitleManager.disable());
  }

  /// Emit `audioTrackFailed`, as iOS's `onAudioTrackFailed(error:)`. Null
  /// means the switch happened.
  void _reportAudioFailure(FastPixTrackError? error) {
    if (error == null || _disposed) return;
    _eventManager.emit(
      FastPixAudioTrackFailedEvent(timestamp: DateTime.now(), error: error),
    );
  }

  /// Emit `subtitlesLoadedFailed`, as iOS's and Android's
  /// `onSubtitlesLoadedFailed(error:)`. Null means the switch happened.
  void _reportSubtitleFailure(FastPixTrackError? error) {
    if (error == null || _disposed) return;
    _eventManager.emit(
      FastPixSubtitlesLoadedFailedEvent(
        timestamp: DateTime.now(),
        error: error,
      ),
    );
  }

  // ---- Saved audio and subtitle language (per player) ----

  /// This player's languages, as on iOS and Android: kept for every video it
  /// plays. An app that wants one setting everywhere gives it to each player
  /// it creates.
  String? _preferredAudioLanguage;
  String? _preferredSubtitleLanguage;

  /// Whether a track was chosen for the current video — by the app, or put
  /// back after a reload — which a saved language never overrides.
  bool _audioChosenForSource = false;
  bool _subtitleChosenForSource = false;

  /// Whether the SDK has made this video's starting audio selection. The
  /// engine records its first track as current on its own, before the
  /// platform player can apply it, so that record cannot tell.
  bool _initialAudioApplied = false;

  /// Whether the SDK has made this video's starting subtitle selection.
  bool _initialSubtitleApplied = false;

  /// Whether this player starts every video with subtitles off.
  bool _subtitlesOffByDefault = false;

  /// Save the audio language this player starts every video in, as iOS's
  /// `setPreferredAudioTrack(_:)`.
  ///
  /// [languageName] is matched case-insensitively against each track's label
  /// ("English") or language code ("en"; "en" also finds "en-US"). Applied to
  /// each video this player loads as its tracks become available, and at once
  /// to the current one, unless an audio track was already chosen for it with
  /// [setAudioTrack]. A video with no matching track starts on its
  /// `DEFAULT=YES` track, or else its first, as on Android. Null clears it;
  /// the current video keeps the track it is playing.
  void setPreferredAudioTrack(String? languageName) {
    _preferredAudioLanguage = languageName;
    _applyPreferredAudioTrack();
  }

  /// Save the subtitle language this player starts every video in, as iOS's
  /// `setPreferredSubtitleTrack(_:)`.
  ///
  /// Matched and applied like [setPreferredAudioTrack], never over a choice
  /// made for the current video with [setSubtitleTrack],
  /// [setSubtitleTrackById] or [disableSubtitles]. A video with no matching
  /// track starts on its `DEFAULT=YES` track, else its first, as the web
  /// player does. Null clears it; the current video
  /// keeps what it is showing.
  void setPreferredSubtitleTrack(String? languageName) {
    _preferredSubtitleLanguage = languageName;
    _applyPreferredSubtitleTrack();
  }

  /// Start every video this player loads with subtitles off, as the web
  /// player's `disable-hidden-captions`. The viewer can still turn subtitles
  /// on. Takes effect from
  /// the next video; false goes back to the starting rule of
  /// [setPreferredSubtitleTrack].
  void setSubtitlesOffByDefault(bool off) {
    _subtitlesOffByDefault = off;
  }

  /// The audio track a video starts on, as Android's
  /// `decideAutoAudioSelection`: the saved language, else the manifest's
  /// `DEFAULT=YES` track, else the first. Selected by the SDK rather than left
  /// to ExoPlayer or AVPlayer, so the track that plays is the one
  /// [getCurrentAudioTrack] and `isSelected` report.
  void _applyPreferredAudioTrack() {
    if (_disposed || _audioChosenForSource) return;
    // Android ignores an audio switch before the player is prepared; the
    // track readiness check applies it once it is.
    if (!(_betterPlayerController?.isVideoInitialized() ?? false)) return;
    final tracks = _audioManager.getTracks();
    if (tracks.isEmpty) return;
    final preferred = _preferredAudioLanguage;
    final saved = preferred == null
        ? null
        : fastPixPreferredTrack<FastPixAudioTrack>(
          tracks,
          preferred,
          label: (t) => t.label,
          language: (t) => t.language,
        );
    if (_initialAudioApplied) {
      // Later lists, or a language saved mid-video: only a saved match
      // switches; the track playing is otherwise kept.
      if (saved == null || saved == _audioManager.current) return;
      unawaited(_audioManager.setTrack(saved));
      return;
    }
    _initialAudioApplied = true;
    // Selected even when the engine already names it: its own pick of the
    // first track was made before the platform player could apply it.
    unawaited(
      _audioManager.setTrack(
        saved ??
            tracks.firstWhere((t) => t.isDefault, orElse: () => tracks.first),
      ),
    );
  }

  /// The subtitle a video starts on: off when [setSubtitlesOffByDefault],
  /// else the saved language, else the manifest's `DEFAULT=YES` track, else
  /// the first, as the web player does. Made once the engine has finished listing the tracks,
  /// so a late in-manifest track is not passed over, and called again with
  /// every new list, where only a saved language switches.
  void _applyPreferredSubtitleTrack() {
    if (_disposed || _subtitleChosenForSource) return;
    // A reload is putting back what the viewer had; that wins.
    if (_pendingSubtitleRestore != null) return;
    // The engine makes its own pick when the list is complete, which would
    // replace one made before.
    if (!_subtitleListSettled()) return;
    final tracks = _subtitleManager.getTracks();
    final current = _subtitleManager.current;
    final preferred = _preferredSubtitleLanguage;
    final saved = preferred == null
        ? null
        : fastPixPreferredTrack<FastPixSubtitleTrack>(
          tracks,
          preferred,
          label: (t) => t.label,
          language: (t) => t.language,
        );
    if (_initialSubtitleApplied) {
      // Later lists, or a language saved mid-video: only a saved match
      // switches; what is showing is otherwise kept.
      if (_subtitlesOffByDefault || saved == null || saved == current) return;
      unawaited(_subtitleManager.setTrack(saved));
      return;
    }
    _initialSubtitleApplied = true;
    if (_subtitlesOffByDefault) {
      // The engine showed the manifest's DEFAULT=YES track.
      if (current != null) unawaited(_subtitleManager.disable());
      return;
    }
    if (tracks.isEmpty) return;
    final start = saved ??
        tracks.firstWhere((t) => t.isDefault, orElse: () => tracks.first);
    if (start == current) return;
    unawaited(_subtitleManager.setTrack(start));
  }

  /// Select the subtitle track whose [FastPixSubtitleTrack.id] is [trackId].
  ///
  /// When no listed track has that id, `subtitlesLoadedFailed` is emitted
  /// with [FastPixTrackError.trackNotFound]
  /// ([FastPixTrackError.playerNotReady] before a video is loaded,
  /// [FastPixTrackError.noTracksAvailable] for a video with no subtitles),
  /// and nothing changes.
  Future<void> setSubtitleTrackById(String trackId) async {
    if (_betterPlayerController == null) {
      _reportSubtitleFailure(FastPixTrackError.playerNotReady);
      return;
    }
    final tracks = _subtitleManager.getTracks();
    if (tracks.isEmpty) {
      _reportSubtitleFailure(FastPixTrackError.noTracksAvailable);
      return;
    }
    for (final track in tracks) {
      if (track.id == trackId) {
        _subtitleChosenForSource = true;
        _reportSubtitleFailure(await _subtitleManager.setTrack(track));
        return;
      }
    }
    _reportSubtitleFailure(FastPixTrackError.trackNotFound);
  }

  // ---- Feature 5: Chromecast control ----

  FastPixCastController? _cast;

  /// The attached cast controller, or null when none has been attached.
  ///
  /// Attach one with [attachCastController]; the app owns its lifecycle, so this
  /// controller's [dispose] never disposes it (a session is expected to outlive
  /// the player screen).
  FastPixCastController? get cast => _cast;

  /// Attach a [FastPixCastController] so [toggleCast]/[isCasting] and the
  /// existing handoff (`startCastingFrom`/`stopCastingTo`) can drive it from
  /// application-owned UI.
  void attachCastController(FastPixCastController controller) {
    _cast?.removeEventListener(
      FastPixPlayerEventTypes.castStarted,
      _reevaluatePrerenderPolicy,
    );
    _cast = controller;
    controller.addEventListener(
      FastPixPlayerEventTypes.castStarted,
      _reevaluatePrerenderPolicy,
    );
  }

  /// A PiP or Cast start can end a prerender's policy. Read on the
  /// next microtask: the start is announced before its state is recorded.
  void _reevaluatePrerenderPolicy(FastPixPlayerEvent _) => scheduleMicrotask(() {
    if (_disposed) return;
    FastPixPrerenderManager.instance.reevaluatePolicy();
    if (!_pipManager.isPipActiveOrPending) _retryAutoPrerender();
  });

  /// Ask again for a prerender that an earlier attempt gave up on.
  ///
  /// [_maybeAutoPrerender] asks once per item, and an attempt declined while
  /// a PiP window was open or closing — the one made the moment the app
  /// returns from the window, before its close is recorded — or released when
  /// the window opened, ended that item's prerender for good. Next then
  /// started cold behind a loader.
  void _retryAutoPrerender() {
    final asked = _autoPrerenderAskedFor;
    if (asked == null) return;
    final status = FastPixPrerenderManager.instance.statusOf(
      _prerenderOwner,
      asked,
    );
    if (status == FastPixPrerenderStatus.preparing ||
        status == FastPixPrerenderStatus.frameReady) {
      return;
    }
    _autoPrerenderAskedFor = null;
    _maybeAutoPrerender();
  }

  /// Whether a cast session is active.
  bool get isCasting => _cast?.isConnected ?? false;

  /// Connect to the nearest receiver and hand playback over, or stop casting and
  /// resume locally if a session is already active. Reuses the existing
  /// handoff, so behaviour matches the built-in cast button.
  Future<void> toggleCast() async {
    final cast = _cast;
    if (cast == null) {
      _emitCustomUiError(
        'No cast controller is attached. Call attachCastController first.',
        FastPixCustomUIErrorCode.castUnavailable,
      );
      return;
    }
    if (cast.isConnected) {
      await cast.stopCastingTo(this);
      return;
    }
    final devices = cast.devices;
    if (devices.isEmpty) {
      _emitCustomUiError(
        'No Cast receiver is available to cast to.',
        FastPixCustomUIErrorCode.castUnavailable,
      );
      return;
    }
    await cast.startCastingFrom(this, devices.first);
  }

  // ---- Feature: Picture-in-Picture ----

  /// Picture-in-Picture control.
  ///
  /// Use `controller.pip.enterPip()` / `togglePip()` / `exitPip()`, and
  /// `controller.pip.isPipActive` / `isPipAvailable()`. PiP needs a
  /// [FastPixVideoSurface] mounted to anchor to on iOS, and app-side platform
  /// config (Android `supportsPictureInPicture`; iOS `audio` background mode).
  FastPixPipManager get pip => _pipManager;

  // ---- Custom-UI internals ----

  Duration _bufferedPosition() {
    final ranges =
        _betterPlayerController?.videoPlayerController?.value.buffered;
    if (ranges == null || ranges.isEmpty) return Duration.zero;
    // The furthest buffered edge is what a seekbar paints as "loaded".
    return ranges.last.end;
  }

  FastPixPlaybackState _buildPlaybackState() {
    final scrubbing = _scrubController.isScrubbing;
    return FastPixPlaybackState(
      position:
          scrubbing
              ? _scrubController.scrubPosition
              : (getCurrentPosition() ?? Duration.zero),
      duration: getTotalDuration() ?? Duration.zero,
      bufferedPosition: _bufferedPosition(),
      isPlaying: isPlaying,
      isBuffering: isBuffering,
      playbackRate: _rateManager.rate,
    );
  }

  void _emitPlaybackState() {
    // Every play and pause passes through here, so native always knows in
    // advance whether leaving should open a PiP window.
    if (!_disposed) _pipManager.updatePlaying(isPlaying);
    if (_playbackStateController.isClosed) return;
    _playbackStateController.add(_buildPlaybackState());
    _publishNowPlaying();
  }

  /// Publishes the source as iOS's Now Playing media and answers the lock
  /// screen and Control Center's remote commands.
  late final FastPixNowPlayingManager _nowPlayingManager =
      FastPixNowPlayingManager(onCommand: _handleRemoteCommand);

  /// Keep Now Playing describing the source, from the same snapshots the
  /// playback-state stream carries; the manager sends only real changes.
  void _publishNowPlaying() {
    if (_disposed || _betterPlayerController == null) return;
    final enabled =
        (_playlistConfiguration ?? _configuration)?.enableNowPlaying ?? true;
    // While casting, the Cast library describes the session itself.
    if (!enabled || (_cast?.state.isCasting ?? false)) {
      _nowPlayingManager.clear();
      return;
    }
    final source = currentPlaylistItem ?? dataSource;
    _nowPlayingManager.publish(
      FastPixNowPlayingInfo(
        title: source?.title,
        duration: getTotalDuration() ?? Duration.zero,
        position: getCurrentPosition() ?? Duration.zero,
        playing: isPlaying,
        rate: _rateManager.rate,
        isLive: source?.streamType == StreamType.live,
      ),
    );
  }

  /// A play, pause or seek from the lock screen or Control Center, taken
  /// through the same methods as a tap in the app so events and analytics
  /// cannot tell the two apart.
  void _handleRemoteCommand(FastPixRemoteCommand command, Duration? position) {
    if (_disposed || _betterPlayerController == null) return;
    final source = currentPlaylistItem ?? dataSource;
    final isLive = source?.streamType == StreamType.live;
    // Live has no seek bar, and a stale one must not move the edge.
    if (command == FastPixRemoteCommand.seek && (isLive || position == null)) {
      return;
    }
    // The viewer's choice stands over a pause the lifecycle rule made.
    if (command != FastPixRemoteCommand.seek) {
      _lifecycleManager.viewerTookOver();
    }
    switch (command) {
      case FastPixRemoteCommand.play:
        unawaited(play());
      case FastPixRemoteCommand.pause:
        unawaited(pause());
      case FastPixRemoteCommand.toggle:
        unawaited(togglePlayPause());
      case FastPixRemoteCommand.seek:
        unawaited(seekTo(_clampToDuration(position!)));
    }
  }

  /// [target] held inside `0...duration`; unclamped above while the duration
  /// is unknown.
  Duration _clampToDuration(Duration target) {
    if (target < Duration.zero) return Duration.zero;
    final duration = getTotalDuration();
    if (duration != null && duration > Duration.zero && target > duration) {
      return duration;
    }
    return target;
  }

  // ---- Track watch: apply the saved languages before the first frame ----

  /// How often the tracks are checked while a video loads, and for how long
  /// at most. The progress tick runs only during playback, every 500 ms, so
  /// on its own a saved language reached an autoplaying video only after it
  /// had started in its default track, and a paused one not until play.
  static const Duration _trackWatchInterval = Duration(milliseconds: 100);
  static const Duration _trackWatchLimit = Duration(seconds: 20);

  Timer? _trackWatch;

  void _startTrackWatch() {
    _stopTrackWatch();
    final started = DateTime.now();
    _trackWatch = Timer.periodic(_trackWatchInterval, (_) {
      if (_disposed ||
          DateTime.now().difference(started) > _trackWatchLimit) {
        _stopTrackWatch();
        return;
      }
      _detectTrackReadiness();
      if (_tracksSettled()) _stopTrackWatch();
    });
  }

  void _stopTrackWatch() {
    _trackWatch?.cancel();
    _trackWatch = null;
  }

  /// Whether both families are known: the engine has finished reading the
  /// manifest (its subtitle list ends with the "off" entry it adds then) and
  /// the platform player is prepared, so audio has been announced if the
  /// video has any. Later changes still arrive through the progress tick.
  bool _tracksSettled() =>
      _subtitleListSettled() &&
      (_betterPlayerController?.isVideoInitialized() ?? false);

  /// Whether the engine has finished reading the manifest: its subtitle list
  /// ends with the "off" entry it adds then.
  bool _subtitleListSettled() =>
      _betterPlayerController?.betterPlayerSubtitlesSourceList.any(
        (source) => source.type == BetterPlayerSubtitlesSourceType.none,
      ) ??
      false;

  /// Emit the *Ready events once, the first tick after the engine has parsed
  /// each track family. Cheap: the `hasTracks` checks are list-empty tests.
  void _detectTrackReadiness() {
    // Quality and audio wait for the prepared platform player, as they did
    // when only the progress tick ran this: a selection made before is lost.
    final prepared = _betterPlayerController?.isVideoInitialized() ?? false;
    if (!_qualityTracksReady && _qualityManager.hasTracks && prepared) {
      _qualityTracksReady = true;
      final player = _betterPlayerController;
      // A set codec the video lacks, when its master could not be read before
      // loading: the other codec plays, and its levels are listed.
      if (player != null && _fallBackIfCodecMissing(player)) {
        unawaited(_applyPreferredCodec(player, announce: true));
        return;
      }
      _eventManager.emit(
        FastPixQualityLevelsReadyEvent(
          timestamp: DateTime.now(),
          levels: _qualityManager.getLevels(),
        ),
      );
    }
    // Android ignores an audio switch until it has track info, so a saved
    // language applied earlier would be lost. Announced again whenever the
    // list changes, as iOS's `onAudioTracksUpdated`.
    if (prepared && _audioManager.hasTracks) {
      final audioTracks = _audioManager.getTracks();
      if (!listEquals(audioTracks, _announcedAudioTracks)) {
        _announcedAudioTracks = audioTracks;
        _eventManager.emit(
          FastPixAudioTracksReadyEvent(
            timestamp: DateTime.now(),
            tracks: audioTracks,
          ),
        );
        _applyPreferredAudioTrack();
      }
    }
    _manifestSubtitleList.check();
    // Announced again whenever the list changes: in-manifest tracks are
    // listed only after the engine has read the manifest — later still on a
    // weak network, or when the list check above
    // puts back ones it failed to read. A menu told only the first list never
    // offered the manifest's tracks.
    final subtitleTracks = _subtitleManager.getTracks();
    if (subtitleTracks.isNotEmpty &&
        !listEquals(subtitleTracks, _announcedSubtitleTracks)) {
      _subtitleTracksReady = true;
      _announcedSubtitleTracks = subtitleTracks;
      _eventManager.emit(
        FastPixSubtitleTracksReadyEvent(
          timestamp: DateTime.now(),
          tracks: subtitleTracks,
        ),
      );
      _manifestSubtitles.reconcile();
      _applyPendingSubtitleRestore();
      _applyPreferredSubtitleTrack();
    } else if (!_initialSubtitleApplied && _subtitleListSettled()) {
      // The list was complete before the engine said so: no new list to
      // trigger the starting pick.
      _applyPreferredSubtitleTrack();
    }
    if (subtitleTracks.isEmpty &&
        _announcedSubtitleTracks == null &&
        _subtitleListSettled()) {
      // A video with no subtitles, as Android's `onSubtitlesLoaded([])`: an
      // empty list once the engine has read the manifest, not a failure.
      // [_subtitleTracksReady] stays false, so a reload has no "off" to put
      // back, and a list that arrives later is announced as usual.
      _announcedSubtitleTracks = const <FastPixSubtitleTrack>[];
      _eventManager.emit(
        FastPixSubtitleTracksReadyEvent(
          timestamp: DateTime.now(),
          tracks: const <FastPixSubtitleTrack>[],
        ),
      );
    }
  }

  /// Surface a custom-UI failure on the existing `error` channel, so an app
  /// already listening for playback errors sees it without a new transport.
  void _emitCustomUiError(String message, FastPixCustomUIErrorCode code) {
    _eventManager.emit(
      FastPixPlayerErrorEvent(
        timestamp: DateTime.now(),
        message: message,
        code: code.value,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Playlist (additive)
  //
  // The controller owns the sequence: which item is active, how the viewer
  // moves between items, what happens when one finishes, and what is warmed
  // ahead of them. A host that plays a single video is unaffected — every
  // setting here defaults to the behaviour that existed before.
  // -------------------------------------------------------------------------

  /// The cursor. Engine-free, and the only thing that knows what is playing.
  final FastPixPlaylistManager _playlist = FastPixPlaylistManager();

  late final FastPixSkipManager _skipManager = FastPixSkipManager(
    _eventManager,
  );

  final StreamController<FastPixPlaylistState> _playlistStateController =
      StreamController<FastPixPlaylistState>.broadcast();

  /// Configuration used for every item after the first, so a playlist advance
  /// derives the same preload fingerprint as the load that preceded it.
  FastPixPlayerConfiguration? _playlistConfiguration;

  /// Whether reaching the end of an item moves to the next one.
  ///
  /// Off by default, so single-source behaviour is unchanged.
  bool autoPlayNext = false;

  /// What happens when an item finishes.
  ///
  /// Independent of [FastPixPlayerDataSource.loop], which continues to mean
  /// that one source repeats indefinitely at the engine.
  FastPixPlaylistRepeatMode repeatMode = FastPixPlaylistRepeatMode.off;

  /// How many items either side of the active one the SDK warms after a load.
  ///
  /// Set to `0` to declare nothing and leave warming entirely to the host.
  int preloadRadius = 2;

  /// Whether a playlist is set.
  bool get hasPlaylist => _playlist.count > 0;

  /// How many items the playlist holds.
  int get playlistCount => _playlist.count;

  /// Position of the active item, or `-1` when the playlist is on no item —
  /// which is what loading a source outside the playlist leaves behind.
  int get currentPlaylistIndex => _playlist.currentIndex;

  /// The active item, or null when there is none.
  FastPixPlayerDataSource? get currentPlaylistItem => _playlist.currentItem;

  /// The item at [index], or null when [index] is outside the playlist.
  ///
  /// This is what lets a host draw an up-next list from the player alone: the
  /// items are the sources it supplied, with every descriptive field intact.
  FastPixPlayerDataSource? playlistItemAt(int index) => _playlist.itemAt(index);

  /// Whether a later item exists to move to.
  bool get canGoNext => _playlist.canGoNext;

  /// Whether an earlier item exists to move to.
  bool get canGoPrevious => _playlist.canGoPrevious;

  /// A snapshot of where the playlist is.
  FastPixPlaylistState get playlistState => _playlist.state;

  /// Playlist position, published on every change of the active item.
  ///
  /// Broadcast and non-replaying, like [playbackStateStream]: seed a
  /// `StreamBuilder` with [playlistState] so it is not blank until the first
  /// change. Closed when the controller is disposed.
  Stream<FastPixPlaylistState> get playlistStateStream =>
      _playlistStateController.stream;

  /// Play an ordered list of sources.
  ///
  /// The items are [FastPixPlayerDataSource]s — the same type [initialize]
  /// takes — so an item can express everything a directly prepared source can:
  /// DRM, resolution caps, subtitles, buffering, skip segments.
  ///
  /// Rejects an empty list, an entry without a playback ID, and a [startIndex]
  /// outside the list, by throwing [FastPixPlaylistException] and emitting the
  /// failure as an error event. A rejected playlist changes nothing: no
  /// playlist is adopted, no source is switched, and playback continues.
  ///
  /// Supplying a playlist while an item is playing preserves that playback
  /// when the item is still present in the new list — appending to or
  /// reordering a playlist should not restart a video the viewer is part-way
  /// through.
  Future<void> setPlaylist(
    List<FastPixPlayerDataSource> items, {
    int startIndex = 0,
    FastPixPlayerConfiguration? configuration,
  }) async {
    _validatePlaylist(items, startIndex);

    // Wait for a load that is already in flight before deciding whether the
    // playing item is in this list.
    //
    // `initialize()` is routinely called without `await` — it is a
    // fire-and-forget call from `initState` — and until it completes there is
    // no engine player and no current source. Deciding here would then read
    // "nothing is playing" and load item 0, which is a second manifest fetch,
    // a second DRM licence and a second adoption attempt for the very video
    // that is already loading. The wait costs nothing when nothing is in
    // flight, and a failed load must not stop the playlist being set.
    final inFlight = _loadInFlight;
    if (inFlight != null) {
      try {
        await inFlight;
      } catch (_) {}
      if (_disposed) return;
    }

    if (configuration != null) {
      _spritesheetOverride = null;
    }
    _playlistConfiguration =
        configuration ?? _playlistConfiguration ?? _configuration;

    // Keep playing if the playing item is still in the list, wherever it has
    // moved to. Matching on playback ID keeps the rule simple and observable.
    final playingId = _dataSource?.playbackId;
    final keptIndex =
        playingId == null || _betterPlayerController == null
            ? -1
            : items.indexWhere((item) => item.playbackId == playingId);

    _playlist.setItems(items, startIndex: keptIndex >= 0 ? keptIndex : -1);
    _emitPlaylistChanged();

    if (keptIndex >= 0) {
      _publishPlaylistState();
      _reconcilePrerenderTarget();
      _declareWarmWindow();
      return;
    }

    await _loadItem(startIndex, FastPixPlaylistItemChangeReason.initial);
  }

  /// Play a playlist supplied as JSON.
  ///
  /// Accepts a top-level array of objects, or an object carrying that array
  /// under an `items` key. Each entry needs a non-empty `playbackId`;
  /// everything else is optional and unknown keys are ignored, so a producer
  /// can add fields without breaking integrations already in the field. See
  /// [FastPixPlayerDataSource.fromJson] for the shape of one entry.
  ///
  /// The decoded JSON is not retained: it is converted to sources and the
  /// playlist proceeds exactly as the list form does.
  Future<void> setPlaylistFromJson(
    String json, {
    int startIndex = 0,
    FastPixPlayerConfiguration? configuration,
  }) async {
    // Async so a parse failure arrives the same way a validation failure does
    // — as a rejected future — rather than as a synchronous throw the caller
    // has to guard separately.
    return setPlaylist(
      _parsePlaylistJson(json),
      startIndex: startIndex,
      configuration: configuration,
    );
  }

  /// Drop the playlist.
  ///
  /// The current item keeps playing — clearing a playlist is not a reason to
  /// stop a video — and navigation is no longer available.
  void clearPlaylist() {
    if (!hasPlaylist) return;
    _playlist.clear();
    _emitPlaylistChanged();
    _publishPlaylistState();
    _reconcilePrerenderTarget();
  }

  /// Move to the next item, reporting whether the position moved.
  ///
  /// Movement that cannot be performed — past the end, with no playlist —
  /// reports `false`, raises nothing and leaves playback alone.
  Future<bool> next() => jumpTo(_playlist.currentIndex + 1);

  /// Move to the previous item, reporting whether the position moved.
  Future<bool> previous() => jumpTo(_playlist.currentIndex - 1);

  /// Move to [index], reporting whether the position moved.
  ///
  /// An out-of-range index, or the index already playing, reports `false`
  /// without restarting anything.
  Future<bool> jumpTo(int index) async {
    if (_disposed) return false;
    if (index < 0 || index >= _playlist.count) return false;
    if (index == _playlist.currentIndex) return false;
    await _loadItem(index, FastPixPlaylistItemChangeReason.userJump);
    return true;
  }

  /// Play [source] on this controller, replacing what is playing.
  ///
  /// When the source is one of the playlist's items, the active index moves to
  /// it and navigation continues from there. When it is not, it plays and the
  /// playlist reports no active position until navigation or a new playlist.
  Future<void> loadPlaybackId(FastPixPlayerDataSource source) async {
    if (_disposed) return;
    final index = _playlist.indexOfPlaybackId(source.playbackId);
    final previousIndex = _playlist.currentIndex;
    _playlist.repointTo(index);
    if (index >= 0 && index != previousIndex) {
      _emitItemChanged(
        index,
        previousIndex,
        FastPixPlaylistItemChangeReason.userJump,
      );
    }
    _publishPlaylistState();
    await _loadSource(
      source,
      configuration: _playlistConfiguration ?? _configuration,
    );
    if (_disposed) return;
    _declareWarmWindow();
  }

  /// The segment playback is currently inside, or null.
  FastPixSkipSegment? get activeSkipSegment => _skipManager.activeSegment;

  /// Jump to the end of the active skip segment.
  ///
  /// Reports `true` when playback moved. With no segment active, or while the
  /// player cannot seek, a typed skip failure is emitted and playback is left
  /// exactly as it was.
  Future<bool> skipCurrentSegment() async {
    // Seekability is checked first, and deliberately: with no player, or none
    // that knows its duration, the engine's own seek throws rather than
    // returning, and "the player cannot seek yet" is the more actionable of
    // the two answers.
    final duration = getTotalDuration();
    if (_betterPlayerController == null ||
        duration == null ||
        duration <= Duration.zero) {
      _skipManager.reportFailure(
        FastPixSkipFailureReason.seekUnavailable,
        'The player cannot seek yet, so nothing can be skipped.',
        segment: _skipManager.activeSegment,
      );
      return false;
    }
    final segment = _skipManager.activeSegment;
    if (segment == null) {
      _skipManager.reportFailure(
        FastPixSkipFailureReason.noActiveSegment,
        'No skip segment is active at the current position.',
      );
      return false;
    }
    await seekTo(segment.end);
    _skipManager.notifySkipped(segment);
    return true;
  }

  // ---- Playlist internals ----

  /// Reject a playlist that cannot be played, naming what is wrong.
  ///
  /// Rejection rather than silence: an empty or malformed playlist almost
  /// always means the caller's own fetch or filter returned nothing, and the
  /// failure mode of silence is a blank player with no diagnostic.
  void _validatePlaylist(List<FastPixPlayerDataSource> items, int startIndex) {
    if (items.isEmpty) {
      throw _rejectPlaylist(
        const FastPixPlaylistException(
          FastPixPlaylistErrorCode.emptyPlaylist,
          'A playlist needs at least one item.',
        ),
      );
    }
    for (var index = 0; index < items.length; index++) {
      if (items[index].playbackId.isEmpty) {
        throw _rejectPlaylist(
          FastPixPlaylistException(
            FastPixPlaylistErrorCode.missingPlaybackId,
            'Every playlist item needs a non-empty playback ID.',
            itemIndex: index,
          ),
        );
      }
    }
    if (startIndex < 0 || startIndex >= items.length) {
      throw _rejectPlaylist(
        FastPixPlaylistException(
          FastPixPlaylistErrorCode.startIndexOutOfRange,
          'Start index $startIndex is outside a playlist of '
          '${items.length} items.',
        ),
      );
    }
  }

  /// Report a rejected playlist on the error channel, and hand the exception
  /// back to be thrown. The caller sees both, which is the point: the throw is
  /// for the code path, the event for whatever is listening.
  FastPixPlaylistException _rejectPlaylist(FastPixPlaylistException failure) {
    _eventManager.emit(
      FastPixPlayerErrorEvent(
        timestamp: DateTime.now(),
        message: failure.message,
        code: failure.code.value,
      ),
    );
    return failure;
  }

  List<FastPixPlayerDataSource> _parsePlaylistJson(String json) {
    Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException catch (error) {
      throw _rejectPlaylist(
        FastPixPlaylistException(
          FastPixPlaylistErrorCode.malformedJson,
          'The playlist JSON could not be parsed: ${error.message}',
        ),
      );
    }

    final List<dynamic> entries;
    if (decoded is List) {
      entries = decoded;
    } else if (decoded is Map && decoded['items'] is List) {
      entries = decoded['items'] as List<dynamic>;
    } else {
      throw _rejectPlaylist(
        const FastPixPlaylistException(
          FastPixPlaylistErrorCode.malformedJson,
          'Playlist JSON must be an array of items, or an object with an '
          '"items" array.',
        ),
      );
    }

    final items = <FastPixPlayerDataSource>[];
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      if (entry is! Map) {
        throw _rejectPlaylist(
          FastPixPlaylistException(
            FastPixPlaylistErrorCode.malformedEntry,
            'Every playlist entry must be an object.',
            itemIndex: index,
          ),
        );
      }
      try {
        items.add(
          FastPixPlayerDataSource.fromJson(
            Map<String, dynamic>.from(entry),
            itemIndex: index,
          ),
        );
      } on FastPixPlaylistException catch (failure) {
        throw _rejectPlaylist(failure);
      }
    }
    return items;
  }

  /// Move the active item to [index] and load it.
  ///
  /// The cursor moves *before* the load, so every event the load raises is
  /// already attributed to the item it belongs to, and a host's highlight
  /// follows the tap rather than the buffering.
  Future<void> _loadItem(
    int index,
    FastPixPlaylistItemChangeReason reason,
  ) async {
    final item = _playlist.itemAt(index);
    if (item == null || _disposed) return;

    final previousIndex = _playlist.currentIndex;
    _playlist.repointTo(index);
    _emitItemChanged(index, previousIndex, reason);
    _publishPlaylistState();

    try {
      await _loadSource(
        item,
        configuration: _playlistConfiguration ?? _configuration,
      );
    } on FastPixDrmException {
      // Already emitted on the error channel, carrying this item's playback ID
      // and index. The playlist stops here rather than skipping onward: a list
      // of expired tokens would otherwise walk itself to the end in seconds,
      // showing a black screen, which from the viewer's side is
      // indistinguishable from a playlist that never worked.
      return;
    }
    if (_disposed) return;
    _declareWarmWindow();
  }

  /// Declare the items around the active one to the preload manager.
  ///
  /// Called only *after* a load has completed. Declaring before it would evict
  /// the very entry the load is about to adopt — the warm thrown away
  /// microseconds before it would have paid off, which measured on device as
  /// nine completed warm-ups and not one warm start.
  void _declareWarmWindow() {
    if (_disposed || preloadRadius <= 0 || !hasPlaylist) return;
    final upcoming = _playlist.warmWindow(radius: preloadRadius);
    if (upcoming.isEmpty) return;
    unawaited(
      FastPixPreloadManager.instance.preload(
        upcoming,
        // Must match what the load passes, or adoption is refused on a
        // fingerprint mismatch — silently, and it looks like a cold start.
        configuration: _playlistConfiguration ?? _configuration,
        // A playlist is the one place a full player warm is worth a hardware
        // decoder: the dwell is the whole of the current video. The manager
        // clamps the window to what the device can hold.
        strategy: FastPixPreloadStrategy.player,
        window: upcoming.length,
      ),
    );
  }

  /// Decide what a finished item leads to, and say whether playback goes on.
  ///
  /// Ordered by precedence: repeat-one replays whatever the other settings
  /// say; a live Cast session suppresses local advance, since the local player
  /// is not the surface the viewer is watching; autoplay-next advances; and
  /// repeat-all wraps only because it is a rule about automatic advancing.
  ///
  /// Returns false when nothing follows.
  bool _handlePlaylistCompletion() {
    if (_disposed) return false;

    if (repeatMode == FastPixPlaylistRepeatMode.one) {
      unawaited(_repeatCurrentItem());
      return true;
    }
    if (!hasPlaylist || _playlist.currentIndex < 0) return false;
    if (isCasting) return false;
    if (!autoPlayNext) return false;

    if (_playlist.canGoNext) {
      unawaited(
        _loadItem(
          _playlist.currentIndex + 1,
          FastPixPlaylistItemChangeReason.autoAdvance,
        ),
      );
      return true;
    }
    if (repeatMode == FastPixPlaylistRepeatMode.all) {
      unawaited(_loadItem(0, FastPixPlaylistItemChangeReason.repeat));
      return true;
    }
    _eventManager.emit(
      FastPixPlaylistEndedEvent(
        timestamp: DateTime.now(),
        count: _playlist.count,
      ),
    );
    return false;
  }

  /// Replay the active item from its start.
  ///
  /// A seek rather than the engine's looping flag, so there is one mechanism
  /// for "replay" instead of two and the emitted sequence stays honest — an
  /// engine-level loop either suppresses completion, so analytics see one
  /// endless view, or re-fires it, which makes the completion de-duplication
  /// load-bearing in a way it was not designed for. Per-source
  /// [FastPixPlayerDataSource.loop] still drives the engine flag and is
  /// untouched.
  Future<void> _repeatCurrentItem() async {
    if (_disposed || _betterPlayerController == null) return;
    _isEndedCalled = false;
    _lastEndedAt = null;
    await seekTo(Duration.zero);
    if (_disposed) return;
    await play();
  }

  void _emitPlaylistChanged() {
    _eventManager.emit(
      FastPixPlaylistChangedEvent(
        timestamp: DateTime.now(),
        count: _playlist.count,
        currentIndex: _playlist.currentIndex,
      ),
    );
  }

  void _emitItemChanged(
    int index,
    int previousIndex,
    FastPixPlaylistItemChangeReason reason,
  ) {
    final item = _playlist.itemAt(index);
    if (item == null || index == previousIndex) return;
    _eventManager.emit(
      FastPixPlaylistItemChangedEvent(
        timestamp: DateTime.now(),
        index: index,
        previousIndex: previousIndex,
        playbackId: item.playbackId,
        reason: reason,
      ),
    );
  }

  void _publishPlaylistState() {
    if (_playlistStateController.isClosed) return;
    _playlistStateController.add(_playlist.state);
  }

  /// Which item every emitted event describes.
  ///
  /// Attached at the single emission point rather than at each of the several
  /// dozen construction sites — including the managers', which hold no
  /// playlist of their own. Without it, "pause" and "error" in a playlist's
  /// event log cannot be attributed to a video.
  Map<String, dynamic>? _eventAttribution() {
    final playbackId = _dataSource?.playbackId;
    if (playbackId == null) return null;
    final index = _playlist.currentIndex;
    return <String, dynamic>{
      'playbackId': playbackId,
      if (hasPlaylist && index >= 0) 'playlistIndex': index,
    };
  }

  /// Get the current player state
  FastPixPlayerState get currentState => _currentState;

  /// Get the underlying BetterPlayerController
  BetterPlayerController? get betterPlayerController => _betterPlayerController;

  /// Get the current data source
  FastPixPlayerDataSource? get dataSource => _dataSource;

  /// Null until [initialize] has built it. It stays null when initialization
  /// fails early — an invalid DRM setup rejects the source before metrics
  /// exist — so every use has to tolerate its absence: a controller must be
  /// disposable whether or not it was ever successfully initialized.
  FastPixMetrics? _fastPixMetrics;

  /// What the current metrics session reads playback from.
  FastPixMetricsObserver? _metricsObserver;

  /// Whether the current metrics session has been sent its view start.
  bool _metricsViewBegun = false;
  ErrorModel? _errorModel;
  FastPixDrmException? _lastDrmError;
  FastPixPlayerErrorEvent? _lastError;

  /// Most recent DRM failure, or `null` when DRM playback has not failed.
  ///
  /// Cleared by [reset].
  FastPixDrmException? get lastDrmError => _lastDrmError;

  /// Most recent playback error of any kind, DRM or not.
  ///
  /// Retained so a widget that mounts after the failure can still render it.
  /// Cleared by [reset].
  FastPixPlayerErrorEvent? get lastError => _lastError;

  /// Initialize the controller with data source and configuration
  ///
  /// When [FastPixPreloadManager] holds a player warmed for [dataSource] under
  /// a matching configuration, it is adopted and playback starts without the
  /// manifest round trip, the DRM licence acquisition or decoder setup. That
  /// is an optimisation and never a precondition: if no warm player is
  /// available, or it was warmed for different settings, this takes exactly
  /// the path it always has.
  Future<void> initialize({
    required FastPixPlayerDataSource dataSource,
    FastPixPlayerConfiguration? configuration,

    /// Whether a player warmed by [FastPixPreloadManager] may be adopted.
    ///
    /// Set false to force a cold start — when measuring baseline startup
    /// latency, for example, since an adopted player reports a near-zero
    /// time-to-first-frame and would otherwise pollute the comparison.
    bool adoptPreloaded = true,
  }) async {
    // Re-initialising a controller the host disposed is a deliberate,
    // supported path, so this is the one place the flag is cleared.
    //
    // It stays here rather than moving into [_loadSource] with the rest of the
    // per-source work. A source change — an automatic playlist advance, a
    // switch queued behind one — must never revive a controller the host has
    // already thrown away: such a controller would build an engine player
    // nothing will ever release, and start accepting events again, while
    // looking entirely correct from the outside.
    _disposed = false;
    // An explicit configuration is newer intent than an earlier override.
    if (configuration != null) {
      _spritesheetOverride = null;
    }
    await _loadSource(
      dataSource,
      configuration: configuration,
      adoptPreloaded: adoptPreloaded,
    );
  }

  /// The load currently in flight, whether or not anyone is still awaiting it.
  ///
  /// Source changes are serialised through this: the engine swap is
  /// asynchronous, and a playlist UI generates rapid repeat taps. Two
  /// overlapping loads can leave an orphaned engine player alive — the leak
  /// this path exists to fix, reintroduced by a different route.
  Future<void>? _loadInFlight;

  /// Incremented per request so a superseded load can stand down. The last
  /// request wins: intermediate ones are skipped rather than played briefly.
  int _loadRequestId = 0;

  /// Number of sources this controller has loaded.
  ///
  /// Exposed as a listenable so a mounted view can re-read
  /// [betterPlayerController] when the source changes, rather than latching the
  /// engine player it saw at mount and rendering one that has been released.
  ValueListenable<int> get sourceGeneration => _sourceGeneration;
  final ValueNotifier<int> _sourceGeneration = ValueNotifier<int>(0);

  /// Replace the playing source, on the same controller.
  ///
  /// The one path both first initialization and every later source change take,
  /// so per-source correctness cannot diverge between them: the outgoing engine
  /// player is released, every piece of per-source state is reset, the metrics
  /// session is recycled, and the analytics event sequence is reopened.
  Future<void> _loadSource(
    FastPixPlayerDataSource dataSource, {
    FastPixPlayerConfiguration? configuration,
    bool adoptPreloaded = true,
  }) {
    final int request = ++_loadRequestId;
    final Future<void>? previous = _loadInFlight;

    final Future<void> load = () async {
      if (previous != null) {
        // A failed load must not stop the one queued behind it.
        try {
          await previous;
        } catch (_) {}
      }
      // Disposal during the wait, or a newer request having arrived, both mean
      // this load has nothing left to do.
      if (_disposed) return;
      if (request != _loadRequestId) return;
      await _loadForCodec(
        () => _performLoad(
          dataSource,
          configuration: configuration,
          adoptPreloaded: adoptPreloaded,
          request: request,
        ),
        isCurrent: () => !_disposed && request == _loadRequestId,
      );
    }();

    _loadInFlight = load;
    return load;
  }

  // --- Prerendering --------------------------------------------------------

  /// What [FastPixPrerenderManager] reads from this controller.
  late final _ControllerPrerenderOwner _prerenderOwner =
      _ControllerPrerenderOwner(this);

  final ValueNotifier<BetterPlayerController?> _prerenderEngine =
      ValueNotifier<BetterPlayerController?>(null);

  /// How many surfaces able to host a hidden slot are mounted for this
  /// controller.
  int _prerenderSurfaces = 0;

  /// The navigation target already asked about for the active item, so the
  /// progress tick asks once rather than on every tick.
  String? _autoPrerenderAskedFor;

  /// The longest the outgoing player stays on screen waiting for a warm
  /// player's first frame.
  static const Duration _warmHandOffCap = Duration(seconds: 2);

  FastPixPlayerPrerenderConfiguration get _prerenderConfiguration =>
      (_playlistConfiguration ?? _configuration)?.prerenderConfiguration ??
      const FastPixPlayerPrerenderConfiguration();

  /// The engine player mounted in this controller's hidden slot, or null.
  ///
  /// The SDK's surfaces build the hidden slot from it.
  @visibleForTesting
  ValueListenable<BetterPlayerController?> get prerenderEngine =>
      _prerenderEngine;

  /// Called by [FastPixVideoSurface] and [FastPixPlayer] when they mount, so
  /// a prerender has a surface to be hidden on.
  void attachPrerenderSurface() => _prerenderSurfaces++;

  /// Called by [FastPixVideoSurface] and [FastPixPlayer] when they unmount.
  /// The last one going ends a prerender's surface.
  void detachPrerenderSurface() {
    if (_prerenderSurfaces > 0) _prerenderSurfaces--;
    if (_prerenderSurfaces == 0) {
      FastPixPrerenderManager.instance.surfaceUnavailable(_prerenderOwner);
    }
  }

  /// Prerender [source]: warm it, mount it hidden beneath the active video,
  /// position it at its start and wait until a frame is ready, so loading it
  /// later swaps straight to that frame.
  ///
  /// Completes when the request settles. A refusal is a skip with a reason,
  /// never an error, and a source already warmed is reused.
  Future<FastPixPrerenderResult> prerender(FastPixPlayerDataSource source) =>
      FastPixPrerenderManager.instance.request(_prerenderOwner, source);

  /// Cancel the prerender of [playbackId]. Nothing happens when there is none.
  void cancelPrerender(String playbackId) =>
      FastPixPrerenderManager.instance.cancel(_prerenderOwner, playbackId);

  /// The prerender status of [playbackId]; idle when it was never requested.
  FastPixPrerenderStatus prerenderStatusOf(String playbackId) =>
      FastPixPrerenderManager.instance.statusOf(_prerenderOwner, playbackId);

  /// Change the prerender settings for the source playing now and the rest of
  /// its playlist, without reloading anything.
  ///
  /// Prerender settings never reach the engine, so the active player and the
  /// warm players are left as they are. Applied at once: a prerender the new
  /// settings rule out is released, and one they now allow is made. A later
  /// [setPlaylist] or [initialize] with its own configuration replaces them.
  void updatePrerenderConfiguration(
    FastPixPlayerPrerenderConfiguration configuration,
  ) {
    if (_disposed) return;
    _configuration = _configuration?.copyWith(
      prerenderConfiguration: configuration,
    );
    _playlistConfiguration = _playlistConfiguration?.copyWith(
      prerenderConfiguration: configuration,
    );
    FastPixPrerenderManager.instance.reevaluatePolicy();
    _retryAutoPrerender();
    _maybeAutoPrerender();
  }

  /// The configuration a load with [configuration] ends up playing with —
  /// what [_recycleMetricsSession] installs — fingerprinted for [dataSource].
  String _fingerprintFor(
    FastPixPlayerDataSource dataSource,
    FastPixPlayerConfiguration? configuration,
  ) => betterPlayerConfigurationFingerprint(
    configuration: configuration ?? FastPixPlayerConfiguration('', '', ''),
    dataSource: dataSource,
  );

  /// Take this controller's prerender for the load of [dataSource], or
  /// release it when it cannot be used.
  FastPixPrerenderClaim? _claimPrerender(
    FastPixPlayerDataSource dataSource,
    FastPixPlayerConfiguration? configuration, {
    required bool adoptPreloaded,
  }) {
    final manager = FastPixPrerenderManager.instance;
    final live = manager.livePlaybackIdOf(_prerenderOwner);
    if (live == null) return null;
    if (live != dataSource.playbackId) {
      manager.releaseFor(_prerenderOwner, 'replaced');
      return null;
    }
    final settings =
        (configuration ?? _playlistConfiguration ?? _configuration)
            ?.prerenderConfiguration ??
        const FastPixPlayerPrerenderConfiguration();
    if (!settings.enablePrerender) {
      manager.releaseFor(
        _prerenderOwner,
        'policyChanged',
      );
      return null;
    }
    if (!adoptPreloaded) {
      manager.releaseFor(_prerenderOwner, 'replaced');
      return null;
    }
    // The engine's fullscreen route holds only the active player; the warm
    // player stays adoptable on the normal path.
    if (isFullscreen || _betterPlayerController == null) {
      manager.releaseFor(
        _prerenderOwner,
        'policyChanged',
        keepWarm: true,
      );
      return null;
    }
    return manager.tryClaim(
      _prerenderOwner,
      dataSource.playbackId,
      fingerprint: _fingerprintFor(dataSource, configuration),
    );
  }

  /// Whether a warm player for [dataSource] could take over with the
  /// outgoing player kept on screen. DRM keeps today's order: two secure
  /// decoders at once break Widevine L1.
  bool _mayHandOffWarm(FastPixPlayerDataSource dataSource, bool adoptPreloaded) {
    if (!adoptPreloaded || dataSource.drmEnabled) return false;
    if (!_prerenderConfiguration.enablePrerender) return false;
    if (_betterPlayerController == null || isFullscreen) return false;
    if (_prerenderSurfaces == 0) return false;
    if (_pipManager.isPipActiveOrPending) return false;
    if (isCasting) return false;
    return FastPixPreloadManager.instance.isReady(dataSource.playbackId);
  }

  /// Make [claim]'s player the active one with the outgoing player kept on
  /// screen until the incoming one's frame is.
  ///
  /// `done` is false when the load must continue on the normal path, adopting
  /// `adopt` if set: a warm player whose frame did not arrive in time.
  Future<({bool done, BetterPlayerController? adopt})> _handOff(
    FastPixPrerenderClaim claim,
    FastPixPlayerDataSource dataSource,
    FastPixPlayerConfiguration? configuration,
    int? request,
  ) async {
    final manager = FastPixPrerenderManager.instance;
    final outgoing = _betterPlayerController;
    final incoming = claim.engine;

    // Silent at once, and deaf: its pause must not read as the viewer's.
    if (outgoing != null) {
      outgoing.removeEventsListener(_onPlayerEvent);
      unawaited(outgoing.pause());
      unawaited(outgoing.setVolume(0));
    }

    if (claim.kind == FastPixPrerenderClaimKind.warm) {
      final settled = await _awaitWarmFrame(claim, outgoing, request);
      if (settled != null) return settled;
    }

    final clock = Stopwatch()..start();
    if (outgoing != null) fastPixFullscreenOverlays[outgoing] = null;
    _resetForNewSource();
    _emitPlaybackState();
    _skipManager.setSegments(dataSource.skipSegments);
    // The metrics view for this source opens here, at promotion, and only
    // here: a prerender that is never promoted is never a view.
    await _recycleMetricsSession(dataSource, configuration);
    if (_disposed) {
      manager.abandonClaim(claim, 'disposed');
      outgoing?.dispose(forceDispose: true);
      return (done: true, adopt: null);
    }

    final betterPlayerConfiguration = _createBetterPlayerConfiguration();
    _startedFromWarmPlayer = true;
    // The outgoing frame stays until the incoming one replaces it.
    _betterPlayerController = incoming;
    unawaited(incoming.setLooping(dataSource.loop));
    // Never holds up the swap: a prerendered player is ready, so this applies
    // at once.
    unawaited(_applyStoredPlaybackSettings(incoming));

    await _activateEngine(
      dataSource,
      incoming,
      onSwap: () {
        // One rebuild: the incoming player's view moves up to the active slot
        // and the outgoing one goes under the cover until it is released.
        _prerenderEngine.value = outgoing;
        unawaited(manager.setRole(incoming, FastPixPrerenderRole.active));
        if (outgoing != null) {
          unawaited(manager.setRole(outgoing, FastPixPrerenderRole.prerender));
        }
      },
    );
    if (betterPlayerConfiguration.autoPlay && !_disposed) {
      unawaited(incoming.play());
    }

    // The swap frame has been presented before the outgoing player goes.
    await manager.afterFrames();
    clock.stop();
    manager.completeClaim(claim, startupGap: clock.elapsed);
    if (identical(_prerenderEngine.value, outgoing)) {
      _prerenderEngine.value = null;
    }
    outgoing?.dispose(forceDispose: true);
    // The outgoing player's release can wipe the lock screen.
    _publishNowPlaying();
    return (done: true, adopt: null);
  }

  /// This controller's prerender for [dataSource], or else a warm player that
  /// can be handed over. A Future only when a warm claim is attempted.
  FutureOr<FastPixPrerenderClaim?> _claimFor(
    FastPixPlayerDataSource dataSource,
    FastPixPlayerConfiguration? configuration, {
    required bool adoptPreloaded,
  }) {
    final claim = _claimPrerender(
      dataSource,
      configuration,
      adoptPreloaded: adoptPreloaded,
    );
    if (claim != null || !_mayHandOffWarm(dataSource, adoptPreloaded)) {
      return claim;
    }
    return FastPixPrerenderManager.instance.claimWarm(
      _prerenderOwner,
      dataSource,
      fingerprint: _fingerprintFor(dataSource, configuration),
    );
  }

  /// Hand [dataSource]'s load to [claim]'s player, or abandon the claim when
  /// this controller was disposed while it was being taken.
  Future<({bool done, BetterPlayerController? adopt})> _settleClaim(
    FastPixPrerenderClaim claim,
    FastPixPlayerDataSource dataSource,
    FastPixPlayerConfiguration? configuration,
    int? request,
  ) async {
    if (_disposed) {
      FastPixPrerenderManager.instance.abandonClaim(
        claim,
        'disposed',
      );
      return (done: true, adopt: null);
    }
    return _handOff(claim, dataSource, configuration, request);
  }

  /// Wait, capped, for a warm [claim]'s first frame. Null when it arrived and
  /// the swap goes ahead; otherwise the hand-off's result.
  Future<({bool done, BetterPlayerController? adopt})?> _awaitWarmFrame(
    FastPixPrerenderClaim claim,
    BetterPlayerController? outgoing,
    int? request,
  ) async {
    final manager = FastPixPrerenderManager.instance;
    final incoming = claim.engine;
    final ready = await claim.frame.timeout(
      _warmHandOffCap,
      onTimeout: () => false,
    );
    if (_disposed) {
      manager.abandonClaim(claim, 'disposed');
      return (done: true, adopt: null);
    }
    if (request != null && request != _loadRequestId) {
      // A newer load is queued behind this one and starts from the outgoing
      // player, which it releases.
      manager.abandonClaim(claim, 'replaced');
      return (done: true, adopt: null);
    }
    if (ready) return null;
    // Today's order: the outgoing player goes, the loading state shows, and
    // this warm player is adopted as any other would be.
    _prerenderEngine.value = null;
    manager.completeClaim(claim);
    // Forgotten, not announced: it is mounted afresh on the normal path.
    unawaited(manager.setRole(incoming, FastPixPrerenderRole.released));
    unawaited(_volumeManager.applyTo(incoming));
    // Listening again, so the normal path's release is the usual one.
    outgoing?.addEventsListener(_onPlayerEvent);
    return (done: false, adopt: incoming);
  }

  /// Where a prerender should be made from the active item, and the reason
  /// there is none when the playlist rules one out.
  ({FastPixPlayerDataSource? target, FastPixPrerenderErrorCode? skip})
  _navigationTarget() {
    final index = _playlist.currentIndex;
    final count = _playlist.count;
    if (count <= 1 || index < 0) return (target: null, skip: null);
    if (repeatMode == FastPixPlaylistRepeatMode.one) {
      final candidate = _playlistItemAt(_forwardIndex(index, count));
      final skip =
          candidate == null ? null : FastPixPrerenderErrorCode.navigationPolicy;
      return (target: candidate, skip: skip);
    }
    final target = _playlistItemAt(_forwardIndex(index, count));
    if (target == null) return (target: null, skip: null);
    if (_dataSource?.streamType == StreamType.live) {
      return (target: target, skip: FastPixPrerenderErrorCode.live);
    }
    return (target: target, skip: null);
  }

  /// The item after [index] of [count], wrapping to the first only with
  /// repeat-all; null past the end.
  int? _forwardIndex(int index, int count) {
    if (index + 1 < count) return index + 1;
    return repeatMode == FastPixPlaylistRepeatMode.all ? 0 : null;
  }

  /// The playlist item at [index], or null when there is no index.
  FastPixPlayerDataSource? _playlistItemAt(int? index) =>
      index == null ? null : _playlist.itemAt(index);

  /// Prerender the navigation target once the active item has shown its
  /// first frame, so the next move finds it ready however early it comes.
  void _maybeAutoPrerender() {
    if (_disposed || !_firstFrameReported) return;
    final settings = _prerenderConfiguration;
    if (!settings.enablePrerender) return;
    if (!hasPlaylist) return;
    final manager = FastPixPrerenderManager.instance;
    final (:target, :skip) = _navigationTarget();
    if (target == null) return;
    final playbackId = target.playbackId;
    if (_autoPrerenderAskedFor == playbackId) return;
    if (skip != null) {
      _autoPrerenderAskedFor = playbackId;
      manager.skip(_prerenderOwner, target, skip);
      return;
    }
    _autoPrerenderAskedFor = playbackId;
    unawaited(manager.request(_prerenderOwner, target, automatic: true));
  }

  /// The playlist changed: a prerender that is no longer the navigation
  /// target goes.
  void _reconcilePrerenderTarget() {
    final manager = FastPixPrerenderManager.instance;
    // A new configuration may have switched prerendering off.
    manager.reevaluatePolicy();
    final live = manager.livePlaybackIdOf(_prerenderOwner);
    if (live == null) return;
    final (:target, :skip) = _navigationTarget();
    if (skip == null && target?.playbackId == live) return;
    manager.releaseFor(_prerenderOwner, 'replaced');
  }

  /// Throws, after emitting it as an error event, when [dataSource] has an
  /// unusable DRM setup. Does nothing for a clear source.
  void _validateDrm(FastPixPlayerDataSource dataSource) {
    if (!dataSource.drmEnabled) return;
    try {
      dataSource.drmConfiguration!.validate(
        playbackId: dataSource.playbackId,
        hasPlaybackToken: dataSource.token?.isNotEmpty == true,
      );
    } on FastPixDrmException catch (exception) {
      _handleDrmException(exception);
      rethrow;
    }
  }

  /// The warmed player for [dataSource], if one matches the current
  /// configuration. Taking it removes it from the preload window.
  BetterPlayerController? _consumePreloaded(
    FastPixPlayerDataSource dataSource,
  ) {
    return FastPixPreloadManager.instance.consume(
      dataSource.playbackId,
      fingerprint: betterPlayerConfigurationFingerprint(
        configuration: _configuration,
        dataSource: dataSource,
      ),
    );
  }

  /// Records whether this load acquires a DRM licence or reuses an adopted
  /// player's.
  void _logDrmLicence(
    FastPixPlayerDataSource dataSource, {
    required bool adopted,
  }) {
    if (adopted) {
      FastPixDrmLog.reused(
        playbackId: dataSource.playbackId,
        detail: 'adopted a warm player that already holds its licence',
      );
      return;
    }
    final host =
        Uri.tryParse(dataSource.drmConfiguration?.resolvedBaseUrl ?? '')?.host ??
        '';
    FastPixDrmLog.armed(
      playbackId: dataSource.playbackId,
      reason: FastPixDrmLog.reasonPlayback,
      host: host,
    );
  }

  Future<void> _performLoad(
    FastPixPlayerDataSource dataSource, {
    FastPixPlayerConfiguration? configuration,
    bool adoptPreloaded = true,
    int? request,
  }) async {
    // Started before any work so the measurement covers the whole load,
    // including the DRM validation and the adoption attempt.
    _playStartClock = Stopwatch()..start();
    _firstFrameReported = false;
    _autoPrerenderAskedFor = null;

    // Fail fast on an unusable DRM setup: the exception carries an actionable
    // message and is also emitted as an error event so listeners see it.
    //
    // Checked before anything is torn down, so a source that cannot play never
    // costs the viewer the source that is playing.
    _validateDrm(dataSource);

    // With a codec set, the codec to play is decided from the master: the
    // one set, or the other with a warning when the video lacks it or the
    // device cannot decode it. On iOS the master filtered to that codec is
    // registered before any player is built, so AVPlayer never sees the other
    // codec; a warm or prerendered player was built from the full master, so
    // it is not adopted for such a source.
    //
    // Awaited only when a codec is set, or one set before has to be undone, so
    // a load without one keeps its timing exactly.
    if (_needsCodecPreparation) {
      await _prepareCodec(dataSource);
      if (_disposed) return;
    }
    final adopt = adoptPreloaded && _codecManifestUrl == null;

    // A prerendered or warm player for this source can take over with the
    // outgoing player still on screen. Anything else — including every case in
    // which prerendering is off — takes the path below, unchanged.
    BetterPlayerController? handedOver;
    final pendingClaim = _claimFor(
      dataSource,
      configuration,
      adoptPreloaded: adopt,
    );
    // Awaited only when there is a warm player to hand over, so a load with
    // nothing to hand over keeps today's timing exactly.
    final claim = pendingClaim is Future<FastPixPrerenderClaim?>
        ? await pendingClaim
        : pendingClaim;
    if (claim != null) {
      final handOff = await _settleClaim(
        claim,
        dataSource,
        configuration,
        request,
      );
      if (handOff.done) return;
      handedOver = handOff.adopt;
    } else if (_disposed) {
      return;
    }

    // The outgoing player goes before the replacement is built, so at most one
    // engine player — and one decoder, and one MediaDrm session — is ever held.
    _releaseEngine();

    // Nothing from the previous source may leak into this one.
    _resetForNewSource();

    // Published now, not at the new source's first tick: until then a bound
    // seekbar kept the previous source's duration and stayed draggable, so a
    // drag begun in that window belonged to the new source. When the next
    // snapshot reported no duration the bar disabled itself mid-drag, its
    // release never reached [endScrub], and the scrub outlived the drag —
    // position and preview frozen, seekForward/seekBackward ignored.
    _emitPlaybackState();

    // Held pending until this source's duration is known, then validated once
    // against it — never against the previous item's.
    _skipManager.setSegments(dataSource.skipSegments);

    await _recycleMetricsSession(dataSource, configuration);
    // Closing the previous session yields; the host may have disposed us.
    if (_disposed) return;

    // FairPlay only, iOS only, and always before the engine builds its player:
    // the engine installs its resource-loader delegate during that build, and
    // the patch substitutes ours at that moment or not at all.
    //
    // Best effort. A false answer changes nothing here — playback proceeds on
    // the engine's own path exactly as it does without the patch.
    await FastPixFairPlayBridge.configure(dataSource);
    if (_disposed) return;

    // Widevine only, Android only, and before the engine is given the source:
    // decides whether it plays through the L1 patches. Best effort the same
    // way — on any other device it plays on the engine's own path (L3).
    await FastPixWidevineBridge.configure(dataSource);
    if (_disposed) return;

    final betterPlayerDataSource = dataSource.toBetterPlayerDataSource();
    // The master names every subtitle track; kept so the menu can list them
    // all even if the network drops before the engine reads each one.
    unawaited(_manifestSubtitleList.prime(betterPlayerDataSource));
    final betterPlayerConfiguration = _createBetterPlayerConfiguration();
    final startAt = _startPositionOf(dataSource);
    // A warmed player is already past the manifest fetch, the DRM licence and
    // decoder setup, which is what makes playback start instantly. It is never
    // guaranteed to exist: the window may have moved on, the warm-up may have
    // failed or still be in flight, the source may have been warmed over the
    // network only, or it may have been warmed for a different configuration.
    // Every one of those resolves to the same thing — a normal cold start.
    //
    // The fingerprint is computed from `_configuration`, not the `configuration`
    // parameter: the two differ when the caller passes null, and using the
    // parameter would make every adoption fail to match.
    final BetterPlayerController? preloaded =
        handedOver ?? (adopt ? _consumePreloaded(dataSource) : null);

    final player = _installEnginePlayer(
      dataSource,
      preloaded: preloaded,
      configuration: betterPlayerConfiguration,
      engineDataSource: betterPlayerDataSource,
      startAt: startAt,
    );
    if (player == null) return;

    await _activateEngine(dataSource, player);
  }

  /// Make [preloaded], or a new engine player when there is none, the active
  /// player and start it. Null when the controller was disposed meanwhile.
  BetterPlayerController? _installEnginePlayer(
    FastPixPlayerDataSource dataSource, {
    required BetterPlayerController? preloaded,
    required BetterPlayerConfiguration configuration,
    required BetterPlayerDataSource engineDataSource,
    required Duration? startAt,
  }) {
    _startedFromWarmPlayer = preloaded != null;

    // After the adoption decision, never before it. An adopted player already
    // holds its licence and acquires nothing further, so counting here — where
    // the answer is known — is the difference between "one licence per play"
    // and a number that double counts every warm start.
    if (dataSource.drmEnabled) {
      _logDrmLicence(dataSource, adopted: preloaded != null);
    }
    final player =
        preloaded ??
        _buildEnginePlayer(configuration, engineDataSource, startAt);

    // Disposal can have landed between the guard above and here — the engine
    // constructor runs synchronously but adoption does not. A player built for
    // a controller that is gone would be held by nothing and released by
    // nobody, so it goes straight back.
    if (_disposed) {
      player.dispose(forceDispose: true);
      return null;
    }

    _betterPlayerController = player;
    // The viewer's speed and volume, not the engine's defaults.
    unawaited(_applyStoredPlaybackSettings(player));
    if (preloaded != null) {
      // A gated Widevine warm (L1) holds back its secure decoder until now;
      // the outgoing player was released above, so this one may start it. A
      // no-op for every other warm player.
      unawaited(FastPixWidevineBridge.openGate(preloaded));
      _adoptPreloadedController(preloaded, configuration, startAt);
    } else if (startAt != null) {
      unawaited(
        _startFrom(player, startAt, play: configuration.autoPlay),
      );
    }

    return player;
  }

  /// A new engine player for a cold start.
  BetterPlayerController _buildEnginePlayer(
    BetterPlayerConfiguration configuration,
    BetterPlayerDataSource dataSource,
    Duration? startAt,
  ) {
    final player = BetterPlayerController(
      // The engine's autoplay starts from 0 and the engine's own startAt
      // seeks only after that, so the opening frames showed before the
      // jump. With a start position, autoplay is held back here and
      // [_startFrom] positions the player before starting it.
      startAt == null ? configuration : configuration.copyWith(autoPlay: false),
    );
    // Set up here rather than through the constructor, which drops the
    // future: a load that fails — every load made offline — then failed
    // it at the root zone as an unhandled `PlatformException(VideoError)`,
    // which crash reporters record as a crash. The failure itself still
    // arrives as the engine's exception event.
    unawaited(player.setupDataSource(dataSource).catchError((_) {}));
    return player;
  }

  /// Bind everything per-source to [player], now the active engine player,
  /// and announce it. Shared by every load and by a prerender's promotion.
  ///
  /// [onSwap] runs on the same turn as the surfaces' rebind, so whatever it
  /// changes on screen lands in the same frame as the new player.
  Future<void> _activateEngine(
    FastPixPlayerDataSource dataSource,
    BetterPlayerController player, {
    VoidCallback? onSwap,
  }) async {
    // Both branches above replaced the player, so any fullscreen overlay the
    // host registered is still pointing at the previous one.
    _rebindFullscreenOverlay();
    // An adopted player is already playing and may send no event for a while.
    _bindPositionFeed();
    // Its captions are sized for where it is drawn, which only this
    // controller knows.
    final subtitles = player.betterPlayerConfiguration.subtitlesConfiguration;
    if (subtitles is FastPixSubtitlesConfiguration) {
      subtitles.isCompact = () => _subtitlesCompact(player);
    }
    _setupEventListeners();
    // A new player, warmed ones included, knows nothing of the codec, set or
    // automatic, and the list follows the codec it plays.
    unawaited(_applyPreferredCodec(player));
    // The saved languages apply as soon as the tracks are known, before the
    // first frame, rather than on the first progress tick of playback.
    _startTrackWatch();
    // A controller initialized again after disposal, or with listeners added
    // through [eventManager] directly, starts observing here.
    _syncListenerWatchers();
    _lifecycleManager.attach();
    // Hold the playback audio category from the start of every source, not
    // only when PiP opens, and through our own plugin rather than the engine's
    // per-player `setMixWithOthers` — which answers with a
    // MissingPluginException when called before the platform player is
    // registered, as it is here. See [FastPixAudioSession].
    unawaited(_pipManager.applyAudioSession());
    await _applySecureScreen(dataSource);
    _currentState = FastPixPlayerState.ready;

    // Last, so anything that re-reads the controller on this signal — a mounted
    // view rebinding to the new engine player — sees a fully built source.
    onSwap?.call();
    _sourceGeneration.value++;
    _eventManager.emit(FastPixPlayerReadyEvent(timestamp: DateTime.now()));

    // After ready, and unawaited: a spritesheet must never delay playback.
    // `_configuration` rather than the argument, since it is the one that is
    // never null, with any [setSpritesheetConfiguration] override applied.
    unawaited(
      _spritesheetManager.load(
        dataSource,
        _withSpritesheetOverride(_configuration),
      ),
    );
  }

  /// Release the engine player this controller holds, if any.
  ///
  /// `forceDispose` is required, not defensive: a player adopted from
  /// [FastPixPreloadManager] was built with `autoDispose: false`, so an
  /// ordinary `dispose()` on it returns immediately and releases nothing —
  /// leaking its decoder, and its MediaDrm session for protected content.
  void _releaseEngine() {
    final player = _betterPlayerController;
    if (player == null) return;
    // The listeners have to come off before the player goes away, or they keep
    // delivering events into a disposed engine controller.
    player.removeEventsListener(_onPlayerEvent);
    // The overlay is registered against the player, not against this
    // controller, so it has to be released with it.
    fastPixFullscreenOverlays[player] = null;
    player.dispose(forceDispose: true);
    _betterPlayerController = null;
    // All three describe the player just released.
    _unbindPositionFeed();
    _stopLoopSeekWatch();
    _loopSeekGuard.reset();
    _bufferingGuard.reset();
  }

  /// Everything that describes the source being replaced, cleared in one place.
  ///
  /// Shared by first initialization and every later source change, because the
  /// list is exactly what is easy to get wrong: a second code path would have
  /// to re-derive all of it, and the analytics entry below fails silently.
  void _resetForNewSource() {
    // A new source is a new attempt: nothing from the previous one may leak
    // into it, or a retry with corrected credentials keeps reporting the old
    // failure.
    _lastError = null;
    _lastDrmError = null;
    _errorModel = null;
    _isEndedCalled = false;
    _lastEndedAt = null;
    _lastSeekAt = null;
    _announcedCodec = null;
    // A different video has different intrinsic dimensions.
    _lastVideoSourceWidth = 0;
    _lastVideoSourceHeight = 0;

    // The analytics fix, and the reason this list is shared.
    //
    // `validTransitions` terminates the sequence at `ended` and at `error`. A
    // source change that does not reopen it leaves every later event refused
    // by [_tryDispatch]: the video plays perfectly and reports nothing, with no
    // exception and no log. One line, and it looks like bookkeeping.
    _lastDispatchedEvent = null;

    // Segments belong to the source that declared them, so the previous
    // source's are dropped and any control on screen is hidden before the new
    // source's are installed.
    _skipManager.resetForNewSource();

    // The previous source's spritesheet goes, and any retry for it stops.
    _spritesheetManager.resetForNewSource();

    // Custom-UI state is per-source: a new source starts at normal speed, with
    // no scrub in flight and its track-ready signals not yet fired.
    _rateManager.resetForNewSource();
    _scrubController.resetForNewSource();
    _qualityManager.resetForNewSource();
    _pipManager.resetForNewSource();
    _lastPipVideoSize = null;
    _lifecycleManager.resetForNewSource();
    // A new source cannot be mid-churn, and must not inherit a settle timer
    // that would dispatch the previous source's transport state.
    _transportSettleTimer?.cancel();
    _transportSettleTimer = null;
    _lastTransportAt = null;
    _lastTransportKind = null;
    _transportFlipStreak = 0;
    _qualityTracksReady = false;
    _subtitleTracksReady = false;
    _announcedSubtitleTracks = null;
    _announcedAudioTracks = null;
    // A choice made for the previous video does not hold for this one: it
    // starts in the saved languages again.
    _audioChosenForSource = false;
    _subtitleChosenForSource = false;
    _initialAudioApplied = false;
    _initialSubtitleApplied = false;
    // The next source's load starts its own.
    _stopTrackWatch();
    // A choice kept across a reload is set after the reload's own reset, so
    // this clears only one meant for a source that has since been replaced.
    _pendingSubtitleRestore = null;
  }

  /// Close the previous source's metrics session and open one for [dataSource].
  ///
  /// Each source is an independent playback session, so measurements for one
  /// are never attributed to another. A teardown failure is swallowed: a beacon
  /// flush that throws on its way out must not stop the next source loading.
  Future<void> _recycleMetricsSession(
    FastPixPlayerDataSource dataSource,
    FastPixPlayerConfiguration? configuration,
  ) async {
    final previous = _fastPixMetrics;
    _fastPixMetrics = null;
    _metricsViewBegun = false;
    if (previous != null) {
      try {
        await previous.dispose(true);
      } catch (_) {}
    }

    final workspaceId = configuration?.workSpaceId;
    final beaconUrl = configuration?.beaconUrl;
    final viewerId = configuration?.viewerId;
    final video = dataSource.videoData;
    final customData = dataSource.customData;

    _dataSource = dataSource;
    _configuration =
        configuration ??
        FastPixPlayerConfiguration(
          workspaceId ?? '',
          viewerId ?? '',
          beaconUrl ?? '',
        );

    final observer = FastPixMetricsObserver(this, dataSource);
    _metricsObserver = observer;
    _fastPixMetrics =
        FastPixMetricsBuilder()
            .setPlayerObserver(observer)
            .setMetricsConfiguration(
              MetricsConfiguration(
                workspaceId: workspaceId,
                beaconUrl: beaconUrl,
                viewerId: viewerId,
                videoData: VideoData(
                  videoTitle: video?.title ?? na,
                  videoId: video?.videoId ?? na,
                  videoSourceUrl: dataSource.url,
                  videoThumbnail: video?.thumbnailUrl ?? na,
                  fpPlaybackId: dataSource.playbackId,
                ),
                playerData: PlayerData(fastPixPlayerName, fastPixSdkVersion),
                customData: fastPixMetricsCustomData(customData),
              ),
            )
            .build();
  }

  /// Wall clock from [initialize] to the first frame actually rendered.
  ///
  /// Started at `initialize()` rather than at widget mount, because mount
  /// happens after the work being measured and would flatter every number.
  Stopwatch? _playStartClock;

  /// Whether the player in use came from [FastPixPreloadManager].
  ///
  /// Reported alongside the timing, because a warm start and a cold start are
  /// not comparable numbers and averaging them together hides the entire
  /// effect being measured.
  bool _startedFromWarmPlayer = false;

  bool _firstFrameReported = false;

  /// Log the tap-to-first-frame time, once per source.
  ///
  /// Fired from the progress tick because that is the first signal that media
  /// is genuinely advancing — `initialized` only says the player accepted the
  /// source, which on an adopted player already happened during the warm.
  void _reportFirstFrameOnce() {
    if (_firstFrameReported) return;
    final clock = _playStartClock;
    if (clock == null) return;

    final position =
        _betterPlayerController?.videoPlayerController?.value.position;
    // A progress tick at position zero is the player reporting for duty, not a
    // rendered frame.
    if (position == null || position <= Duration.zero) return;

    _firstFrameReported = true;
    clock.stop();
    // The navigation target is prerendered from here.
    _maybeAutoPrerender();

    final drm = _dataSource?.drmEnabled ?? false;
    FastPixWarmLog.preload(
      'FIRST FRAME in ${clock.elapsedMilliseconds}ms  '
      'drm=$drm  start=${_startedFromWarmPlayer ? "WARM (adopted)" : "COLD"}',
      playbackId: _dataSource?.playbackId,
    );
  }

  /// Whether this controller turned FLAG_SECURE on.
  ///
  /// Tracked so [dispose] only clears a flag this controller set. Clearing it
  /// unconditionally would re-enable screenshots for a host app that had set
  /// the flag itself for its own reasons.
  bool _secureScreenApplied = false;

  /// Block screenshots and screen recording for DRM playback.
  ///
  /// Android only. The flag belongs to the Activity window, so it covers the
  /// whole app while playback lasts — see
  /// [FastPixPlayerDrmConfiguration.secureScreen], which turns this off.
  ///
  /// Best effort: a window flag that cannot be set is not a reason to fail
  /// playback that is otherwise ready, so failures are reported as an event
  /// rather than thrown.
  Future<void> _applySecureScreen(FastPixPlayerDataSource dataSource) async {
    if (!Platform.isAndroid) return;

    // A source that does not want the flag *clears* it, rather than returning
    // and leaving whatever the previous source set.
    //
    // This runs on every source change, and one controller now plays many
    // sources in place — a playlist advance, or the demo's up-next rail. So
    // DRM followed by clear content used to leave the window flagged for the
    // rest of the session: screenshots stayed blocked across the whole app,
    // for videos that never needed it, with only disposal to undo it. Nothing
    // errors, nothing logs, and the flag is invisible until someone tries to
    // take a screenshot.
    final wantsSecureScreen =
        dataSource.drmEnabled &&
        dataSource.drmConfiguration?.secureScreen == true;
    if (!wantsSecureScreen) {
      await _clearSecureScreen();
      return;
    }

    // Already on, from the previous source. Setting it twice is harmless, but
    // the flag is the Activity's and a redundant platform call on every
    // playlist advance is not.
    if (_secureScreenApplied) return;

    try {
      await FlutterWindowManagerPlus.addFlags(
        FlutterWindowManagerPlus.FLAG_SECURE,
      );
      _secureScreenApplied = true;
    } catch (error) {
      _eventManager.emit(
        FastPixPlayerErrorEvent(
          timestamp: DateTime.now(),
          message: 'Could not block screen capture for this DRM stream: $error',
        ),
      );
    }
  }

  /// Release FLAG_SECURE if this controller set it.
  Future<void> _clearSecureScreen() async {
    if (!_secureScreenApplied) return;
    _secureScreenApplied = false;
    try {
      await FlutterWindowManagerPlus.clearFlags(
        FlutterWindowManagerPlus.FLAG_SECURE,
      );
    } catch (_) {
      // Leaving the flag set is safer than throwing while tearing down: the
      // host app can still clear it, and playback is already finished.
    }
  }

  /// Bring an adopted player up to playback settings.
  ///
  /// Only these two can be applied after the fact. Everything else —
  /// controls, `fit`, aspect ratio, screen sleep — was already applied at warm
  /// time through [buildBetterPlayerConfiguration], because
  /// [BetterPlayerController.betterPlayerConfiguration] is a final field and
  /// cannot be replaced now. That is what the fingerprint check in
  /// [FastPixPreloadManager.consume] exists to guarantee.
  void _adoptPreloadedController(
    BetterPlayerController controller,
    BetterPlayerConfiguration configuration,
    Duration? startAt,
  ) {
    unawaited(controller.setLooping(_dataSource?.loop ?? false));
    if (startAt != null) {
      unawaited(_startFrom(controller, startAt, play: configuration.autoPlay));
    } else if (configuration.autoPlay) {
      unawaited(controller.play());
    }
  }

  /// Apply the stored playback speed and volume to [player], a new source.
  ///
  /// Both belong to the controller, not to a source, so a playlist next or
  /// previous, an automatic advance and a new `setDataSource` keep them.
  /// Nothing is emitted: neither has changed.
  ///
  /// The volume is set at once as well, so a muted viewer hears nothing while
  /// the player starts — the engine applies a volume set before it is created.
  /// The engine applies no speed until it is set on a ready player, so both
  /// are applied again once [player] is initialized.
  Future<void> _applyStoredPlaybackSettings(
    BetterPlayerController player,
  ) async {
    bool current() => !_disposed && identical(_betterPlayerController, player);
    // A previous source still waiting to load is abandoned: it never will, and
    // its listener must not stay on a discarded player.
    _cancelSettingsWait?.call();
    try {
      final loading = player.videoPlayerController?.value.initialized != true;
      if (loading && !await _applyVolumeUntilReady(player)) return;
      if (!current()) return;
      await _rateManager.applyTo(player);
      if (!current()) return;
      await _volumeManager.applyTo(player);
      if (!current()) return;
      await _limitForwardBuffer(player, current);
    } catch (_) {
      // A player released while this ran. Speed and volume are never a
      // playback error.
    }
  }

  /// On iOS, keep [player] - the playing one, its source initialized - to
  /// [fastPixPlayingForwardBuffer] ahead, so a lower quality shows within
  /// seconds instead of after most of the video. Each source is a new native
  /// item, which starts unlimited, so this runs for every one. Its view can
  /// mount just after initialization, so a miss is retried once.
  Future<void> _limitForwardBuffer(
    BetterPlayerController player,
    bool Function() current,
  ) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    final textureId = fastPixEngineTextureId(player);
    if (textureId == null) return;
    if (await fastPixSetForwardBuffer(textureId, fastPixPlayingForwardBuffer)) {
      return;
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    if (!current()) return;
    await fastPixSetForwardBuffer(textureId, fastPixPlayingForwardBuffer);
  }

  /// Apply the stored volume to [player], still loading, and wait until it is
  /// initialized: true once it is, false if it failed or the wait was
  /// abandoned through [_cancelSettingsWait] (a newer source, or disposal).
  Future<bool> _applyVolumeUntilReady(BetterPlayerController player) async {
    final settled = Completer<bool>();
    void onEvent(BetterPlayerEvent event) {
      if (settled.isCompleted) return;
      final type = event.betterPlayerEventType;
      if (type == BetterPlayerEventType.initialized) {
        settled.complete(true);
      } else if (type == BetterPlayerEventType.exception) {
        settled.complete(false);
      }
    }

    void cancel() {
      if (!settled.isCompleted) settled.complete(false);
    }

    // Listening before anything is awaited, so the event is never missed.
    player.addEventsListener(onEvent);
    _cancelSettingsWait = cancel;
    try {
      await _volumeManager.applyTo(player);
      return await settled.future;
    } finally {
      player.removeEventsListener(onEvent);
      if (identical(_cancelSettingsWait, cancel)) _cancelSettingsWait = null;
    }
  }

  /// [source]'s start position, or null when it starts at the beginning.
  static Duration? _startPositionOf(FastPixPlayerDataSource source) {
    final startAt = source.startAt;
    return startAt == null || startAt <= Duration.zero ? null : startAt;
  }

  /// Position [player] at [position] once it is initialized, and only then
  /// start it when [play] is set — so the first frame shown is the one at
  /// [position], never the opening of the video.
  ///
  /// A warmed player is initialized already and is sought at once; a fresh
  /// one is waited for. A player that fails, or is replaced or disposed
  /// before it is ready, is left alone.
  Future<void> _startFrom(
    BetterPlayerController player,
    Duration position, {
    required bool play,
  }) async {
    if (player.isVideoInitialized() != true) {
      final settled = Completer<void>();
      void onEvent(BetterPlayerEvent event) {
        final type = event.betterPlayerEventType;
        if (type == BetterPlayerEventType.initialized ||
            type == BetterPlayerEventType.exception) {
          if (!settled.isCompleted) settled.complete();
        }
      }

      player.addEventsListener(onEvent);
      await settled.future;
      player.removeEventsListener(onEvent);
    }
    bool current() =>
        !_disposed &&
        identical(_betterPlayerController, player) &&
        player.isVideoInitialized() == true;
    if (!current()) return;
    try {
      await player.seekTo(position);
    } catch (_) {
      // A failed seek still plays, from wherever the player is.
    }
    if (play && current()) await player.play();
  }

  /// Wraps the player on the way into the fullscreen route.
  ///
  /// Fullscreen is a separate route that better_player builds itself, holding
  /// nothing but the player: anything stacked over the player by the host —
  /// the cast button, for one — lives in the page tree left behind, so it
  /// cannot follow. This hook is the way back in. Set by [FastPixPlayer] while
  /// it is mounted and cleared when it goes.
  ///
  /// Stored against the underlying player rather than in a plain field,
  /// because the route builder baked into the configuration is a top-level
  /// function — see [fastPixFullscreenOverlays]. That indirection is what lets
  /// an adopted, preloaded player still show the overlay: its configuration
  /// was fixed at warm time, long before this controller existed.
  Widget Function(Widget player)? get fullscreenOverlayBuilder =>
      _fullscreenOverlayBuilder;

  set fullscreenOverlayBuilder(Widget Function(Widget player)? builder) {
    _fullscreenOverlayBuilder = builder;
    final player = _betterPlayerController;
    if (player != null) fastPixFullscreenOverlays[player] = builder;
  }

  Widget Function(Widget player)? _fullscreenOverlayBuilder;

  /// Re-point the overlay at whichever player this controller now owns.
  ///
  /// Needed because adoption swaps the underlying player after the host has
  /// already handed over its builder: without this the overlay would stay
  /// registered against a player that has been discarded, and fullscreen on a
  /// warm start would come up bare.
  void _rebindFullscreenOverlay() {
    final player = _betterPlayerController;
    final builder = _fullscreenOverlayBuilder;
    if (player != null && builder != null) {
      fastPixFullscreenOverlays[player] = builder;
    }
  }

  /// Create BetterPlayerConfiguration from FastPix configuration
  ///
  /// Delegates to [buildBetterPlayerConfiguration]. The builder lives in
  /// `utils/fastpix_better_player_configuration.dart` so that the preload path
  /// can construct a *warmed* controller with exactly these settings:
  /// [BetterPlayerController.betterPlayerConfiguration] is a final field, so a
  /// player warmed with different settings keeps them for its entire life and
  /// nothing at adoption time can correct it. One builder, both paths.
  BetterPlayerConfiguration _createBetterPlayerConfiguration() =>
      buildBetterPlayerConfiguration(
        configuration: _configuration,
        dataSource: _dataSource,
      );

  /// Setup event listeners
  ///
  /// One handler for every platform. There used to be two — `_onPlayerEvent`
  /// and an `_oniOSPlayerEvent` that differed by eight lines of seek debounce
  /// inside eighty-five otherwise identical ones. Two copies of a `switch` is
  /// two places to change, and the platforms drift the first time only one of
  /// them is edited; the debounce is now a guard inside the single `seekTo`
  /// case instead.
  void _setupEventListeners() {
    _betterPlayerController?.addEventsListener(_onPlayerEvent);
  }

  // Player dimensions
  double _playerWidth = 0.0;
  double _playerHeight = 0.0;

  /// Last non-zero intrinsic size reported by the platform player.
  ///
  /// The metrics SDK divides the player size by the video size to work out
  /// view scaling, with no guard against a zero denominator: a zero here
  /// produces Infinity or NaN and its `toInt()` throws on every pulse event.
  ///
  /// The platform player reports a zero size whenever its render surface is
  /// gone — which is exactly what happens while casting, since the local
  /// player is removed from the widget tree. The intrinsic size of the video
  /// has not actually changed at that point, so the last known value is the
  /// truthful answer and zero is the lie.
  int _lastVideoSourceWidth = 0;
  int _lastVideoSourceHeight = 0;

  PlayerEvent? _lastDispatchedEvent;
  bool _isEndedCalled = false;
  DateTime? _lastEndedAt;

  /// Set by [dispose] so an event still in flight cannot reach the platform
  /// player after it has been torn down.
  bool _disposed = false;

  void _tryDispatch(
    PlayerEvent next,
    Function eventBuilder, {
    BetterPlayerEvent? event,
    ErrorModel? errorModel,
  }) {
    final allowed = validTransitions[_lastDispatchedEvent] ?? {};
    // Errors must never be swallowed by the transition table: a failure can
    // arrive in any state (a DRM license rejection typically lands right after
    // `play` or `buffered`, neither of which lists `error` as a transition).
    final isAllowed =
        allowed.contains(next) ||
        (next == PlayerEvent.error &&
            _lastDispatchedEvent != PlayerEvent.error);
    // Invalid transitions are ignored.
    if (!isAllowed) return;

    if (_lastDispatchedEvent == PlayerEvent.ended && next == PlayerEvent.play) {
      return;
    }
    if (next == PlayerEvent.variantChanged) {
      _handleChangedTrackEvent(event!);
      return;
    }
    if (next == PlayerEvent.error) {
      // Metrics read the error through getPlayerError() while dispatching,
      // so it has to be set before dispatchEvent below.
      _errorModel =
          errorModel ??
          ErrorModel(
            event?.parameters?['exception'] ?? _unknownErrorMessage,
            event?.parameters?['source'] ?? '503',
          );
    }
    _emitDispatched(next, eventBuilder);
  }

  /// Send something to metrics, swallowing both a synchronous throw and a
  /// rejected future. Measurement is never a reason to fail playback.
  void _beacon(Future<void>? Function() send) {
    try {
      final pending = send();
      if (pending != null) unawaited(pending.catchError((_) {}));
    } catch (_) {}
  }

  /// Beacon the transition to metrics, then emit the built event to listeners.
  void _emitDispatched(PlayerEvent next, Function eventBuilder) {
    if (next == PlayerEvent.play && !_metricsViewBegun) {
      // The core SDK no longer opens the view on the first play by itself.
      _metricsViewBegun = true;
      _beacon(() => _fastPixMetrics?.dispatchEvent(PlayerEvent.playerReady));
      _beacon(() => _fastPixMetrics?.dispatchEvent(PlayerEvent.viewBegin));
    }
    // A failing metrics beacon must never suppress the player's own events,
    // least of all the error ones. The beacon is asynchronous, so a synchronous
    // catch is not enough: an unreachable endpoint rejects its future long
    // after this returns, and an unhandled rejection is an app-level crash in
    // release mode for something the viewer cannot see.
    _beacon(() => _fastPixMetrics?.dispatchEvent(next));
    _lastDispatchedEvent = next;
    final emitted = eventBuilder();
    if (emitted is FastPixPlayerErrorEvent) {
      // Retained so a widget mounted after the failure can still render it.
      _lastError = emitted;
      _currentState = FastPixPlayerState.error;
    }
    _eventManager.emit(emitted);
    if (next == PlayerEvent.playing) {
      _isEndedCalled = false;
    }
  }

  /// Record a DRM failure and emit it to `error` listeners
  void _handleDrmException(FastPixDrmException exception) {
    _lastDrmError = exception;
    _errorModel = ErrorModel(exception.message, exception.code);
    _currentState = FastPixPlayerState.error;
    final event = FastPixPlayerDrmErrorEvent.fromException(
      exception,
      timestamp: DateTime.now(),
    );
    _lastError = event;
    _eventManager.emit(event);
  }

  /// Handle a playback exception from the platform player.
  ///
  /// On a DRM protected source the raw platform error is classified into a
  /// [FastPixDrmException] so listeners get an actionable cause instead of an
  /// opaque `CoreMediaErrorDomain` / `DrmSession` string.
  void _handlePlaybackException(BetterPlayerEvent event) {
    final rawError = event.parameters?['exception']?.toString();
    final drmEnabled = _dataSource?.drmEnabled ?? false;

    // Given only the set codec's renditions on a device without a decoder for
    // it, the player fails to decode them: its error is reported as that,
    // with the player's own text kept as the underlying error.
    if (_codecDecoderMissing &&
        _preferredCodec != null &&
        !_looksOffline(rawError)) {
      _failForCodec(
        FastPixCodecErrorCode.decoderUnavailable,
        underlyingError: rawError,
        event: event,
      );
      return;
    }

    // Armed before the error is classified, so it is still reported as the
    // error it is — the retry is in addition to that, not instead of it.
    if (_looksOffline(rawError)) {
      _armOfflineRetry();
    } else if (_isOpaqueSourceError(rawError)) {
      unawaited(_armOfflineRetryIfOffline());
    }

    if (FastPixDrmErrorClassifier.isDrmError(
      rawError,
      drmEnabled: drmEnabled,
    )) {
      // A DRM failure on a source with no DRM configuration means the media is
      // protected and playback was never set up for it.
      final exception =
          drmEnabled
              ? FastPixDrmErrorClassifier.toException(
                rawError,
                playbackId: _dataSource?.playbackId,
              )
              : FastPixDrmException(
                FastPixDrmErrorCode.configurationMissing,
                FastPixDrmErrorClassifier.describe(
                  FastPixDrmErrorCode.configurationMissing,
                ),
                playbackId: _dataSource?.playbackId,
                underlyingError: rawError,
              );
      _lastDrmError = exception;
      _currentState = FastPixPlayerState.error;
      _tryDispatch(
        PlayerEvent.error,
        event: event,
        errorModel: ErrorModel(exception.message, exception.code),
        () => FastPixPlayerDrmErrorEvent.fromException(
          exception,
          timestamp: DateTime.now(),
        ),
      );
      return;
    }

    _tryDispatch(
      PlayerEvent.error,
      event: event,
      () => FastPixPlayerErrorEvent(
        timestamp: DateTime.now(),
        message: rawError ?? _unknownErrorMessage,
        // `better_player_plus` only ever sends an `exception` parameter, so
        // there is no platform code to report here. The player's own error
        // text is opaque by design: ExoPlayer collapses a missing playback ID,
        // an expired token and a rejected DRM license into the same
        // `Source error`. Call [diagnosePlayback] to recover the real cause.
        code: null,
      ),
    );
  }

  /// Explain a playback failure by probing the FastPix endpoints directly.
  ///
  /// The platform players report every load failure as the same opaque error,
  /// so this re-requests the manifest and, for DRM sources, the license and
  /// certificate endpoints, and reports the HTTP status each returns. That
  /// separates a bad playback ID (manifest 404) from an expired playback token
  /// (manifest 403) from a rejected DRM token (license 401/403).
  ///
  /// Returns `null` when no data source has been set.
  Future<FastPixPlaybackDiagnosis?> diagnosePlayback() async {
    final dataSource = _dataSource;
    if (dataSource == null) return null;

    final drm = dataSource.drmConfiguration;
    final String manifestUrl;
    try {
      manifestUrl = dataSource.url;
    } on FastPixDrmException {
      // The configuration is invalid, which is already the diagnosis.
      return null;
    }

    return FastPixPlaybackDiagnostics.diagnose(
      manifestUrl: manifestUrl,
      licenseUrl: drm?.licenseUrl(dataSource.playbackId),
      certificateUrl: drm?.certificateUrl(dataSource.playbackId),
      headers: dataSource.headers,
      drmConfigured: dataSource.drmEnabled,
    );
  }

  DateTime? _lastSeekAt;

  /// How close together two `seekTo` events must be to count as one drag.
  ///
  /// Named because the value used to disagree with the comment beside it: the
  /// comment said 200ms while the code compared against 500.
  static const Duration _seekBurstWindow = Duration(milliseconds: 500);

  /// Advance the state machine on a progress tick.
  ///
  /// Each check is evaluated against the event dispatched by the preceding
  /// one, so the order of these blocks is significant.
  void _handleProgressTick() {
    _reportFirstFrameOnce();
    _metricsObserver?.capture();
    updatePlayerDimensions();
    _reportVideoShapeToPip();
    if (_lastDispatchedEvent == PlayerEvent.buffering) {
      _tryDispatch(
        PlayerEvent.buffered,
        () => FastPixPlayerBufferedEvent(timestamp: DateTime.now()),
      );
    }
    if (_lastDispatchedEvent == PlayerEvent.seeking) {
      _tryDispatch(
        PlayerEvent.seeked,
        () => FastPixPlayerSeekedEvent(timestamp: DateTime.now()),
      );
    }
    if (_lastDispatchedEvent == PlayerEvent.seeked) {
      _tryDispatch(
        PlayerEvent.play,
        () => FastPixPlayerPlayEvent(timestamp: DateTime.now()),
      );
    }
    if (_lastDispatchedEvent == PlayerEvent.play) {
      _tryDispatch(
        PlayerEvent.playing,
        () => FastPixPlayerPlayingEvent(timestamp: DateTime.now()),
      );
    }

    // Custom-UI additions. Side-effect free with respect to the state machine
    // above: they only publish a snapshot and emit one-shot track-ready events.
    _detectTrackReadiness();
    unawaited(_announceCodec());
    // Skip detection rides this tick rather than a timer of its own: the tick
    // already fires during playback and already carries a position, and its
    // cadence is the resolution at which a skip control needs to appear. It is
    // also where deferred validation lands — the fourth one-shot latch of the
    // same shape as [_detectTrackReadiness].
    _skipManager.evaluate(
      position: getCurrentPosition() ?? Duration.zero,
      duration: getTotalDuration(),
    );
    _emitPlaybackState();
    _maybeAutoPrerender();
  }

  /// How close together an alternating play/pause pair has to arrive to count
  /// towards the churn streak.
  static const Duration _transportChurnWindow = Duration(milliseconds: 400);

  /// How many back-to-back flips it takes before they are read as engine churn
  /// rather than as a viewer working the button. Three inside
  /// [_transportChurnWindow] is already past what a finger can do, and the
  /// stall loop does thousands, so the first flips of a real interaction are
  /// never delayed.
  static const int _transportChurnStreak = 3;

  DateTime? _lastTransportAt;
  PlayerEvent? _lastTransportKind;
  int _transportFlipStreak = 0;
  Timer? _transportSettleTimer;

  /// Handle the engine's own `play`/`pause` events.
  ///
  /// Two things happen here that the bare `_tryDispatch` calls this replaced
  /// did not do, both additive to the analytics dispatch itself:
  ///
  /// 1. The custom-UI snapshot is published. Progress ticks stop when playback
  ///    does, and they were [playbackStateStream]'s only feed, so a pause left
  ///    the last `isPlaying: true` snapshot standing and a bound play/pause
  ///    button kept its pause icon until playback resumed.
  /// 2. A sustained run of alternating events is held back. iOS posts
  ///    play/pause from its `rate` KVO (`BetterPlayer.swift:271`) and can trade
  ///    thousands of them when the OS suspends a backgrounded player and the
  ///    engine's stall handler restarts it (`:286`) — enough to saturate the
  ///    analytics dispatcher (the "Using OverFlow queue" flood) and wedge the
  ///    UI. Suppression needs [_transportChurnStreak] flips to engage, so a
  ///    viewer's taps are reported immediately, and the settle timer reports
  ///    whichever state the churn ended on, so no transition is lost.
  void _handleTransportEvent(PlayerEvent kind) {
    final now = DateTime.now();
    final last = _lastTransportAt;
    final flipped =
        last != null &&
        _lastTransportKind != kind &&
        now.difference(last) < _transportChurnWindow;
    _transportFlipStreak = flipped ? _transportFlipStreak + 1 : 0;
    _lastTransportAt = now;
    _lastTransportKind = kind;

    if (_transportFlipStreak >= _transportChurnStreak) {
      // Report only where the churn settles, once it stops.
      _transportSettleTimer?.cancel();
      _transportSettleTimer = Timer(_transportChurnWindow, () {
        _transportSettleTimer = null;
        _transportFlipStreak = 0;
        if (_disposed) return;
        _dispatchTransportEvent(_lastTransportKind ?? kind);
      });
      return;
    }

    _transportSettleTimer?.cancel();
    _transportSettleTimer = null;
    _dispatchTransportEvent(kind);
  }

  void _dispatchTransportEvent(PlayerEvent kind) {
    if (kind == PlayerEvent.play) {
      _tryDispatch(
        PlayerEvent.play,
        () => FastPixPlayerPlayEvent(timestamp: DateTime.now()),
      );
    } else {
      _tryDispatch(
        PlayerEvent.pause,
        () => FastPixPlayerPauseEvent(timestamp: DateTime.now()),
      );
    }
    _emitPlaybackState();
  }

  /// Emit the end-of-playback pair, ignoring the duplicate `finished` events
  /// the platform players deliver within two seconds of each other.
  void _handleFinished() {
    final now = DateTime.now();
    if (_lastEndedAt != null && now.difference(_lastEndedAt!).inSeconds < 2) {
      return;
    }
    _lastEndedAt = now;
    if (!_isEndedCalled) {
      _isEndedCalled = true;
      _lastEndedAt = now;
      _tryDispatch(
        PlayerEvent.pause,
        () => FastPixPlayerPauseEvent(timestamp: DateTime.now()),
      );
      _tryDispatch(
        PlayerEvent.ended,
        () => FastPixPlayerFinishedEvent(timestamp: DateTime.now()),
      );
      // Inside the de-duplication, so the platform reporting completion twice
      // for the same item — which both platforms do — advances the playlist
      // exactly once.
      if (!_handlePlaylistCompletion()) {
        // The engine marks the end as paused on the Dart side only. On iOS it
        // builds its AVPlayer with `actionAtItemEnd = .none`, which keeps the
        // rate at 1 past the end, so iOS still counted the app as playing and
        // the lock screen showed a play state the player no longer had.
        // The video player's own pause, not the engine's: that one announces
        // a second pause after the one dispatched above.
        unawaited(
          _betterPlayerController?.videoPlayerController
              ?.pause()
              .catchError((_) {}),
        );
      }
      // Playback has stopped, so progress ticks have too: publish the final
      // snapshot here or a bound control keeps its "playing" icon at the end
      // of the media.
      _emitPlaybackState();
    }
  }

  /// Close out whatever was in flight before the seek, then report the seek.
  void _handleSeekTo() {
    if (_lastDispatchedEvent == PlayerEvent.seeking) {
      _tryDispatch(
        PlayerEvent.seeked,
        () => FastPixPlayerSeekedEvent(timestamp: DateTime.now()),
      );
    }
    if (_lastDispatchedEvent == PlayerEvent.buffering) {
      _tryDispatch(
        PlayerEvent.buffered,
        () => FastPixPlayerBufferedEvent(timestamp: DateTime.now()),
      );
    }
    _tryDispatch(
      PlayerEvent.pause,
      () => FastPixPlayerPauseEvent(timestamp: DateTime.now()),
    );
    _tryDispatch(
      PlayerEvent.seeking,
      () => FastPixPlayerSeekingEvent(timestamp: DateTime.now()),
    );
    // A seek made while paused produces no progress tick, so a bound seekbar
    // would sit at the old position until playback resumed.
    _emitPlaybackState();
  }

  void _onPlayerEvent(BetterPlayerEvent event) {
    if (_disposed) return;
    _bindPositionFeed();
    switch (event.betterPlayerEventType) {
      case BetterPlayerEventType.play:
        _handleTransportEvent(PlayerEvent.play);
        break;

      case BetterPlayerEventType.setVolume:
        // Includes the default controls' mute button and volume slider, which
        // call the engine directly: the volume state follows them.
        final level = event.parameters?['volume'];
        if (level is num) _volumeManager.onEngineVolume(level.toDouble());
        break;

      case BetterPlayerEventType.progress:
        _handleProgressTick();
        _manifestSubtitlePrefetch.reconcile();
        break;

      case BetterPlayerEventType.finished:
        _handleFinished();
        break;

      case BetterPlayerEventType.changedTrack:
        _tryDispatch(
          PlayerEvent.variantChanged,
          event: event,
          () => FastPixPlayerFinishedEvent(timestamp: DateTime.now()),
        );
        break;

      case BetterPlayerEventType.bufferingStart:
        _bufferingGuard.onBufferingStart(getCurrentPosition() ?? Duration.zero);
        _tryDispatch(
          PlayerEvent.buffering,
          () => FastPixPlayerBufferingEvent(timestamp: DateTime.now()),
        );
        // A stall produces no progress tick, so a bound loader would never
        // learn the video stopped.
        _emitPlaybackState();
        break;

      case BetterPlayerEventType.bufferingEnd:
        _tryDispatch(
          PlayerEvent.buffered,
          () => FastPixPlayerBufferedEvent(timestamp: DateTime.now()),
        );
        // Nor does a paused video recovering, which would leave the loader up.
        _emitPlaybackState();
        break;

      case BetterPlayerEventType.pause:
        _handleTransportEvent(PlayerEvent.pause);
        break;

      case BetterPlayerEventType.seekTo:
        // One viewer seek arrives as a burst of `seekTo` events, so a single
        // drag would otherwise dispatch a stream of seeking/seeked pairs into
        // analytics. Collapsed to the first of each burst.
        //
        // Both platforms, not just iOS. The engine's own progress bar seeks on
        // every `onHorizontalDragUpdate`, so Android produces the same burst —
        // measured at dozens of pause/seeking/seeked/play cycles for one drag,
        // every one of them a metrics beacon describing a seek the viewer did
        // not make.
        final now = DateTime.now();
        if (_lastSeekAt != null &&
            now.difference(_lastSeekAt!) < _seekBurstWindow) {
          return;
        }
        _lastSeekAt = now;
        _handleSeekTo();
        break;

      case BetterPlayerEventType.exception:
        _handlePlaybackException(event);
        break;

      // Every way a subtitle gets selected — the API, the engine's own menu,
      // the default at start — ends here.
      case BetterPlayerEventType.changedSubtitles:
        _manifestSubtitles.reconcile();
        _manifestSubtitlePrefetch.reconcile();
        break;

      // Picture-in-Picture is no longer sourced from the engine. Its
      // `pipStart`/`pipStop` only ever fire from its own PiP paths, and this
      // SDK does not use them — PiP state arrives on the SDK's own channel
      // instead, so a window the system opened or the viewer dismissed is
      // reported just as reliably as one the app asked for.

      // See the matching cases in the other event handler: bridge the engine's
      // own fullscreen transitions (including the back button) so a custom
      // control's fullscreen button stays in sync. Additive; deduped.
      case BetterPlayerEventType.openFullscreen:
        _emitFullscreen(true);
        break;

      case BetterPlayerEventType.hideFullscreen:
        _emitFullscreen(false);
        break;

      default:
        break;
    }
  }

  /// Play the video
  Future<void> play() async {
    if (await _reloadFailedSource()) return;
    await _betterPlayerController?.play();
  }

  /// Load the current source again when its player has failed, so play is
  /// not a dead button.
  ///
  /// A failed player never plays again — ExoPlayer sits idle until it is
  /// prepared anew and a failed `AVPlayerItem` is failed for good — so after
  /// a failure the network retry did not catch (a WiFi that stayed joined
  /// while its internet dropped reports no change), play did nothing and the
  /// viewer had to load another video and come back.
  Future<bool> _reloadFailedSource() async {
    final failed =
        _betterPlayerController?.videoPlayerController?.value.hasError ?? false;
    final source = _dataSource;
    if (!failed || source == null || _disposed) return false;
    _offlineFailureFor = null;
    final position = getCurrentPosition() ?? Duration.zero;
    debugPrint('FastPix: play on a failed player — reloading '
        '${source.playbackId}');
    await _reloadKeepingSubtitle(
      position > Duration.zero ? source.copyWith(startAt: position) : source,
    );
    if (_disposed) return true;
    // Without autoplay the reload only prepares; the viewer asked to play.
    // With it, the load starts playback itself — after its seek, which a play
    // from here would get ahead of.
    if (!isPlayerAutoPlayOn()) {
      await _betterPlayerController?.play();
    }
    return true;
  }

  /// Pause the video
  Future<void> pause() async {
    await _betterPlayerController?.pause();
  }

  /// Seek to a specific position
  Future<void> seekTo(Duration position) async {
    final player = _betterPlayerController;
    if (player != null) {
      // The engine reports the target clamped to the media, so the guard
      // watches for exactly that.
      final duration = getTotalDuration();
      var target = position < Duration.zero ? Duration.zero : position;
      if (duration != null && target > duration) target = duration;
      final looping = _dataSource?.loop ?? false;
      _loopSeekGuard.onSeek(
        target,
        looping: looping,
        from: getCurrentPosition(),
      );
      _bufferingGuard.reset();
      if (looping) _startLoopSeekWatch();
    }
    await player?.seekTo(position);
  }

  /// Set volume (0.0 to 1.0)
  ///
  /// 0 mutes and anything above it unmutes, so [isMuted] follows. The volume
  /// is kept on the next source.
  ///
  /// A value outside 0.0–1.0 is clamped first — the engine throws on one — so
  /// the player, both volume events and [getCurrentVolume] report the same
  /// level. NaN is ignored.
  Future<void> setVolume(double volume) async {
    if (volume.isNaN) return;
    final clamped = volume.clamp(0.0, 1.0).toDouble();

    // Emit volume changed event
    _eventManager.emit(
      FastPixPlayerVolumeChangedEvent(
        timestamp: DateTime.now(),
        volume: clamped,
      ),
    );
    await _volumeManager.setVolume(clamped);
  }

  /// Get current position
  ///
  /// After a seek on a looping source this is the real playhead once the video
  /// has looped, not the seek target the engine goes on reporting — see
  /// [FastPixLoopSeekGuard].
  Duration? getCurrentPosition() {
    final reported =
        _betterPlayerController?.videoPlayerController?.value.position;
    if (reported == null) return null;
    return _loopSeekGuard.positionFor(reported);
  }

  /// The engine player whose position [_onPositionFeed] is listening to.
  ValueNotifier<VideoPlayerValue>? _positionFeedSource;
  Duration? _positionFeedLast;

  /// Publish the playhead to [playbackStateStream] as often as the engine
  /// reads it (every 300 ms), not only on its progress events.
  ///
  /// Progress events are held to one per 500 ms (`better_player_controller`),
  /// so with a 300 ms read they arrive about every 600 ms: a seekbar stopped
  /// up to 0.9 s short of the end and stayed there after the video looped.
  /// Only the snapshot is published here; the progress tick still does the
  /// heavier work — Now Playing, background audio, Picture-in-Picture.
  ///
  /// Rebinds whenever the engine player changes: a cold player creates its
  /// platform player only once the source is set up.
  void _bindPositionFeed() {
    final video = _betterPlayerController?.videoPlayerController;
    if (identical(video, _positionFeedSource)) return;
    _unbindPositionFeed();
    if (video == null) return;
    _positionFeedSource = video;
    video.addListener(_onPositionFeed);
  }

  void _unbindPositionFeed() {
    _positionFeedSource?.removeListener(_onPositionFeed);
    _positionFeedSource = null;
    _positionFeedLast = null;
  }

  void _onPositionFeed() {
    if (_disposed || _scrubController.isScrubbing) return;
    final position = getCurrentPosition();
    if (position == null || position == _positionFeedLast) return;
    _positionFeedLast = position;
    if (_playbackStateController.isClosed) return;
    _playbackStateController.add(_buildPlaybackState());
  }

  final FastPixLoopSeekGuard _loopSeekGuard = FastPixLoopSeekGuard();
  bool _loopSeekReadInFlight = false;
  Timer? _loopSeekWatch;

  /// How often the real playhead is read while a looping source's seek target
  /// is watched. Its own timer rather than the engine's progress ticks, which
  /// come every 500 ms at best, so the bar reaches the start while the loop is
  /// still buffering there.
  static const Duration _loopSeekWatchInterval = Duration(milliseconds: 200);

  void _startLoopSeekWatch() {
    _loopSeekWatch ??= Timer.periodic(
      _loopSeekWatchInterval,
      (_) => _checkLoopSeek(),
    );
  }

  void _stopLoopSeekWatch() {
    _loopSeekWatch?.cancel();
    _loopSeekWatch = null;
  }

  /// Read the real playhead while the engine is still reporting a looping
  /// source's seek target, and publish at once when the correction starts or
  /// stops. Stops watching once there is nothing left to correct.
  void _checkLoopSeek() {
    final video = _betterPlayerController?.videoPlayerController;
    if (_disposed || video == null) return _stopLoopSeekWatch();
    if (_loopSeekReadInFlight) return;
    if (!_loopSeekGuard.needsRealPosition(video.value.position)) {
      return _stopLoopSeekWatch();
    }
    final generation = _loopSeekGuard.generation;
    _loopSeekReadInFlight = true;
    video.position.then(
      (real) {
        _loopSeekReadInFlight = false;
        if (_disposed ||
            real == null ||
            !identical(video, _betterPlayerController?.videoPlayerController)) {
          return;
        }
        if (_loopSeekGuard.onRealPosition(real, generation)) {
          _emitPlaybackState();
        }
      },
      onError: (Object _) {
        _loopSeekReadInFlight = false;
      },
    );
  }

  /// Get total duration
  Duration? getTotalDuration() {
    return _betterPlayerController?.videoPlayerController?.value.duration;
  }

  /// Emit position changed event (can be called periodically or on significant position changes)
  void emitPositionChangedEvent() {
    final position = getCurrentPosition();
    final duration = getTotalDuration();

    if (position != null && duration != null) {
      _eventManager.emit(
        FastPixPlayerPositionChangedEvent(
          timestamp: DateTime.now(),
          position: position.inMilliseconds,
          duration: duration.inMilliseconds,
        ),
      );
    }
  }

  /// Emit duration changed event
  void emitDurationChangedEvent() {
    final duration = getTotalDuration();

    if (duration != null) {
      _eventManager.emit(
        FastPixPlayerDurationChangedEvent(
          timestamp: DateTime.now(),
          duration: duration.inMilliseconds,
        ),
      );
    }
  }

  /// Check if video is playing
  bool get isPlaying {
    return _betterPlayerController?.isPlaying() ?? false;
  }

  /// Check if video is paused
  bool get isPaused {
    return _currentState == FastPixPlayerState.paused;
  }

  /// Check if video is finished
  bool get isFinished {
    return _currentState == FastPixPlayerState.finished;
  }

  /// The player box's shape, as last reported by the widget drawing it.
  ///
  /// Kept so the calls that pass no shape — the progress tick recomputes the
  /// default size on every tick — size to the same box the widget draws.
  double _playerAspectRatio = kFastPixDefaultAspectRatio;

  /// Update player dimensions (called by the widget)
  /// If width or height is null, calculates default dimensions based on screen size and orientation
  /// In portrait: 90% of screen width at [aspectRatio], capped at 80% of screen height
  /// In landscape: 90% of screen height at [aspectRatio], capped at 80% of screen width
  ///
  /// [aspectRatio] is width divided by height; when omitted, the shape the
  /// widget last reported, else 16:9.
  void updatePlayerDimensions({
    double? width,
    double? height,
    double? aspectRatio,
  }) {
    if (fastPixIsUsableAspectRatio(aspectRatio)) {
      _playerAspectRatio = aspectRatio!;
    }
    final ratio = _playerAspectRatio;

    // Get screen dimensions
    final screenSize = _getScreenSize();
    final screenWidth = screenSize.width;
    final screenHeight = screenSize.height;

    // Determine if we're in landscape mode
    final isLandscape = screenWidth > screenHeight;

    // Calculate default dimensions based on screen size, orientation, and aspect ratio
    if (width == null || height == null) {
      if (isLandscape) {
        // In landscape mode, use height as the primary dimension
        final defaultHeight = screenHeight * 0.9; // 90% of screen height
        final defaultWidth = defaultHeight * ratio;

        // Ensure width doesn't exceed 80% of screen width
        final maxWidth = screenWidth * 0.8;
        final finalWidth = defaultWidth > maxWidth ? maxWidth : defaultWidth;
        final finalHeight = finalWidth / ratio;

        _playerWidth = finalWidth;
        _playerHeight = finalHeight;
      } else {
        // In portrait mode, use width as the primary dimension
        final defaultWidth = screenWidth * 0.9; // 90% of screen width
        final defaultHeight = defaultWidth / ratio;

        // Ensure height doesn't exceed 80% of screen height
        final maxHeight = screenHeight * 0.8;
        final finalHeight =
            defaultHeight > maxHeight ? maxHeight : defaultHeight;
        final finalWidth = finalHeight * ratio;

        _playerWidth = finalWidth;
        _playerHeight = finalHeight;
      }
    } else {
      _playerWidth = width;
      _playerHeight = height;
    }
  }

  /// The video shape last handed to the PiP owner, so a per-tick call does not
  /// become a per-tick channel message.
  Size? _lastPipVideoSize;

  /// Tell the PiP owner the video's real shape, so a portrait video gets a
  /// portrait window.
  ///
  /// Read from the engine's reported size rather than the layout box: the
  /// window's shape must follow the *video*, not whatever rectangle the host
  /// happened to lay the player out in. Reported from the progress tick
  /// because that is the first place the size is reliably known and the place
  /// it would change if the stream switched to a differently-shaped rendition.
  void _reportVideoShapeToPip() {
    final size = _betterPlayerController?.videoPlayerController?.value.size;
    if (size == null || size.width <= 0 || size.height <= 0) return;
    if (size == _lastPipVideoSize) return;
    _lastPipVideoSize = size;
    _pipManager.setVideoSize(size.width, size.height);
  }

  /// Get screen size safely
  Size _getScreenSize() {
    try {
      return MediaQueryData.fromView(
        WidgetsBinding.instance.platformDispatcher.views.first,
      ).size;
    } catch (e) {
      // Fallback to default screen size if MediaQuery is not available
      return const Size(375, 812); // iPhone X dimensions as fallback
    }
  }

  /// Dispose the controller
  Future<void> dispose() async {
    _disposed = true;
    final codecManifestUrl = _codecManifestUrl;
    _codecManifestUrl = null;
    if (codecManifestUrl != null) {
      unawaited(FastPixCodecBridge.clearManifest(codecManifestUrl));
    }
    // Ahead of the engine's release: a hand-off in progress gives up both
    // players, and the hidden one goes with this controller.
    FastPixPrerenderManager.instance.forget(_prerenderOwner);
    _prerenderEngine.value = null;
    _lifecycleManager.detach();
    // The native volume observer stops with the last listening controller.
    _volumeManager.dispose();
    _qualityManager.dispose();
    _subtitleCueTimer?.cancel();
    _subtitleCueTimer = null;
    _stopTrackWatch();
    _cancelSettingsWait?.call();
    // Take this controller off the PiP channel before anything else: a
    // platform PiP transition arriving after disposal must not reach a
    // disposed event bus.
    _pipManager.dispose();
    // Nothing of this controller's source stays on the lock screen, and the
    // remote commands stop reaching it.
    _nowPlayingManager.dispose();
    _manifestSubtitles.dispose();
    _manifestSubtitlePrefetch.dispose();
    _manifestSubtitleList.dispose();
    unawaited(_networkRetry?.cancel());
    _networkRetry = null;
    _offlineFailureFor = null;
    _transportSettleTimer?.cancel();
    _transportSettleTimer = null;
    _stopLoopSeekWatch();
    _unbindPositionFeed();
    // Releasing takes the listeners off first: removing them after the field
    // is nulled is a no-op, so they stayed attached and kept delivering events
    // into a disposed BetterPlayerController — which surfaces as "A
    // VideoPlayerController was used after being disposed". It also forces the
    // release, which a player adopted from the preload manager needs; see
    // [_releaseEngine].
    _releaseEngine();

    // Screenshots have to work again once DRM playback is over: the flag is
    // window wide, so leaving it set would silently disable them for the rest
    // of the host app's life.
    await _clearSecureScreen();

    // The playlist goes with playback: no navigation, no automatic advance and
    // no warm declaration may follow disposal. The two platform event handlers
    // already return early on `_disposed`, which is what stops a completion
    // arriving afterwards from advancing anything.
    _playlist.clear();
    _skipManager.resetForNewSource();

    // Requests and retries stop and the image is released. The manager itself
    // stays usable, because a disposed controller may be initialized again.
    _spritesheetManager.dispose();

    // Custom-UI stream. The attached cast controller is deliberately NOT
    // disposed here — the app owns it, and a session may outlive this screen.
    if (!_playbackStateController.isClosed) {
      await _playbackStateController.close();
    }
    if (!_playlistStateController.isClosed) {
      await _playlistStateController.close();
    }

    final previousState = _currentState;
    _currentState = FastPixPlayerState.initialized;

    // Emit state changed event
    _eventManager.emit(
      FastPixPlayerStateChangedEvent(
        timestamp: DateTime.now(),
        previousState: previousState.name,
        newState: _currentState.name,
      ),
    );

    // Tearing down metrics must not be able to fail the teardown itself. A
    // controller whose `initialize` was rejected — an invalid DRM setup, say —
    // has no metrics session at all, and a beacon flush can throw on its way
    // out. Either one escaping here aborts the caller mid-teardown, which
    // strands the next playback attempt: the caller never gets to build its
    // replacement controller.
    final metrics = _fastPixMetrics;
    _fastPixMetrics = null;
    try {
      await metrics?.dispose(true);
    } catch (_) {}
  }

  /// Reset the controller state for reinitialization
  void reset() {
    _currentState = FastPixPlayerState.initialized;
    _lastDispatchedEvent = null;
    _errorModel = null;
    _lastDrmError = null;
    _lastError = null;

    // Emit reset event
    _eventManager.emit(
      FastPixPlayerStateChangedEvent(
        timestamp: DateTime.now(),
        previousState: 'disposed',
        newState: _currentState.name,
      ),
    );
  }

  ErrorModel? getPlayerError() {
    return _errorModel;
  }

  bool isPlayerAutoPlayOn() {
    // The host's setting, not the engine's: warmed players and those given a
    // start position are built with the engine's autoplay off and started by
    // this controller instead.
    return _configuration?.controlsConfiguration.autoPlay ?? false;
  }

  bool isPlayerFullScreen() {
    return betterPlayerController?.isFullScreen ?? false;
  }

  bool isPlayerPaused() {
    return betterPlayerController?.isPlaying() == false;
  }

  bool isVideoSourceLive() {
    return betterPlayerController?.isLiveStream() ?? false;
  }

  double playerHeight() {
    return _playerHeight;
  }

  String playerLanguageCode() {
    return 'en';
  }

  Future<int> playerPlayHeadTime() async {
    try {
      final position =
          await betterPlayerController?.videoPlayerController?.position;
      return position?.inMilliseconds ?? 0;
    } catch (e) {
      return 0;
    }
  }

  bool playerPreLoadOn() {
    // BetterPlayer doesn't expose preCache directly, so we'll return false as default
    // This is a limitation of the current BetterPlayer API
    return false;
  }

  double playerWidth() {
    return _playerWidth;
  }

  int videoSourceDuration() {
    try {
      return betterPlayerController
              ?.videoPlayerController
              ?.value
              .duration
              ?.inMilliseconds ??
          0;
    } catch (e) {
      return 0;
    }
  }

  int videoSourceHeight() {
    final height =
        betterPlayerController?.videoPlayerController?.value.size?.height
            .toInt() ??
        0;
    if (height > 0) _lastVideoSourceHeight = height;
    return _lastVideoSourceHeight;
  }

  String _inferMimeTypeFromUrl(String url) {
    if (url.endsWith(".mp4")) return "video/mp4";
    if (url.endsWith(".m3u8")) return "application/x-mpegURL";
    if (url.endsWith(".webm")) return "video/webm";
    if (url.endsWith(".mov")) return "video/quicktime";
    return "application/octet-stream"; // fallback
  }

  String videoSourceMimeType() {
    final videoURL = dataSource?.url ?? '';
    return _inferMimeTypeFromUrl(videoURL);
  }

  String videoSourceUrl() {
    return dataSource?.url ?? 'NA';
  }

  int videoSourceWidth() {
    final width =
        betterPlayerController?.videoPlayerController?.value.size?.width
            .toInt() ??
        0;
    if (width > 0) _lastVideoSourceWidth = width;
    return _lastVideoSourceWidth;
  }

  String videoThumbnailUrl() {
    return dataSource?.thumbnailUrl ?? 'NA';
  }

  void _handleChangedTrackEvent(BetterPlayerEvent event) {
    final paramWidth = event.parameters?['width'];
    final paramHeight = event.parameters?['height'];
    final bitRate = event.parameters?['bitrate'];
    final frameRate = event.parameters?['frameRate'];
    final codec = event.parameters?['codecs'];
    final mimeType = event.parameters?['mimeType'];
    final Map<String, String> attributes = {};
    attributes['width'] =
        (paramWidth ??
                _betterPlayerController
                    ?.videoPlayerController
                    ?.value
                    .size
                    ?.width
                    .toInt())
            .toString();
    attributes['height'] =
        (paramHeight ??
                _betterPlayerController
                    ?.videoPlayerController
                    ?.value
                    .size
                    ?.height
                    .toInt())
            .toString();
    attributes['bitrate'] = bitRate.toString();
    attributes['frameRate'] = frameRate.toString();
    attributes['codecs'] = codec.toString();
    attributes['mimeType'] = mimeType.toString();

    _beacon(
      () => _fastPixMetrics?.dispatchEvent(
        PlayerEvent.variantChanged,
        attributes: attributes,
      ),
    );

    // Emit quality changed event
    _eventManager.emit(
      FastPixPlayerQualityChangedEvent(
        timestamp: DateTime.now(),
        qualityAttributes: attributes,
      ),
    );

    // Custom-UI mirror of the same change, carrying the FastPix-owned model.
    // Only reported while quality is automatic — a player-driven switch — so a
    // custom "Auto" menu can show what the ladder actually settled on. A user
    // selection already emitted its own event from the quality manager.
    if (_qualityManager.isAuto) {
      final width = int.tryParse(attributes['width'] ?? '') ?? 0;
      final height = int.tryParse(attributes['height'] ?? '') ?? 0;
      final bitrate = int.tryParse(attributes['bitrate'] ?? '') ?? 0;
      _qualityManager.reportAutomaticChange(
        FastPixQualityLevel(
          id: '${width}x$height@$bitrate',
          label: height > 0 ? '${height}p' : 'Auto',
          width: width,
          height: height,
          bitrate: bitrate,
        ),
      );
    }
  }
}

/// [FastPixPlayerController] as the prerender manager sees it. Kept off the
/// controller's own surface so none of it becomes public API.
class _ControllerPrerenderOwner implements FastPixPrerenderOwner {
  _ControllerPrerenderOwner(this._controller);

  final FastPixPlayerController _controller;

  @override
  FastPixPlayerPrerenderConfiguration get prerenderConfiguration =>
      _controller._prerenderConfiguration;

  @override
  FastPixPlayerConfiguration? get prerenderPlayerConfiguration =>
      _controller._playlistConfiguration ?? _controller._configuration;

  @override
  String? get prerenderActivePlaybackId => _controller._dataSource?.playbackId;

  @override
  int? prerenderPlaylistIndexOf(String playbackId) {
    if (!_controller.hasPlaylist) return null;
    final index = _controller._playlist.indexOfPlaybackId(playbackId);
    return index < 0 ? null : index;
  }

  @override
  bool get prerenderSurfaceAvailable =>
      _controller._prerenderSurfaces > 0 && !_controller.isFullscreen;

  @override
  bool get prerenderPipActive => _controller._pipManager.isPipActiveOrPending;

  @override
  bool get prerenderExternalPlayback => _controller.isCasting;

  @override
  double get prerenderPlaybackRate => _controller._rateManager.rate;

  @override
  void emitPrerenderEvent(FastPixPlayerEvent event) =>
      _controller._eventManager.emit(event);

  @override
  void onPrerenderEngineChanged(BetterPlayerController? engine) =>
      _controller._prerenderEngine.value = engine;
}
