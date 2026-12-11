import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:better_player_plus/better_player_plus.dart';

import '../enums/fastpix_network_type.dart';
import '../utils/fastpix_network_monitor.dart';
import '../utils/fastpix_subtitle_track_store.dart';
import 'fastpix_engine_accessor.dart';

/// Fetches a master playlist; null when it could not be read.
typedef FastPixManifestFetch =
    Future<String?> Function(String url, Map<String, String>? headers);

/// Reads the subtitle renditions of a master playlist, fetching each one's
/// own playlist. A rendition whose playlist could not be read is left out.
typedef FastPixManifestSubtitleParse =
    Future<List<BetterPlayerAsmsSubtitle>> Function(String data, String url);

/// Puts back in-manifest subtitle tracks the engine failed to list.
///
/// The engine reads the master playlist and each subtitle playlist itself, in
/// Dart, once, as a player is set up. A read that fails — common on a weak
/// network — is logged and swallowed: the master gone means no in-manifest
/// subtitles at all, one subtitle playlist gone means that language missing,
/// for the life of the player. A preloaded player carries what it read when
/// it was warmed into the video it is adopted for.
///
/// So once the engine has finished (it appends its "off" source last), the
/// master's declared subtitle names are compared with what the engine lists.
/// One small request when nothing is missing. When something is, the
/// missing renditions are read and inserted before "off", and the read is
/// retried — on the network coming back and after a few timed waits — until
/// every declared track is listed.
///
/// Offline the master cannot be read at all, though the video plays from the
/// platform cache. So the tracks a previous player of the same stream listed
/// are kept in [FastPixSubtitleTrackStore] and put back in the menu at once
/// — fully working when their cues were downloaded whole, otherwise listed and
/// captioned once the network is back. A track put back from the store whose
/// cues are not all in memory carries segment URLs that may have expired, so
/// it is replaced by a freshly read one as soon as the master can be read.
///
/// Resolutions never go missing like this, because the engine reads them from
/// the master alone; each subtitle track costs it one more request, for its
/// own playlist, and a track whose playlist fails is dropped from the menu
/// although the master named it. So the master's text is kept ([prime] reads
/// it as a source loads, and every read here keeps it), and offline every
/// track it declares goes in the menu: complete when its cues are in memory,
/// otherwise listed only, and read in full once the network is back — or as
/// soon as the viewer picks it.
class FastPixManifestSubtitleListCheck {
  FastPixManifestSubtitleListCheck(
    this._engine, {
    FastPixManifestFetch? fetch,
    FastPixManifestSubtitleParse? parse,
    BetterPlayerDataSource? Function(BetterPlayerController engine)?
    dataSourceOf,
    this.retryDelays = defaultRetryDelays,
  }) : _fetch = fetch ?? _fetchMaster,
       _parse = parse ?? _parseSubtitles,
       _dataSourceOf = dataSourceOf ?? _engineDataSource;

  final FastPixEngineAccessor _engine;
  final BetterPlayerDataSource? Function(BetterPlayerController engine)
  _dataSourceOf;

  static BetterPlayerDataSource? _engineDataSource(
    BetterPlayerController engine,
  ) => engine.betterPlayerDataSource;
  final FastPixManifestFetch _fetch;
  final FastPixManifestSubtitleParse _parse;

  /// The waits before each retry while tracks are still missing.
  static const List<Duration> defaultRetryDelays = <Duration>[
    Duration(seconds: 3),
    Duration(seconds: 8),
    Duration(seconds: 20),
  ];

  /// [defaultRetryDelays] unless a test asks for shorter ones.
  final List<Duration> retryDelays;

  FastPixNetworkMonitor get _network => FastPixNetworkMonitor.instance;

  /// The engine player checked, or being checked. A new one is checked anew.
  BetterPlayerController? _checked;
  bool _loading = false;
  int _attempt = 0;

  /// The listed-only track last picked, so picking it again is one read, not
  /// one per progress tick.
  BetterPlayerSubtitlesSource? _readForSelection;
  Timer? _retryTimer;
  StreamSubscription<FastPixNetworkType>? _networkChanges;
  bool _disposed = false;

  /// Check the current engine player once it has finished listing its tracks.
  /// Cheap when there is nothing to do; called on every progress tick.
  void check() {
    if (_disposed) return;
    final engine = _engine();
    if (engine == null) return;
    if (identical(engine, _checked)) {
      _readIfPicked(engine);
      return;
    }
    final source = _dataSourceOf(engine);
    if (source == null || !(source.useAsmsSubtitles ?? false)) return;
    if (source.videoFormat != BetterPlayerVideoFormat.hls &&
        !BetterPlayerAsmsUtils.isDataSourceHls(source.url)) {
      return;
    }
    // Still reading the manifest.
    if (!engine.betterPlayerSubtitlesSourceList.any(_isOff)) return;
    _finish();
    _checked = engine;
    _attempt = 0;
    unawaited(_verify(engine));
  }

  void dispose() {
    _disposed = true;
    _finish();
  }

  /// Read [source]'s master playlist and keep it, so the subtitle menu can be
  /// filled from it if the network drops before the engine has read every
  /// subtitle playlist. Called as a source loads, alongside the engine's own
  /// read; nothing waits on it. Never throws.
  Future<void> prime(BetterPlayerDataSource source) async {
    try {
      if (_disposed || !(source.useAsmsSubtitles ?? false)) return;
      if (source.liveStream ?? false) return;
      if (source.videoFormat != BetterPlayerVideoFormat.hls &&
          !BetterPlayerAsmsUtils.isDataSourceHls(source.url)) {
        return;
      }
      final key = FastPixSubtitleTrackStore.keyOf(source);
      if (key == null) return;
      final data = await _fetch(source.url, _headers(source.headers));
      if (data != null && declaredSubtitleNames(data).isNotEmpty) {
        _store.rememberMaster(key, data);
      }
    } catch (_) {
      // Best effort.
    }
  }

  /// The viewer picked a listed-only track: read the master again now rather
  /// than wait for the next timed retry.
  void _readIfPicked(BetterPlayerController engine) {
    final selected = engine.betterPlayerSubtitlesSource;
    if (selected == null ||
        !_isStale(selected) ||
        identical(selected, _readForSelection) ||
        _loading) {
      return;
    }
    _readForSelection = selected;
    unawaited(_verify(engine));
  }

  Future<void> _verify(BetterPlayerController engine) async {
    if (_loading) return;
    _loading = true;
    try {
      final complete = await _restoreMissing(engine);
      if (complete == null) return;
      if (complete) {
        _finish();
      } else {
        _scheduleRetry(engine);
      }
    } catch (_) {
      if (_isCurrent(engine)) _scheduleRetry(engine);
    } finally {
      _loading = false;
    }
  }

  /// Read the master and list the declared tracks [engine] is missing. True
  /// when every one is listed, false when some still are not or the read
  /// failed, null when the player was replaced meanwhile.
  Future<bool?> _restoreMissing(BetterPlayerController engine) async {
    final source = _dataSourceOf(engine)!;
    final url = source.url;
    _remember(engine);
    // From the kept master, at once: a read that is going to fail offline
    // can take many seconds to.
    _insertRemembered(engine);
    final data = await _fetch(url, _headers(source.headers));
    if (!_isCurrent(engine)) return null;
    final key = FastPixSubtitleTrackStore.keyOf(source);
    if (data != null && key != null) _store.rememberMaster(key, data);
    if (data == null) {
      _insertRemembered(engine);
      return false;
    }
    final declared = declaredSubtitleNames(data);
    if (_missing(engine, declared).isEmpty) return true;
    final parsed = await _parse(data, url);
    if (!_isCurrent(engine)) return null;
    _insert(engine, parsed, _missing(engine, declared));
    _remember(engine);
    // A track whose playlist could not be read is still listed.
    _insertRemembered(engine);
    return _missing(engine, declared).isEmpty;
  }

  bool _isCurrent(BetterPlayerController engine) =>
      !_disposed && identical(_engine(), engine) && identical(_checked, engine);

  void _scheduleRetry(BetterPlayerController engine) {
    _retryTimer?.cancel();
    _retryTimer = null;
    unawaited(_network.start());
    _networkChanges ??= _network.changes.listen((type) {
      if (type == FastPixNetworkType.none ||
          type == FastPixNetworkType.unknown) {
        return;
      }
      final checked = _checked;
      if (checked == null || !_isCurrent(checked)) return;
      // A new connection earns a fresh series of timed attempts.
      _attempt = 0;
      _retryTimer?.cancel();
      _retryTimer = null;
      unawaited(_verify(checked));
    });
    if (_attempt < retryDelays.length) {
      _retryTimer = Timer(retryDelays[_attempt++], () {
        _retryTimer = null;
        if (_isCurrent(engine)) unawaited(_verify(engine));
      });
    }
  }

  /// Stop retrying and listening. The check of [_checked] is over.
  void _finish() {
    _retryTimer?.cancel();
    _retryTimer = null;
    unawaited(_networkChanges?.cancel());
    _networkChanges = null;
  }

  /// Insert the renditions named in [missing], in the master's order, before
  /// the engine's "off" source, built as the engine builds its own. One put
  /// back from the store is replaced where it stands.
  void _insert(
    BetterPlayerController engine,
    List<BetterPlayerAsmsSubtitle> parsed,
    Set<String> missing,
  ) {
    final list = engine.betterPlayerSubtitlesSourceList;
    for (final subtitle in parsed) {
      final name = subtitle.name;
      if (name == null || !missing.contains(name)) continue;
      final fresh = BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.network,
        name: name,
        urls: subtitle.realUrls,
        asmsIsSegmented: subtitle.isSegmented,
        asmsSegmentsTime: subtitle.segmentsTime,
        asmsSegments: subtitle.segments,
        selectedByDefault: subtitle.isDefault,
      );
      final stale = list.indexWhere((s) => _isStale(s) && s.name == name);
      if (stale >= 0) {
        final old = list[stale];
        list[stale] = fresh;
        if (identical(engine.betterPlayerSubtitlesSource, old)) {
          _reselect(engine, fresh);
        }
        continue;
      }
      final off = list.indexWhere(_isOff);
      list.insert(off < 0 ? list.length : off, fresh);
    }
  }

  /// Select [fresh] in place of the selected stale track, keeping its cues.
  static void _reselect(
    BetterPlayerController engine,
    BetterPlayerSubtitlesSource fresh,
  ) {
    final kept = engine.subtitlesLines.toList();
    unawaited(
      Future<void>.sync(() => engine.setupSubtitleSource(fresh)).then((_) {
        if (identical(engine.betterPlayerSubtitlesSource, fresh)) {
          engine.subtitlesLines.addAll(kept);
        }
      }).catchError((Object _) {}),
    );
  }

  FastPixSubtitleTrackStore get _store => FastPixSubtitleTrackStore.instance;

  /// Tracks put back from the store, not read from this player's master.
  final Expando<bool> _fromStore = Expando<bool>();

  /// Put back from the store and not complete: replaced once the master can
  /// be read, since its segment URLs may have expired.
  bool _isStale(BetterPlayerSubtitlesSource source) =>
      _fromStore[source] == true &&
      !FastPixSubtitleTrackStore.isCompleted(source);

  /// Keep the in-manifest tracks [engine] lists, as read from a master.
  void _remember(BetterPlayerController engine) {
    final key = FastPixSubtitleTrackStore.keyOf(_dataSourceOf(engine));
    if (key == null) return;
    final listed = engine.betterPlayerSubtitlesSourceList
        .where(_isManifest)
        .toList();
    // Only a list wholly read from a master is a fresh one.
    if (listed.isEmpty ||
        listed.any((s) =>
            _fromStore[s] == true || FastPixSubtitleTrackStore.isCompleted(s))) {
      return;
    }
    _store.rememberTracks(key, listed);
  }

  /// Put back, before "off", every track the kept master declares, or failing
  /// that every stored track, that [engine] does not list. A track whose cues
  /// are all stored goes back complete, needing no network; one read before
  /// goes back as read; any other is listed from the master alone.
  void _insertRemembered(BetterPlayerController engine) {
    final key = FastPixSubtitleTrackStore.keyOf(_dataSourceOf(engine));
    if (key == null) return;
    final list = engine.betterPlayerSubtitlesSourceList;
    final listed = {for (final s in list.where(_isManifest)) s.name};
    final stored = {for (final t in _store.tracksFor(key)) t.name: t};
    final declared = _declaredFor(key);
    for (final name in _namesToRestore(declared, stored)) {
      if (listed.contains(name)) continue;
      final isDefault = declared.any((d) => d.name == name && d.isDefault);
      final source = _restoredSource(key, name, stored[name], isDefault);
      _fromStore[source] = true;
      _insertBeforeOff(list, source);
    }
  }

  /// The tracks the kept master of [key] declares; none when none is kept.
  List<({String name, bool isDefault})> _declaredFor(String key) {
    final master = _store.masterFor(key);
    if (master == null) return const <({String name, bool isDefault})>[];
    return declaredSubtitles(master);
  }

  /// The names to put back: those the master declares, or failing that those
  /// stored.
  static List<String> _namesToRestore(
    List<({String name, bool isDefault})> declared,
    Map<String?, BetterPlayerSubtitlesSource> stored,
  ) {
    if (declared.isNotEmpty) return [for (final d in declared) d.name];
    return [for (final name in stored.keys) if (name != null) name];
  }

  /// Insert [source] before the engine's "off" source, or last without one.
  static void _insertBeforeOff(
    List<BetterPlayerSubtitlesSource> list,
    BetterPlayerSubtitlesSource source,
  ) {
    final off = list.indexWhere(_isOff);
    list.insert(off < 0 ? list.length : off, source);
  }

  /// The source to put back for track [name]: complete when its cues are
  /// stored, as read before when [track] was, otherwise listed only. Always a
  /// copy, so one player's selection never touches another's.
  BetterPlayerSubtitlesSource _restoredSource(
    String key,
    String name,
    BetterPlayerSubtitlesSource? track,
    bool isDefault,
  ) {
    if (_store.cuesFor(key, name) != null) {
      return FastPixSubtitleTrackStore.completedCopyOf(
        track ??
            FastPixSubtitleTrackStore.listedOnly(name, isDefault: isDefault),
      );
    }
    if (track != null) {
      return BetterPlayerSubtitlesSource(
        type: track.type,
        name: track.name,
        urls: track.urls,
        selectedByDefault: track.selectedByDefault,
        headers: track.headers,
        asmsIsSegmented: track.asmsIsSegmented,
        asmsSegmentsTime: track.asmsSegmentsTime,
        asmsSegments: track.asmsSegments,
      );
    }
    return FastPixSubtitleTrackStore.listedOnly(name, isDefault: isDefault);
  }

  static bool _isManifest(BetterPlayerSubtitlesSource source) =>
      source.type == BetterPlayerSubtitlesSourceType.network;

  /// The names in [declared] the engine does not list, or lists only from the
  /// store with segment URLs that may have expired.
  Set<String> _missing(
    BetterPlayerController engine,
    List<String> declared,
  ) {
    final listed = <String?>{
      for (final source in engine.betterPlayerSubtitlesSourceList)
        if (_isManifest(source) && !_isStale(source)) source.name,
    };
    return {
      for (final name in declared)
        if (!listed.contains(name)) name,
    };
  }

  static bool _isOff(BetterPlayerSubtitlesSource source) =>
      source.type == BetterPlayerSubtitlesSourceType.none;

  static Map<String, String>? _headers(Map<String, String?>? headers) =>
      headers == null
          ? null
          : {
              for (final entry in headers.entries)
                if (entry.value != null) entry.key: entry.value!,
            };

  static final RegExp _name = RegExp(r'NAME="([^"]*)"');
  static final RegExp _default = RegExp(r'DEFAULT=YES');

  /// Each subtitle rendition a master playlist declares: its `NAME`, the name
  /// the engine gives the track, and whether it is the default.
  static List<({String name, bool isDefault})> declaredSubtitles(
    String master,
  ) => [
    for (final line in const LineSplitter().convert(master))
      if (line.startsWith('#EXT-X-MEDIA:') && line.contains('TYPE=SUBTITLES'))
        if (_name.firstMatch(line)?.group(1) case final name?)
          (name: name, isDefault: _default.hasMatch(line)),
  ];

  /// The `NAME` of each subtitle rendition a master playlist declares, which
  /// is the name the engine gives the track.
  static List<String> declaredSubtitleNames(String master) => [
    for (final line in const LineSplitter().convert(master))
      if (line.startsWith('#EXT-X-MEDIA:') && line.contains('TYPE=SUBTITLES'))
        if (_name.firstMatch(line)?.group(1) case final name?) name,
  ];

  static final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);

  static Future<String?> _fetchMaster(
    String url,
    Map<String, String>? headers,
  ) async {
    try {
      final request = await _http.getUrl(Uri.parse(url));
      headers?.forEach(request.headers.add);
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 15));
      return response.statusCode == HttpStatus.ok ? body : null;
    } catch (_) {
      return null;
    }
  }

  static Future<List<BetterPlayerAsmsSubtitle>> _parseSubtitles(
    String data,
    String url,
  ) async => (await BetterPlayerAsmsUtils.parse(data, url)).subtitles ?? [];
}
