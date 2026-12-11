import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:better_player_plus/better_player_plus.dart';
// The cue type is not exported from the engine's barrel.
// ignore: implementation_imports
import 'package:better_player_plus/src/subtitles/better_player_subtitle.dart';
// ignore: implementation_imports
import 'package:better_player_plus/src/subtitles/better_player_subtitles_factory.dart';
import 'package:flutter/foundation.dart';

import '../utils/fastpix_subtitle_track_store.dart';
import 'fastpix_engine_accessor.dart';

/// Fetches one subtitle segment. Returns its body, or null when it could not
/// be fetched — unlike the engine's own fetch, which reports a failure as an
/// empty segment. Injectable so the prefetcher is testable without a network.
typedef FastPixSubtitleSegmentFetcher =
    Future<String?> Function(String url, Map<String, String>? headers);

/// Downloads the whole of the selected in-manifest subtitle while the video
/// plays, so captions survive the network dropping.
///
/// The engine downloads a segmented subtitle only five segments — about
/// thirty seconds — ahead of the playhead, while the video buffers much
/// further. Go offline and the picture plays on from its buffer but the
/// captions stop within half a minute, and the segments that failed are
/// never asked for again.
///
/// So, once playback is under way, every segment of the selected track is
/// fetched in the background, nearest the playhead first, a few at a time. A
/// whole track is typically 100–300 KiB. Nothing waits on it, so start-up is
/// exactly as fast as before.
///
/// Once every segment is in, the track is swapped, in the engine's own list,
/// for a copy with no segments left to fetch. The engine's loader then finds
/// nothing to do and makes no more requests, and the cues are put back from
/// memory whenever the track is selected again. The copy is still flagged
/// segmented, so the track is reported as in-manifest exactly as before.
///
/// Driven by [reconcile], which is cheap and called on every progress tick
/// and subtitle change: a progress tick is the first sign that playback has
/// started, and the engine announces nothing when it selects a segmented
/// track. A failed batch is retried on a later tick after a growing pause, so
/// an offline player does not try twice a second.
///
/// A completed track's cues are also kept in [FastPixSubtitleTrackStore], so
/// playing the same stream again completes the track at once, with no
/// network, and a track the store put back in an offline menu shows its
/// captions.
///
/// Live streams are left alone: their segment list keeps growing, so there is
/// never a whole track to fetch.
class FastPixManifestSubtitlePrefetcher {
  FastPixManifestSubtitlePrefetcher(
    this._engine, {
    FastPixSubtitleSegmentFetcher? fetcher,
    this.concurrency = 3,
    this.initialRetryPause = const Duration(seconds: 3),
    this.maxRetryPause = const Duration(seconds: 30),
    DateTime Function()? now,
    BetterPlayerDataSource? Function(BetterPlayerController engine)?
    dataSourceOf,
  }) : _fetcher = fetcher,
       _now = now ?? DateTime.now,
       _dataSourceOf = dataSourceOf ?? _engineDataSource;

  static BetterPlayerDataSource? _engineDataSource(
    BetterPlayerController engine,
  ) => engine.betterPlayerDataSource;
  final BetterPlayerDataSource? Function(BetterPlayerController engine)
  _dataSourceOf;

  final FastPixEngineAccessor _engine;
  final FastPixSubtitleSegmentFetcher? _fetcher;
  final DateTime Function() _now;

  /// Segments fetched at once. Low, so the captions never compete with the
  /// video for bandwidth.
  final int concurrency;

  /// The pause after a failed batch, doubled on each further failure.
  final Duration initialRetryPause;
  final Duration maxRetryPause;

  /// Cues of each completed copy, put back whenever it is selected.
  final Expando<List<BetterPlayerSubtitle>> _completed =
      Expando<List<BetterPlayerSubtitle>>();

  BetterPlayerController? _runEngine;
  BetterPlayerSubtitlesSource? _runSource;
  final Set<String> _fetched = <String>{};
  final List<BetterPlayerSubtitle> _cues = <BetterPlayerSubtitle>[];
  bool _running = false;
  DateTime? _retryAt;
  Duration? _retryPause;
  HttpClient? _client;
  bool _disposed = false;

  void reconcile() {
    if (_disposed) return;
    final engine = _engine();
    final source = engine?.betterPlayerSubtitlesSource;
    if (engine == null || source == null) return;

    final done = _completed[source] ?? _storedCompleted(engine, source);
    if (done != null) {
      // Selecting a track clears the engine's cues; put the whole track back.
      if (engine.subtitlesLines.isEmpty && done.isNotEmpty) {
        engine.subtitlesLines.addAll(done);
      }
      return;
    }

    if (!_isPrefetchable(engine, source)) return;
    if (!identical(engine, _runEngine) || !identical(source, _runSource)) {
      _reset(engine, source);
    }
    if (_running) return;
    final stored = _storedCues(engine, source);
    if (stored != null) {
      _cues
        ..clear()
        ..addAll(stored);
      _complete(engine, source);
      return;
    }
    final retryAt = _retryAt;
    if (retryAt != null && _now().isBefore(retryAt)) return;
    unawaited(_run(engine, source));
  }

  void dispose() {
    _disposed = true;
    _client?.close(force: true);
    _client = null;
  }

  @visibleForTesting
  bool get debugIsRunning => _running;

  void _reset(BetterPlayerController engine, BetterPlayerSubtitlesSource source) {
    _runEngine = engine;
    _runSource = source;
    _fetched.clear();
    _cues.clear();
    _retryAt = null;
    _retryPause = null;
  }

  bool _isCurrent(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
  ) =>
      !_disposed &&
      identical(_engine(), engine) &&
      identical(_runSource, source) &&
      identical(engine.betterPlayerSubtitlesSource, source);

  Future<void> _run(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
  ) async {
    _running = true;
    try {
      final position =
          engine.videoPlayerController?.value.position ?? Duration.zero;
      final pending = _ordered(source.asmsSegments!, position)
          .where((segment) => !_fetched.contains(segment.realUrl))
          .toList();

      for (var i = 0; i < pending.length; i += concurrency) {
        if (!_isCurrent(engine, source)) return;
        final batch = pending.sublist(i, math.min(i + concurrency, pending.length));
        final outcome = await _fetchBatch(engine, source, batch);
        if (outcome == _BatchOutcome.abandoned) return;
        if (outcome == _BatchOutcome.failed) {
          _pauseBeforeRetry();
          return;
        }
        _retryPause = null;
        _retryAt = null;
      }

      if (_isCurrent(engine, source) &&
          _fetched.length >= source.asmsSegments!.length) {
        _complete(engine, source);
      }
    } catch (_) {
      // A subtitle problem must never become a playback problem.
    } finally {
      _running = false;
    }
  }

  /// Fetch and show [batch]. Every segment that arrives is kept, even when
  /// another in the batch failed.
  Future<_BatchOutcome> _fetchBatch(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
    List<BetterPlayerAsmsSubtitleSegment> batch,
  ) async {
    final bodies = await Future.wait(
      batch.map((segment) => _fetch(segment.realUrl, source.headers)),
    );
    if (!_isCurrent(engine, source)) return _BatchOutcome.abandoned;

    var failed = false;
    for (var j = 0; j < batch.length; j++) {
      final body = bodies[j];
      if (body == null) {
        failed = true;
        continue;
      }
      final added = await _addSegment(engine, source, batch[j], body);
      if (!added) return _BatchOutcome.abandoned;
    }
    return failed ? _BatchOutcome.failed : _BatchOutcome.done;
  }

  /// Parse [body] and show its cues. False when the track changed meanwhile.
  Future<bool> _addSegment(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
    BetterPlayerAsmsSubtitleSegment segment,
    String body,
  ) async {
    final cues = await BetterPlayerSubtitlesFactory.parseSubtitles(
      BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.memory,
        content: body,
      ),
    );
    if (!_isCurrent(engine, source)) return false;
    _fetched.add(segment.realUrl);
    _cues.addAll(cues);
    // Shown straight away; the engine draws the first cue that matches, so
    // one it also fetched itself is harmless.
    engine.subtitlesLines.addAll(cues);
    return true;
  }

  /// Wait before the next attempt: [initialRetryPause], doubled after each
  /// further failure, up to [maxRetryPause].
  void _pauseBeforeRetry() {
    final previous = _retryPause;
    Duration pause;
    if (previous == null) {
      pause = initialRetryPause;
    } else {
      pause = previous * 2;
      if (pause > maxRetryPause) pause = maxRetryPause;
    }
    _retryPause = pause;
    _retryAt = _now().add(pause);
  }

  /// Swap [source] for a copy with nothing left to fetch, keeping its cues.
  void _complete(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
  ) {
    final copy = FastPixSubtitleTrackStore.completedCopyOf(source);
    final cues = List<BetterPlayerSubtitle>.unmodifiable(_cues);
    _completed[copy] = cues;
    final key = FastPixSubtitleTrackStore.keyOf(_dataSourceOf(engine));
    if (key != null) _store.rememberCues(key, source.name, cues);

    final list = engine.betterPlayerSubtitlesSourceList;
    final index = list.indexWhere((s) => identical(s, source));
    if (index >= 0) list[index] = copy;

    // Not selected — the copy is only swapped into the menu.
    if (!identical(engine.betterPlayerSubtitlesSource, source)) return;
    unawaited(
      Future<void>.sync(() => engine.setupSubtitleSource(copy)).then((_) {
        // Only if nothing else was selected meanwhile. The whole track, which
        // holds every cue the engine fetched itself.
        if (identical(engine.betterPlayerSubtitlesSource, copy)) {
          engine.subtitlesLines.addAll(cues);
        }
      }).catchError((Object _) {}),
    );
  }

  FastPixSubtitleTrackStore get _store => FastPixSubtitleTrackStore.instance;

  /// The stored cues of [source]'s track, if it was downloaded whole before.
  List<BetterPlayerSubtitle>? _storedCues(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
  ) {
    final key = FastPixSubtitleTrackStore.keyOf(_dataSourceOf(engine));
    return key == null ? null : _store.cuesFor(key, source.name);
  }

  /// The cues of a completed copy made elsewhere — put back in an offline
  /// menu from the store — remembered as this prefetcher's own.
  List<BetterPlayerSubtitle>? _storedCompleted(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
  ) {
    if (source.type != BetterPlayerSubtitlesSourceType.network ||
        !FastPixSubtitleTrackStore.isCompleted(source)) {
      return null;
    }
    final cues = _storedCues(engine, source);
    if (cues != null) _completed[source] = cues;
    return cues;
  }

  /// Segments from the playhead to the end, then those behind it.
  static List<BetterPlayerAsmsSubtitleSegment> _ordered(
    List<BetterPlayerAsmsSubtitleSegment> segments,
    Duration position,
  ) => <BetterPlayerAsmsSubtitleSegment>[
    ...segments.where((s) => s.endTime > position),
    ...segments.where((s) => s.endTime <= position),
  ];

  bool _isPrefetchable(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource source,
  ) =>
      source.type == BetterPlayerSubtitlesSourceType.network &&
      source.asmsIsSegmented == true &&
      (source.asmsSegments?.isNotEmpty ?? false) &&
      _dataSourceOf(engine)?.liveStream != true;

  Future<String?> _fetch(String url, Map<String, String>? headers) {
    final fetcher = _fetcher;
    if (fetcher != null) return fetcher(url, headers);
    return _fetchNetwork(url, headers);
  }

  Future<String?> _fetchNetwork(String url, Map<String, String>? headers) async {
    try {
      final client = _client ??= HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      final request = await client.getUrl(Uri.parse(url));
      headers?.forEach(request.headers.add);
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        unawaited(response.drain<void>().catchError((_) {}));
        return null;
      }
      return await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      return null;
    }
  }
}

/// How fetching one batch of segments ended.
enum _BatchOutcome {
  /// Every segment arrived.
  done,

  /// At least one segment failed; the rest were kept.
  failed,

  /// The track, engine or prefetcher changed meanwhile.
  abandoned,
}
