import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/foundation.dart';

import '../enums/fastpix_network_type.dart';
import '../utils/fastpix_network_monitor.dart';
import 'fastpix_engine_accessor.dart';

/// Fetches the selected in-manifest subtitle's segments again once the
/// network is back.
///
/// The engine downloads a segmented subtitle a few segments ahead of the
/// playhead, and remembers each segment it has asked for. A download that
/// fails offline is swallowed — it comes back as no cues, not as an error —
/// and the segment is remembered all the same, so it is never asked for
/// again: after a network drop the captions stayed missing for that stretch,
/// on both platforms, unless the player itself failed and was reloaded.
///
/// Selecting the source again is the only way to make the engine forget what
/// it asked for. The cues it already holds are put back straight after, so
/// the caption on screen does not blink and the stretch behind the playhead
/// is kept; the engine draws the first cue that matches, so a segment fetched
/// twice is harmless.
///
/// Two triggers: the network coming back, and a few
/// timed attempts after it, because a connection is often reported before
/// its internet works. The connectivity listener runs only for a source that
/// offers a segmented in-manifest track; each refresh acts only while one is
/// selected. A WiFi that stays joined while its internet
/// comes and goes reports nothing, and is not covered.
class FastPixManifestSubtitleRecovery {
  FastPixManifestSubtitleRecovery(
    this._engine, {
    this.retryDelays = defaultRetryDelays,
  });

  final FastPixEngineAccessor _engine;

  /// The waits, after the network comes back, before each further refresh.
  static const List<Duration> defaultRetryDelays = <Duration>[
    Duration(seconds: 3),
    Duration(seconds: 8),
    Duration(seconds: 20),
  ];

  /// [defaultRetryDelays] unless a test asks for shorter ones.
  final List<Duration> retryDelays;

  FastPixNetworkMonitor get _network => FastPixNetworkMonitor.instance;

  StreamSubscription<FastPixNetworkType>? _networkChanges;
  final List<Timer> _timers = <Timer>[];
  bool _disposed = false;

  /// Listen for the network while the engine offers a segmented in-manifest
  /// track. Called when a source's subtitle tracks are listed, and on every
  /// subtitle change the engine reports — which is not a reliable signal on
  /// its own: the engine announces no change when it selects a segmented
  /// source.
  void reconcile() {
    if (_disposed) return;
    final offered = _engine()?.betterPlayerSubtitlesSourceList ??
        const <BetterPlayerSubtitlesSource>[];
    if (offered.any(_isSegmentedManifest)) {
      unawaited(_network.start());
      _networkChanges ??= _network.changes.listen(_onNetworkChanged);
    } else {
      unawaited(_networkChanges?.cancel());
      _networkChanges = null;
    }
  }

  void dispose() {
    _disposed = true;
    _cancelTimers();
    unawaited(_networkChanges?.cancel());
    _networkChanges = null;
  }

  void _onNetworkChanged(FastPixNetworkType type) {
    if (_disposed) return;
    _cancelTimers();
    if (type == FastPixNetworkType.none || type == FastPixNetworkType.unknown) {
      return;
    }
    _refresh();
    // Timers run against whichever engine is current then, so a reload after
    // the drop — a new engine — is refreshed too.
    for (final delay in retryDelays) {
      _timers.add(Timer(delay, _refresh));
    }
  }

  void _cancelTimers() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }

  /// Select the selected source again, keeping its cues.
  @visibleForTesting
  void debugRefresh() => _refresh();

  void _refresh() {
    if (_disposed) return;
    final engine = _engine();
    final source = _selectedSegmented(engine);
    if (engine == null || source == null) return;
    // A copy, so a download still in flight for the old one — likely failed —
    // is discarded by the engine rather than remembered again.
    final copy = BetterPlayerSubtitlesSource(
      type: source.type,
      name: source.name,
      urls: source.urls,
      content: source.content,
      selectedByDefault: source.selectedByDefault,
      headers: source.headers,
      asmsIsSegmented: source.asmsIsSegmented,
      asmsSegmentsTime: source.asmsSegmentsTime,
      asmsSegments: source.asmsSegments,
    );
    final list = engine.betterPlayerSubtitlesSourceList;
    final index = list.indexWhere((s) => identical(s, source));
    if (index >= 0) list[index] = copy;
    final kept = engine.subtitlesLines.toList();
    unawaited(
      Future<void>.sync(() => engine.setupSubtitleSource(copy)).then((_) {
        // Only if nothing else was selected meanwhile.
        if (identical(engine.betterPlayerSubtitlesSource, copy)) {
          engine.subtitlesLines.addAll(kept);
        }
      }).catchError((Object _) {}),
    );
  }

  /// The selected source when it is a segmented in-manifest one, else null.
  static BetterPlayerSubtitlesSource? _selectedSegmented(
    BetterPlayerController? engine,
  ) {
    final source = engine?.betterPlayerSubtitlesSource;
    return source != null &&
            _isSegmentedManifest(source) &&
            // A track the prefetcher completed has nothing left to fetch.
            (source.asmsSegments?.isNotEmpty ?? false)
        ? source
        : null;
  }

  static bool _isSegmentedManifest(BetterPlayerSubtitlesSource source) =>
      source.type == BetterPlayerSubtitlesSourceType.network &&
      source.asmsIsSegmented == true;
}
