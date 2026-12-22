import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'enums/fastpix_preload_status.dart';
import 'enums/fastpix_preload_strategy.dart';
import 'fastpix_player_configuration.dart';
import 'models/fastpix_player_data_source.dart';
import 'models/fastpix_player_event.dart';
import 'utils/fastpix_network_monitor.dart';
import 'utils/fastpix_drm_log.dart';
import 'utils/fastpix_fairplay_bridge.dart';
import 'utils/fastpix_widevine_bridge.dart';
import 'utils/fastpix_warm_log.dart';
import 'models/fastpix_preload_event.dart';
import 'utils/fastpix_better_player_configuration.dart';
import 'utils/fastpix_manifest_warmer.dart';
import 'utils/fastpix_prerender_channel.dart';

/// Builds and prepares a detached player for [source].
///
/// Injectable so the manager's bookkeeping can be tested without a platform
/// channel; [FastPixPreloadManager] installs the real implementation.
typedef FastPixWarmedPlayerFactory =
    Future<BetterPlayerController> Function(
      FastPixPlayerDataSource source,
      BetterPlayerConfiguration configuration,
    );

/// One upcoming source and whatever has been warmed for it.
class _PreloadEntry {
  _PreloadEntry(this.source, this.strategy, this.fingerprint);

  final FastPixPlayerDataSource source;

  final FastPixPreloadStrategy strategy;

  /// Configuration this entry was warmed for.
  ///
  /// A warmed controller cannot change its configuration later, so it may only
  /// be adopted by a playback that wants the same one.
  final String fingerprint;

  FastPixPreloadStatus status = FastPixPreloadStatus.queued;
  BetterPlayerController? controller;
  DateTime? startedAt;

  /// Set when the entry leaves the window while its warm-up is still in
  /// flight. `setupDataSource` is not cancellable, so the warm-up checks this
  /// after each await and discards whatever it built.
  bool cancelled = false;

  /// Set while a prerender borrows [controller]. A lent entry still counts
  /// against [FastPixPreloadManager.maxPlayerWindow], and the window, a
  /// cancel or [FastPixPreloadManager.consume] leave it to its borrower, who
  /// ends the loan with [FastPixPreloadManager.giveBack].
  bool lent = false;
}

/// Warms upcoming sources so the next playback starts without paying for the
/// manifest fetch, the DRM licence and decoder setup at the tap.
///
/// ## The contract
///
/// Warming is an **optimisation, never a precondition**. A failed manifest
/// fetch, an exhausted decoder budget, a refused adoption or an entry that
/// simply has not finished all resolve to the same outcome: playback proceeds
/// exactly as it does today. Nothing here can make playback fail or wait.
///
/// ## Declarative, not imperative
///
/// [preload] takes the state of the world rather than a command. The manager
/// diffs it against what it holds and reconciles — cancelling departures,
/// preserving survivors, starting arrivals. That makes it safe to call on
/// every scroll frame, and removes the bug class where a fast-moving user
/// accumulates orphaned warm-ups that starve the decoder budget.
///
/// Everything here lives in memory for the app session.
class FastPixPreloadManager {
  FastPixPreloadManager._();

  static final FastPixPreloadManager instance = FastPixPreloadManager._();

  /// Hard cap on concurrently warmed platform players.
  ///
  /// Platform-specific because the two hold different things.
  ///
  /// Android is capped at 1. A warm there is a whole ExoPlayer — a full
  /// loading pipeline, its buffers, a decoder, and for DRM an open `MediaDrm`
  /// session that the device caps separately. A second warm would compete with
  /// the video already playing for a budget the device genuinely enforces.
  ///
  /// iOS is capped at 3, because a warm is lighter there and a detail page
  /// commonly needs a trailer *and* the feature. A smaller window risks one
  /// extra prewarm evicting the very title about to play.
  ///
  /// Exceeding the device cap does not fail the preload — it fails **live
  /// playback**, minutes later and far from the cause. Requests past the cap
  /// are dropped, not queued.
  static int get maxPlayerWindow => Platform.isAndroid ? 1 : 3;

  /// A warm-up that has not finished by now will not beat the user to the tap,
  /// so it is abandoned and its resources released.
  static const Duration warmTimeout = Duration(seconds: 12);

  /// Insertion-ordered so eviction can reason about arrival order.
  final LinkedHashMap<String, _PreloadEntry> _entries =
      LinkedHashMap<String, _PreloadEntry>();

  /// Warmed players still being built, whether or not their entry survives.
  ///
  /// Counted separately from [_entries] because a timeout or an eviction
  /// removes the entry but cannot stop the build: the player keeps loading,
  /// holding a decoder, until the factory settles. Measured on a device over a
  /// slow network: without this, 45 warms produced 41 live players against a
  /// window of 3, because each advance started new builds while the abandoned
  /// ones were still loading.
  final Set<Object> _playerBuildsInFlight = <Object>{};

  final FastPixPlayerEventManager _eventManager = FastPixPlayerEventManager();

  /// Preload lifecycle events. Deliberately separate from the playback error
  /// channel: a warm-up that did not finish is not a playback failure and must
  /// never render as one.
  FastPixPlayerEventManager get eventManager => _eventManager;

  FastPixManifestWarmer _warmer = FastPixManifestWarmer();

  /// How deep [FastPixPreloadStrategy.network] resolves.
  ///
  /// Defaults to master-only because warming is bounded by dwell — the gap
  /// between a warm starting and the user tapping — not by patience. Raise it
  /// only once your own dwell measurements say the budget is there.
  FastPixWarmDepth warmDepth = FastPixManifestWarmer.defaultDepth;

  /// Installed by the host to report a live Cast session.
  ///
  /// While casting, a locally warmed player spends a decoder on playback that
  /// will happen on the receiver. `FastPixCastController` is constructed by
  /// the host rather than being a singleton, so the manager cannot reach it
  /// directly — wire it up with
  /// `FastPixPreloadManager.instance.isCastActive = () => cast.isConnected;`
  bool Function()? isCastActive;

  /// Overridable for tests. See [FastPixWarmedPlayerFactory].
  @visibleForTesting
  FastPixWarmedPlayerFactory? warmedPlayerFactory;

  /// Forget the builds started by a replaced [warmedPlayerFactory]. For
  /// tests: a fake factory may never settle, and on this singleton its builds
  /// would otherwise hold the cap for every test that follows.
  @visibleForTesting
  void debugForgetPlayerBuilds() => _playerBuildsInFlight.clear();

  /// Replace the manifest warmer. For tests.
  @visibleForTesting
  set warmer(FastPixManifestWarmer value) {
    _warmer.close();
    _warmer = value;
  }

  /// Declare what is coming next.
  ///
  /// Idempotent: sources no longer in [upcoming] are cancelled and released,
  /// sources already warm are left untouched, and only genuinely new ones
  /// start work. Re-warming a survivor would be a defect, not a cost.
  ///
  /// [configuration] must be the same one passed to
  /// `FastPixPlayerController.initialize` for these sources, or the warmed
  /// player is refused at adoption time and the work is wasted.
  ///
  /// [window] is how many of [upcoming] are warmed; under
  /// [FastPixPreloadStrategy.player] it is clamped to [maxPlayerWindow].
  ///
  /// [warmDrm] controls whether protected sources are warmed. Defaults to true
  /// because the licence acquisition is the largest single item on the tap
  /// path — but a warm that is never tapped still burns a licence acquisition,
  /// so hosts with issuance quotas or DRM-metric concerns can turn it off.
  Future<void> preload(
    List<FastPixPlayerDataSource> upcoming, {
    FastPixPlayerConfiguration? configuration,
    FastPixPreloadStrategy strategy = FastPixPreloadStrategy.network,
    int window = 3,
    bool warmDrm = true,
  }) async {
    // Started here rather than at construction so an app that never preloads
    // never opens a connectivity listener. Idempotent, and never throws: a
    // platform that will not report leaves every event labelled `unknown`
    // rather than failing the warm-up.
    unawaited(FastPixNetworkMonitor.instance.start());

    final isPlayerStrategy = strategy == FastPixPreloadStrategy.player;
    final effectiveWindow = _effectiveWindow(isPlayerStrategy, window);

    final targets = _windowTargets(upcoming, effectiveWindow, isPlayerStrategy);
    final wanted = targets.map((source) => source.playbackId).toSet();

    FastPixWarmLog.preload(
      'preload() strategy=${strategy.name} requested=${upcoming.length} '
      'window=$window effective=$effectiveWindow warmDrm=$warmDrm',
    );
    // The running licence total, on the line that decides the window. A count
    // is only useful next to the decision that moved it — reading it off
    // scattered per-licence lines means counting them by hand in a log that is
    // mostly codec noise.
    FastPixDrmLog.logSummary();
    if (isPlayerStrategy && window > effectiveWindow) {
      // Silent clamping is how a caller ends up believing five titles are warm
      // when one is.
      FastPixWarmLog.preload(
        'window clamped $window -> $effectiveWindow (device cap on warm '
        'players; the excess is dropped, not queued)',
      );
    }

    // Evict first, so decoders are handed back before new ones are claimed.
    _evictOutside(wanted);

    // A live Cast session means local decoders would be spent on playback
    // that is not going to happen locally.
    final casting = isPlayerStrategy && _isCasting;

    for (final source in targets) {
      if (_entries.containsKey(source.playbackId)) {
        // Not re-warmed. Worth saying, or a repeated preload() looks ignored.
        FastPixWarmLog.preload(
          'already warm, left alone',
          playbackId: source.playbackId,
        );
        continue; // survivor
      }

      final entryStrategy = _entryStrategyFor(
        source,
        strategy,
        casting: casting,
        warmDrm: warmDrm,
      );
      if (entryStrategy == null) continue;

      final entry = _PreloadEntry(
        source,
        entryStrategy,
        betterPlayerConfigurationFingerprint(
          configuration: configuration,
          dataSource: source,
        ),
      );
      _entries[source.playbackId] = entry;
      unawaited(_warm(entry, configuration));
    }
  }

  /// The sources [preload] warms: the first [effectiveWindow] of [upcoming].
  ///
  /// A player lent to a prerender holds a decoder whether or not it is still
  /// in the window, so under the player strategy it takes one of the window's
  /// places.
  List<FastPixPlayerDataSource> _windowTargets(
    List<FastPixPlayerDataSource> upcoming,
    int effectiveWindow,
    bool isPlayerStrategy,
  ) {
    final targets = upcoming.take(effectiveWindow).toList();
    if (!isPlayerStrategy) return targets;
    final inWindow = targets.map((source) => source.playbackId).toSet();
    final lentOutside =
        _entries.values
            .where((e) => e.lent && !inWindow.contains(e.source.playbackId))
            .length;
    if (lentOutside == 0) return targets;
    return upcoming
        .take((effectiveWindow - lentOutside).clamp(0, effectiveWindow))
        .toList();
  }

  /// The strategy a new entry for [source] is warmed with, or null when the
  /// source is skipped (the reason is logged).
  ///
  /// Under the player strategy a source the player warm refuses is skipped. A
  /// Widevine source on an L1 device stays a player warm: its player is gated
  /// (see [FastPixWidevineBridge.gatesWarm]), so it holds no secure decoder
  /// until it is adopted.
  FastPixPreloadStrategy? _entryStrategyFor(
    FastPixPlayerDataSource source,
    FastPixPreloadStrategy strategy, {
    required bool casting,
    required bool warmDrm,
  }) {
    if (strategy != FastPixPreloadStrategy.player) return strategy;
    final skipReason = _playerWarmSkipReason(
      source,
      casting: casting,
      warmDrm: warmDrm,
    );
    if (skipReason != null) {
      FastPixWarmLog.preload(skipReason, playbackId: source.playbackId);
      return null;
    }
    return strategy;
  }

  /// How many of the requested sources are actually warmed.
  ///
  /// A player warm is capped by the device's decoder budget, because exceeding
  /// it fails live playback rather than the preload; a network warm only has
  /// to be non-negative.
  static int _effectiveWindow(bool isPlayerStrategy, int window) {
    if (isPlayerStrategy) return window.clamp(0, maxPlayerWindow);
    return window < 0 ? 0 : window;
  }

  /// Release every entry that is no longer in [wanted].
  void _evictOutside(Set<String> wanted) {
    for (final key in _entries.keys.toList()) {
      if (!wanted.contains(key) && !_entries[key]!.lent) {
        _release(key, cancelled: true);
      }
    }
  }

  /// Whether the host reports a live Cast session. False when it never wired
  /// [isCastActive] up, which is the same answer as "not casting".
  bool get _isCasting => isCastActive?.call() ?? false;

  /// Why [source] must not get a warmed player, or null when it may have one.
  ///
  /// Every reason here leaves playback perfectly functional, which is exactly
  /// why each one is phrased to be logged: otherwise "nothing was warmed" is
  /// indistinguishable from "preloading is broken".
  String? _playerWarmSkipReason(
    FastPixPlayerDataSource source, {
    required bool casting,
    required bool warmDrm,
  }) {
    if (casting) {
      return 'skipped: a Cast session is live, so a local decoder would be '
          'spent on playback happening on the receiver';
    }
    // A parked live player drifts behind the live edge for as long as it is
    // held, so it is warm in name only.
    if (source.streamType == StreamType.live) {
      return 'skipped: live stream — a parked player drifts behind the live '
          'edge and is warm in name only';
    }
    if (source.drmEnabled && !warmDrm) {
      FastPixDrmLog.skipped(
        playbackId: source.playbackId,
        reason: 'warmDrm=false',
      );
      return 'skipped: DRM source and warmDrm=false';
    }
    // The window caps entries; this caps decoders. Skipped rather than queued:
    // the next preload() call re-declares the window and picks it up then.
    if (_playerBuildsInFlight.length >= maxPlayerWindow) {
      return 'skipped: ${_playerBuildsInFlight.length} earlier warm players '
          'are still loading (cap $maxPlayerWindow), so another would only '
          'add a decoder on a network that is not keeping up';
    }
    return null;
  }

  /// The [FastPixDrmLog.skipped] reason for a Widevine prerender refused at
  /// L1. See [FastPixWidevineCapabilities.gatesWarmDrmPlayers].
  static const String secureDecoderLimitReason = 'l1-secure-decoder-limit';

  /// Whether [source]'s warm player would be gated because it plays at L1, as
  /// far as the device is known yet. A gated player shows no frame before
  /// adoption, so a prerender cannot use one.
  bool _secureDecoderLimited(FastPixPlayerDataSource source) =>
      FastPixWidevineBridge.applies(source) &&
      (FastPixWidevineBridge.capabilitiesOrNull?.gatesWarmDrmPlayers ?? false);

  void _logSecureDecoderLimit(FastPixPlayerDataSource source) {
    FastPixDrmLog.skipped(
      playbackId: source.playbackId,
      reason: secureDecoderLimitReason,
    );
    FastPixWarmLog.preload(
      'no prerender: Widevine L1 — a prerendered frame needs a secure decoder '
      'alongside the video on screen',
      playbackId: source.playbackId,
    );
  }

  /// How long a gated Widevine warm waits before it starts, so a viewer
  /// scrolling past does not cost a licence for every title they pass.
  @visibleForTesting
  Duration gatedWarmDwell = const Duration(milliseconds: 800);

  /// How much a gated Widevine warm buffers before it counts as ready.
  static const Duration gatedWarmBuffer = Duration(seconds: 2);

  /// How often a gated Widevine warm's progress is read from the native side.
  static const Duration _gatePollInterval = Duration(milliseconds: 150);

  Future<void> _warm(
    _PreloadEntry entry,
    FastPixPlayerConfiguration? configuration,
  ) async {
    entry.status = FastPixPreloadStatus.loading;
    entry.startedAt = DateTime.now();
    FastPixWarmLog.preload(
      'warm started strategy=${entry.strategy.name} '
      'drm=${entry.source.drmEnabled} '
      'network=${FastPixNetworkMonitor.instance.current.name}',
      playbackId: entry.source.playbackId,
    );
    _emit(
      FastPixPreloadStartedEvent(
        timestamp: entry.startedAt!,
        playbackId: entry.source.playbackId,
        strategy: entry.strategy,
        networkType: FastPixNetworkMonitor.instance.current,
      ),
    );

    try {
      switch (entry.strategy) {
        case FastPixPreloadStrategy.network:
          await _warmNetworkSerialised(entry).timeout(warmTimeout);
        case FastPixPreloadStrategy.player:
          await _warmPlayer(entry, configuration).timeout(warmTimeout);
      }

      // The entry may have left the window while an await was in flight.
      // `setupDataSource` cannot be cancelled, so this is where the result of
      // an abandoned warm-up is discarded.
      if (entry.cancelled) {
        FastPixWarmLog.preload(
          'warm finished but the entry had already left the window — '
          'discarding it',
          playbackId: entry.source.playbackId,
        );
        _disposeController(entry);
        return;
      }

      entry.status = FastPixPreloadStatus.ready;
      FastPixWarmLog.preload(
        'READY in ${DateTime.now().difference(entry.startedAt!).inMilliseconds}ms '
        '— ${entry.strategy == FastPixPreloadStrategy.player ? "a player is "
                "warmed and adoptable" : "manifest warmed; playback still builds "
                "its own player"}',
        playbackId: entry.source.playbackId,
      );
      _emit(
        FastPixPreloadReadyEvent(
          timestamp: DateTime.now(),
          playbackId: entry.source.playbackId,
          strategy: entry.strategy,
          networkType: FastPixNetworkMonitor.instance.current,
          elapsed: DateTime.now().difference(entry.startedAt!),
        ),
      );
    } catch (error) {
      entry.status = FastPixPreloadStatus.failed;
      FastPixWarmLog.preload(
        'FAILED after '
        '${DateTime.now().difference(entry.startedAt!).inMilliseconds}ms — '
        'playback is unaffected and will cold-start: $error',
        playbackId: entry.source.playbackId,
      );
      _disposeController(entry);
      _emit(
        FastPixPreloadFailedEvent(
          timestamp: DateTime.now(),
          playbackId: entry.source.playbackId,
          strategy: entry.strategy,
          networkType: FastPixNetworkMonitor.instance.current,
          reason: error.toString(),
        ),
      );
    }
  }

  /// Serialises network warms so they run one at a time.
  ///
  /// Measured on a real device over cellular: three master playlists warming
  /// concurrently turned a 5 KB fetch into 1,331 ms, and a DRM play running
  /// alongside them took 2,678 ms to first frame against a ~1,640 ms median.
  /// The payload is trivial — the contention is connection setup on a radio
  /// that only has so much to give.
  ///
  /// A warm-up exists to make the next tap faster. One that competes with the
  /// video the viewer is *currently waiting for* has made things worse, and it
  /// does so invisibly, because the cost lands on a different playback than
  /// the one being warmed.
  Future<void> _networkWarmQueue = Future<void>.value();

  Future<void> _warmNetworkSerialised(_PreloadEntry entry) {
    final next = _networkWarmQueue.then((_) {
      // The entry may have left the window while queued; warming it now would
      // spend a request on something already discarded.
      if (entry.cancelled) return Future<void>.value();
      return _warmNetwork(entry);
    });
    // Errors are handled by the caller's try/catch; the queue itself must
    // never become a failed future or every later warm is skipped.
    _networkWarmQueue = next.catchError((_) {});
    return next;
  }

  Future<void> _warmNetwork(_PreloadEntry entry) async {
    // Reuse the real data source so the warm-up sends the same headers the
    // player will. A CDN that varies on them would otherwise be warmed for a
    // different cache entry than the one playback reads.
    final betterPlayerSource = entry.source.toBetterPlayerDataSource();

    // On iOS, hand the same warm to AVFoundation as well. `FastPixManifestWarmer`
    // uses `dart:io`, whose connection pool the native player never touches, so
    // on its own it warms DNS and the CDN edge but leaves AVFoundation's own
    // stack cold. The native warmer closes that gap.
    //
    // Additive and best effort: it is not awaited alongside the Dart warm
    // because a platform channel failure must not fail the entry.
    unawaited(_warmNativeAsset(entry, betterPlayerSource.headers));

    return _warmer.warm(
      entry.source.url,
      headers: betterPlayerSource.headers,
      depth: warmDepth,
    );
  }

  /// Ask the iOS side to warm an `AVURLAsset` for [entry].
  ///
  /// iOS only, and deliberately silent about failure. There is no adoption on
  /// iOS — the engine builds its own asset at playback — so this warms the
  /// network path and nothing more. Treating a failure here as a preload
  /// failure would report a broken warm for something that never had a
  /// guarantee attached.
  Future<void> _warmNativeAsset(
    _PreloadEntry entry,
    Map<String, String>? headers,
  ) async {
    if (!Platform.isIOS) return;
    try {
      await _nativeChannel.invokeMethod<void>('preloadStart', {
        // playbackId, never the URL: the token rotates, so a URL key is
        // written under one token and looked up under another.
        'key': entry.source.playbackId,
        'url': entry.source.url,
        'headers': headers ?? const <String, String>{},
      });
    } catch (_) {
      // A missing plugin, an old host app, a refused argument — all resolve to
      // the ordinary cold load.
    }
  }

  /// Tell the iOS side to drop the asset warmed for [playbackId].
  Future<void> _stopNativeAsset(String playbackId) async {
    if (!Platform.isIOS) return;
    try {
      await _nativeChannel.invokeMethod<void>('preloadStop', {
        'key': playbackId,
      });
    } catch (_) {
      // Stopping something that was never started is not an error.
    }
  }

  /// Shared with the precache manager: one channel, one native plugin.
  static const MethodChannel _nativeChannel = MethodChannel(
    'fastpix_video_player/precache',
  );

  Future<void> _warmPlayer(
    _PreloadEntry entry,
    FastPixPlayerConfiguration? configuration,
  ) async {
    final warmConfiguration = buildBetterPlayerConfiguration(
      configuration: configuration,
      dataSource: entry.source,
    ).copyWith(
      // A parked player must not play — otherwise a warmed video plays audio
      // offscreen.
      autoPlay: false,
      // The manager owns this controller's lifetime. Without this a widget
      // that never displayed it could still tear it down underneath us.
      autoDispose: false,
      // No widget is attached, so there is no app-lifecycle owner. Leaving
      // this on makes a backgrounded app pause a player nobody is watching
      // and emit spurious events into metrics.
      handleLifecycle: false,
    );

    if (entry.source.drmEnabled) {
      // Counted here rather than in preload(), because this is the point of no
      // return: a warm player acquires its licence while setting up, for a
      // video nobody has asked for yet, and pays for another one if the window
      // moves and this entry is evicted before it is ever played.
      FastPixDrmLog.armed(
        playbackId: entry.source.playbackId,
        reason: FastPixDrmLog.reasonPreload,
        host:
            Uri.tryParse(
              entry.source.drmConfiguration?.resolvedBaseUrl ?? '',
            )?.host ??
            '',
      );
    }

    // Before the player is built, never after: the engine installs its
    // resource-loader delegate during that build, and the FairPlay patch
    // substitutes ours at that moment or not at all. Without this the warm
    // player captures whichever video was configured last — the one currently
    // playing — and acquires a licence that cannot decrypt the video it was
    // warmed for. Playback then adopts it and shows a black frame.
    //
    // Counted before the first await, so a preload() call that starts several
    // warms in one pass sees each of them against the cap.
    final build = Object();
    _playerBuildsInFlight.add(build);
    final BetterPlayerController controller;
    try {
      // Best effort, and a no-op off iOS or on a source without FairPlay.
      await FastPixFairPlayBridge.configure(entry.source);
      // Best effort, and a no-op off Android or on a source without Widevine.
      await FastPixWidevineBridge.configure(entry.source);

      // A gated warm acquires a licence for a video nobody has asked for yet,
      // so it waits for the viewer to settle first.
      if (FastPixWidevineBridge.gatesWarm(entry.source) &&
          gatedWarmDwell > Duration.zero) {
        await Future<void>.delayed(gatedWarmDwell);
        if (entry.cancelled || entry.status != FastPixPreloadStatus.loading) {
          FastPixWarmLog.preload(
            'gated warm not started — the viewer moved on during the dwell',
            playbackId: entry.source.playbackId,
          );
          return;
        }
      }

      final factory = warmedPlayerFactory ?? _createWarmedPlayer;
      controller = await factory(entry.source, warmConfiguration);
    } finally {
      _playerBuildsInFlight.remove(build);
    }

    // [warmTimeout] in [_warm] stops the waiting, not the build, so the player
    // can land after its entry was failed or evicted. Nothing would ever
    // adopt or dispose it then.
    if (entry.cancelled || entry.status != FastPixPreloadStatus.loading) {
      FastPixWarmLog.preload(
        'player arrived after the warm was ${entry.status.name} — released',
        playbackId: entry.source.playbackId,
      );
      controller.dispose(forceDispose: true);
      return;
    }
    entry.controller = controller;
  }

  Future<BetterPlayerController> _createWarmedPlayer(
    FastPixPlayerDataSource source,
    BetterPlayerConfiguration configuration,
  ) async {
    if (FastPixWidevineBridge.gatesWarm(source)) {
      return _createGatedWarmedPlayer(source, configuration);
    }
    final controller = BetterPlayerController(configuration);

    final ready = Completer<void>();
    // A failed load fails both `setupDataSource` and this, and the first
    // throws before this is awaited — so its error was left unhandled at the
    // root zone, logged on every warm-up made offline. Awaiting it below
    // still sees the error.
    ready.future.ignore();
    void listener(BetterPlayerEvent event) {
      if (ready.isCompleted) return;
      switch (event.betterPlayerEventType) {
        case BetterPlayerEventType.initialized:
          ready.complete();
        case BetterPlayerEventType.exception:
          ready.completeError(
            event.parameters?['exception'] ?? 'preload failed',
          );
        default:
          break;
      }
    }

    controller.addEventsListener(listener);
    try {
      // Bounded as a whole: a stalled load emits neither `initialized` nor
      // `exception`, and `setupDataSource` itself awaits the engine's
      // initialization, so an unbounded wait on either keeps the player alive
      // for good.
      await () async {
        await controller.setupDataSource(source.toBetterPlayerDataSource());
        // `initialized` is what says a first frame is actually decodable —
        // and for DRM, that the licence has been acquired.
        await ready.future;
      }().timeout(warmTimeout);
      return controller;
    } catch (_) {
      controller.dispose(forceDispose: true);
      rethrow;
    } finally {
      controller.removeEventsListener(listener);
    }
  }

  /// A warm player for a Widevine source at L1 that holds back its decoder.
  ///
  /// Its URL carries [FastPixWidevineBridge.gatedWarmMarker], which the native
  /// session patch strips and answers with a gated session: the player fetches
  /// the playlists and the licence and buffers, but creates no secure decoder
  /// until [FastPixWidevineBridge.openGate] at adoption.
  ///
  /// So it never reaches `initialized` while parked — that needs a decoded
  /// frame — and readiness is read from the native side instead: licence in,
  /// and [gatedWarmBuffer] buffered. A player that turns out not to be gated
  /// would hold a secure decoder, so it is released rather than kept.
  Future<BetterPlayerController> _createGatedWarmedPlayer(
    FastPixPlayerDataSource source,
    BetterPlayerConfiguration configuration,
  ) async {
    final controller = BetterPlayerController(configuration);
    final failed = Completer<Object>();
    void listener(BetterPlayerEvent event) {
      if (failed.isCompleted) return;
      if (event.betterPlayerEventType == BetterPlayerEventType.exception) {
        failed.complete(event.parameters?['exception'] ?? 'preload failed');
      }
    }

    controller.addEventsListener(listener);
    final dataSource = source.toBetterPlayerDataSource();
    // `timeout` stops the waiting, not the polling loop; this stops the loop.
    var abandoned = false;
    try {
      // Not awaited: it completes on `initialized`, which a gated player
      // reaches only after adoption. A failure arrives on [failed] as well.
      unawaited(
        controller
            .setupDataSource(
              dataSource.copyWith(
                url: '${dataSource.url}${FastPixWidevineBridge.gatedWarmMarker}',
              ),
            )
            .catchError((Object error) {
              if (!failed.isCompleted) failed.complete(error);
            }),
      );
      await _pollGatedWarm(
        controller,
        source,
        failed,
        isAbandoned: () => abandoned,
      ).timeout(warmTimeout);
      return controller;
    } catch (_) {
      controller.dispose(forceDispose: true);
      rethrow;
    } finally {
      abandoned = true;
      controller.removeEventsListener(listener);
    }
  }

  /// Poll the native side until [controller]'s gated warm is ready — licence
  /// in and [gatedWarmBuffer] buffered — and mark it gated.
  ///
  /// Throws the first failure on [failed], or when the warm can never be
  /// ready. Returns early once [isAbandoned]: the caller's timeout stops the
  /// waiting, not the loop.
  Future<void> _pollGatedWarm(
    BetterPlayerController controller,
    FastPixPlayerDataSource source,
    Completer<Object> failed, {
    required bool Function() isAbandoned,
  }) async {
    int? textureId;
    while (!isAbandoned()) {
      await Future<void>.delayed(_gatePollInterval);
      if (isAbandoned()) return;
      if (failed.isCompleted) throw await failed.future;
      textureId ??= fastPixEngineTextureId(controller);
      if (textureId == null) continue;
      final status = await FastPixWidevineBridge.gateStatus(textureId);
      if (_gatedWarmReady(status)) {
        FastPixWarmLog.preload(
          'gated warm ready — licence in, ${status.bufferedMs}ms buffered, '
          'no decoder until adoption',
          playbackId: source.playbackId,
        );
        FastPixWidevineBridge.markGated(controller, textureId);
        return;
      }
    }
  }

  /// Whether [status] shows a gated warm ready for adoption.
  ///
  /// Throws when it never will be: a player the native side did not gate
  /// would hold a secure decoder, and a failed one cannot play.
  bool _gatedWarmReady(FastPixWidevineGateStatus status) {
    if (!status.gated) {
      throw StateError(
        'the native side did not gate this warm player; released so it '
        'cannot hold a secure decoder',
      );
    }
    final error = status.error;
    if (error != null) throw StateError(error);
    return status.isReady(gatedWarmBuffer);
  }

  /// Hand over the warmed player for [playbackId], removing it from the window.
  ///
  /// Returns null whenever no warm player can be adopted — warmed over the
  /// network only, still in flight, failed, or warmed for a different
  /// configuration. **Callers must treat null as the normal case** and take
  /// the cold path.
  ///
  /// Ownership transfers to the caller, which must dispose with
  /// `forceDispose: true` — a warmed player is configured `autoDispose: false`
  /// and a plain `dispose()` on it is a no-op that leaks its decoder.
  BetterPlayerController? consume(
    String playbackId, {
    required String fingerprint,
  }) {
    final entry = _entries[playbackId];
    if (entry == null) {
      FastPixWarmLog.preload(
        'COLD START — nothing was warmed for this source',
        playbackId: playbackId,
      );
      return null;
    }

    // Still loading: leave the entry in place. It may yet become useful for a
    // later attempt, and dropping it here would throw away work that is
    // seconds from completing.
    if (entry.status != FastPixPreloadStatus.ready) {
      FastPixWarmLog.preload(
        'COLD START — the warm was still ${entry.status.name} at the tap '
        '(dwell was shorter than the warm needed)',
        playbackId: playbackId,
      );
      return null;
    }

    // A warmed controller's configuration is final. Adopting one built for
    // different settings would silently render with the wrong controls, fit
    // and screen-sleep behaviour for the whole session — worse than the cold
    // start it would have saved. Unlike the loading case this can never
    // succeed, so the entry is dropped.
    if (entry.fingerprint != fingerprint) {
      // The most confusing failure in the whole feature: everything warmed
      // perfectly and is then refused. Both fingerprints are printed because
      // the difference is the diagnosis.
      FastPixWarmLog.preload(
        'COLD START — configuration mismatch, warmed player refused.\n'
        '  warmed with : ${entry.fingerprint}\n'
        '  playing with: $fingerprint\n'
        '  preload() and initialize() must be passed the same configuration.',
        playbackId: playbackId,
      );
      _release(playbackId, cancelled: true);
      return null;
    }

    // The prerender that borrowed it hands it over itself, through
    // [giveBack], so it is never adopted twice.
    if (entry.lent) {
      FastPixWarmLog.preload(
        'not adopted here — the warm player is lent to a prerender',
        playbackId: playbackId,
      );
      return null;
    }

    final controller = entry.controller;
    if (controller == null) {
      FastPixWarmLog.preload(
        'COLD START — warmed over the network only, so there is no player to '
        'adopt (use FastPixPreloadStrategy.player for adoption)',
        playbackId: playbackId,
      );
      return null;
    }

    // Ownership transfers, so the entry is dropped without disposing what it
    // held.
    entry.controller = null;
    _entries.remove(playbackId);
    // The line to grep for. Its presence is the difference between preloading
    // working and preloading merely running.
    FastPixWarmLog.preload(
      FastPixWidevineBridge.isGated(controller)
          ? 'ADOPTED (gated) — playback is starting from the warmed player, '
                'skipping the manifest fetch and DRM licence; the secure '
                'decoder starts now'
          : 'ADOPTED — playback is starting from the warmed player, skipping '
                'the manifest fetch, DRM licence and decoder setup',
      playbackId: playbackId,
    );
    _emit(
      FastPixPreloadConsumedEvent(
        timestamp: DateTime.now(),
        playbackId: playbackId,
        strategy: entry.strategy,
        networkType: FastPixNetworkMonitor.instance.current,
      ),
    );
    return controller;
  }

  /// Whether [playbackId] has been warmed to the point of being useful.
  bool isReady(String playbackId) =>
      _entries[playbackId]?.status == FastPixPreloadStatus.ready;

  /// Window bookkeeping only. Anything other than
  /// [FastPixPreloadStatus.ready] means the next playback takes the cold path.
  FastPixPreloadStatus statusOf(String playbackId) =>
      _entries[playbackId]?.status ?? FastPixPreloadStatus.queued;

  /// Release one entry and cancel its warm-up.
  ///
  /// Call this on eviction or teardown — **never on player mount**. Adoption
  /// happens after mount, and a warm needs several hundred milliseconds, so
  /// cancelling at mount throws away exactly the work about to be adopted.
  ///
  /// A player lent to a prerender is left to its borrower.
  void cancel(String playbackId) {
    if (_entries[playbackId]?.lent ?? false) return;
    _release(playbackId, cancelled: true);
  }

  /// Release everything. For queue teardown or memory pressure.
  ///
  /// A player lent to a prerender is left to its borrower, which releases it
  /// through [giveBack].
  void clearAll() {
    for (final key in _entries.keys.toList()) {
      if (_entries[key]!.lent) continue;
      _release(key, cancelled: true);
    }
  }

  /// Borrow the ready warm player for [playbackId], for a prerender.
  ///
  /// Unlike [consume], the entry stays in the window, so the player keeps
  /// counting against [maxPlayerWindow] and nothing else is warmed into its
  /// place. Returns null when there is no ready player warmed for
  /// [fingerprint]; a mismatched one is released, as in [consume].
  ///
  /// Every loan ends with [giveBack].
  BetterPlayerController? lend(
    String playbackId, {
    required String fingerprint,
  }) {
    final entry = _entries[playbackId];
    if (entry == null || entry.status != FastPixPreloadStatus.ready) {
      return null;
    }
    if (entry.lent) return null;
    if (entry.fingerprint != fingerprint) {
      FastPixWarmLog.preload(
        'not lent — configuration mismatch, warmed player refused',
        playbackId: playbackId,
      );
      _release(playbackId, cancelled: true);
      return null;
    }
    final controller = entry.controller;
    if (controller == null) return null;
    // A gated player shows no frame before adoption, so a prerender would
    // wait on it forever.
    if (FastPixWidevineBridge.isGated(controller)) return null;
    entry.lent = true;
    FastPixWarmLog.preload('LENT to a prerender', playbackId: playbackId);
    return controller;
  }

  /// End the loan of [playbackId]'s warm player.
  ///
  /// [promoted] hands the player over for good: the entry goes and the player
  /// is left running, now owned by the controller that promoted it.
  /// With [keepWarm] the player goes back into the window, adoptable again,
  /// for a prerender that could not finish. Otherwise the player is released
  /// with `forceDispose` and the entry goes.
  void giveBack(
    String playbackId, {
    required bool promoted,
    bool keepWarm = false,
  }) {
    final entry = _entries[playbackId];
    if (entry == null || !entry.lent) return;
    entry.lent = false;
    if (!promoted && keepWarm) {
      FastPixWarmLog.preload(
        'returned from a prerender — warm and adoptable again',
        playbackId: playbackId,
      );
      return;
    }
    if (promoted) {
      entry.controller = null;
      _entries.remove(playbackId);
      FastPixWarmLog.preload(
        'PROMOTED — the prerendered player is now playing',
        playbackId: playbackId,
      );
      _emit(
        FastPixPreloadConsumedEvent(
          timestamp: DateTime.now(),
          playbackId: playbackId,
          strategy: entry.strategy,
          networkType: FastPixNetworkMonitor.instance.current,
        ),
      );
      return;
    }
    _release(playbackId, cancelled: true);
  }

  /// Warm [source] as a player without touching the rest of the window, for
  /// a prerender whose source is not warm yet.
  ///
  /// Returns false, and starts nothing, when the device's warm-player budget
  /// is already spent or the source may not have a warm player. Watch
  /// [eventManager] for its ready or failed event.
  bool warmOne(
    FastPixPlayerDataSource source, {
    FastPixPlayerConfiguration? configuration,
  }) {
    if (_entries.containsKey(source.playbackId)) return true;
    final players =
        _entries.values
            .where((e) => e.strategy == FastPixPreloadStrategy.player)
            .length;
    if (players >= maxPlayerWindow) return false;
    final skipReason = _playerWarmSkipReason(
      source,
      casting: _isCasting,
      warmDrm: true,
    );
    if (skipReason != null) {
      FastPixWarmLog.preload(skipReason, playbackId: source.playbackId);
      return false;
    }
    // A prerender needs a player; a network warm would never give it one.
    if (_secureDecoderLimited(source)) {
      _logSecureDecoderLimit(source);
      return false;
    }
    unawaited(FastPixNetworkMonitor.instance.start());
    final entry = _PreloadEntry(
      source,
      FastPixPreloadStrategy.player,
      betterPlayerConfigurationFingerprint(
        configuration: configuration,
        dataSource: source,
      ),
    );
    _entries[source.playbackId] = entry;
    unawaited(_warm(entry, configuration));
    return true;
  }

  /// Release every resource and reset the shared HTTP client.
  ///
  /// The manager stays usable afterwards — it is a singleton, so leaving it
  /// dead would break the next playback session in the same process.
  void dispose() {
    clearAll();
    _warmer.close();
    _warmer = FastPixManifestWarmer();
  }

  void _release(String playbackId, {required bool cancelled}) {
    final entry = _entries.remove(playbackId);
    if (entry == null) return;

    // An in-flight warm-up cannot be interrupted mid-await; flagging it makes
    // it discard its own result when it lands.
    entry.cancelled = true;
    _disposeController(entry);
    // The native iOS warm is a separate resource with its own pool, so it has
    // to be released explicitly — the Dart entry going away does not free it.
    unawaited(_stopNativeAsset(playbackId));

    if (cancelled && entry.status != FastPixPreloadStatus.failed) {
      entry.status = FastPixPreloadStatus.cancelled;
      _emit(
        FastPixPreloadCancelledEvent(
          timestamp: DateTime.now(),
          playbackId: playbackId,
          strategy: entry.strategy,
          networkType: FastPixNetworkMonitor.instance.current,
        ),
      );
    }
  }

  void _disposeController(_PreloadEntry entry) {
    // `dispose()` returns early when `autoDispose` is false, so without
    // `forceDispose` the decoder — and for DRM the MediaDrm session — leaks.
    // That is the exact failure this feature exists to avoid causing.
    entry.controller?.dispose(forceDispose: true);
    entry.controller = null;
  }

  void _emit(FastPixPlayerEvent event) => _eventManager.emit(event);
}
