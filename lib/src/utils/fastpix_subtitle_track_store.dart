import 'dart:collection';

import 'package:better_player_plus/better_player_plus.dart';
// The cue type is not exported from the engine's barrel.
// ignore: implementation_imports
import 'package:better_player_plus/src/subtitles/better_player_subtitle.dart';
import 'package:flutter/foundation.dart';

/// The in-manifest subtitle tracks of recently played streams, and the cues
/// of each track downloaded whole, kept for the life of the process.
///
/// The engine lists in-manifest tracks by reading the master playlist and
/// each subtitle playlist itself, in Dart, over its own HTTP client — not
/// through the platform cache the video plays from. So a player set up
/// offline plays a cached video with an empty subtitle menu. What a previous
/// player of the same stream listed is kept here to fill that menu, and a
/// track whose cues are kept here needs no network at all.
///
/// Keyed by the master playlist's URL without its query, which for FastPix is
/// the playback ID: a signed source's token changes on every resolution and
/// would make every lookup miss.
///
/// The master playlist's text is kept too: it names every subtitle track,
/// so the menu can list them all offline, as it lists every resolution, even
/// when the subtitle playlists themselves were never read.
///
/// In memory only: an app restarted offline starts with nothing.
class FastPixSubtitleTrackStore {
  FastPixSubtitleTrackStore._();

  static final FastPixSubtitleTrackStore instance =
      FastPixSubtitleTrackStore._();

  /// Streams kept. The oldest is dropped beyond this; a whole track's cues
  /// are a few hundred KiB.
  static const int maxStreams = 10;

  final LinkedHashMap<String, _Entry> _entries =
      LinkedHashMap<String, _Entry>();

  /// The key for [source], or null when there is no URL to key by.
  static String? keyOf(BetterPlayerDataSource? source) {
    final url = source?.url;
    if (url == null || url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    return uri.replace(query: '', fragment: '').toString().replaceAll('?', '');
  }

  /// A copy of [source] with no segments left to fetch, for a track whose
  /// cues are all in memory. Still flagged segmented, so it is reported as an
  /// in-manifest track.
  static BetterPlayerSubtitlesSource completedCopyOf(
    BetterPlayerSubtitlesSource source,
  ) => BetterPlayerSubtitlesSource(
    type: source.type,
    name: source.name,
    urls: source.urls,
    content: source.content,
    selectedByDefault: source.selectedByDefault,
    headers: source.headers,
    asmsIsSegmented: true,
    asmsSegmentsTime: source.asmsSegmentsTime,
    asmsSegments: const <BetterPlayerAsmsSubtitleSegment>[],
  );

  /// Whether [source] is a copy with nothing left to fetch.
  static bool isCompleted(BetterPlayerSubtitlesSource source) =>
      source.asmsIsSegmented == true &&
      (source.asmsSegments?.isEmpty ?? false) &&
      !isListedOnly(source);

  static final Expando<bool> _listedOnly = Expando<bool>();

  /// A track listed from the master's declaration alone, its own playlist not
  /// read yet: in the menu, with nothing to show until it is.
  static BetterPlayerSubtitlesSource listedOnly(
    String name, {
    bool isDefault = false,
  }) {
    final source = BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.network,
      name: name,
      selectedByDefault: isDefault,
      // Flagged segmented, so it is reported as an in-manifest track, with no
      // segments, so the engine fetches nothing for it.
      asmsIsSegmented: true,
      asmsSegments: const <BetterPlayerAsmsSubtitleSegment>[],
    );
    _listedOnly[source] = true;
    return source;
  }

  /// Whether [source] was made by [listedOnly].
  static bool isListedOnly(BetterPlayerSubtitlesSource source) =>
      _listedOnly[source] == true;

  void rememberMaster(String key, String master) {
    if (master.isEmpty) return;
    _touch(key).master = master;
  }

  String? masterFor(String key) => _entries[key]?.master;

  void rememberTracks(String key, List<BetterPlayerSubtitlesSource> tracks) {
    if (tracks.isEmpty) return;
    _touch(key).tracks = List<BetterPlayerSubtitlesSource>.unmodifiable(tracks);
  }

  List<BetterPlayerSubtitlesSource> tracksFor(String key) =>
      _entries[key]?.tracks ?? const <BetterPlayerSubtitlesSource>[];

  void rememberCues(String key, String? name, List<BetterPlayerSubtitle> cues) {
    if (name == null) return;
    _touch(key).cues[name] = List<BetterPlayerSubtitle>.unmodifiable(cues);
  }

  List<BetterPlayerSubtitle>? cuesFor(String key, String? name) =>
      name == null ? null : _entries[key]?.cues[name];

  @visibleForTesting
  void debugClear() => _entries.clear();

  _Entry _touch(String key) {
    final entry = _entries.remove(key) ?? _Entry();
    _entries[key] = entry;
    while (_entries.length > maxStreams) {
      _entries.remove(_entries.keys.first);
    }
    return entry;
  }
}

class _Entry {
  String? master;
  List<BetterPlayerSubtitlesSource> tracks =
      const <BetterPlayerSubtitlesSource>[];
  final Map<String, List<BetterPlayerSubtitle>> cues =
      <String, List<BetterPlayerSubtitle>>{};
}
